#if DEBUG
import WebKit

/// Closes the floating pages for a UI test, since it cannot reach the Immersive Space's panels,
/// and tells the test whether their web views went away.
///
/// With `TUNER_UITEST_CLOSE_PAGES` set to an address, it waits until every page's tab is drawn and
/// one of them has its site's icon, which a slow machine may fetch only later. It then
/// brings the first page in front until its tab has gone, and closes them all with the others'
/// tabs still drawn. It then asks for the address with how many pages it closed in the query's
/// `closed`, how many of their web views are left after up to ten seconds in `left`, and how many
/// stayed on a panel that had left the space, where a page that zooms stops the app, in `adrift`.
struct UITestClosedPages {
    private struct Kept {
        weak var webView: WKWebView?
        /// Whether it was ever seen still on the panel after that had left the space.
        var wasAdrift = false
    }
    private enum Step {
        case waitingForTabs
        case bringingFirstInFront
        case closed(waited: Float)
        case reported
    }

    private static let address = ProcessInfo.processInfo.environment["TUNER_UITEST_CLOSE_PAGES"].flatMap { URL(string: $0) }

    private var step = Step.waitingForTabs
    private var kept: [Kept] = []

    /// `drawnTabs` are the windows whose indicators are drawn, by key.
    @MainActor
    mutating func update(_ model: VisionAppModel, drawnTabs: Set<String>, deltaTime: Float) {
        guard let address = Self.address else { return }
        let pages = model.openBrowsers
        switch step {
        case .waitingForTabs:
            guard pages.count > 1, pages.allSatisfy({ drawnTabs.contains($0.windowKey) }),
                  pages.contains(where: { model.browserPage(for: $0).siteIcon != nil }) else { return }
            model.pendingFocusAgentID = pages[0].windowKey
            step = .bringingFirstInFront
        case .bringingFirstInFront:
            guard !drawnTabs.contains(pages[0].windowKey),
                  pages.dropFirst().allSatisfy({ drawnTabs.contains($0.windowKey) }) else { return }
            kept = pages.map { Kept(webView: model.browserPage(for: $0).webView) }
            for page in pages { model.closeBrowser(page.windowKey) }
            step = .closed(waited: 0)
        case .closed(let waited):
            for index in kept.indices {
                guard let webView = kept[index].webView, webView.window != nil else { continue }
                let place = webView.convert(CGPoint.zero, to: nil)
                if !place.x.isFinite || !place.y.isFinite { kept[index].wasAdrift = true }
            }
            let left = kept.count { $0.webView != nil }
            guard left == 0 || waited > 10 else {
                step = .closed(waited: waited + deltaTime)
                return
            }
            let counts = ["closed": kept.count, "left": left, "adrift": kept.count(where: \.wasAdrift)]
            let query = counts.map { URLQueryItem(name: $0.key, value: "\($0.value)") }
            URLSession.shared.dataTask(with: address.appending(queryItems: query)).resume()
            step = .reported
        case .reported:
            break
        }
    }
}
#endif
