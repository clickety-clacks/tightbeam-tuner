import CryptoKit
import Network
import XCTest

/// A stand-in for Chat and a seeded connection, shared by the iPhone, iPad and Vision Pro UI tests.
/// The app loads the page named by `TUNER_UITEST_CHAT_PAGE` in Debug builds.
enum UITestChat {
    static let agentName = "Copy Test Agent"
    static let replyText = "Copyable reply from the agent"

    /// A complete connection and a cached roster with one agent, and any `extraAgentNames`, so the
    /// app opens straight to its agent list. The roster refresh itself fails, which leaves the
    /// cached agents in place. `agentDetails` adds fields to each agent in turn. Nothing is open,
    /// whatever an earlier test left open, unless `reopening` asks for what was open at the last quit.
    static func seededDefaults(
        chatServer: String = "https://chat.invalid", extraAgentNames: [String] = [],
        agentDetails: [[String: String]] = [], user: String = "tester", reopening: Bool = false
    ) -> [String] {
        let connection: [String: Any] = [
            "chatServer": chatServer,
            "gateway": "http://127.0.0.1:9",
            "tightbeamUser": user,
        ]
        let roster: [String: Any] = [
            "schemaVersion": 1,
            "connection": connection,
            "agents": ([agentName] + extraAgentNames).enumerated().map { index, name in
                ["sessionKey": index == 0 ? "s_uitest" : "s_uitest\(index + 1)", "displayName": name,
                 "state": "active", "archetype": "generic"]
                    .merging(agentDetails.indices.contains(index) ? agentDetails[index] : [:]) { _, detail in detail }
            },
        ]
        func plistData(_ object: Any) -> String {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return "<" + data.map { String(format: "%02x", $0) }.joined() + ">"
        }
        return [
            "-connection.v1", plistData(connection),
            "-rosterSnapshot.v1", plistData(roster),
            "-releaseNotesLastSeenBuild", "1000000",
            // Each test starts with empty message fields.
            "-composerDrafts", plistData([String: String]()),
        ] + (reopening ? [] : ["-openEnvironment.v1", "", "-playgroundScenes.v2", ""])
    }

    /// What a Chat server answers Tuner: how it is set up, and its agents, named as in `seededDefaults`.
    static func chatServerRoutes(agentNames: [String] = [agentName]) -> [String: PageServer.Route] {
        let agents = agentNames.enumerated().map { index, name in
            ["sessionKey": index == 0 ? "s_uitest" : "s_uitest\(index + 1)", "displayName": name, "archetype": "generic", "host": "one"]
        }
        func route(_ answer: [String: Any]) -> PageServer.Route {
            let body = String(decoding: try! JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
            return { _ in PageServer.Response(body: body) }
        }
        return [
            "/chat-config.json": route(["gateway": "http://127.0.0.1:9", "sessionKey": "s_uitest", "principalKey": "tester"]),
            "/__chat/api/tuner/roster": route(["agents": agents, "incompleteCount": 0]),
        ]
    }

    static let style = """
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>body { font: 28px -apple-system; margin: 32px; } input { font: 24px -apple-system; width: 80%; }</style>
        """

    /// Stands in for Chat: one agent reply, the host handshake that turns on Tuner's composer, and
    /// a "Sent: …" line for each message the composer sends.
    static let page = """
        <!doctype html><html><head>\(style)
        <style>.bubble { -webkit-user-select: text; user-select: text; background: #eee; border-radius: 18px; padding: 16px; }</style>
        </head><body>
        <div class="bubble" role="article"><p>\(replyText)</p></div>
        <script>
        window.__TIGHTBEAM_CHAT_COMMAND__ = (command) => {
          if (command.type !== 'send') return;
          const sent = document.createElement('p');
          sent.textContent = 'Sent: ' + JSON.stringify(command.content);
          document.body.appendChild(sent);
        };
        const host = window.__TIGHTBEAM_CHAT_HOST__;
        if (host) host.onEvent({
          event: 'ready', version: 1, lifetimeId: 'uitest',
          sessionKey: new URLSearchParams(location.search).get('session') || 's_uitest',
          agentDisplayName: '\(agentName)', capabilities: {}
        });
        </script></body></html>
        """
}

/// Serves HTML pages on the loopback interface: fixed pages by path, and pages a route builds from
/// the request, for pages that set cookies or show the cookies sent to them.
final class PageServer: @unchecked Sendable {
    struct Request: Sendable {
        let path: String
        let query: [String: String]
        /// By lowercased name.
        let headers: [String: String]
        /// The request's `Cookie` header, or "" when the browser sent none.
        var cookie: String { headers["cookie"] ?? "" }
    }

    struct Response: Sendable {
        var status = "200 OK"
        var headers: [String] = []
        var contentType = "text/html; charset=utf-8"
        var body: Data
        /// How long the server takes to answer.
        var delay: TimeInterval = 0

