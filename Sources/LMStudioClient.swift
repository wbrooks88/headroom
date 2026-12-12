import Foundation

/// LM Studio's native v1 REST API (LM Studio 0.4 or later):
/// GET /api/v1/models, POST /api/v1/models/load, POST /api/v1/models/unload.
struct LMStudioClient {
    let port: Int
    let token: String?

    private var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private struct ModelsResponse: Decodable {
        struct Instance: Decodable {
            let id: String
        }
        struct Item: Decodable {
            let type: String?
            let key: String
            let display_name: String?
            let size_bytes: Int64?
            let loaded_instances: [Instance]?
        }
        let models: [Item]
    }

    func fetch() async -> (models: [LocalAIModel], status: BackendStatus) {
        do {
            let data = try await HTTP.get(base.appendingPathComponent("api/v1/models"), token: token)
            let decoded = try JSONDecoder().decode(ModelsResponse.self, from: data)
            let models = decoded.models.map { item -> LocalAIModel in
                let instances = (item.loaded_instances ?? []).map(\.id)
                let size = item.size_bytes ?? 0
                return LocalAIModel(
                    name: item.key,
                    displayName: item.display_name ?? item.key,
                    backend: .lmStudio,
                    diskBytes: size,
                    isLoaded: !instances.isEmpty,
                    memoryBytes: size * Int64(instances.count),
                    instanceIDs: instances
                )
            }
            return (models, .online)
        } catch let error as HTTPError {
            if case .status(let code, _) = error {
                if code == 401 || code == 403 { return ([], .problem("Needs an API token (Settings)")) }
                if code == 404 { return ([], .problem("Needs LM Studio 0.4 or later")) }
            }
            return ([], HTTP.status(for: error))
        } catch {
            return ([], HTTP.status(for: error))
        }
    }

    func load(_ key: String) async throws {
        try await HTTP.postJSON(base.appendingPathComponent("api/v1/models/load"), body: ["model": key], token: token)
    }

    /// Unloads every loaded instance of a model.
    func unload(instanceIDs: [String]) async throws {
        for id in instanceIDs {
            try await HTTP.postJSON(base.appendingPathComponent("api/v1/models/unload"), body: ["instance_id": id], token: token)
        }
    }
}
