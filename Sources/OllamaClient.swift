import Foundation

/// Ollama's local API: /api/tags lists installed models, /api/ps lists loaded ones,
/// and /api/generate with keep_alive loads (-1 = stay loaded) or unloads (0).
struct OllamaClient {
    let port: Int

    private var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private struct TagsResponse: Decodable {
        struct Item: Decodable {
            let name: String
            let size: Int64?
        }
        let models: [Item]?
    }

    private struct RunningResponse: Decodable {
        struct Item: Decodable {
            let name: String
            let model: String?
            let size: Int64?
            let size_vram: Int64?
            let expires_at: String?
        }
        let models: [Item]?
    }

    func fetch() async -> (models: [LocalAIModel], status: BackendStatus) {
        do {
            async let tagsData = HTTP.get(base.appendingPathComponent("api/tags"))
            async let runningData = HTTP.get(base.appendingPathComponent("api/ps"))
            let tagsBody = try await tagsData
            let runningBody = try await runningData
            let installed = try JSONDecoder().decode(TagsResponse.self, from: tagsBody).models ?? []
            let running = try JSONDecoder().decode(RunningResponse.self, from: runningBody).models ?? []

            var runningByName: [String: RunningResponse.Item] = [:]
            for item in running {
                runningByName[item.name] = item
                if let model = item.model { runningByName[model] = item }
            }

            var models = installed.map { item -> LocalAIModel in
                let live = runningByName[item.name]
                return LocalAIModel(
                    name: item.name,
                    displayName: item.name,
                    backend: .ollama,
                    diskBytes: item.size ?? 0,
                    isLoaded: live != nil,
                    memoryBytes: live.map { self.memory(of: $0) } ?? 0,
                    expiresAt: OllamaDate.parse(live?.expires_at)
                )
            }

            // A loaded model that isn't in the installed list still gets a row, so it can be unloaded.
            let installedNames = Set(installed.map(\.name))
            for item in running where !installedNames.contains(item.name) && !installedNames.contains(item.model ?? "") {
                models.append(LocalAIModel(
                    name: item.name,
                    displayName: item.name,
                    backend: .ollama,
                    diskBytes: 0,
                    isLoaded: true,
                    memoryBytes: self.memory(of: item),
                    expiresAt: OllamaDate.parse(item.expires_at)
                ))
            }
            return (models, .online)
        } catch {
            return ([], HTTP.status(for: error))
        }
    }

    func setLoaded(_ name: String, loaded: Bool) async throws {
        try await HTTP.postJSON(
            base.appendingPathComponent("api/generate"),
            body: ["model": name, "keep_alive": loaded ? -1 : 0, "stream": false]
        )
    }

    private func memory(of item: RunningResponse.Item) -> Int64 {
        if let vram = item.size_vram, vram > 0 { return vram }
        return item.size ?? 0
    }
}

enum OllamaDate {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Ollama sends up to nanosecond fractions, which ISO8601DateFormatter can't always read, so drop them.
    static func parse(_ string: String?) -> Date? {
        guard var text = string else { return nil }
        if let range = text.range(of: #"\.\d+"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        return formatter.date(from: text)
    }
}
