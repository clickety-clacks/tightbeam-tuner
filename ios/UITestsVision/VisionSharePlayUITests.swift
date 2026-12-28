import XCTest

/// SharePlay on Vision Pro: spatial Personas in the Immersive Space, and nothing of Tuner's shared.
/// SharePlay is offered in the window and in the Agent Bar Menu while a FaceTime call can take it
/// and no session is joined. A session is configured before it is joined, and opens the Immersive
/// Space unless it is open already, also one waiting as Tuner launches. When it ends, Tuner stays
/// where it is; when the Digital Crown ends the space, the session stays joined, Tuner does not go
/// back in by itself, and the Immersive button goes back in.
///
/// The simulator has no FaceTime, so `TUNER_UITEST_SHAREPLAY` puts a stand-in in its place. These
/// tests check Tuner's own steps; seeing another person's spatial Persona takes a FaceTime call
/// between two Vision Pros. The Immersive Space's panels are not exposed to UI tests, so the app
/// runs their controls' actions by name as this test's server tells it (`UITestControls`).
@MainActor
final class VisionSharePlayUITests: ImmersiveControlsTestCase {
    private var server: PageServer!

    private static let joined = "configured: true, group immersive space: true, template: "

    override func setUp() async throws {
        continueAfterFailure = false
        let controls = controls
        server = try await PageServer.start(pages: ["/chat": UITestChat.page], routes: [
            "/controls": { PageServer.Response(body: controls.answer($0.query["state"] ?? "")) },
        ])
        app = XCUIApplication()
        app.launchEnvironment["TUNER_UITEST_CHAT_PAGE"] = server.url("/chat").absoluteString
        app.launchEnvironment["TUNER_UITEST_CONTROLS"] = server.url("/controls").absoluteString
        app.launchArguments += UITestChat.seededDefaults()
        app.launchArguments += ["-immersiveChatLayout.v1", "{}", "-immersiveBrowserLayout.v1", "{}"]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    func testSharePlayFromTheWindowJoinsAndOpensImmersive() throws {
        app.launchEnvironment["TUNER_UITEST_SHAREPLAY"] = "eligible"
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        let sharePlay = app.buttons["SharePlay"]
        XCTAssertTrue(sharePlay.waitForExistence(timeout: 10), "The window does not offer SharePlay")
        sharePlay.tap()

        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "Joining did not open Immersive")
        wait("the session to be joined") { $0.sharePlay?.hasSuffix("joined") == true }
        assertJoined()

        // Not offered again while one is joined.
        try openAgentBarMenu()
        wait("the menu") { $0.buttons.contains("Exit Immersive") }
        XCTAssertFalse(try XCTUnwrap(controls.report).buttons.contains("SharePlay"), "Offered SharePlay while joined")

        // The call ends: Tuner stays in Immersive and offers SharePlay again.
        try press("End SharePlay Session")
        wait("the session to end") { $0.sharePlay == "none" }
        wait("SharePlay in the menu again") { $0.buttons.contains("SharePlay") }
        XCTAssertFalse(immersive.exists, "Ending the session left Immersive")

        wait("Exit Immersive in the menu") { $0.buttons.contains("Exit Immersive") }
        // Nothing is left in Immersive to say it was done; the window coming back does.
        _ = controls.next(press: "Exit Immersive")
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "Exit Immersive did not bring the window back")
        XCTAssertTrue(sharePlay.waitForExistence(timeout: 10), "The window does not offer SharePlay again")
    }

    func testSharePlayFromTheAgentBarMenuStaysJoinedAfterTheDigitalCrown() throws {
        app.launchEnvironment["TUNER_UITEST_SHAREPLAY"] = "eligible"
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        wait("the space to report") { $0.sharePlay == "none" }

        try openAgentBarMenu()
        try press("SharePlay")
        wait("the session to be joined") { $0.sharePlay?.hasSuffix("joined") == true }
        assertJoined()
        sleep(3)
        XCTAssertFalse(immersive.exists, "The window came back while joining in Immersive")

        // The Digital Crown ends the space. The session stays joined, and Tuner does not go back in
        // by itself.
        controls.startOver()
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 10)
        app.activate()
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "The Digital Crown did not leave Immersive")
        sleep(5)
        XCTAssertTrue(immersive.exists, "Tuner went back into Immersive by itself")
        XCTAssertFalse(app.buttons["SharePlay"].exists, "The window offered SharePlay while joined")

        // The Immersive button goes back into the shared space.
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        wait("the same session, still joined") { $0.sharePlay?.hasSuffix("joined") == true }
        try press("End SharePlay Session")
        wait("the session to end") { $0.sharePlay == "none" }
        XCTAssertFalse(immersive.exists, "Ending the session left Immersive")
    }

    /// Join accepted in FaceTime with Tuner not running: the session is there as Tuner launches,
    /// before its window is, and still opens Immersive, once.
    func testASessionWaitingAtLaunchOpensImmersiveOnce() throws {
        app.launchEnvironment["TUNER_UITEST_SHAREPLAY"] = "incoming"
        app.launch()
        wait("the session waiting at launch to open Immersive", timeout: 40) { $0.sharePlay?.hasSuffix("joined") == true }
        assertJoined()
        let immersive = app.buttons["Immersive"]
        XCTAssertFalse(immersive.exists, "The window stayed open in Immersive")

        // The Digital Crown ends the space. The window that comes back does not take the session
        // into Immersive again.
        controls.startOver()
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 10)
        app.activate()
        XCTAssertTrue(immersive.waitForExistence(timeout: 30), "The Digital Crown did not leave Immersive")
        sleep(5)
        XCTAssertTrue(immersive.exists, "Tuner went back into Immersive by itself")

        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        wait("the same session, still joined") { $0.sharePlay?.hasSuffix("joined") == true }
        try press("End SharePlay Session")
        wait("the session to end") { $0.sharePlay == "none" }
    }

    /// With no FaceTime call, as in the simulator itself, nothing offers SharePlay.
    func testNoSharePlayWithoutAFaceTimeCall() throws {
        app.launch()
        let immersive = app.buttons["Immersive"]
        XCTAssertTrue(immersive.waitForExistence(timeout: 30))
        sleep(3)
        XCTAssertFalse(app.buttons["SharePlay"].exists, "The window offers SharePlay with no call")
        immersive.tap()
        XCTAssertTrue(immersive.waitForNonExistence(timeout: 20), "The window did not give way to Immersive")
        try openAgentBarMenu()
        wait("the menu") { $0.buttons.contains("Exit Immersive") && $0.buttons.contains("Tile Row") }
        let report = try XCTUnwrap(controls.report)
        XCTAssertFalse(report.buttons.contains("SharePlay"), "The menu offers SharePlay with no call")
        XCTAssertEqual(report.sharePlay, "none")
    }

    private func assertJoined() {
        let state = controls.report?.sharePlay ?? ""
        print("SHAREPLAY state: \(state)")
        XCTAssertTrue(state.hasPrefix(Self.joined), state)
        XCTAssertTrue(state.lowercased().contains("side"), "Not side by side: \(state)")
    }
}
