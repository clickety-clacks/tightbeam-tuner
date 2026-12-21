import SwiftUI
import XCTest
import simd
@testable import TightbeamTunerVision

/// What a browser window's off-screen indicator shows: its site's name and icon, and how far the
/// page has loaded. Pages come from a small HTTP server in this process.
@MainActor
final class BrowserTabIndicatorTests: XCTestCase {
    private var server: PageServer!
    private let askedForStuckIcon = XCTestExpectation(description: "The stuck icon was asked for")

    override func setUp() async throws {
        continueAfterFailure = false
        let asked = askedForStuckIcon
        let small = Self.icon(16), large = Self.icon(64), usual = Self.icon(32)
        server = try await PageServer.start(pages: [
            "/icons": """
                <!doctype html><html><head><title>Icons</title>
                <link rel="icon" sizes="16x16" href="/small.png">
                <link rel="icon" sizes="64x64" href="/large.png">
                </head><body>Icons</body></html>
                """,
            "/broken": """
                <!doctype html><html><head><title>Broken</title>
                <link rel="icon" href="/missing.png"></head><body>Broken</body></html>
                """,
            "/stuck": """
                <!doctype html><html><head><title>Stuck</title>
                <link rel="icon" href="/never.png"></head><body>Stuck</body></html>
                """,
            "/slow": "<!doctype html><html><head><title>Slow</title></head><body><img src='/late.png'></body></html>",
        ], routes: [
            "/small.png": { _ in PageServer.Response(png: small) },
            "/large.png": { _ in PageServer.Response(png: large) },
            "/favicon.ico": { _ in PageServer.Response(png: usual) },
            "/never.png": { _ in
                asked.fulfill()
                return PageServer.Response(body: "", delay: 600)
            },
            "/late.png": { _ in
                var response = PageServer.Response(png: small)
                response.delay = 2
                return response
            },
        ])
    }

    override func tearDown() async throws { server?.stop() }

