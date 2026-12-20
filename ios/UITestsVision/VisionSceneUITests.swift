import XCTest

/// A scene from an agent's chat, in the Immersive Space. The page stands in for Chat with a host
/// that takes blocks: it hands over each block this test gives it and sends back what Tuner tells it.
@MainActor
final class VisionSceneUITests: ImmersiveControlsTestCase {
    private final class Chat: @unchecked Sendable {
        private let lock = NSLock()
        private var blocks: [[String: Any]] = []
        private var heard: [[String: Any]] = []

        /// An agent's message with one block, or a tap on the card of an earlier one.
        func block(_ message: String, _ info: String, _ content: String, reason: String = "message") {
            lock.withLock {
                blocks.append([
                    "messageId": message, "index": 0, "createdAt": Date().timeIntervalSince1970 * 1000,
                    "language": "tuner-scene", "info": info, "content": content, "reason": reason,
                ])
            }
        }

        /// The blocks from the one numbered `from` on.
        func blocks(from: Int) -> String {
            lock.withLock {
                let data = try? JSONSerialization.data(withJSONObject: Array(blocks.dropFirst(from)))
                return String(decoding: data ?? Data("[]".utf8), as: UTF8.self)
            }
        }

        func hear(_ command: String) {
            guard let command = try? JSONSerialization.jsonObject(with: Data(command.utf8)) as? [String: Any] else { return }
            lock.withLock { heard.append(command) }
        }

        var messages: [String] {
            lock.withLock { heard.filter { $0["type"] as? String == "send" }.compactMap { $0["content"] as? String } }
        }

        /// What the card of `message`'s block shows: its button's state and any error.
        func card(_ message: String) -> (state: String?, error: String?) {
            let last = lock.withLock { heard.last { $0["type"] as? String == "host-block-state" && $0["messageId"] as? String == message } }
            return (last?["state"] as? String, last?["error"] as? String)
        }
    }

    private static let page = """
        <!doctype html><html><head>\(UITestChat.style)</head><body><p>A chat with scenes</p><script>
        const host = window.__TIGHTBEAM_CHAT_HOST__;
        const seam = { version: 1, lifetimeId: 'uitest-' + Date.now(), sessionKey: 's_uitest' };
        window.__TIGHTBEAM_CHAT_COMMAND__ = (command) => {
          fetch('/heard?command=' + encodeURIComponent(JSON.stringify(command)));
          if (command.type !== 'send') return;
          for (const event of ['accepted', 'delivered'])
            host.onEvent({ ...seam, event, correlationId: command.correlationId, attempt: 1 });
        };
        host.onEvent({ ...seam, event: 'ready', agentDisplayName: '\(UITestChat.agentName)', capabilities: {} });
        let next = 0;
        const takesBlocks = host.events['host-block'] && host.blocks.includes('tuner-scene')
          && host.foldBlocks.includes('tuner-scene-state');
        if (takesBlocks) setInterval(async () => {
          const from = next;
          const blocks = await (await fetch('/blocks?from=' + from)).json();
          if (from !== next) return;
          next += blocks.length;
          for (const block of blocks) host.onEvent({ ...seam, event: 'host-block', ...block });
        }, 300);
        </script></body></html>
        """

    /// Three tangents with two points each, and a curve through their middles.
    private static let bezier = """
        const starts = [
          [[-0.32, -0.08, 0.00], [-0.20, 0.06, 0.00]],
          [[-0.07,  0.10, 0.05], [ 0.07, 0.10, -0.05]],
          [[ 0.20,  0.06, 0.00], [ 0.32, -0.08, 0.00]],
        ]
        const things = { curve: { line: 'bezier', color: '#7fd4ff', width: 0.004, glow: 0.6 } }
        starts.forEach(([a, b], i) => {
          things['in' + i]      = { shape: 'circle', at: a, size: 0.016, color: '#ffb347', grab: true }
          things['out' + i]     = { shape: 'circle', at: b, size: 0.016, color: '#ffb347', grab: true }
          things['mid' + i]     = { shape: 'square', at: mid(a, b), size: 0.012, grab: true }
          things['tangent' + i] = { line: 'straight', width: 0.0015, opacity: 0.6 }
        })

        scene({
          things,
          update(t, moved) {
            const spans = []
            starts.forEach((_, i) => {
              const a = t['in' + i], b = t['out' + i], m = t['mid' + i]
              const by = moved['mid' + i]                       // how far the hand moved the middle
              if (by) { a.at = add(a.at, by); b.at = add(b.at, by) }
              m.at = mid(a.at, b.at)
              t['tangent' + i].points = [a.at, b.at]
              if (i > 0) spans.push([t['mid' + (i - 1)].at, t['out' + (i - 1)].at, a.at, m.at])
            })
            t.curve.spans = spans
          },
        })
        """

