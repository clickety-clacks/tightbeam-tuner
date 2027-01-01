import XCTest
import simd

/// A finished reply links to a live scene served by the test's own HTTP server.
@MainActor
final class VisionSceneUITests: ImmersiveControlsTestCase {
    private final class Chat: @unchecked Sendable {
        private let lock = NSLock()
        private var source = ""
        private var link: [String: Any]?
        private var heard: [[String: Any]] = []

        private var delivery = 0

        func offer(_ url: URL, source: String, name: String = "Bezier") {
            edit(source)
            linkTo("tuner://scene?url=" + url.absoluteString, text: name)
        }

        func linkTo(_ href: String, text: String = "Scene command", follow: Bool = false) {
            lock.withLock {
                delivery += 1
                link = [
                    "messageId": "scene-message-\(delivery)", "index": 0,
                    "createdAt": (follow ? Date(timeIntervalSince1970: 0) : Date()).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
                    "href": href, "text": text, "delivery": delivery, "follow": follow,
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
        let seen = 0;
        if (host.events['host-link'] && host.linkSchemes.includes('tuner')
          && host.foldBlocks.includes('tuner-scene-state')) setInterval(async () => {
          const link = await (await fetch('/link')).json();
          if (!link || link.delivery <= seen) return;
          seen = link.delivery;
          const anchor = document.createElement('a');
          anchor.href = link.href;
          anchor.textContent = link.text;
          document.body.append(anchor);
          host.onEvent({ ...seam, event: 'host-link', ...link });
          if (link.follow) anchor.click();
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
            "/telemetry.jsx": { _ in PageServer.Response(body: chat.file()) },
            "/triangles.jsx": { _ in PageServer.Response(body: chat.file()) },
            "/wings.jsx": { _ in PageServer.Response(body: chat.file()) },
            "/lit.jsx": { _ in PageServer.Response(body: chat.file()) },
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
        app.launchArguments += [
            "-recentAgents.v1", "<plist version=\"1.0\"><array><string>s_uitest</string></array></plist>",
        ]
        if !reopening {
            // Earlier scenarios send prompts without replies. A fresh scene starts idle,
            // while reopening retains the scenario's own persisted reply state.
            app.launchArguments += ["-repliedStateSnapshot.v1", "",
                                    "-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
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
        try typeIn("Message", "")
        let first = String(text.prefix(1))
        typeFirst(first, "Message") { controls.report?.fields["Message"]?.lowercased() == first }
        type(String(text.dropFirst()))
        wait("the whole message typed") { $0.fields["Message"]?.lowercased() == text }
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
        try openAgentBarMenu()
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
        XCTAssertFalse(try XCTUnwrap(controls.report).sceneRoomHandles.contains("Bezier"))
        chat.edit(source + "\nexport const draggable = true")
        wait("the grab bar after opting in") { $0.sceneRoomHandles.contains("Bezier") }
        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], originalPose)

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
                && !report.sceneRoomHandles.contains("Bezier")
        }

        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], movedPose)

        chat.edit("export default function Scene() { throw new Error('broken edit') }")
        wait("the broken file error") { $0.scenes["Bezier"]?.contains("broken edit") == true }
        XCTAssertEqual(try places()["tangent 2 in"], [-0.06, 0.19, 0.14])
        XCTAssertTrue(try send("what broke").contains("broken edit"))
        try drag("tangent 2 in", by: [0, 0.03, 0])
        wait("the last working scene to remain draggable") { $0.scenes["Bezier"]?.contains("0.22") == true }

        app.terminate()
        controls.startOver()
        launchIntoImmersive(reopening: true)
        wait("cached scene on relaunch") { $0.scenes["Bezier"]?.contains("0.22") == true }
        XCTAssertEqual(try places()["tangent 2 in"], [-0.06, 0.22, 0.14])
        XCTAssertEqual(try places()["tangent 1 in"]?.first, -0.28)
        XCTAssertFalse(try XCTUnwrap(controls.report).sceneRoomHandles.contains("Bezier"))

        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], movedPose)

        try openAgentBarMenu()
        let menuActions = ["Exit Immersive", "Settings…", "Tile Row"]
        wait("the populated Agent Bar menu") {
            Set(menuActions).isSubset(of: $0.buttons)
                && ($0.buttons.contains("Crosshair On") || $0.buttons.contains("Crosshair Off"))
        }
        let menuButtons = try XCTUnwrap(controls.report?.buttons)
        XCTAssertFalse(menuButtons.contains("Bezier"))
        XCTAssertFalse(menuButtons.contains("Remove Bezier"))

