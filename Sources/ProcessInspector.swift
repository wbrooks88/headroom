import Foundation
import Darwin

/// A model-related process found by scanning the process table.
struct ScannedProcess {
    enum Kind: Equatable {
        case mlxServer
        case drawThings
        case llamaServer
    }

    let pid: pid_t
    let kind: Kind
    /// Same number as Activity Monitor's Memory column (CPU and GPU memory on Apple silicon).
    let footprintBytes: Int64
    /// `--model` argument, for MLX servers.
    let model: String?
    /// `--port` argument, for MLX servers (8080 when not given).
    let port: Int?
}

enum ProcessInspector {
    /// Finds MLX servers, Draw Things and llama-server, with each one's memory footprint.
    static func scanAIProcesses() -> [ScannedProcess] {
        var found: [ScannedProcess] = []
        for pid in allPIDs() {
            let name = processName(pid)
            guard !name.isEmpty else { continue }
            let lower = name.lowercased()

            if lower.contains("draw things") {
                if let bytes = footprint(of: pid) {
                    found.append(ScannedProcess(pid: pid, kind: .drawThings, footprintBytes: bytes, model: nil, port: nil))
                }
            } else if lower == "llama-server" {
                if let bytes = footprint(of: pid) {
                    found.append(ScannedProcess(pid: pid, kind: .llamaServer, footprintBytes: bytes, model: nil, port: nil))
                }
            } else if lower.hasPrefix("python") || lower.hasPrefix("mlx_lm") {
                let args = arguments(of: pid)
                guard args.contains(where: { $0.hasSuffix("mlx_lm.server") || $0 == "mlx_lm.server" }) else { continue }
                guard let bytes = footprint(of: pid) else { continue }
                let model = value(after: "--model", in: args)
                let port = value(after: "--port", in: args).flatMap { Int($0) } ?? 8080
                found.append(ScannedProcess(pid: pid, kind: .mlxServer, footprintBytes: bytes, model: model, port: port))
            }
        }
        return found
    }

    // MARK: - Top memory users

    private struct MemoryGroup {
        var name: String
        var bundlePath: String?
        var isProtected: Bool
        var isAIRuntime: Bool
        var pids: [pid_t] = []
        var bytes: Int64 = 0
    }

    private static let aiBundles: Set<String> = ["ollama.app", "lm studio.app", "draw things.app"]
    private static let aiExecutables: Set<String> = ["ollama", "llama-server", "lms"]

    /// macOS services that really belong to the apps using them, so they count as your apps.
    private static let appServices: [String: String] = [
        "com.apple.WebKit.WebContent": "Web pages (Safari and other apps)",
        "com.apple.WebKit.GPU": "Web graphics (Safari and other apps)",
        "com.apple.WebKit.Networking": "Web networking (Safari and other apps)",
        "com.apple.Virtualization.VirtualMachine": "Virtual machines (Claude, Docker, UTM)",
    ]

    /// Measures every process this user can see. Apps are grouped with their helper processes;
    /// identical executables are grouped too. Processes of other users (most of macOS) can't be measured.
    static func scanMemoryUsage(limit: Int) -> MemoryUsageScan {
        let ownPID = getpid()
        let ownBundle = Bundle.main.bundlePath
        var groups: [String: MemoryGroup] = [:]

        for pid in allPIDs() where pid != ownPID {
            guard let bytes = footprint(of: pid), bytes > 0 else { continue }
            let path = processPath(pid)
            let shortName = processName(pid)
            // Framework Python runs inside a Python.app bundle, but it's a script runner, not an app:
            // group it by the script it runs, so an MLX server counts as an AI model and not as an app.
            let isPython = shortName.lowercased().hasPrefix("python")
            let key: String
            var group: MemoryGroup

            if !isPython, let range = path.range(of: ".app/") {
                let bundle = String(path[..<range.lowerBound]) + ".app"
                if bundle == ownBundle { continue }
                let bundleName = (bundle as NSString).lastPathComponent
                key = bundle
                group = groups[key] ?? MemoryGroup(
                    name: String(bundleName.dropLast(4)),
                    bundlePath: bundle,
                    isProtected: isProtected(path: bundle, name: ""),
                    isAIRuntime: aiBundles.contains(bundleName.lowercased())
                )
            } else {
                let executable = path.isEmpty ? shortName : (path as NSString).lastPathComponent
                guard !executable.isEmpty else { continue }
                var name = executable
                var script = ""
                if isPython, let found = scriptName(arguments(of: pid)) {
                    script = found
                    name += " · " + found
                }
                var protected = isProtected(path: path, name: shortName)
                if let label = appServices[executable] {
                    name = label
                    protected = false
                }
                let ai = aiExecutables.contains(executable.lowercased())
                    || script.hasPrefix("mlx_lm") || script.hasPrefix("mlx_vlm")
                key = "exe:" + (path.isEmpty ? "pid \(pid)" : path) + "|" + script
                group = groups[key] ?? MemoryGroup(
                    name: name,
                    bundlePath: nil,
                    isProtected: protected,
                    isAIRuntime: ai
                )
            }
            group.pids.append(pid)
            group.bytes += bytes
            groups[key] = group
        }

        var scan = MemoryUsageScan()
        var entries: [AppMemoryEntry] = []
        for (key, group) in groups {
            if group.isProtected {
                scan.systemBytes += group.bytes
            } else if group.isAIRuntime {
                scan.aiBytes += group.bytes
            } else {
                scan.appsBytes += group.bytes
            }
            entries.append(AppMemoryEntry(
                id: key,
                name: group.name,
                bundlePath: group.bundlePath,
                pids: group.pids,
                footprintBytes: group.bytes,
                isProtected: group.isProtected,
                isAIRuntime: group.isAIRuntime
            ))
        }
        scan.top = Array(entries.sorted { $0.footprintBytes > $1.footprintBytes }.prefix(limit))
        return scan
    }

