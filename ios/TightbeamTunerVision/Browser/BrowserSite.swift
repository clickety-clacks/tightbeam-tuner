import SwiftUI
import UIKit
import WebKit

/// The site a browser window is on, as its off-screen indicator and gather badge show it.
enum BrowserSite {
    /// The site's name: its domain, without a leading "www.".
    static func name(of url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Where the icon of the site `webView` is showing may be: the ones its page names, the
    /// largest first, and then the site's usual address.
    @MainActor
    static func iconAddresses(for webView: WKWebView) async -> [URL] {
        guard let page = webView.url else { return [] }
        let script = """
            return [...document.querySelectorAll('link[rel~="icon" i], link[rel^="apple-touch-icon" i]')]
              .map(link => ({
                address: link.href,
                // Touch icons that give no size are 180 pixels across.
                size: parseInt(link.sizes.value) || (link.relList.contains('icon') ? 0 : 180)
              }))
              .sort((a, b) => b.size - a.size)
              .map(icon => icon.address);
            """
        let named = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? [String]
        let usual = URL(string: "/favicon.ico", relativeTo: page)
        return (named ?? []).compactMap { URL(string: $0) } + [usual].compactMap { $0 }
    }

    /// The first icon at `addresses` that can be drawn, or nil when there is none.
    static func icon(at addresses: [URL]) async -> UIImage? {
        for address in addresses {
            if Task.isCancelled { return nil }
            if let (data, _) = try? await URLSession.shared.data(from: address), let image = UIImage(data: data) {
                return image
            }
        }
        return nil
    }
}

/// A site's icon, or the first letter of its domain when it has none.
struct BrowserSiteIcon: View {
    let icon: UIImage?
    let siteName: String
    let size: CGFloat

    init(icon: UIImage?, siteName: String, size: CGFloat) {
        self.icon = icon
        self.siteName = siteName
        self.size = size
    }

    init(page: BrowserPage, size: CGFloat) {
        self.init(icon: page.siteIcon, siteName: page.siteName, size: size)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        Group {
            if let icon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFit()
                    .clipShape(shape)
            } else {
                Text(siteName.prefix(1).uppercased())
                    .font(.system(size: size * 0.64, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(BrowserTabLook.edge.opacity(0.45), in: shape)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
