import Foundation

/// Decides whether text typed in an agent search field is a web address.
enum BrowserAddress {
    /// The page to open for `input`, or nil when it is not clearly a URL or a domain, in which
    /// case it is an agent search. A web URL with a host (`https://…`, `http://…`) is used as
    /// typed. A bare domain with an optional port and path (`example.com/path`) opens over
    /// HTTPS; the system link detector decides what counts as a domain, so agent names with a
    /// dot in them stay searches.
    static func url(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }

        if let scheme = text.range(of: "://").map({ text[..<$0.lowerBound].lowercased() }) {
            guard scheme == "http" || scheme == "https",
                  let url = URL(string: text), url.host?.isEmpty == false else { return nil }
            return url
        }

        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
              let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.range == NSRange(text.startIndex..., in: text),
              let detected = match.url,
              detected.scheme == "http" || detected.scheme == "https" else { return nil }
        return URL(string: "https://" + text)
    }
}

/// One browser window. Each request has its own identity, so opening the same address twice
/// opens two windows.
struct BrowserWindowRequest: Codable, Hashable, Sendable {
    var id = UUID()
    var url: URL

    /// What the Immersive Space places this window by, beside the chats' agent IDs.
    var windowKey: String { Self.windowKeyPrefix + id.uuidString }

    static func isWindowKey(_ key: String) -> Bool { key.hasPrefix(windowKeyPrefix) }

    private static let windowKeyPrefix = "browser:"
}