    private let chat = Chat()
    private var server: PageServer!

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, chat = chat
        server = try await PageServer.start(pages: ["/chat": Self.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/blocks": { PageServer.Response(body: chat.blocks(from: Int($0.query["from"] ?? "") ?? 0)) },
            "/heard": { chat.hear($0.query["command"] ?? ""); return PageServer.Response(body: "") },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    private func launchIntoImmersive(reopening: Bool = false) {
        app.launchArguments = UITestChat.seededDefaults(reopening: reopening)
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
        if !reopening {
            app.staticTexts[UITestChat.agentName].firstMatch.tap()
            let immersive = app.buttons["Immersive"]
            XCTAssertTrue(immersive.waitForExistence(timeout: 20))
            immersive.tap()
        }
        wait("the Immersive Space") { !$0.buttons.isEmpty && !$0.windowsOpen.isEmpty }
    }

    private func drag(_ thing: String, by distance: [Float], seconds: Float = 2, in scene: String = "Bezier") throws {
        try perform(controls.next(drag: .init(scene: scene, thing: thing, by: distance, seconds: seconds)), "\(thing) could not be taken")
    }

    private func send(_ text: String) throws -> String {
        let before = chat.messages.count
        try typeIn("Message", text)
        app.typeKey(XCUIKeyboardKey(rawValue: "\n"), modifierFlags: [])
        let end = Date().addingTimeInterval(20)
        while chat.messages.count == before, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(chat.messages.count, before + 1)
        return try XCTUnwrap(chat.messages.last)
    }

    private func waitForCard(_ message: String, _ state: String, line: UInt = #line) {
        let end = Date().addingTimeInterval(20)
        while chat.card(message).state != state, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(chat.card(message).state, state, line: line)
    }

    private func places(_ scene: String = "Bezier") throws -> [String: [Double]] {
        let json = try XCTUnwrap(controls.report?.scenes[scene])
        let state = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return try XCTUnwrap(state?["positions"] as? [String: [Double]])
    }

    func testASceneArrivesIsMovedAndIsReplaced() throws {
        launchIntoImmersive()
        chat.block("m1", "Bezier", Self.bezier)
        wait("the scene") { $0.scenes["Bezier"] != nil }
        waitForCard("m1", "shown")
        XCTAssertNil(chat.card("m1").error)

        // Nothing has changed yet, so the agent is told nothing.
        XCTAssertEqual(try send("hi"), "hi")

        // One end of a tangent moves alone; its middle follows halfway.
        try drag("in1", by: [0, 0.12, 0.1])
        wait("the point to move") { $0.scenes["Bezier"]?.contains("\"in1\": [-0.07, 0.22, 0.15]") == true }
        var now = try places()
        XCTAssertEqual(now["out1"], [0.07, 0.1, -0.05])
        XCTAssertEqual(now["mid1"], [0, 0.16, 0.05])

        // The middle takes the whole tangent along.
        try drag("mid2", by: [0.05, 0.1, 0])
        wait("the tangent to move") { $0.scenes["Bezier"]?.contains("\"in2\": [0.25, 0.16, 0]") == true }
        now = try places()
        XCTAssertEqual(now["out2"], [0.37, 0.02, 0])

        // The next message says where things are, once.
        let sent = try send("look")
        XCTAssertTrue(sent.hasPrefix("look\n\n```tuner-scene-state Bezier\n{\"positions\": {\"in0\": [-0.32, -0.08, 0], "), sent)
        XCTAssertTrue(sent.contains("\"in1\": [-0.07, 0.22, 0.15]"), sent)
        XCTAssertTrue(sent.hasSuffix("\"error\": null}\n```"), sent)
        XCTAssertEqual(try send("ok"), "ok")

        // A later version replaces the scene where it is, and keeps what was moved.
        chat.block("m2", "Bezier", Self.bezier.replacingOccurrences(of: "'#7fd4ff'", with: "'#ff5f8f'"))
        waitForCard("m2", "shown")
        waitForCard("m1", "hidden")
        XCTAssertEqual(try places()["in1"], [-0.07, 0.22, 0.15])
        XCTAssertEqual(try places()["out2"], [0.37, 0.02, 0])
    }
}
