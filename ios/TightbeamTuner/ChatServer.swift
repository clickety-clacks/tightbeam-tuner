import Foundation
import WebKit

/// The one line a Tightbeam's owner hands out to connect Tuner: the Chat server's address and its
/// access key, as unpadded base64url of `{"v":1,"server":"https://…","key":"…"}`.
struct SetupCode: Equatable, Sendable {
    let server: URL
    /// Nil when the server has no key.
    let key: String?

    init?(_ text: String) {
        var base64 = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        struct Contents: Decodable {
            let v: Int
            let server: String
            let key: String?
        }
        guard let data = Data(base64Encoded: base64),
              let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.v == 1,
              let server = Connection().origin(contents.server) else { return nil }
        self.server = server
        key = contents.key.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Why the Chat server's answer was no use, in words for the person using Tuner.
enum ChatServerError: LocalizedError, Equatable {
    case keyRefused, tooOld, notChat, noTightbeam, failed(Int)

    var errorDescription: String? {
        switch self {
        case .keyRefused:
            "The Chat server didn't accept this device's access key. Ask the person who runs your Tightbeam for a new setup code, then paste it in Settings."
        case .tooOld:
            "This Chat server is too old for this version of Tuner. Update Tightbeam Chat on the server, then try again."
        case .notChat:
            "The server in this setup code didn't answer as a Tightbeam Chat server."
        case .noTightbeam:
            "This Chat server isn't set up with a Tightbeam yet."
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
    let key: String?

    enum Route {
        case roster, planUsage, readMarkers, messageSequences
        case messages(sessionKey: String)

        var path: String {
            switch self {
            case .roster: "/__chat/api/tuner/roster"
            case .planUsage: "/__chat/api/tuner/plan-usage"
            case .readMarkers: "/__chat/api/tuner/read-markers"
            case .messageSequences: "/__chat/api/tuner/message-sequences"
            case .messages(let sessionKey): "/__chat/api/sessions/\(ChatServer.encoded(sessionKey))/messages"
            }
        }
    }

    /// Reads the gateway and user a server is set up with, given its setup code.
    static func connection(from code: SetupCode) async throws -> Connection {
        struct Defaults: Decodable {
            let gateway: String?
            let principalKey: String?
        }
        var request = URLRequest(url: code.server.appending(path: "chat-config.json"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        authorize(&request, key: code.key)
        let data: Data
        do {
            data = try await answer(to: request)
        } catch ChatServerError.tooOld {
            throw ChatServerError.notChat
        }
        guard let defaults = try? JSONDecoder().decode(Defaults.self, from: data) else { throw ChatServerError.notChat }
        let connection = Connection(chatServer: code.server.absoluteString, gateway: defaults.gateway ?? "",
                                    tightbeamUser: defaults.principalKey ?? "")
        guard connection.isComplete else { throw ChatServerError.noTightbeam }
        return connection
    }

    func data(_ route: Route, query: [(String, String)] = []) async throws -> Data {
        try await Self.answer(to: request(route, query: query))
    }

    func request(_ route: Route, query: [(String, String)] = []) -> URLRequest {
        var request = URLRequest(url: url(route.path, query: [("gateway", gateway)] + query))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(Self.encoded(user), forHTTPHeaderField: "X-Tightbeam-Chat-User")
        Self.authorize(&request, key: key)
        return request
    }

    /// The live feed. The server takes the user from the address here, as browsers can't set headers.
    var changesRequest: URLRequest {
        let address = url("/__chat/api/tuner/changes",
                          query: [("gateway", gateway), ("protocolVersion", "2"), ("user", user)])
        var components = URLComponents(url: address, resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        var request = URLRequest(url: components.url!)
        Self.authorize(&request, key: key)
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

    private static func authorize(_ request: inout URLRequest, key: String?) {
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    }

    private static func answer(to request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return data
        case 401: throw ChatServerError.keyRefused
        case 404: throw ChatServerError.tooOld
        case let status: throw ChatServerError.failed(status)
        }
    }
}

extension Connection {
    /// The server to ask, with the key this device holds for it. Nil while setup is unfinished.
    var server: ChatServer? {
        guard isComplete, let origin = origin(chatServer) else { return nil }
        return ChatServer(origin: origin, gateway: gateway, user: tightbeamUser, key: ChatAccessKey.load(for: origin))
    }
}

/// The connected Chat server's access key, in this device's Keychain.
enum ChatAccessKey {
    private static let service = "co.clicketyclacks.tightbeam-tuner.chat-access-key"
    static let cookieName = "tightbeam_chat_key"

    /// The key for the server at `url`, or nil when it has none.
    static func load(for url: URL) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: url),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Keeps `key` for the server at `url`, in place of any earlier server's.
    static func save(_ key: String?, for url: URL) throws {
        let all: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        let deleted = SecItemDelete(all as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { throw SaveError(status: deleted) }
        guard let key else { return }
        let item = all.merging([
            kSecAttrAccount as String: account(for: url),
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw SaveError(status: added) }
    }

    /// What signs in the Chat page at `url`, its requests and its live connections. Nil without a key.
    static func cookie(for url: URL) -> HTTPCookie? {
        guard let key = load(for: url), let host = url.host else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [.name: cookieName, .value: key, .domain: host, .path: "/"]
        if url.scheme == "https" { properties[.secure] = "TRUE" }
        return HTTPCookie(properties: properties)
    }

    private static func account(for url: URL) -> String {
        "\(url.scheme ?? "")://\(url.host ?? "")\(url.port.map { ":\($0)" } ?? "")".lowercased()
    }

    private struct SaveError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "Tuner could not store the access key in this device's Keychain (\(status))." }
    }
}
