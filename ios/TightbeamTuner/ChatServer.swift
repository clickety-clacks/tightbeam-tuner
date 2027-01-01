import Foundation

/// Why the Chat server's answer was no use, in words for the person using Tuner.
enum ChatServerError: LocalizedError, Equatable {
    case tooOld, notChat, incomplete, failed(Int)

    var errorDescription: String? {
        switch self {
        case .tooOld:
            "This Chat server is too old for this version of Tuner. Update Tightbeam Chat on the server, then try again."
        case .notChat:
            "That address didn't answer as a Tightbeam Chat server."
        case .incomplete:
            "Enter the gateway URL, such as http://127.0.0.1:11373, and the Tightbeam user."
        case .failed(let status):
            "The Chat server couldn't answer (error \(status)). Try again in a moment."
        }
    }
}

/// The Chat server, as Tuner asks it: everything Tuner shows comes from here.
struct ChatServer: Equatable, Sendable {
    let origin: URL
    let gateway: String
    /// The Tightbeam user Tuner acts as.
    let user: String

    enum Route {
        case roster, planUsage, readMarkers, messageSequences, decisionPills
        case messages(sessionKey: String)

        var path: String {
            switch self {
            case .roster: "/__chat/api/tuner/roster"
            case .planUsage: "/__chat/api/tuner/plan-usage"
            case .readMarkers: "/__chat/api/tuner/read-markers"
            case .messageSequences: "/__chat/api/tuner/message-sequences"
            case .decisionPills: "/__chat/api/tuner/decision-pills"
            case .messages(let sessionKey): "/__chat/api/sessions/\(ChatServer.encoded(sessionKey))/messages"
            }
        }
    }

    /// The gateway and Tightbeam user a server is set up with, as far as it says.
    struct Defaults: Decodable {
        let gateway: String?
        let principalKey: String?
    }

    static func defaults(at origin: URL) async throws -> Defaults {
        var request = URLRequest(url: origin.appending(path: "chat-config.json"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data
        do {
            data = try await answer(to: request)
        } catch ChatServerError.tooOld {
            throw ChatServerError.notChat
        }
        guard let defaults = try? JSONDecoder().decode(Defaults.self, from: data) else { throw ChatServerError.notChat }
        return defaults
    }

    func data(_ route: Route, query: [(String, String)] = []) async throws -> Data {
        try await Self.answer(to: request(route, query: query))
    }

    func request(_ route: Route, query: [(String, String)] = []) -> URLRequest {
        var request = URLRequest(url: url(route.path, query: [("gateway", gateway)] + query))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(Self.encoded(user), forHTTPHeaderField: "X-Tightbeam-Chat-User")
        return request
    }

    /// The live feed. The server takes the user from the address here, as browsers can't set headers.
    var changesRequest: URLRequest {
        let address = url("/__chat/api/tuner/changes",
                          query: [("gateway", gateway), ("protocolVersion", "2"), ("user", user)])
        var components = URLComponents(url: address, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        var request = URLRequest(url: components.url!)
        return request
    }

    private func url(_ path: String, query: [(String, String)]) -> URL {
        var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = path
        // URLComponents leaves "+" alone, which the server would read as a space.
        components.percentEncodedQuery = query.map { "\($0)=\(Self.encoded($1))" }.joined(separator: "&")
        return components.url!
    }

    static func encoded(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static func answer(to request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return data
        case 404: throw ChatServerError.tooOld
        case let status: throw ChatServerError.failed(status)
        }
    }
}

extension Connection {
    /// The server to ask. Nil while setup is unfinished.
    var server: ChatServer? {
        guard isComplete, let origin = origin(chatServer) else { return nil }
        return ChatServer(origin: origin, gateway: gateway, user: tightbeamUser)
    }
}
