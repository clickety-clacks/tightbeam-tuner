import XCTest

/// A finished reply links to a live scene served by the test's own HTTP server.
@MainActor
final class VisionSceneUITests: ImmersiveControlsTestCase {
    private final class Chat: @unchecked Sendable {
        private let lock = NSLock()
        private var source = ""
        private var link: [String: Any]?
        private var heard: [[String: Any]] = []

        func offer(_ url: URL, source: String, name: String = "Bezier") {
            lock.withLock {
                self.source = source
                link = [
                    "messageId": "scene-message", "index": 0,
                    "createdAt": Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    "href": "tuner://scene?url=" + url.absoluteString, "text": name,
                ]
            }
        }

        func edit(_ text: String) { lock.withLock { source = text } }
        func file() -> String { lock.withLock { source } }

        func latest() -> String {
            lock.withLock {
                guard let link, let data = try? JSONSerialization.data(withJSONObject: link) else { return "null" }
                return String(decoding: data, as: UTF8.self)
            }
        }

        func hear(_ command: String) {
            guard let command = try? JSONSerialization.jsonObject(with: Data(command.utf8)) as? [String: Any] else { return }
            lock.withLock { heard.append(command) }
        }

        var hasEmittedLink: Bool { lock.withLock { heard.contains { $0["type"] as? String == "fixture-link" } } }

