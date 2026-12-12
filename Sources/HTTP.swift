import Foundation

enum HTTPError: LocalizedError {
    case status(Int, String)

    var errorDescription: String? {
        switch self {
        case .status(let code, let message):
            return message.isEmpty ? "HTTP \(code)" : message
        }
    }
}

enum HTTP {
    /// Short timeouts for status polling, so a stuck runtime never stalls the HUD.
    static let pollSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Long timeouts for load and unload, since large models can take minutes to load.
    static let actionSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 900
        config.timeoutIntervalForResource = 900
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, token: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        authorize(&request, token: token)
        let (data, response) = try await pollSession.data(for: request)
        try check(response, data)
        return data
    }

    @discardableResult
    static func postJSON(_ url: URL, body: [String: Any], token: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&request, token: token)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await actionSession.data(for: request)
        try check(response, data)
        return data
    }

    /// Maps a failed poll to a backend status: refused connections mean the runtime isn't running.
    static func status(for error: Error) -> BackendStatus {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .timedOut, .notConnectedToInternet:
                return .offline
            default:
                return .problem(urlError.localizedDescription)
            }
        }
        if let httpError = error as? HTTPError, case .status(let code, let message) = httpError {
            return .problem(message.isEmpty ? "HTTP \(code)" : message)
        }
        if error is DecodingError {
            return .problem("Unexpected response")
        }
        return .problem(error.localizedDescription)
    }

    private static func authorize(_ request: inout URLRequest, token: String?) {
        if let token = token, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) else { return }
        throw HTTPError.status(http.statusCode, message(from: data))
    }

    private static func message(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let text = object["error"] as? String { return text }
            if let nested = object["error"] as? [String: Any], let text = nested["message"] as? String { return text }
            if let text = object["message"] as? String { return text }
        }
        return String(decoding: data.prefix(200), as: UTF8.self)
    }
}
