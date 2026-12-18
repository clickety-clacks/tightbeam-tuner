import Foundation
import Observation

/// The web pages opened in Tuner's browser windows, the latest first, kept across launches. Typing
/// in either agent search field offers the past pages whose title or address matches.
@MainActor @Observable
final class BrowserHistory {
    struct Entry: Codable, Hashable, Identifiable, Sendable {
        var url: URL
        var title: String?
        var lastVisited: Date

        var id: URL { url }
    }

    /// One entry per address, the latest visit first.
    private(set) var entries: [Entry]
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL = BrowserHistory.defaultFileURL) {
        self.fileURL = fileURL
        entries = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    nonisolated static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "BrowserHistory.json")
    }

    /// A page finished loading at `url`: it becomes the latest entry, with its title if it has one.
    func record(_ url: URL, title: String?) {
        guard url.scheme == "http" || url.scheme == "https" else { return }
        let previous = entries.first { $0.url == url }
        entries.removeAll { $0.url == url }
        entries.insert(Entry(url: url, title: title ?? previous?.title, lastVisited: .now), at: 0)
        save()
    }

    /// The page at `url` changed its title after it loaded.
    func updateTitle(_ title: String, for url: URL) {
        guard let index = entries.firstIndex(where: { $0.url == url }), entries[index].title != title else { return }
        entries[index].title = title
        save()
    }

    /// Past pages with every word of `query` in their title or address, the latest first. The
    /// `https://` that every address starts with doesn't count, typed or not.
    func matching(_ query: String) -> [Entry] {
        let words = query.split(whereSeparator: \.isWhitespace)
            .map { Self.withoutScheme(String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        return entries.filter { entry in
            let address = Self.withoutScheme(entry.url.absoluteString)
            return words.allSatisfy { word in
                address.localizedCaseInsensitiveContains(word)
                    || entry.title?.localizedCaseInsensitiveContains(word) == true
            }
        }
    }

    private static func withoutScheme(_ address: String) -> String {
        address.replacing(/^https?:\/\//.ignoresCase(), with: "")
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            print("BrowserHistory: could not save: \(error)")
        }
    }
}
