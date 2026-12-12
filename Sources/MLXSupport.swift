import Foundation
import Darwin

struct MLXRepo: Hashable {
    let repoID: String
    let bytes: Int64
}

enum MLXError: LocalizedError {
    case executableNotFound
    case exited(Int32)
    case timedOut
    case cannotStop(Int32)

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "mlx_lm.server not found. Set its path in Settings."
        case .exited(let status):
            return "mlx_lm.server quit (status \(status)). See the MLX log."
        case .timedOut:
            return "mlx_lm.server didn't answer within 10 minutes."
        case .cannotStop(let code):
            return "Couldn't stop the server (\(String(cString: strerror(code))))."
        }
    }
}

/// mlx_lm.server runs one model per process. Loading starts a server, unloading stops it.
/// Which model is loaded comes from each server's own --model argument, not from /v1/models,
/// which can list every model in the Hugging Face cache.
enum MLXSupport {
    static var defaultCachePath: String { NSHomeDirectory() + "/.cache/huggingface/hub" }
    static let defaultExecutablePath = "~/.local/bin/mlx_lm.server"

    static var logURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Headroom/mlx-server.log")
    }

    // MARK: Hugging Face cache

    /// Lists cached repos whose name mentions MLX, sized by their blob files. Slow on big caches, so run it off the main thread.
    static func scanCache(at path: String) -> [MLXRepo] {
        let root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }

        var repos: [MLXRepo] = []
        for dir in entries where dir.lastPathComponent.hasPrefix("models--") {
            let repoID = String(dir.lastPathComponent.dropFirst("models--".count))
                .replacingOccurrences(of: "--", with: "/")
            guard repoID.lowercased().contains("mlx") else { continue }
            let bytes = blobBytes(in: dir.appendingPathComponent("blobs"))
            guard bytes > 0 else { continue }
            repos.append(MLXRepo(repoID: repoID, bytes: bytes))
        }
        return repos.sorted { $0.repoID.lowercased() < $1.repoID.lowercased() }
    }

    /// Snapshots are symlinks into blobs/, so only blobs are counted. Newer huggingface_hub versions keep
    /// large files in a shared store (hub/blobs) and leave symlinks in the repo's blobs/, so links are followed.
    /// Partial downloads are skipped.
    private static func blobBytes(in dir: URL) -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for file in files where !file.lastPathComponent.hasSuffix(".incomplete") {
            let target = file.resolvingSymlinksInPath()
            guard let values = try? target.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    // MARK: Server lifecycle

    /// Finds mlx_lm.server: the path in Settings first, then the usual install locations and virtual environments.
    static func resolveExecutable(_ configured: String) -> String? {
        let home = NSHomeDirectory()
        var candidates = [
            configured,
            home + "/.local/bin/mlx_lm.server",
            "/opt/homebrew/bin/mlx_lm.server",
            "/usr/local/bin/mlx_lm.server",
            home + "/miniforge3/bin/mlx_lm.server",
            home + "/miniconda3/bin/mlx_lm.server",
            home + "/anaconda3/bin/mlx_lm.server",
        ]
        // Virtual environments, such as ~/.venvs/mlx/bin, plus pipx and uv tool environments.
        for parent in [".venvs", ".virtualenvs", "venvs", ".local/pipx/venvs", ".local/share/uv/tools"] {
            let folder = home + "/" + parent
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for name in names.sorted() where !name.hasPrefix(".") {
                candidates.append(folder + "/" + name + "/bin/mlx_lm.server")
            }
        }
        for candidate in candidates {
            let path = (candidate as NSString).expandingTildeInPath
            if !path.isEmpty && FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// Starts a server for one model and waits until it answers and the weights are in memory.
    static func start(model: String, executable: String, port: Int, extraArguments: String) async throws -> Process {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: logURL.path) {
            fileManager.createFile(atPath: logURL.path, contents: nil)
        }
        let log = try FileHandle(forWritingTo: logURL)
        log.seekToEndOfFile()
        log.write(Data("\n--- \(Date()) starting \(model) on port \(port)\n".utf8))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        var arguments = ["--model", model, "--port", String(port)]
        arguments += extraArguments.split(separator: " ").map(String.init)
        process.arguments = arguments
        process.standardOutput = log
        process.standardError = log
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        process.environment = environment
        try process.run()

        // Wait for the HTTP server, giving up if the process dies or 10 minutes pass.
        let ready = URL(string: "http://127.0.0.1:\(port)/v1/models")!
        let deadline = Date().addingTimeInterval(600)
        var answered = false
        while Date() < deadline {
            guard process.isRunning else { throw MLXError.exited(process.terminationStatus) }
            if (try? await HTTP.get(ready)) != nil {
                answered = true
                break
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        guard answered else {
            process.terminate()
            throw MLXError.timedOut
        }

        // A one-token request makes sure the weights are loaded, in case this version loads lazily.
        _ = try? await HTTP.postJSON(
            URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!,
            body: ["messages": [["role": "user", "content": "hi"]], "max_tokens": 1]
        )
        guard process.isRunning else { throw MLXError.exited(process.terminationStatus) }
        return process
    }

    /// Stops a server: SIGTERM, then SIGKILL after 5 seconds.
    static func stop(pid: pid_t) async throws {
        if kill(pid, SIGTERM) != 0 {
            let code = errno
            if code == ESRCH { return }   // already gone
            throw MLXError.cannotStop(code)
        }
        for _ in 0..<50 {
            if kill(pid, 0) != 0 { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        kill(pid, SIGKILL)
    }
}