        init(status: String = "200 OK", headers: [String] = [], body: String, delay: TimeInterval = 0) {
            self.status = status
            self.headers = headers
            self.body = Data(body.utf8)
            self.delay = delay
        }

        init(png: Data) {
            contentType = "image/png"
            body = png
        }
    }

    typealias Route = @Sendable (Request) -> Response

    private let listener: NWListener
    private let pages: [String: String]
    private let routes: [String: Route]
    private let changes: ChangeFeed?
    private let queue = DispatchQueue(label: "PageServer")
    private(set) var port: UInt16 = 0
    private var starting: CheckedContinuation<Void, Error>?

    private init(pages: [String: String], routes: [String: Route], changes: ChangeFeed?) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.pages = pages
        self.routes = routes
        self.changes = changes
    }

    /// With `changes`, the server also takes Tuner's change socket at `ChangeFeed.path`.
    static func start(
        pages: [String: String], routes: [String: Route] = [:], changes: ChangeFeed? = nil
    ) async throws -> PageServer {
        let server = try PageServer(pages: pages, routes: routes, changes: changes)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // The handlers run one at a time on the server's queue.
            server.starting = continuation
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    server.port = server.listener.port?.rawValue ?? 0
                    server.starting?.resume()
                    server.starting = nil
                case .failed(let error):
                    server.starting?.resume(throwing: error)
                    server.starting = nil
                default: break
                }
            }
            server.listener.newConnectionHandler = { connection in server.serve(connection) }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [queue, pages, routes, changes] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let lines = request.components(separatedBy: "\r\n")
            let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let components = URLComponents(string: target)
            let path = components?.path ?? target
            var query: [String: String] = [:]
            for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            var headers: [String: String] = [:]
            for line in lines.dropFirst().prefix(while: { !$0.isEmpty }) {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
            }

            if path == ChangeFeed.path, let changes, headers["upgrade"]?.lowercased() == "websocket",
               let key = headers["sec-websocket-key"] {
                changes.accept(connection, key: key)
                return
            }
            let response: Response
            if let route = routes[path] {
                response = route(Request(path: path, query: query, headers: headers))
            } else if let page = pages[path] {
                response = Response(body: page)
            } else {
                response = Response(status: "404 Not Found", body: "Not found")
            }
            let payload = response.body
            let head = (["HTTP/1.1 \(response.status)",
                         "Content-Type: \(response.contentType)",
                         "Content-Length: \(payload.count)",
                         "Cache-Control: no-store",
                         "Connection: close"] + response.headers).joined(separator: "\r\n") + "\r\n\r\n"
            let send: @Sendable () -> Void = {
                connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
            if response.delay > 0 {
                queue.asyncAfter(deadline: .now() + response.delay, execute: send)
            } else {
                send()
            }
        }
    }
}

/// Stands in for Chat's change stream: it accepts Tuner's socket, authenticates it, confirms the
/// Replies subscription, then sends each change a test pushes to every subscribed socket.
final class ChangeFeed: @unchecked Sendable {
    static let path = "/__chat/api/tuner/changes"

    private let lock = NSLock()
    private var subscribed: [ObjectIdentifier: NWConnection] = [:]
    private var subscriptionCount = 0

    var hasSubscriber: Bool { lock.withLock { !subscribed.isEmpty } }
    /// How many sockets have subscribed so far, to tell a relaunched app's from an earlier one's.
    var subscriptions: Int { lock.withLock { subscriptionCount } }

    /// Sends a `change` frame of `changeClass` carrying `payload` and `refs`.
    func push(_ changeClass: String, payload: [String: Any] = [:], refs: [String: Any] = [:]) {
        let frame = Self.frame(["type": "change", "class": changeClass, "payload": payload, "refs": refs])
        for socket in lock.withLock({ Array(subscribed.values) }) {
            socket.send(content: frame, completion: .idempotent)
        }
    }

