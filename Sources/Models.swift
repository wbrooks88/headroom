import Foundation

// MARK: - Backends

enum AIBackend: String, CaseIterable, Identifiable, Hashable {
    case ollama = "Ollama"
    case lmStudio = "LM Studio"
    case mlx = "MLX"

    var id: String { rawValue }
}

enum BackendStatus: Equatable {
    case unknown
    case online
    case offline
    case problem(String)

    var isOnline: Bool {
        if case .online = self { return true }
        return false
    }

    var detail: String {
        switch self {
        case .unknown: return "Checking…"
        case .online: return "Running"
        case .offline: return "Not running"
        case .problem(let message): return message
        }
    }
}

// MARK: - Models and processes

struct LocalAIModel: Identifiable, Hashable {
    var id: String { "\(backend.rawValue)::\(name)" }

    /// Identifier the runtime's API expects (Ollama name, LM Studio key, Hugging Face repo id).
    let name: String
    let displayName: String
    let backend: AIBackend
    /// Size on disk, 0 when unknown.
    var diskBytes: Int64
    var isLoaded: Bool
    /// Memory held while loaded (Ollama size_vram, LM Studio size per instance, MLX server footprint).
    var memoryBytes: Int64
    /// When Ollama will unload the model on its own.
    var expiresAt: Date? = nil
    /// LM Studio instance ids, needed to unload.
    var instanceIDs: [String] = []
    /// MLX server process id, needed to stop it.
    var pid: pid_t? = nil
    /// MLX server port.
    var port: Int? = nil

    /// Rough memory a load will need: weights plus a margin for the context (KV) cache.
    var estimatedLoadBytes: Int64 { Int64(Double(diskBytes) * 1.15) }
}

/// A model process shown read-only (no load/unload API), such as Draw Things.
struct AIProcess: Identifiable, Hashable {
    var id: pid_t { pid }
    let pid: pid_t
    let label: String
    let footprintBytes: Int64
}

/// One row of the "Top apps by memory" list: an app bundle with all its helper processes, or one other process.
struct AppMemoryEntry: Identifiable, Equatable {
    let id: String
    let name: String
    /// The .app bundle, or nil for a process outside any app.
    let bundlePath: String?
    /// Empty for a row made from a runtime's own report, which has no process to quit.
    let pids: [pid_t]
    var footprintBytes: Int64
    /// Part of macOS: shown, but without a quit button.
    let isProtected: Bool
    /// A model runtime (Ollama, LM Studio, MLX, Draw Things, llama-server).
    let isAIRuntime: Bool
    /// The memory figure comes from the runtime (Ollama, LM Studio), not the process footprint.
    var reportedByRuntime = false
}

/// One measurement of every process this user can see, split three ways.
struct MemoryUsageScan {
    /// The largest apps and processes, for the "Top apps by memory" list.
    var top: [AppMemoryEntry] = []
    /// Apps and tools you run, other than model runtimes.
    var appsBytes: Int64 = 0
    /// Model runtimes.
    var aiBytes: Int64 = 0
    /// Parts of macOS running under your account. The rest of macOS can't be measured per process.
    var systemBytes: Int64 = 0
}

struct FitWarning: Equatable {
    let modelID: String
    let neededBytes: Int64
    let roomBytes: Int64
    /// The model needs more than the room left.
    let tooBig: Bool
    /// The Mac has been swapping to disk in the last 30 seconds.
    let swapping: Bool
}

// MARK: - Formatting

enum Bytes {
    static let gib: Double = 1_073_741_824

    static func gb(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        return String(format: "%.1f GB", Double(bytes) / gib)
    }

    /// Like `gb`, but shows 0.0 GB instead of a dash.
    static func amount(_ bytes: Int64) -> String {
        String(format: "%.1f GB", max(0, Double(bytes)) / gib)
    }

    /// MB under 1 GB, GB above it.
    static func compact(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / gib
        if gigabytes >= 1 { return String(format: "%.1f GB", gigabytes) }
        return String(format: "%.0f MB", Double(bytes) / 1_048_576)
    }

    /// A per-second rate, such as 120 MB/s.
    static func rate(_ bytesPerSecond: Int64) -> String {
        let megabytes = Double(bytesPerSecond) / 1_048_576
        if megabytes >= 1024 { return String(format: "%.1f GB/s", megabytes / 1024) }
        return String(format: "%.0f MB/s", megabytes)
    }

    static func gbValue(_ bytes: Int64) -> Double {
        Double(bytes) / gib
    }
}
