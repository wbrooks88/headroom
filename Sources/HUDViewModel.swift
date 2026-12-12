import Foundation
import AppKit
import Darwin
import SystemConfiguration

@MainActor
final class HUDViewModel: ObservableObject {
    @Published private(set) var memory = MemoryMonitor.read()
    @Published private(set) var models: [LocalAIModel] = []
    @Published private(set) var otherProcesses: [AIProcess] = []
    @Published private(set) var status: [AIBackend: BackendStatus] = [.ollama: .unknown, .lmStudio: .unknown, .mlx: .unknown]
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var fitWarning: FitWarning?
    @Published var selectedFilter: AIBackend?
    @Published private(set) var topApps: [AppMemoryEntry] = []
    @Published private(set) var usage = MemoryUsageScan()
    /// Pages moving between memory and disk, in bytes per second (in plus out).
    @Published private(set) var swapRateBytes: Int64 = 0
    /// The app row showing its quit confirmation.
    @Published var pendingQuitID: String?
    @Published private(set) var quitErrors: [String: String] = [:]

    /// Poll the runtimes often while the panel is open, rarely while it's closed.
    var panelVisible = false {
        didSet {
            if panelVisible && !oldValue {
                Task { await refresh() }
            }
        }
    }

    let computerName = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "This Mac"

    private var mlxRepos: [MLXRepo] = []
    private var mlxServers: [ScannedProcess] = []
    private var lastCacheScan = Date.distantPast
    private var launchedMLX: [pid_t: Process] = [:]
    private var isRefreshing = false
    private var refreshQueued = false
    private var memoryTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var lastSwapSample: (time: TimeInterval, ins: UInt64, outs: UInt64)?
    private var lastSwapActivity: TimeInterval = -.infinity

    /// Below this, swap traffic is background noise.
    private let swappingThreshold: Int64 = 1_048_576