        let recent = "Recents: \(UITestChat.agentName)"
        try perform(controls.next(arm: "right"), "raise the right arm")
        wait("Recents and Recenter by the right arm") {
            $0.buttons.contains(recent) && $0.buttons.contains("Recenter Agent Bar")
        }
        XCTAssertFalse(try XCTUnwrap(controls.report).buttons.contains("Bezier"))

        try perform(controls.next(arm: "left"), "switch to the raised left arm")
        wait("the scene controls by the left arm") {
            $0.buttons.contains("Bezier") && $0.buttons.contains("Remove Bezier")
                && !$0.buttons.contains(recent) && !$0.buttons.contains("Recenter Agent Bar")
        }
        try press("Bezier")
        wait("scene hidden") { $0.scenes["Bezier"] == nil }
        try press("Bezier")
        wait("scene shown again") { $0.scenes["Bezier"]?.contains("0.22") == true }
        XCTAssertEqual(controls.report?.sceneRoomPoses["Bezier"], movedPose)

        // Lowering the arm puts the scenes list away and leaves the shown scene in place.
        try perform(controls.next(arm: ""), "lower both arms")
        wait("the scenes list put away with the arm") {
            !$0.buttons.contains("Bezier") && !$0.buttons.contains("Remove Bezier")
                && $0.scenes["Bezier"]?.contains("0.22") == true
        }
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
        try perform(controls.next(arm: "left"), "raise the left arm again")
        wait("the scenes list back by the left arm") {
            $0.buttons.contains("Bezier") && $0.buttons.contains("Remove Bezier") && !$0.buttons.contains(recent)
        }
        try press("Remove Bezier")
        wait("scene and its controls removed") {
            $0.scenes["Bezier"] == nil && !$0.buttons.contains("Bezier") && !$0.buttons.contains("Remove Bezier")
        }
    }

