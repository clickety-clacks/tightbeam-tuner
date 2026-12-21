import XCTest

@MainActor
final class VisionNativeLinksUITests: ImmersiveControlsTestCase {
    private var server: PageServer!

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        server = try await PageServer.start(pages: [
            "/chat": UITestAgentLinks.page,
            "/page": "<html><body><p>Web link fixture</p></body></html>",
            "/link-scene.jsx": """
                export default function Scene() {
                  return <mesh><sphereGeometry args={[0.04]}/><meshBasicMaterial color="red"/></mesh>;
                }
                """,
        ], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
            "/__chat/api/tuner/roster": { _ in PageServer.Response(body: UITestAgentLinks.roster, delay: 2) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testSystemAgentLinksSelectAndRestoreTheExactChatOutsideImmersive() throws {
        app.launchArguments = UITestAgentLinks.coldDefaults(server: server)
        app.open(UITestAgentLinks.link)
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.reply].waitForExistence(timeout: 30))
        XCUIDevice.shared.system.open(UITestAgentLinks.otherLink)
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.otherReply].waitForExistence(timeout: 20))

        app.terminate()
        app.launchArguments = UITestAgentLinks.coldDefaults(server: server, reopening: true)
        app.launch()
        XCTAssertTrue(app.staticTexts[UITestAgentLinks.otherReply].waitForExistence(timeout: 30))
    }

    func testHUDRoutesNativeScenesAndChatsSeparatelyFromSearchAndWeb() throws {
        let existing = "s_uitest", target = UITestAgentLinks.key
        app.launchArguments = UITestChat.seededDefaults(
            extraAgentNames: [UITestAgentLinks.name, UITestAgentLinks.otherName],
            agentDetails: [[:], ["sessionKey": target], ["sessionKey": UITestAgentLinks.otherKey]]
        )
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
        app.staticTexts[UITestChat.agentName].firstMatch.tap()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()
        wait("the first Immersive chat") { $0.windowsOpen[existing] != nil }

        try submit(UITestAgentLinks.link.absoluteString, typing: true)
        wait("the new agent chat") { $0.windowsOpen[target] != nil && $0.windowsOpen.count == 2 }
        let scene = "link-scene.jsx"
        try submit("tuner://scene?url=" + server.url("/" + scene).absoluteString)
        wait("the linked scene") { $0.scenes[scene] != nil && $0.windowsOpen.count == 2 }
        try submit("tuner://scene/hide?name=" + scene)
        wait("the hidden scene") { $0.scenes[scene] == nil && $0.windowsOpen.count == 2 }

        try submit(UITestAgentLinks.otherName, typing: true)
        wait("the ordinary search result") { $0.windowsOpen[UITestAgentLinks.otherKey] != nil }
        try submit(server.url("/page").absoluteString)
        wait("the ordinary browser address") { $0.windowsOpen.count == 4 }
    }

    func testHUDAddressResultFocusesTheExistingChatInAnotherRow() throws {
        let existing = "s_uitest", target = "s_uitest2"
        app.launchEnvironment["TUNER_UITEST_FLOAT_ALL_CHATS"] = "1"
        app.launchArguments = UITestChat.seededDefaults(extraAgentNames: ["Upper Row Chat"])
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
        app.launch()
        app.staticTexts[UITestChat.agentName].firstMatch.tap()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 20))
        immersive.tap()

        wait("the two chats") { $0.windowsOpen.count == 2 }
        try perform(controls.next(place: .init(window: target, x: 1.2, y: 0.45, z: -1.1)),
                    "The target chat could not be placed above the initial row")
        wait("distinct rows with the target off-axis", timeout: 30) {
            guard let first = $0.windowsOpen[existing], let second = $0.windowsOpen[target] else { return false }
            return abs(first[1] - second[1]) > 0.55 && abs(second[0]) > 0.4
        }
        let before = try XCTUnwrap(controls.report?.windowsOpen)
        print("Window positions before opening the native result: \(before)")
        try enter("tuner://agent/open?session=" + target)
        try press("Open in Tuner")
        wait("the existing chat's row to come forward", timeout: 30) {
            guard $0.windowsOpen.count == 2, let pose = $0.windowsOpen[target],
                  let previous = $0.windowsOpen[existing] else { return false }
            // The target settles at the default row level rather than the initial window's
            // pop-in height. The previous row moves down as the target row takes its place.
            return abs(pose[0]) < 0.12 && abs(pose[1] + 0.15) < 0.05 && previous[1] < -0.8
        }
        print("Window positions after opening the native result: \(controls.report?.windowsOpen ?? [:])")
    }

    func testSystemSceneLinkStillOpensImmersive() throws {
        app.launchArguments = UITestChat.seededDefaults()
        let scene = "link-scene.jsx"
        app.open(URL(string: "tuner://scene?url=" + server.url("/" + scene).absoluteString)!)
        wait("the system-opened scene", timeout: 40) { $0.scenes[scene] != nil }
    }

    private func enter(_ input: String, typing: Bool = false) throws {
        let field = "Search agents or URL"
        try typeIn(field, "")
        if typing {
            let first = String(input.prefix(1))
            type(first)
            if hudContains(first) {
                type(String(input.dropFirst()))
                if hudContains(input) {
                    print("HUD input entered with keyboard: \(input)")
                    return
                }
            }
            print("HUD keyboard dropped characters; using native text-field paste for this input")
        }
        try perform(controls.next(paste: input), "The HUD field could not paste")
        wait("the complete input") { $0.fields[field] == input }
    }

    private func hudContains(_ text: String) -> Bool {
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if controls.report?.fields["Search agents or URL"] == text { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func submit(_ input: String, typing: Bool = false) throws {
        try enter(input, typing: typing)
        app.typeKey(XCUIKeyboardKey(rawValue: "\n"), modifierFlags: [])
        if hudContains("") {
            print("HUD submitted with hardware Return: \(input)")
            return
        }
        print("HUD Return did not reach the attachment; invoking the same submit action through the debug control")
        try press("Submit HUD query")
    }
}