    fileprivate func accept(_ connection: NWConnection, key: String) {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        let head = ["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
                    "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())"].joined(separator: "\r\n") + "\r\n\r\n"
        connection.send(content: Data(head.utf8) + Self.frame(["type": "auth_result", "success": true]),
                        completion: .idempotent)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            var buffer = buffer + (data ?? Data())
            while let (opcode, text) = Self.nextClientFrame(in: &buffer) {
                if opcode == 0x8 { return drop(connection) }
                guard opcode == 0x1, text.contains("\"subscribe\"") else { continue }
                connection.send(content: Self.frame(["type": "subscription_ready", "subscriptionId": "replied"]),
                                completion: .contentProcessed { [self] _ in
                    lock.withLock {
                        subscribed[ObjectIdentifier(connection)] = connection
                        subscriptionCount += 1
                    }
                })
            }
            if isComplete || error != nil { return drop(connection) }
            receive(on: connection, buffer: buffer)
        }
    }

    private func drop(_ connection: NWConnection) {
        _ = lock.withLock { subscribed.removeValue(forKey: ObjectIdentifier(connection)) }
        connection.cancel()
    }

    /// An unmasked server text frame.
    private static func frame(_ object: [String: Any]) -> Data {
        let payload = try! JSONSerialization.data(withJSONObject: object)
        var frame = Data([0x81])
        switch payload.count {
        case ..<126: frame.append(UInt8(payload.count))
        case ..<65_536: frame.append(126); frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xff)])
        default: frame.append(127); frame.append(contentsOf: (0..<8).reversed().map { UInt8((payload.count >> ($0 * 8)) & 0xff) })
        }
        return frame + payload
    }

    /// Takes one complete masked client frame off the front of `buffer`.
    private static func nextClientFrame(in buffer: inout Data) -> (UInt8, String)? {
        let bytes = [UInt8](buffer)
        guard bytes.count >= 2 else { return nil }
        var index = 2, length = Int(bytes[1] & 0x7f)
        if length == 126 {
            guard bytes.count >= 4 else { return nil }
            length = Int(bytes[2]) << 8 | Int(bytes[3]); index = 4
        } else if length == 127 {
            guard bytes.count >= 10 else { return nil }
            length = bytes[2..<10].reduce(0) { $0 << 8 | Int($1) }; index = 10
        }
        let masked = bytes[1] & 0x80 != 0
        let mask = masked ? Array(bytes.dropFirst(index).prefix(4)) : []
        index += mask.count
        guard mask.count == (masked ? 4 : 0), bytes.count >= index + length else { return nil }
        let payload = bytes[index..<index + length].enumerated().map { masked ? $1 ^ mask[$0 % 4] : $1 }
        buffer = Data(bytes.dropFirst(index + length))
        return (bytes[0] & 0x0f, String(decoding: payload, as: UTF8.self))
    }
}

/// The decision-request pills a fixture Chat server shows, by session, as Chat's Tuner route lists them.
final class UITestDecisionPills: @unchecked Sendable {
    struct Pill { let token, light, dark: String }

    private let lock = NSLock()
    private var pills: [(sessionKey: String, pill: Pill)] = []

    func show(_ pill: Pill, for sessionKey: String) {
        lock.withLock { pills.removeAll { $0.sessionKey == sessionKey }; pills.append((sessionKey, pill)) }
    }

    func resolveAll() { lock.withLock { pills.removeAll() } }

    /// `GET /__chat/api/tuner/decision-pills`, and the empty read-marker and sequence pages Replies reads.
    var routes: [String: PageServer.Route] {
        [
            "/__chat/api/tuner/decision-pills": { [self] _ in
                let items = lock.withLock {
                    pills.map { ["sessionKey": $0.sessionKey,
                                 "color": ["token": $0.pill.token, "light": $0.pill.light, "dark": $0.pill.dark]] as [String: Any] }
                }
                return PageServer.Response(body: String(decoding: try! JSONSerialization.data(withJSONObject: ["items": items]), as: UTF8.self))
            },
            "/__chat/api/tuner/read-markers": { _ in
                PageServer.Response(body: #"{"items":[],"page":{"hasMoreAfter":false,"newestCursor":null}}"#)
            },
            "/__chat/api/tuner/message-sequences": { _ in PageServer.Response(body: #"{"items":[]}"#) },
        ]
    }
}

enum UITestAgentLinks {
    static let key = "agent:fixture:encoded%2F+key"
    static let otherKey = "agent:fixture:encoded/+key"
    static let link = URL(string: "tuner://agent/open?session=agent%3Afixture%3Aencoded%252F%2Bkey")!
    static let otherLink = URL(string: "tuner://agent/open?session=agent%3Afixture%3Aencoded%2F%2Bkey")!
    static let name = "Exact Link Agent"
    static let otherName = "Other Link Agent"
    static let reply = "Reply for " + key
    static let otherReply = "Reply for " + otherKey

    static let page = UITestChat.page
        .replacingOccurrences(of: UITestChat.replyText, with: "")
        .replacingOccurrences(of: "const host = ", with: """
            document.querySelector('.bubble p').textContent = 'Reply for ' + new URLSearchParams(location.search).get('session');
            const host =
            """)
        .replacingOccurrences(of: "capabilities: {}", with: """
            capabilities: { fileAttachments: 1, attachments: { maxAttachments: 4, maxAttachmentBytes: 10000, maxTotalBytes: 20000 } }
            """)

    static let roster = """
        {"agents":[
          {"sessionKey":"\(key)","displayName":"\(name)","host":"one"},
          {"sessionKey":"\(otherKey)","displayName":"\(otherName)","host":"one"}
        ]}
        """

    static func coldDefaults(server: PageServer, reopening: Bool = false) -> [String] {
        var arguments = UITestChat.seededDefaults(chatServer: server.url("").absoluteString, reopening: reopening)
        if let cached = arguments.firstIndex(of: "-rosterSnapshot.v1") { arguments[cached + 1] = "<>" }
        return arguments
    }
}