    private nonisolated static func icon(_ size: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < end else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testShowsTheLargestIconThePageNames() async throws {
        let page = BrowserPage(url: server.url("/icons"), history: nil)
        try await waitFor("the icon") { page.siteIcon != nil }
        XCTAssertEqual(page.siteIcon?.size.width, 64)
        XCTAssertEqual(page.siteName, "127.0.0.1")
    }

    func testUsesTheSitesUsualIconWhenThePagesOwnIsMissing() async throws {
        let page = BrowserPage(url: server.url("/broken"), history: nil)
        try await waitFor("the icon") { page.siteIcon != nil }
        XCTAssertEqual(page.siteIcon?.size.width, 32)
    }

    func testMovingToAnotherSiteDropsTheIconAndChangesTheName() async throws {
        let page = BrowserPage(url: server.url("/icons"), history: nil)
        try await waitFor("the icon") { page.siteIcon != nil }
        page.load(try XCTUnwrap(URL(string: "http://localhost:\(server.port)/icons")))
        XCTAssertNil(page.siteIcon)
        XCTAssertEqual(page.siteName, "localhost")
        try await waitFor("the new site's icon") { page.siteIcon != nil }
    }

    /// A page closed while its icon is still being fetched goes away at once.
    func testAClosedPageDoesNotWaitForItsIcon() async throws {
        var page: BrowserPage? = BrowserPage(url: server.url("/stuck"), history: nil)
        weak var webView = page?.webView
        XCTAssertNotNil(webView)
        await fulfillment(of: [askedForStuckIcon], timeout: 20)
        page = nil
        try await waitFor("the closed page to go away", timeout: 5) { webView == nil }
    }

    func testReportsHowFarThePageHasLoaded() async throws {
        let suite = "BrowserActivity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: RepliedFeed(defaults: defaults))
        model.isImmersiveActive = true
        let request = model.openBrowser(server.url("/slow"))
        let page = model.browserPage(for: request)
        func activity() -> [String: Any]? { model.sceneWindowActivity(for: request.windowKey, waitingForReply: false) }

        try await waitFor("part of the page") { page.isLoading && page.title == "Slow" }
        XCTAssertEqual(activity()?["mode"] as? String, "loading")
        let progress = try XCTUnwrap(activity()?["progress"] as? Double)
        XCTAssertGreaterThan(progress, 0)
        XCTAssertLessThan(progress, 1)
        try await waitFor("the whole page") { page.navigationPhase == .loaded && !page.isLoading }
        XCTAssertEqual(page.loadProgress, 1)
        XCTAssertEqual(activity()?["mode"] as? String, "loaded")
        XCTAssertNil(activity()?["progress"])

        let stopped = try await PageServer.start(pages: [:], routes: [:])
        let unavailable = stopped.url("/offline")
        stopped.stop()
        page.load(unavailable)
        try await waitFor("the real WebKit navigation failure") { activity()?["mode"] as? String == "failed" }
        XCTAssertNil(activity()?["progress"])
        page.load(server.url("/icons"))
        try await waitFor("recovery after navigation failure") { activity()?["mode"] as? String == "loaded" }
        model.closeBrowser(request.windowKey)
        XCTAssertNil(activity())
    }

    func testSiteNameIsTheDomainWithoutWWW() {
        XCTAssertEqual(BrowserSite.name(of: URL(string: "https://www.example.com/a?b")), "example.com")
        XCTAssertEqual(BrowserSite.name(of: URL(string: "https://docs.example.com")), "docs.example.com")
        XCTAssertNil(BrowserSite.name(of: nil))
    }

    /// A gather badge and an indicator name a browser window by its site.
    func testAnOpenBrowserWindowGoesByItsSitesName() throws {
        let suite = "BrowserTab-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let model = VisionAppModel(store: TunerStore(defaults: defaults), repliedFeed: RepliedFeed(defaults: defaults))
        model.isImmersiveActive = true
        let window = model.openBrowser(server.url("/icons"))
        XCTAssertEqual(model.windowName(forKey: window.windowKey), "127.0.0.1")
        XCTAssertNotNil(model.browserPage(forWindowKey: window.windowKey))
    }

    /// The tab closes into exactly the window's outline, so a window carried out of it ends whole.
    func testTabOutlineStaysInsideItsBoundsAndEndsAsTheWindow() {
        let bounds = CGRect(x: 0, y: 0, width: 1040, height: 780)
        for angle in stride(from: Float(0), to: 2 * .pi, by: .pi / 12) {
            for step in 0...20 {
                let shape = BrowserTabShape(
                    direction: SIMD2(cos(angle), sin(angle)), progress: CGFloat(step) / 20, scale: 5, cornerRadius: 28
                )
                let drawn = shape.path(in: bounds).boundingRect, body = bounds.insetBy(dx: shape.pointLength, dy: shape.pointLength)
                XCTAssertTrue(bounds.insetBy(dx: -0.5, dy: -0.5).contains(drawn), "\(angle), step \(step): \(drawn)")
                XCTAssertTrue(drawn.insetBy(dx: -0.01, dy: -0.01).contains(body), "\(angle), step \(step): \(drawn)")
            }
        }
        let end = BrowserTabShape(direction: SIMD2(1, 0), progress: 1, scale: 5, cornerRadius: 28).path(in: bounds)
        let window = Path(roundedRect: bounds, cornerRadius: 28)
        for corner in [CGPoint(x: 4, y: 4), CGPoint(x: 1036, y: 776), CGPoint(x: 12, y: 768), CGPoint(x: 1028, y: 12)] {
            XCTAssertEqual(end.contains(corner), window.contains(corner), "\(corner)")
        }
    }

    /// The tab with an icon and while loading, pointing all round, beside chat windows' flags doing the
    /// same, and a window growing out of a tab. The picture is attached to the test result.
    func testRenderTheTabAndAWindowGrowingOutOfIt() async throws {
        let withIcon = BrowserPage(url: server.url("/icons"), history: nil)
        try await waitFor("the icon") { withIcon.siteIcon != nil && !withIcon.isLoading }
        let loading = BrowserPage(url: server.url("/slow"), history: nil)
        try await waitFor("part of the page") { loading.isLoading && loading.title == "Slow" }
        let window = CGSize(width: 520, height: 390)
        let tab = CGSize(width: 204, height: 84)
        let sheet = VStack(spacing: 24) {
            ForEach([Float(0), 15, 45], id: \.self) { offset in
                HStack(spacing: 24) {
                    ForEach(0..<6, id: \.self) { step in
                        let angle = (offset + Float(step) * 60) * .pi / 180, direction = SIMD2(cos(angle), sin(angle))
                        BrowserTabIndicator(
                            page: step == 2 ? loading : withIcon, indicator: PeripheralIndicatorModel(side: .left, direction: direction),
                            onTap: {}, onPinch: { _ in }
                        )
                        Text("Release agent")
                            .font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                            .padding(.vertical, 9).padding(.horizontal, 14).padding(IndicatorPoint.length)
                            .background {
                                PointerFlagShape(direction: direction).fill(Color.black.opacity(0.62))
                                PointerFlagShape(direction: direction).stroke(.white, lineWidth: 1.25)
                            }
                            .flameHaloPointerFlag(state: step.isMultiple(of: 2) ? .working : .answered, direction: direction)
                    }
                }
            }
            HStack(spacing: 24) {
                ForEach([Float(0), 0.25, 0.5, 0.75, 1], id: \.self) { progress in
                    IndicatorMorphFrame(
                        progress: progress, flagSize: tab, windowSize: window, isMorphing: progress < 1,
                        outline: { BrowserTabShape(direction: SIMD2(0, 1), progress: CGFloat(progress), scale: $0, cornerRadius: 28) },
                        look: { shape, scale in
                            BrowserTabBackground(page: withIcon, shape: shape)
                            BrowserTabLabel(page: withIcon, scale: scale)
                        }
                    ) {
                        Text("The page").font(.largeTitle).foregroundStyle(.black)
                            .frame(width: window.width, height: window.height)
                            .background(.white, in: .rect(cornerRadius: 28, style: .continuous))
                    }
                }
            }
        }
        .padding(40)
        .background(Color(red: 0.35, green: 0.33, blue: 0.3))
        let renderer = ImageRenderer(content: sheet)
        let image = try XCTUnwrap(renderer.uiImage)
        let attachment = XCTAttachment(image: image)
        attachment.name = "browser-tab-and-morph"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