    /// System processes keep a lock instead of a quit button.
    static func isProtected(path: String, name: String) -> Bool {
        if ["loginwindow", "WindowServer", "launchd", "kernel_task"].contains(name) { return true }
        if path.isEmpty { return true }
        if path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/") { return true }
        return ["/System/Library/", "/System/iOSSupport/", "/Library/Apple/", "/sbin/", "/bin/"].contains { path.hasPrefix($0) }
    }

    /// For a python process, the script or module it runs.
    private static func scriptName(_ args: [String]) -> String? {
        var index = 1
        while index < args.count {
            let arg = args[index]
            if arg == "-m", index + 1 < args.count { return args[index + 1] }
            if !arg.hasPrefix("-") { return (arg as NSString).lastPathComponent }
            index += 1
        }
        return nil
    }

    // MARK: - libproc helpers

    static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer { buffer -> Int32 in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<pid_t>.size))
        }
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }
    }

    static func processName(_ pid: pid_t) -> String {
        let size = 256
        var buffer = [CChar](repeating: 0, count: size)
        let length = proc_name(pid, &buffer, UInt32(size))
        guard length > 0 else { return "" }
        return string(from: buffer)
    }

    static func processPath(_ pid: pid_t) -> String {
        let size = 4096   // PROC_PIDPATHINFO_MAXSIZE
        var buffer = [CChar](repeating: 0, count: size)
        let length = proc_pidpath(pid, &buffer, UInt32(size))
        guard length > 0 else { return "" }
        return string(from: buffer)
    }

    /// Physical footprint, as Activity Monitor's Memory column shows it. Nil if the process is gone or not ours.
    static func footprint(of pid: pid_t) -> Int64? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        return Int64(usage.ri_phys_footprint)
    }

    /// Command-line arguments of a process (argv), read with KERN_PROCARGS2.
    static func arguments(of pid: pid_t) -> [String] {
        var argMax: Int32 = 0
        var argMaxSize = MemoryLayout<Int32>.size
        var argMaxMIB: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&argMaxMIB, 2, &argMax, &argMaxSize, nil, 0) == 0, argMax > 0 else { return [] }

        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        var length = Int(argMax)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0, length > 4 else { return [] }

        // Layout: argc (Int32), executable path, padding NULs, then argc NUL-terminated strings.
        let argc = Int(Int32(buffer[0]) | Int32(buffer[1]) << 8 | Int32(buffer[2]) << 16 | Int32(buffer[3]) << 24)
        var index = 4
        while index < length && buffer[index] != 0 { index += 1 }
        while index < length && buffer[index] == 0 { index += 1 }

        var args: [String] = []
        while index < length && args.count < argc {
            let start = index
            while index < length && buffer[index] != 0 { index += 1 }
            args.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return args
    }

    private static func value(after flag: String, in args: [String]) -> String? {
        for (i, arg) in args.enumerated() {
            if arg == flag, i + 1 < args.count { return args[i + 1] }
            if arg.hasPrefix(flag + "=") { return String(arg.dropFirst(flag.count + 1)) }
        }
        return nil
    }

    private static func string(from buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