    func testSceneCommandLinksAndPersistence() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "bezier", withExtension: "jsx"))
        let source = try String(contentsOf: fixture, encoding: .utf8)
        let name = "Solar System"
        let encoded = "name=Solar%20System"
        let file = server.url("/bezier.jsx?revision=2&mode=full")
        launchIntoImmersive()
        chat.offer(file, source: source, name: name)
        wait("legacy link with its nested query") {
            $0.sceneRoomPoses[name] != nil && $0.scenes[name]?.contains(file.absoluteString) == true
                && $0.scenes[name]?.contains("tangent 2 in") == true
        }
        let original = try XCTUnwrap(controls.report?.sceneRoomPoses[name])
        let windows = try XCTUnwrap(controls.report?.windowsOpen.keys.sorted())
        let authored = try places(name)

        chat.linkTo("tuner://scene/move?\(encoded)&position=front&distance=1.2")
        wait("the scene in front at 1.2 meters") {
            guard let pose = $0.sceneRoomPoses[name] else { return false }
            return hypot(pose[0] - original[0], pose[2] - original[2]) > 0.39
        }
        let front = try XCTUnwrap(controls.report?.sceneRoomPoses[name])
        XCTAssertEqual(hypot(front[0] - original[0], front[2] - original[2]), 0.4, accuracy: 0.02)

        chat.linkTo("tuner://scene/resize?\(encoded)&scale=0.75")
        wait("the absolute uniform scale") { $0.sceneScales[name] == [0.75, 0.75, 0.75] }
        XCTAssertEqual(controls.report?.sceneRoomPoses[name], front)
        chat.linkTo("tuner://scene/move?\(encoded)&position=left")
        wait("the scene on the left") {
            guard let pose = $0.sceneRoomPoses[name] else { return false }
            return hypot(pose[0] - front[0], pose[2] - front[2]) > 1
        }
        let left = try XCTUnwrap(controls.report?.sceneRoomPoses[name])
        XCTAssertEqual(hypot(left[0] - front[0], left[2] - front[2]), hypot(1.2 as Float, 0.8), accuracy: 0.02)
        XCTAssertEqual(left.dropFirst(3), original.dropFirst(3))
        XCTAssertEqual(controls.report?.sceneScales[name], [0.75, 0.75, 0.75])
        XCTAssertEqual(try places(name), authored)

        chat.linkTo("tuner://scene/close?\(encoded)")
        wait("the scene closed") { $0.scenes[name] == nil }
        chat.linkTo("tuner://scene/show?\(encoded)", follow: true)
        wait("the older show link explicitly followed in chat") { $0.sceneRoomPoses[name] == left }
        chat.linkTo("tuner://scene/hide?\(encoded)")
        wait("the scene hidden") { $0.scenes[name] == nil }
        chat.linkTo("tuner://scene/show?\(encoded)")
        wait("the scene shown with the same placement") { $0.sceneRoomPoses[name] == left }

        chat.offer(server.url("/orrery.jsx"), source: source, name: "Other")
        wait("the second scene") { $0.sceneRoomPoses["Other"] != nil }
        chat.linkTo("tuner://scene/close-all")
        wait("both scenes hidden and windows still open") {
            $0.scenes.isEmpty && $0.windowsOpen.keys.sorted() == windows
        }

        app.terminate()
        controls.startOver()
        launchIntoImmersive(reopening: true)
        XCTAssertTrue(controls.report?.scenes.isEmpty == true)
        chat.linkTo("tuner://scene/show?\(encoded)")
        wait("placement and scale restored after relaunch") {
            $0.sceneRoomPoses[name] == left && $0.sceneScales[name] == [0.75, 0.75, 0.75]
        }
        chat.linkTo("tuner://scene/remove?\(encoded)")
        wait("the scene removed") { $0.scenes[name] == nil }
        try perform(controls.next(arm: "left"), "raise the left arm")
        wait("no left-arm row remains for the removed scene") {
            $0.buttons.contains("Other") && !$0.buttons.contains(name)
        }
        chat.offer(file, source: source, name: name)
        wait("opening the removed file starts fresh") {
            $0.sceneRoomPoses[name] == original && $0.sceneScales[name] == [1, 1, 1]
        }
    }

    func testNativeManipulationMovesSubtreeAndKeepsChildDrag() throws {
        let source = """
            import { DragControls, ManipulationControls } from '@react-three/drei'
            const vertices = new Float32Array([0, 0, 0, 0.08, 0, 0, 0, 0.08, 0])
            export const draggable = true
            export default function Scene() {
                return <ManipulationControls name="model" position={[0.2, 0.1, 0]} scale={[2, 1, 1]}>
                    <mesh position={[0.1, 0, 0]}>
                        <bufferGeometry>
                            <bufferAttribute attach="attributes-position" args={[vertices, 3]} />
                        </bufferGeometry>
                        <meshBasicMaterial color="orange" />
                    </mesh>
                    <mesh position={[0, -0.1, 0]} rotation={[-Math.PI / 2, 0, 0]} scale={0.064}>
                        <planeGeometry args={[8.6, 0.12]} />
                        <meshBasicMaterial color="gray" />
                    </mesh>
                    <DragControls name="child">
                        <mesh position={[0.12, 0.1, 0]}>
                            <sphereGeometry args={[0.01]} />
                            <meshBasicMaterial color="white" />
                        </mesh>
                    </DragControls>
                </ManipulationControls>
            }
            """
        let name = "Model"
        launchIntoImmersive()
        chat.offer(server.url("/triangles.jsx"), source: source, name: name)
        wait("native group and scene bar") {
            $0.sceneTriangles[name]?.count == 1 && $0.sceneRoomHandles.contains(name)
        }
        let room = try XCTUnwrap(controls.report?.sceneRoomPoses[name])
        XCTAssertEqual(try places(name)["model"], [0.2, 0.1, 0])
        XCTAssertEqual(try places(name)["child"], [0.44, 0.2, 0])
        XCTAssertEqual(controls.report?.sceneTriangles[name]?.first?.position[0] ?? 0, 0.4, accuracy: 0.001)

        try perform(controls.next(manipulation: .init(scene: name, name: "model",
                                                      translation: [0.05, 0.02, 0.03], yaw: .pi / 2, scale: 2,
                                                      planeHitSize: [8.6, 0.12, 0.04])),
                    "the model has no native manipulation target with a thin plane hit shape")
        wait("the injected native pose") { report in
            guard let z = report.sceneTriangles[name]?.first?.position[2] else { return false }
            return abs(z + 0.37) < 0.001
        }
        XCTAssertEqual(try places(name)["model"], [0.25, 0.12, 0.03])
        XCTAssertEqual(try places(name)["child"], [0.25, 0.32, -0.45])
        XCTAssertEqual(controls.report?.sceneRoomPoses[name], room)

        try drag("child", by: [0.04, 0, 0], seconds: 0, in: name)
        wait("the translated child in the manipulated group") {
            guard let json = $0.scenes[name], let state = try? JSONDecoder().decode(TestSceneState.self, from: Data(json.utf8))
            else { return false }
            return state.positions["child"] == [0.25, 0.32, -0.53]
        }
        chat.edit(source.replacingOccurrences(of: "position={[0.1, 0, 0]}", with: "position={[0.15, 0, 0]}"))
        wait("the edited mesh at the held pose") { report in
            guard let z = report.sceneTriangles[name]?.first?.position[2] else { return false }
            return abs(z + 0.57) < 0.001
        }
        XCTAssertEqual(try places(name)["child"], [0.25, 0.32, -0.53])
        XCTAssertEqual(controls.report?.sceneRoomPoses[name], room)
    }

    func testLiveSourcesFollowTheRoomThroughSceneMoveScaleAndTrackingLoss() throws {
        let source = """
            import { useRef } from 'react'
            import { useFrame } from '@react-three/fiber'
            import { DragControls } from '@react-three/drei'
            import { Matrix4, Vector3 } from 'three'
            export const subscribe = ['windows', 'rows', 'turntable', 'indicators', 'head', 'hands']
            const names = ['window room', 'window local', 'sample', 'tracking', 'finger', 'activity']
            export default function Scene({ getTunerFrame }) {
                const markers = useRef({})
                useFrame(() => {
                    const frame = getTunerFrame()
                    if (!frame) return
                    const { windows, rows, turntable, indicators, head, hands } = frame.sources
                    const panel = windows[0]
                    if (!panel) return
                    const row = rows.find(row => row.windowIDs.includes(panel.id))
                    const local = new Vector3(...panel.centerM)
                        .applyMatrix4(new Matrix4().fromArray(frame.sceneFromRoom))
                    const mark = (name, xyz) => markers.current[name].position.set(...xyz)
                    mark('window room', panel.centerM)
                    mark('window local', local.toArray())
                    mark('sample', [panel.sizeM[0], row ? 1 : 0, turntable.moving ? 1 : 0])
                    mark('tracking', [head == null ? -1 : Number(head.tracked),
                        Number(hands.left !== null), Number(Array.isArray(indicators))])
                    mark('finger', hands.left?.jointsM.indexTip ?? [0, 0, 0])
                    mark('activity', [Number(panel.activity?.kind === 'chat'),
                        Number(panel.activity?.mode === 'idle'), Number(panel.activity?.unread)])
                })
                return names.map(name => <DragControls key={name} name={name}>
                    <mesh ref={value => { markers.current[name] = value }}>
                        <sphereGeometry args={[0.01]} /><meshBasicMaterial />
                    </mesh>
                </DragControls>)
            }
            """
        let name = "Telemetry"
        func positions(_ report: Controls.Report) -> [String: [Double]]? {
            guard let json = report.scenes[name],
                  let state = try? JSONDecoder().decode(TestSceneState.self, from: Data(json.utf8)),
                  state.error == nil else { return nil }
            return state.positions
        }
        launchIntoImmersive()
        try perform(controls.next(sceneTracking: true), "could not supply simulator hand")
        chat.offer(server.url("/telemetry.jsx"), source: source, name: name)
        wait("the first shared sample with a window, row, head and hand") {
            guard let markers = positions($0) else { return false }
            return markers["tracking"] == [1, 1, 1] && markers["sample"]?[1] == 1
                && markers["finger"] == [-0.2, 1, -0.5] && markers["activity"] == [1, 1, 0]
        }
        let before = try places(name)
        let key = try XCTUnwrap(controls.report?.windowsOpen.keys.first)
        try perform(controls.next(resize: .init(window: key, width: 780, height: 560)), "could not resize the native window")
        wait("live applied width and resting row together") {
            guard let markers = positions($0), let sample = markers["sample"],
                  let oldWidth = before["sample"]?.first else { return false }
            return abs(sample[0] - oldWidth) > 0.06 && sample[1] == 1
        }

        let resized = try places(name)
        chat.linkTo("tuner://scene/move?name=Telemetry&position=left&distance=1.2")
        wait("a changed local point and unchanged room point after moving the scene") {
            guard let markers = positions($0), let local = markers["window local"],
                  let initial = resized["window local"] else { return false }
            return abs(local[0] - initial[0]) > 0.5 && markers["window room"] == resized["window room"]
        }
        chat.linkTo("tuner://scene/resize?name=Telemetry&scale=0.5")
        wait("the drawing root inverse includes the room position, rotation and scale") {
            guard $0.sceneScales[name] == [0.5, 0.5, 0.5], let pose = $0.sceneRoomPoses[name],
                  let markers = positions($0), let local = markers["window local"],
                  let room = markers["window room"] else { return false }
            let rotation = simd_quatf(ix: pose[3], iy: pose[4], iz: pose[5], r: pose[6])
            let rebuilt = rotation.act(SIMD3(Float(local[0]), Float(local[1]), Float(local[2])) * 0.5)
                + SIMD3(pose[0], pose[1], pose[2])
            return simd_distance(rebuilt, SIMD3(Float(room[0]), Float(room[1]), Float(room[2]))) < 0.004
                && room == resized["window room"]
        }

        try perform(controls.next(sceneTracking: false), "could not interrupt tracking")
        wait("the head's last pose is untracked and the hand is absent") {
            guard let markers = positions($0) else { return false }
            return markers["tracking"] == [0, 0, 1] && markers["finger"] == [0, 0, 0]
                && markers["sample"]?[1] == 1
        }
    }

    func testIndexedBufferGeometryPreservesNativeMeshAndMovesWithItsHandle() throws {
        let source = """
            import { useRef } from 'react'
            import { useFrame } from '@react-three/fiber'
            import { BufferAttribute, BufferGeometry } from 'three'
            import { DragControls } from '@react-three/drei'
            export const draggable = true
            export const subscribe = ['head']
            const geometry = new BufferGeometry()
            geometry.setAttribute('position', new BufferAttribute(new Float32Array([
                -0.1, -0.08, 0, 0, -0.08, 0.05, 0.1, -0.08, 0,
                -0.1,  0.08, 0, 0,  0.08, 0.05, 0.1,  0.08, 0,
            ]), 3))
            geometry.setAttribute('normal', new BufferAttribute(new Float32Array([
                -0.6, 0, 0.8, 0, 0, 1, 0.6, 0, 0.8,
                -0.6, 0, 0.8, 0, 0, 1, 0.6, 0, 0.8,
            ]), 3))
            geometry.setIndex([0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
            export default function Scene({ getTunerFrame }) {
                const primitive = useRef(null)
                useFrame(() => {
                    const frame = getTunerFrame()
                    if (frame && 'head' in frame.sources) primitive.current.position.z = 0.03
                })
                return <>
                    <DragControls name="curved mesh">
                        <mesh geometry={geometry} position={[0.02, 0, 0]}>
                            <meshBasicMaterial color="cyan" />
                        </mesh>
                    </DragControls>
                    <DragControls name="primitive">
                        <mesh ref={primitive} position={[0.25, 0, 0]}>
                            <sphereGeometry args={[0.015]} />
                            <meshBasicMaterial color="white" />
                        </mesh>
                    </DragControls>
                </>
            }
            """
        let name = "Triangles"
        launchIntoImmersive()
        chat.offer(server.url("/triangles.jsx"), source: source, name: name)
        func drawsLivePrimitive(_ report: Controls.Report) -> Bool {
            guard let json = report.scenes[name],
                  let state = try? JSONDecoder().decode(TestSceneState.self, from: Data(json.utf8)) else { return false }
            return state.positions["primitive"] == [0.25, 0, 0.03]
        }
        wait("the indexed mesh, grab bar and telemetry-driven primitive") {
            $0.sceneTriangles[name]?.first?.position == [0.02, 0, 0]
                && $0.sceneRoomHandles.contains(name) && drawsLivePrimitive($0)
        }
        let mesh = try XCTUnwrap(controls.report?.sceneTriangles[name]?.first)
        XCTAssertEqual(mesh.vertices, [
            [-0.1, -0.08, 0], [0, -0.08, 0.05], [0.1, -0.08, 0],
            [-0.1, 0.08, 0], [0, 0.08, 0.05], [0.1, 0.08, 0],
        ])
        XCTAssertEqual(mesh.indices, [0, 1, 3, 1, 4, 3, 1, 2, 4, 2, 5, 4])
        XCTAssertEqual(mesh.normals, [
            [-0.6, 0, 0.8], [0, 0, 1], [0.6, 0, 0.8],
            [-0.6, 0, 0.8], [0, 0, 1], [0.6, 0, 0.8],
        ])
        XCTAssertEqual(try places(name)["primitive"], [0.25, 0, 0.03])
        try drag("curved mesh", by: [0, 0.12, 0], seconds: 0, in: name)
        wait("the native mesh moved with the authored handle") {
            guard let position = $0.sceneTriangles[name]?.first?.position else { return false }
            return abs(position[1] - 0.12) < 0.001
        }
        XCTAssertEqual(controls.report?.sceneTriangles[name]?.first?.resource, mesh.resource)

        let edited = source.replacingOccurrences(of: "[0.02, 0, 0]", with: "[0.04, 0, 0]")
            .replacingOccurrences(of: "cyan", with: "orange")
        chat.edit(edited)
        wait("the transformed mesh after the material edit") {
            $0.sceneTriangles[name]?.first?.position.first == 0.04
        }
        XCTAssertEqual(controls.report?.sceneTriangles[name]?.first?.resource, mesh.resource)

        chat.edit(edited.replacingOccurrences(of: "0, 1, 3,", with: "0, 1, 99,"))
        wait("the bad index reported by the normal scene edit path") {
            $0.scenes[name]?.contains("index outside its positions") == true
        }
        XCTAssertEqual(controls.report?.sceneTriangles[name]?.first?.resource, mesh.resource)

        app.terminate()
        controls.startOver()
        launchIntoImmersive(reopening: true)
        wait("the cached indexed mesh and live subscription after relaunch") { report in
            guard let restored = report.sceneTriangles[name]?.first else { return false }
            return restored.vertices == mesh.vertices && restored.normals == mesh.normals
                && restored.indices == mesh.indices && abs(restored.position[1] - 0.12) < 0.001
                && report.sceneRoomHandles.contains(name) && drawsLivePrimitive(report)
        }
    }

    func testSkinnedWingsFlexAsOneSurfaceOverAStaticNativeMesh() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "skinned-wings", withExtension: "jsx"))
        let full = try String(contentsOf: fixture, encoding: .utf8)
        // A coarser grid keeps every deformed vertex within one controls report.
        let columns = 6, width = 2 * columns + 1
        let coarse = full.replacingOccurrences(of: "const COLUMNS = 24", with: "const COLUMNS = \(columns)")
        XCTAssertNotEqual(coarse, full)
        let name = "Wings"
        launchIntoImmersive()
        chat.offer(server.url("/wings.jsx"), source: coarse, name: name)
        wait("seven skinned bands") { report in
            report.sceneTriangles[name]?.filter { $0.skin != nil }.count == 7
        }
        // Order the bands from the leading edge by where each crosses the body.
        func bands(_ report: Controls.Report?) -> [Controls.SceneTriangles] {
            (report?.sceneTriangles[name] ?? []).filter { $0.skin != nil }.sorted { $0.vertices[columns][2] < $1.vertices[columns][2] }
        }
        let first = bands(controls.report)
        for band in first {
            let skin = try XCTUnwrap(band.skin)
            XCTAssertEqual(skin.joints, 7)
            XCTAssertEqual(skin.influencesPerVertex, 4)
            XCTAssertEqual(skin.jointTransforms.count, 7)
            XCTAssertEqual(skin.deformed.count, band.vertices.count)
            XCTAssertNil(band.normals)
        }
        func angle(_ a: [Float], _ b: [Float]) -> Float { atan2(b[1] - a[1], b[0] - a[0]) }
        var tipHeights: [Float] = [], bends: [Float] = [], sampled: [Double] = []
        let start = Date()
        while sampled.count < 12, Date().timeIntervalSince(start) < 30 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.55))
            let now = bands(controls.report)
            guard now.count == 7 else { continue }
            sampled.append(Date().timeIntervalSince(start))
            for (band, rest) in zip(now, first) {
                XCTAssertEqual(band.resource, rest.resource, "the native mesh is reused while the bones move")
                XCTAssertEqual(band.vertices, rest.vertices, "the bind-pose vertex buffer stays static")
                XCTAssertEqual(band.indices, rest.indices)
            }
            // Neighbouring bands share their boundary vertices; a seam or tear would separate them.
            for (outer, inner) in zip(now, now.dropFirst()) {
                let edge = outer.skin!.deformed.suffix(width), next = inner.skin!.deformed.prefix(width)
                for (a, b) in zip(edge, next) {
                    XCTAssertLessThan(simd_distance(SIMD3(a[0], a[1], a[2]), SIMD3(b[0], b[1], b[2])), 1e-5)
                }
            }
            let row = now[3].skin!.deformed
            tipHeights.append(row[width - 1][1] - row[columns][1])
            // Root-to-middle and middle-to-tip directions of the right wing differ while it flexes.
            bends.append(abs(angle(row[columns], row[columns + 3]) - angle(row[columns + 3], row[width - 1])))
        }
        XCTAssertGreaterThanOrEqual(sampled.count, 8)
        XCTAssertGreaterThan((tipHeights.max() ?? 0) - (tipHeights.min() ?? 0), 0.06, "the wing tips sweep through the stroke")
        XCTAssertGreaterThan(bends.max() ?? 0, 0.15, "the membrane bends rather than hinging rigidly")
        print("Skinned wings: tip heights \(tipHeights), bends \(bends), seconds \(sampled)")

        // Hold the full-resolution demo in view. The simulator's own screenshots stay blank in
        // Immersive, so a capture of the device display is taken from outside the test.
        chat.edit(full)
        chat.linkTo("tuner://scene/move?name=\(name)&position=front&distance=0.55")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        print("Skinned wings capture window begins \(Date().timeIntervalSince1970)")
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        print("Skinned wings capture window ends \(Date().timeIntervalSince1970)")
    }

    func testStandardMaterialLightsSmoothMeshesBesideBasic() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "lit-materials", withExtension: "jsx"))
        let source = try String(contentsOf: fixture, encoding: .utf8)
        let name = "Lit"
        launchIntoImmersive()
        chat.offer(server.url("/lit.jsx"), source: source, name: name)
        wait("two sheets and five lit spheres") { report in
            report.sceneMaterials[name]?.count == 7 && report.sceneTriangles[name]?.count == 2
        }
        let materials = try XCTUnwrap(controls.report?.sceneMaterials[name])
        let unlit = materials.filter { $0.kind == "unlit" }, lit = materials.filter { $0.kind == "pbr" }
        XCTAssertEqual(unlit.count, 1)
        XCTAssertEqual(lit.count, 6)
        XCTAssertTrue(materials.allSatisfy { $0.faceCulling == "none" && $0.hasNormals })
        func near(_ a: [Float], _ b: [Float], _ tolerance: Float = 0.002) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < tolerance }
        }
        // #3f9fd8 in the linear working space Three.js and the native drawing share.
        let sheetColor: [Float] = [0.0497, 0.3467, 0.6867]
        let basic = try XCTUnwrap(unlit.first)
        XCTAssertTrue(near(basic.color, sheetColor), "\(basic.color)")
        XCTAssertNil(basic.opacity)
        let litSheet = try XCTUnwrap(lit.first { abs(($0.roughness ?? 0) - 0.35) < 0.001 })
        XCTAssertTrue(near(litSheet.color, basic.color))
        XCTAssertEqual(litSheet.metallic ?? -1, 0, accuracy: 0.001)
        XCTAssertNil(litSheet.opacity)
        // Both sheets hold the same smooth indexed geometry and per-vertex normals.
        let sheets = try XCTUnwrap(controls.report?.sceneTriangles[name])
        XCTAssertEqual(sheets[0].vertices, sheets[1].vertices)
        XCTAssertEqual(sheets[0].indices, sheets[1].indices)
        XCTAssertEqual(sheets[0].normals, sheets[1].normals)
        XCTAssertEqual(sheets[0].normals?.count, sheets[0].vertices.count)
        func sphere(_ roughness: Float) throws -> Controls.SceneMaterial {
            try XCTUnwrap(lit.first { abs(($0.roughness ?? -1) - roughness) < 0.001 }, "roughness \(roughness)")
        }
        XCTAssertEqual(try sphere(0.9).metallic ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(try sphere(0.15).metallic ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(try sphere(0.25).metallic ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(try sphere(0.4).opacity ?? -1, 0.5, accuracy: 0.001)
        XCTAssertNil(try sphere(0.9).opacity)
        let glowing = try sphere(0.6)
        XCTAssertEqual(glowing.emissiveIntensity ?? -1, 1.5, accuracy: 0.001)
        XCTAssertGreaterThan(glowing.emissive?[0] ?? 0, 0.9)
        XCTAssertLessThan(glowing.emissive?[2] ?? 1, 0.02)
        XCTAssertLessThan(try sphere(0.9).emissive?.max() ?? 1, 0.001)

        // A material edit replaces the lit material and keeps the native mesh.
        let resources = Set(sheets.map(\.resource))
        chat.edit(source.replacingOccurrences(of: "roughness={0.35} metalness={0}", with: "roughness={0.8} metalness={0.6}"))
        wait("the edited lit material") { report in
            report.sceneMaterials[name]?.contains { abs(($0.roughness ?? 0) - 0.8) < 0.001 && abs(($0.metallic ?? 0) - 0.6) < 0.001 } == true
        }
        XCTAssertEqual(Set(controls.report?.sceneTriangles[name]?.map(\.resource) ?? []), resources)
        XCTAssertEqual(controls.report?.sceneMaterials[name]?.filter { $0.kind == "unlit" }.count, 1)
        chat.edit(source)
        wait("the original lit material again") { report in
            report.sceneMaterials[name]?.contains { abs(($0.roughness ?? 0) - 0.35) < 0.001 } == true
        }

        // Hold the comparison in view for a device capture taken outside the test.
        chat.linkTo("tuner://scene/move?name=\(name)&position=front&distance=0.5")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        print("Lit materials capture window begins \(Date().timeIntervalSince1970)")
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        print("Lit materials capture window ends \(Date().timeIntervalSince1970)")
    }

    func testLitSkinnedWingKeepsSmoothNormalsWhileFlexing() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "lit-skinned-wing", withExtension: "jsx"))
        let full = try String(contentsOf: fixture, encoding: .utf8)
        let columns = 6, width = 2 * columns + 1
        let coarse = full.replacingOccurrences(of: "const COLUMNS = 24", with: "const COLUMNS = \(columns)")
        XCTAssertNotEqual(coarse, full)
        let name = "Lit wing"
        launchIntoImmersive()
        chat.offer(server.url("/lit.jsx"), source: coarse, name: name)
        wait("the lit skinned surface") { report in
            report.sceneTriangles[name]?.first?.skin != nil && report.sceneMaterials[name]?.first?.kind == "pbr"
        }
        let material = try XCTUnwrap(controls.report?.sceneMaterials[name]?.first)
        XCTAssertEqual(material.roughness ?? -1, 0.45, accuracy: 0.001)
        XCTAssertEqual(material.metallic ?? -1, 0.1, accuracy: 0.001)
        XCTAssertEqual(material.faceCulling, "none")
        XCTAssertTrue(material.hasNormals)
        let rest = try XCTUnwrap(controls.report?.sceneTriangles[name]?.first)
        XCTAssertEqual(rest.normals?.count, rest.vertices.count)
        var tipHeights: [Float] = []
        let start = Date()
        while tipHeights.count < 8, Date().timeIntervalSince(start) < 30 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.55))
            guard let now = controls.report?.sceneTriangles[name]?.first, let skin = now.skin else { continue }
            XCTAssertEqual(now.resource, rest.resource, "the lit native mesh is reused while the bones move")
            XCTAssertEqual(now.vertices, rest.vertices)
            XCTAssertEqual(now.normals, rest.normals, "the bind-pose normals stay static; RealityKit skins them")
            XCTAssertEqual(controls.report?.sceneMaterials[name]?.first?.kind, "pbr")
            tipHeights.append(skin.deformed[width - 1][1] - skin.deformed[columns][1])
        }
        XCTAssertGreaterThanOrEqual(tipHeights.count, 6)
        XCTAssertGreaterThan((tipHeights.max() ?? 0) - (tipHeights.min() ?? 0), 0.06, "the lit wing flexes")
        print("Lit wing tip heights \(tipHeights)")

        // Full resolution, lit and then unlit, each held in view for a device capture.
        chat.edit(full)
        chat.linkTo("tuner://scene/move?name=\(name)&position=front&distance=0.55")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        print("Lit wing capture window begins \(Date().timeIntervalSince1970)")
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        print("Lit wing capture window ends \(Date().timeIntervalSince1970)")
        chat.edit(full.replacingOccurrences(of: "const LIT = true", with: "const LIT = false"))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        print("Unlit wing capture window begins \(Date().timeIntervalSince1970)")
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        print("Unlit wing capture window ends \(Date().timeIntervalSince1970)")
    }

    func testOrreryHasRoomHandle() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "orrery", withExtension: "jsx"))
        launchIntoImmersive()
        chat.offer(server.url("/orrery.jsx"), source: try String(contentsOf: fixture, encoding: .utf8), name: "Orrery")
        wait("the orrery and its room handle") { $0.sceneRoomHandles.contains("Orrery") }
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