    init() {
        memoryTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.sampleMemory()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                let seconds: UInt64 = (self?.panelVisible ?? false) ? 3 : 15
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            }
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.sampleMemory() }
        }
        source.resume()
        pressureSource = source
    }

    // MARK: - Derived values

    var filteredModels: [LocalAIModel] {
        guard let filter = selectedFilter else { return models }
        return models.filter { $0.backend == filter }
    }

    var loadedModels: [LocalAIModel] {
        filteredModels.filter(\.isLoaded).sorted { $0.memoryBytes > $1.memoryBytes }
    }

    var installedModels: [LocalAIModel] {
        filteredModels.filter { !$0.isLoaded }
    }

    var loadedCount: Int { models.filter(\.isLoaded).count }

    /// Memory held by models and model processes (mostly GPU memory, which macOS counts as wired).
    var aiMemoryBytes: Int64 {
        let modelBytes = models.filter(\.isLoaded).reduce(Int64(0)) { $0 + $1.memoryBytes }
        let processBytes = otherProcesses.reduce(Int64(0)) { $0 + $1.footprintBytes }
        return modelBytes + processBytes
    }

    /// Model memory as a slice of Wired, so it's never counted twice in the bar.
    var aiWiredBytes: Int64 { min(memory.wiredBytes, aiMemoryBytes) }

    // MARK: Who is using memory (adds up to Memory Used)

    /// Models and model runtimes: the larger of what the runtimes report and what their processes hold.
    var aiShareBytes: Int64 { max(aiMemoryBytes, usage.aiBytes) }

    /// Apps and tools you run, measured process by process.
    var appsShareBytes: Int64 { usage.appsBytes }

    /// Everything else in Memory Used: the kernel, system services, graphics and macOS processes.
    var macOSShareBytes: Int64 { max(0, memory.usedBytes - aiShareBytes - appsShareBytes) }

    var reserveBytes: Int64 { Int64(AppSettings.current.reserveGB) * 1_073_741_824 }

    /// Room for the next model: the GPU ceiling minus model memory, capped by free plus cached memory minus the macOS reserve.
    var headroomBytes: Int64 {
        let ramRoom = memory.freeBytes + memory.cachedBytes - reserveBytes
        let gpuRoom = memory.gpuCeilingBytes > 0 ? memory.gpuCeilingBytes - aiMemoryBytes : ramRoom
        return max(0, min(ramRoom, gpuRoom))
    }

    var menuBarText: String {
        let used = String(format: "%.1f/%.0f GB", Bytes.gbValue(memory.usedBytes), Bytes.gbValue(memory.totalBytes))
        return loadedCount > 0 ? "\(used) · \(loadedCount)" : used
    }

    // MARK: - Sampling

    func sampleMemory() {
        apply(MemoryMonitor.read())
    }

    /// True while pages are moving to or from disk.
    var isSwapping: Bool { swapRateBytes >= swappingThreshold }

    /// True if the Mac swapped in the last 30 seconds; used by the fit check.
    var recentlySwapping: Bool { ProcessInfo.processInfo.systemUptime - lastSwapActivity < 30 }

    /// Menu bar symbol: critical pressure wins; warning pressure or active swapping shows a warning.
    var menuBarSymbol: String {
        if memory.pressure == .critical { return MemoryPressure.critical.symbol }
        if memory.pressure == .warning || isSwapping { return MemoryPressure.warning.symbol }
        return memory.pressure.symbol
    }

    /// Stores a sample and works out the swap rate from the change since the previous one.
    private func apply(_ snapshot: MemorySnapshot) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastSwapSample {
            let elapsed = now - last.time
            if elapsed >= 1 {
                let pagesIn = snapshot.swapInPages >= last.ins ? snapshot.swapInPages - last.ins : 0
                let pagesOut = snapshot.swapOutPages >= last.outs ? snapshot.swapOutPages - last.outs : 0
                let bytes = Double(pagesIn + pagesOut) * Double(snapshot.pageSize)
                swapRateBytes = Int64(bytes / elapsed)
                if swapRateBytes >= swappingThreshold {
                    lastSwapActivity = now
                }
                lastSwapSample = (now, snapshot.swapInPages, snapshot.swapOutPages)
            }
        } else {
            lastSwapSample = (now, snapshot.swapInPages, snapshot.swapOutPages)
        }
        memory = snapshot
    }

    /// Runs one refresh at a time; a request made during a refresh runs right after it.
    func refresh(rescanCache: Bool = false) async {
        if rescanCache { lastCacheScan = .distantPast }
        if isRefreshing {
            refreshQueued = true
            return
        }
        isRefreshing = true
        repeat {
            refreshQueued = false
            await performRefresh()
        } while refreshQueued
        isRefreshing = false
    }

    private func performRefresh() async {
        let settings = AppSettings.current
        let ollama = OllamaClient(port: settings.ollamaPort)
        let lmStudio = LMStudioClient(port: settings.lmStudioPort, token: LMStudioToken.value)

        // The Hugging Face cache is re-sized every 5 minutes, or on a manual refresh.
        if Date().timeIntervalSince(lastCacheScan) > 300 {
            let path = settings.hfCachePath
            mlxRepos = await Task.detached(priority: .utility) { MLXSupport.scanCache(at: path) }.value
            lastCacheScan = Date()
        }

        async let ollamaResult = ollama.fetch()
        async let lmStudioResult = lmStudio.fetch()
        async let scanned = Task.detached(priority: .utility) { ProcessInspector.scanAIProcesses() }.value
        async let usageScan = Task.detached(priority: .utility) { ProcessInspector.scanMemoryUsage(limit: 200) }.value
        let (ollamaFetch, lmStudioFetch, processes, scan) = await (ollamaResult, lmStudioResult, scanned, usageScan)

        usage = scan

        // MLX: one row per cached repo, marked loaded when a server runs it; servers for other models get their own row.
        let servers = processes.filter { $0.kind == .mlxServer }
        mlxServers = servers
        var mlxModels = mlxRepos.map { repo -> LocalAIModel in
            let server = servers.first { $0.model == repo.repoID }
            return LocalAIModel(
                name: repo.repoID,
                displayName: repo.repoID.components(separatedBy: "/").last ?? repo.repoID,
                backend: .mlx,
                diskBytes: repo.bytes,
                isLoaded: server != nil,
                memoryBytes: server?.footprintBytes ?? 0,
                pid: server?.pid,
                port: server?.port
            )
        }
        let knownRepos = Set(mlxRepos.map(\.repoID))
        for server in servers where !knownRepos.contains(server.model ?? "") {
            let name = server.model ?? "mlx_lm.server (pid \(server.pid))"
            mlxModels.append(LocalAIModel(
                name: name,
                displayName: name.components(separatedBy: "/").last ?? name,
                backend: .mlx,
                diskBytes: 0,
                isLoaded: true,
                memoryBytes: server.footprintBytes,
                pid: server.pid,
                port: server.port
            ))
        }

        let mlxStatus: BackendStatus
        if !servers.isEmpty {
            mlxStatus = .online
        } else if MLXSupport.resolveExecutable(settings.mlxPath) == nil {
            mlxStatus = .problem("mlx_lm.server not found. Set its path in Settings.")
        } else {
            mlxStatus = .offline
        }

        otherProcesses = processes.compactMap { process -> AIProcess? in
            switch process.kind {
            case .drawThings: return AIProcess(pid: process.pid, label: "Draw Things", footprintBytes: process.footprintBytes)
            case .llamaServer: return AIProcess(pid: process.pid, label: "llama-server", footprintBytes: process.footprintBytes)
            case .mlxServer: return nil
            }
        }

        status = [.ollama: ollamaFetch.status, .lmStudio: lmStudioFetch.status, .mlx: mlxStatus]
        models = (ollamaFetch.models + lmStudioFetch.models + mlxModels).sorted {
            if $0.backend != $1.backend {
                return AIBackend.allCases.firstIndex(of: $0.backend)! < AIBackend.allCases.firstIndex(of: $1.backend)!
            }
            return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        updateTopApps(from: scan.top)
        launchedMLX = launchedMLX.filter { $0.value.isRunning }
        apply(MemoryMonitor.read())
    }

    // MARK: - Actions

    /// Called by a row's switch. A load that may not fit asks for confirmation first.
    func toggle(_ model: LocalAIModel, to load: Bool, force: Bool = false) {
        errors[model.id] = nil
        if load && !force {
            let needed = model.estimatedLoadBytes
            let room = headroomBytes + bytesFreedByLoading(model)
            let tooBig = needed > 0 && needed > room
            let swapping = recentlySwapping
            if tooBig || swapping {
                fitWarning = FitWarning(
                    modelID: model.id, neededBytes: needed, roomBytes: room, tooBig: tooBig, swapping: swapping
                )
                return
            }
        }
        fitWarning = nil
        Task { await perform(model, load: load) }
    }

    func cancelFitWarning() {
        fitWarning = nil
    }

    func unloadAll() {
        let loaded = models.filter(\.isLoaded)
        Task {
            for model in loaded {
                await perform(model, load: false)
            }
        }
    }

    private func perform(_ model: LocalAIModel, load: Bool) async {
        busy.insert(model.id)
        let settings = AppSettings.current
        do {
            switch model.backend {
            case .ollama:
                try await OllamaClient(port: settings.ollamaPort).setLoaded(model.name, loaded: load)

            case .lmStudio:
                let client = LMStudioClient(port: settings.lmStudioPort, token: LMStudioToken.value)
                if load {
                    try await client.load(model.name)
                } else {
                    try await client.unload(instanceIDs: model.instanceIDs)
                }

            case .mlx:
                if load {
                    guard let executable = MLXSupport.resolveExecutable(settings.mlxPath) else {
                        throw MLXError.executableNotFound
                    }
                    // One server per port: stop whatever already listens on the configured port.
                    for server in mlxServers where server.port == settings.mlxPort {
                        try await MLXSupport.stop(pid: server.pid)
                    }
                    let process = try await MLXSupport.start(
                        model: model.name,
                        executable: executable,
                        port: settings.mlxPort,
                        extraArguments: settings.mlxExtraArguments
                    )
                    launchedMLX[process.processIdentifier] = process
                } else if let pid = model.pid {
                    try await MLXSupport.stop(pid: pid)
                }
            }
        } catch {
            errors[model.id] = error.localizedDescription
        }
        busy.remove(model.id)
        await refresh()
    }

    /// The 8 largest apps. Ollama and LM Studio rows show the model memory the runtime reports:
    /// a model file mapped into memory for the GPU doesn't count toward the process's own footprint.
    private func updateTopApps(from entries: [AppMemoryEntry]) {
        var reported: [AIBackend: Int64] = [:]
        for backend in [AIBackend.ollama, .lmStudio] {
            reported[backend] = models
                .filter { $0.backend == backend && $0.isLoaded }
                .reduce(Int64(0)) { $0 + $1.memoryBytes }
        }

        var adjusted: [AppMemoryEntry] = []
        var found: Set<AIBackend> = []
        for var entry in entries {
            if let backend = runtime(of: entry), let bytes = reported[backend] {
                found.insert(backend)
                if bytes > entry.footprintBytes {
                    entry.footprintBytes = bytes
                    entry.reportedByRuntime = true
                }
            }
            adjusted.append(entry)
        }
        // A runtime holding models but with no process we can measure still gets a row.
        for (backend, bytes) in reported where bytes > 0 && !found.contains(backend) {
            adjusted.append(AppMemoryEntry(
                id: "runtime:\(backend.rawValue)",
                name: backend.rawValue,
                bundlePath: nil,
                pids: [],
                footprintBytes: bytes,
                isProtected: false,
                isAIRuntime: true,
                reportedByRuntime: true
            ))
        }

        let top = Array(adjusted.sorted { $0.footprintBytes > $1.footprintBytes }.prefix(8))
        topApps = top
        let live = Set(top.map(\.id))
        if let id = pendingQuitID, !live.contains(id) { pendingQuitID = nil }
        quitErrors = quitErrors.filter { live.contains($0.key) }
    }

    private func runtime(of entry: AppMemoryEntry) -> AIBackend? {
        let bundle = ((entry.bundlePath ?? "") as NSString).lastPathComponent.lowercased()
        if bundle == "ollama.app" || entry.name.lowercased() == "ollama" { return .ollama }
        if bundle == "lm studio.app" { return .lmStudio }
        return nil
    }

    /// Quits an app the way the Dock does (it may ask to save), or force quits it.
    /// A process outside any app gets SIGTERM, or SIGKILL when forced.
    func quit(_ entry: AppMemoryEntry, force: Bool) {
        pendingQuitID = nil
        quitErrors[entry.id] = nil
        guard !entry.isProtected else { return }

        if let app = runningApplication(for: entry) {
            let accepted = force ? app.forceTerminate() : app.terminate()
            if !accepted {
                quitErrors[entry.id] = "\(entry.name) didn't accept the request."
            }
        } else {
            for pid in entry.pids {
                kill(pid, force ? SIGKILL : SIGTERM)
            }
        }

        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await refresh()
            if !force && topApps.contains(where: { $0.id == entry.id }) && quitErrors[entry.id] == nil {
                quitErrors[entry.id] = "Still running. It may be waiting for you to save."
            }
        }
    }

    /// The app's main process, matched by bundle name (helpers have their own bundles).
    private func runningApplication(for entry: AppMemoryEntry) -> NSRunningApplication? {
        guard let bundlePath = entry.bundlePath else { return nil }
        let bundleName = (bundlePath as NSString).lastPathComponent
        for pid in entry.pids {
            if let app = NSRunningApplication(processIdentifier: pid), app.bundleURL?.lastPathComponent == bundleName {
                return app
            }
        }
        return nil
    }

    /// Loading an MLX model replaces the server on the same port, which frees that server's memory.
    private func bytesFreedByLoading(_ model: LocalAIModel) -> Int64 {
        guard model.backend == .mlx else { return 0 }
        let port = AppSettings.current.mlxPort
        return mlxServers.filter { $0.port == port }.reduce(Int64(0)) { $0 + $1.footprintBytes }
    }
}
