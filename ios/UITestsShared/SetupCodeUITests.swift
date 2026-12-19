import XCTest

/// Connecting with a setup code, on every platform.
@MainActor
final class SetupCodeUITests: XCTestCase {
    private var server: PageServer!
    private var app: XCUIApplication!
    private let visits = Visits()

    override func setUp() async throws {
        continueAfterFailure = false
        let visits = visits
        server = try await PageServer.start(pages: [:], routes: [
            "/": { request in
                visits.add(request.cookie)
                return PageServer.Response(body: UITestChat.page)
            },
        ].merging(UITestChat.chatServerRoutes(key: "right-key")) { $1 })
        app = XCUIApplication()
        app.launchArguments += UITestChat.seededDefaults() + ["-connection.v1", "", "-rosterSnapshot.v1", ""]
    }

    override func tearDown() async throws {
        app?.terminate()
        server?.stop()
    }

    /// The first screen says what Tuner needs. A bad code changes nothing and says why; the right one
    /// lists the agents, and opens the chat page signed in.
    func testOneCodeConnects() throws {
        app.launch()
        let field = app.textFields["Setup code"]
        XCTAssertTrue(field.waitForExistence(timeout: 30), "The first screen has no field for the code")
        XCTAssertTrue(app.staticTexts["Tuner needs your own Tightbeam"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["How to install Tightbeam"].exists)
        keepPicture("first-screen")

        enter("not a code", in: field)
        XCTAssertTrue(text(containing: "isn't a Tuner setup code").waitForExistence(timeout: 10))
        enter(UITestChat.setupCode(server: server.url(""), key: "wrong-key"), in: field)
        XCTAssertTrue(text(containing: "didn't accept this device's access key").waitForExistence(timeout: 20))
        keepPicture("refused")

        enter(UITestChat.setupCode(server: server.url(""), key: "right-key"), in: field)
        XCTAssertTrue(field.waitForNonExistence(timeout: 30), "Settings did not close once connected")
        let agent = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", UITestChat.agentName)).firstMatch
        XCTAssertTrue(agent.waitForExistence(timeout: 30), "The agents are not listed")
        keepPicture("connected")
        agent.tap()
        XCTAssertTrue(app.staticTexts[UITestChat.replyText].waitForExistence(timeout: 30), "The chat did not open")
        XCTAssertEqual(visits.cookies.first, "tightbeam_chat_key=right-key")
    }

    private func enter(_ code: String, in field: XCUIElement) {
        field.tap()
        if let value = field.value as? String, value != "Setup code", !value.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(code + "\n")
    }

    private func text(containing part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}

/// The cookies sent with each visit to the chat page.
private final class Visits: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ cookie: String) { lock.withLock { all.append(cookie) } }
    var cookies: [String] { lock.withLock { all } }
}
