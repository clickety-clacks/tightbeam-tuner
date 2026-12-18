#if DEBUG
import Foundation

/// Closes the floating pages for a UI test, since it cannot reach the Immersive Space's panels,
/// and tells the test whether their web views went away.
///
/// With `TUNER_UITEST_CLOSE_PAGES` set to an address, it waits until every page's tab is drawn,
/// brings the first page in front until its tab has gone, and closes them all with the others'
/// tabs still drawn. It then asks for the address with how many pages it closed in the query's
/// `closed` and how many of their web views are left after up to ten seconds in `left`.
struct UITestClosedPages {
    private struct Kept { weak var webView: AnyObject? }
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
            guard pages.count > 1, pages.allSatisfy({ drawnTabs.contains($0.windowKey) }) else { return }
            model.pendingFocusAgentID = pages[0].windowKey
            step = .bringingFirstInFront
        case .bringingFirstInFront:
            guard !drawnTabs.contains(pages[0].windowKey),
                  pages.dropFirst().allSatisfy({ drawnTabs.contains($0.windowKey) }) else { return }
            kept = pages.map { Kept(webView: model.browserPage(for: $0).webView) }
            for page in pages { model.closeBrowser(page.windowKey) }
            step = .closed(waited: 0)
        case .closed(let waited):
            let left = kept.count { $0.webView != nil }
            guard left == 0 || waited > 10 else {
                step = .closed(waited: waited + deltaTime)
                return
            }
            let query = [URLQueryItem(name: "closed", value: "\(kept.count)"), URLQueryItem(name: "left", value: "\(left)")]
            URLSession.shared.dataTask(with: address.appending(queryItems: query)).resume()
            step = .reported
        case .reported:
            break
        }
    }
}
#endif
