import Foundation

/// What is open in Tuner, kept across launches so it opens as it was when it quit. Where each
/// window floats in the Immersive Space, and its size, are kept by `ImmersiveChatLayoutStore`.
struct SavedEnvironment: Codable, Equatable {
    struct Page: Codable, Equatable {
        /// The window, with the address it was opened with.
        var request: BrowserWindowRequest
        /// The address it is on now.
        var url: URL
        /// How many times its usual size it is shown. Builds before 123 did not save it.
        var zoom: Double?
        /// What the list shows for it until it loads again. The icon is a small PNG.
        var title: String?
        var icon: Data?
    }

    /// The chats floating in the Immersive Space, by agent ID.
    var chats: [String] = []
    /// Those chats' names, for one whose agent has left the roster by the next launch.
    var chatNames: [String: String] = [:]
    /// The web pages floating in the Immersive Space.
    var pages: [Page] = []
    /// The open windows' keys, the latest used first.
    var useOrder: [String] = []
    /// The pages open in the window outside. Earlier builds kept only `shownPage`.
    var windowPages: [Page]?
    /// The page on the right of the window outside.
    var shownPage: Page?
    /// The chat on the right of the window outside.
    var selectedAgentID: String?
    /// Tuner was in the Immersive Space.
    var isImmersive = false

    private static let key = "openEnvironment.v1"

    static func load(from defaults: UserDefaults) -> SavedEnvironment? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