        var messages: [String] {
            lock.withLock { heard.filter { $0["type"] as? String == "send" }.compactMap { $0["content"] as? String } }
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
        let seen = false;
        if (host.events['host-link'] && host.linkSchemes.includes('tuner')
          && host.foldBlocks.includes('tuner-scene-state')) setInterval(async () => {
          const link = await (await fetch('/link')).json();
          if (seen || !link) return;
          seen = true;
          const anchor = document.createElement('a');
          anchor.href = link.href;
          anchor.textContent = link.text;
          document.body.append(anchor);
          host.onEvent({ ...seam, event: 'host-link', ...link });
          window.__TIGHTBEAM_CHAT_COMMAND__({ type: 'fixture-link' });
        }, 300);
        </script></body></html>
        """

    private let chat = Chat()
    private var server: PageServer!

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls, chat = chat
        server = try await PageServer.start(pages: ["/chat": Self.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/link": { _ in PageServer.Response(body: chat.latest()) },
            "/bezier.jsx": { _ in PageServer.Response(body: chat.file()) },
            "/orrery.jsx": { _ in PageServer.Response(body: chat.file()) },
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
        if !reopening {
            app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        }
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

    private func places(_ scene: String = "Bezier") throws -> [String: [Double]] {
        let json = try XCTUnwrap(controls.report?.scenes[scene])
        let state = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return try XCTUnwrap(state?["positions"] as? [String: [Double]])
    }

    func testLinkedSceneDragsReportsAndReloads() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "bezier", withExtension: "jsx"))
        let source = try String(contentsOf: fixture, encoding: .utf8)
        launchIntoImmersive()
        try press("Menu")
        wait("the menu") { $0.buttons.contains("Exit Immersive") }
        let menu = try XCTUnwrap(controls.report)
        XCTAssertTrue(menu.scenes.isEmpty)
        for label in ["Hide Curve", "Show Curve", "Bezier", "Remove Bezier"] {
            XCTAssertFalse(menu.buttons.contains(label), "Unexpected menu entry: \(label)")
        }
        chat.offer(server.url("/bezier.jsx"), source: source)
        let until = Date().addingTimeInterval(12)
        while !chat.hasEmittedLink, Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertTrue(chat.hasEmittedLink, "The test page did not emit host-link")
        wait("the linked scene and its handles") { $0.scenes["Bezier"]?.contains("tangent 2 in") == true }

        XCTAssertEqual(controls.report?.scenes.keys.sorted(), ["Bezier"])
        let startingPoints = try places()
        let handleNames = (1...3).flatMap { index in
            ["in", "out", "middle"].map { "tangent \(index) \($0)" }
        }
        XCTAssertEqual(startingPoints.keys.sorted(), handleNames.sorted())
        let originalPose = try XCTUnwrap(controls.report?.sceneRoomPoses["Bezier"])
        let translation: [Float] = [0.21, 0.08, -0.14]
        try perform(controls.next(drag: .init(scene: "Bezier", thing: "", movesRoom: true, by: translation, seconds: 0)),
                    "the whole-scene bar could not be dragged")
        let movedPose = try XCTUnwrap(controls.report?.sceneRoomPoses["Bezier"])
        for axis in 0..<3 {
            XCTAssertEqual(movedPose[axis] - originalPose[axis], translation[axis], accuracy: 0.001)
        }
        XCTAssertEqual(movedPose.dropFirst(3), originalPose.dropFirst(3))
        XCTAssertEqual(try places(), startingPoints)

        try drag("tangent 2 in", by: [0, 0.12, 0.1])
        wait("the moved point") { report in
            guard let json = report.scenes["Bezier"],
                  let state = try? JSONDecoder().decode(TestSceneState.self, from: Data(json.utf8)) else { return false }
            return state.positions["tangent 2 in"] == [-0.06, 0.19, 0.14]
        }
        XCTAssertEqual(try places()["tangent 2 middle"], [0, 0.08, 0.05])
        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], movedPose)
        let sent = try send("look")
        XCTAssertEqual(sent.components(separatedBy: "\n").first?.lowercased(), "look")
        XCTAssertTrue(sent.contains("\n\n```tuner-scene-state Bezier\n"), sent)
        XCTAssertTrue(sent.contains(server.url("/bezier.jsx").absoluteString), sent)
        let body = try XCTUnwrap(sent.components(separatedBy: "\n").dropFirst(3).first)
        let state = try JSONDecoder().decode(TestSceneState.self, from: Data(body.utf8))
        XCTAssertEqual(state.positions["tangent 2 in"], [-0.06, 0.19, 0.14])
        XCTAssertNil(state.error)
        XCTAssertEqual(try send("ok").lowercased(), "ok")

        let labeled = source
            .replacingOccurrences(of: "-0.24", with: "-0.28")
            .replacingOccurrences(of: "{ DragControls, Line }", with: "{ DragControls, Line, Billboard, Text, TextAlongCurve, Icon }")
            .replacingOccurrences(of: "import { useState }", with: "import { useEffect, useState }")
            .replacingOccurrences(of: "export default function Scene()", with: """
                function Caption() {
                    const [height, setHeight] = useState(0.17)
                    useEffect(() => { setHeight(0.20) }, [])
                    return <DragControls name="caption"><Billboard position={[0, height, 0]}>
                        <Text fontSize={0.02} color="white">Three tangents</Text>
                    </Billboard></DragControls>
                }
                export default function Scene()
                """)
            .replacingOccurrences(of: "return <>", with: """
                return <>
                    <Caption />
                    <TextAlongCurve curve={curve} fontSize={0.014} color="white">Bézier</TextAlongCurve>
                    <Icon name="star.fill" size={0.022} position={[0.08, 0.20, 0]} color="gold" />
                """)
        chat.edit(labeled)
        wait("the new file without dropping the moved point") { report in
            guard let json = report.scenes["Bezier"],
                  let state = try? JSONDecoder().decode(TestSceneState.self, from: Data(json.utf8)) else { return false }
            return state.positions["tangent 1 in"]?.first == -0.28
                && state.positions["tangent 2 in"] == [-0.06, 0.19, 0.14]
                && state.positions["caption"] == [0, 0.20, 0]
        }

        chat.edit("export default function Scene() { throw new Error('broken edit') }")
        wait("the broken file error") { $0.scenes["Bezier"]?.contains("broken edit") == true }
        XCTAssertEqual(try places()["tangent 2 in"], [-0.06, 0.19, 0.14])
        XCTAssertTrue(try send("what broke?").contains("broken edit"))
        try drag("tangent 2 in", by: [0, 0.03, 0])
        wait("the last working scene to remain draggable") { $0.scenes["Bezier"]?.contains("0.22") == true }

        app.terminate()
        controls.startOver()
        launchIntoImmersive(reopening: true)
        wait("cached scene on relaunch") { $0.scenes["Bezier"]?.contains("0.22") == true }
        XCTAssertEqual(try places()["tangent 2 in"], [-0.06, 0.22, 0.14])
        XCTAssertEqual(try places()["tangent 1 in"]?.first, -0.28)

        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], movedPose)

        try press("Menu")
        try press("Bezier")
        wait("scene hidden") { $0.scenes["Bezier"] == nil }
        try press("Menu")
        try press("Bezier")
        wait("scene shown again") { $0.scenes["Bezier"]?.contains("0.22") == true }
        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], movedPose)
        chat.edit(labeled + "\nexport const reset = true")
        wait("scene reset") { report in
            guard let json = report.scenes["Bezier"],
                  let state = try? JSONDecoder().decode(TestSceneState.self, from: Data(json.utf8)) else { return false }
            return state.positions["tangent 2 in"] == [-0.06, 0.07, 0.04]
        }
        try drag("tangent 2 middle", by: [0.03, 0.02, 0.01])
        let movedPair = try places()
        XCTAssertEqual(movedPair["tangent 2 in"], [-0.03, 0.09, 0.05])
        XCTAssertEqual(movedPair["tangent 2 out"], [0.09, -0.01, -0.03])
        try press("Menu")
        try press("Remove Bezier")
        wait("scene removed") { $0.scenes["Bezier"] == nil }
        wait("scene menu entry removed") { $0.buttons.contains("Exit Immersive") && !$0.buttons.contains("Bezier") }
    }

    func testOrreryHasRoomHandle() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "orrery", withExtension: "jsx"))
        launchIntoImmersive()
        chat.offer(server.url("/orrery.jsx"), source: try String(contentsOf: fixture, encoding: .utf8), name: "Orrery")
        wait("the orrery and its room handle") { $0.sceneRoomPoses["Orrery"] != nil }
        XCTAssertTrue(try places("Orrery").isEmpty)
        try perform(controls.next(drag: .init(scene: "Orrery", thing: "", movesRoom: true, by: [-0.13, 0.15, 0.04], seconds: 0)),
                    "the orrery could not be dragged")
        // Leave the settled scene in view for a simulator capture.
        XCTContext.runActivity(named: "Orrery ready for simulator capture") { _ in
            RunLoop.current.run(until: Date().addingTimeInterval(4))
        }
    }

    private struct TestSceneState: Decodable {
        let positions: [String: [Double]]
        let error: String?
    }
}
