import Foundation
import WebKit

/// Keeps browser windows' session cookies across launches.
///
/// Many web apps sign in with a session cookie, one with no expiry date that a browser keeps until
/// its session ends. The website data store forgets those whenever Tuner quits, as visionOS may
/// do once its windows are closed, so such a sign-in did not last to the next use. Tuner saves the
/// session cookies whenever cookies change and puts them back at launch, before any browser window
/// loads. A site that signs out deletes its cookie, which is then gone from what is saved too.
/// The Chat server's access key is not among them: it stays in the Keychain.
@MainActor
enum BrowserCookies {
    private static var restored = false
    private static var waiting: [() -> Void] = []
    private static let observer = Observer()

    static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "BrowserSessionCookies.plist")
    }

    /// Runs `body` once the saved session cookies are back in the cookie store: at once if they
    /// already are, otherwise after the first call starts putting them back.
    static func afterRestore(_ body: @escaping () -> Void) {
        if restored { return body() }
        waiting.append(body)
        guard waiting.count == 1 else { return }

        let store = WKWebsiteDataStore.default().httpCookieStore
        Task {
            // A page already open, such as Chat, may hold a newer cookie of the same name.
            let current = await store.allCookies()
            for cookie in savedCookies() where !current.contains(where: {
                $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
            }) {
                await store.setCookie(cookie)
            }
            store.add(observer)
            restored = true
            let ready = waiting
            waiting = []
            ready.forEach { $0() }
        }
    }

    private static func savedCookies() -> [HTTPCookie] {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return [] }
        return list.compactMap { properties in
            HTTPCookie(properties: Dictionary(uniqueKeysWithValues: properties.map {
                (HTTPCookiePropertyKey($0.key), $0.value)
            }))
        }
    }

    fileprivate static func save(_ cookies: [HTTPCookie]) {
        let list: [[String: Any]] = cookies.filter { $0.isSessionOnly && $0.name != ChatAccessKey.cookieName }.map { cookie in
            var properties: [String: Any] = [:]
            for (key, value) in cookie.properties ?? [:] {
                switch value {
                case let url as URL: properties[key.rawValue] = url.absoluteString
                case is String, is NSNumber, is Date: properties[key.rawValue] = value
                default: break
                }
            }
            return properties
        }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            print("BrowserCookies: could not save session cookies: \(error)")
        }
    }

    private final class Observer: NSObject, WKHTTPCookieStoreObserver {
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            cookieStore.getAllCookies { cookies in
                MainActor.assumeIsolated { BrowserCookies.save(cookies) }
            }
        }
    }
}
