import Network
import XCTest

/// A stand-in for Chat and a seeded connection, shared by the iPhone, iPad and Vision Pro UI tests.
/// The app loads the page named by `TUNER_UITEST_CHAT_PAGE` in Debug builds.
enum UITestChat {
    static let agentName = "Copy Test Agent"
    static let replyText = "Copyable reply from the agent"

    /// A complete connection and a cached roster with one agent, and any `extraAgentNames`, so the
    /// app opens straight to its agent list. The roster refresh itself fails, which leaves the
    /// cached agents in place. `agentDetails` adds fields to each agent in turn.
    static func seededDefaults(extraAgentNames: [String] = [], agentDetails: [[String: String]] = []) -> [String] {
        let connection: [String: Any] = [
            "chatServer": "https://chat.invalid",
            "gateway": "http://127.0.0.1:9",
            "sshHost": "127.0.0.1",
            "sshPort": 9,
            "sshUser": "tester",
            "sshHostKey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAXWEZVxTQJMZqTghRBFjxylNJgpZQtySyEepJnZcjsn uitest",
            "tightbeamPath": "tightbeam",
            "tightbeamUser": "tester",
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

/// Serves fixed HTML pages on the loopback interface.
final class PageServer: @unchecked Sendable {
    private let listener: NWListener
    private let pages: [String: String]
    private let queue = DispatchQueue(label: "PageServer")
    private(set) var port: UInt16 = 0
    private var starting: CheckedContinuation<Void, Error>?

    private init(pages: [String: String]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.pages = pages
    }

    static func start(pages: [String: String]) async throws -> PageServer {
        let server = try PageServer(pages: pages)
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
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [pages] data, _, _, _ in
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            let path = target.split(separator: "?").first.map(String.init) ?? target
            let body = pages[path]
            let payload = Data((body ?? "Not found").utf8)
            let head = "HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\n"
                + "Content-Type: text/html; charset=utf-8\r\nContent-Length: \(payload.count)\r\n"
                + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + payload, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
