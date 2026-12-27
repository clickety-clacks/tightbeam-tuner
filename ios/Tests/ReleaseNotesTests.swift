import XCTest
@testable import TightbeamTuner

final class ReleaseNotesTests: XCTestCase {
    func testEachPlatformSeesOnlyItsOwnAndCommonItems() throws {
        let note = try JSONDecoder().decode(ReleaseNote.self, from: Data("""
            {"version": "1.0", "build": 987654, "date": "January 1, 2027", "items": [
              {"symbol": "star", "title": "Common", "detail": "All."},
              {"symbol": "star", "title": "Phone", "detail": "One.", "platforms": ["iphone"]},
              {"symbol": "star", "title": "Tablet", "detail": "One.", "platforms": ["ipad"]},
              {"symbol": "star", "title": "Both", "detail": "Two.", "platforms": ["iphone", "ipad"]},
              {"symbol": "star", "title": "Headset", "detail": "One.", "platforms": ["vision"]}
            ]}
            """.utf8))
        func titles(_ platform: ReleaseNote.Platform) -> [String]? {
            ReleaseNotes.notes(including: [note], for: platform).first?.items.map(\.title)
        }

        XCTAssertEqual(titles(.iphone), ["Common", "Phone", "Both"])
        XCTAssertEqual(titles(.ipad), ["Common", "Tablet", "Both"])
        XCTAssertEqual(titles(.vision), ["Common", "Headset"])
        // Vision Pro's list starts at its first build.
        let builds = [94, 95].map { ReleaseNote(version: "1.0", build: $0, date: "", items: note.items) }
        XCTAssertEqual(ReleaseNotes.notes(including: builds, for: .vision).map(\.build), [95])
        // The history changed iPhone and iPad, except for builds that only restated compatibility.
        let history = ReleaseNotes.notes(including: [], for: .ipad).map(\.build)
        XCTAssertEqual(Set(ReleaseNotes.history.map(\.build)).subtracting(history), [73, 75, 76])
    }

    func testOnlyTheNewestCompatibilityThatNeedsActionShows() throws {
        let notes = try JSONDecoder().decode([ReleaseNote].self, from: Data("""
            [{"version": "1.0", "build": 987651, "date": "", "items": [
               {"symbol": "star", "title": "Compatibility", "detail": "Update Chat.", "needsAction": true},
               {"symbol": "star", "title": "Breaking changes", "detail": "None."}]},
             {"version": "1.0", "build": 987652, "date": "", "items": [
               {"symbol": "star", "title": "Compatibility", "detail": "Update Chat again.", "needsAction": true},
               {"symbol": "star", "title": "Breaking changes", "detail": "A real one."}]},
             {"version": "1.0", "build": 987653, "date": "", "items": [
               {"symbol": "star", "title": "What to Test", "detail": "Nothing should change."},
               {"symbol": "star", "title": "Compatibility", "detail": "Works with Chat."},
               {"symbol": "star", "title": "Breaking changes", "detail": "None."}]}]
            """.utf8))
        for platform in [ReleaseNote.Platform.iphone, .ipad, .vision] {
            let shown = ReleaseNotes.notes(including: notes, for: platform).filter { $0.build > 900000 }
            XCTAssertEqual(shown.map(\.build), [987652])
            XCTAssertEqual(shown.first?.items.map(\.detail), ["Update Chat again.", "A real one."])
        }
    }

    @MainActor func testCanonicalNoteAppearsOnFirstLaunchAfterAnUpgrade() throws {
        let latest = try XCTUnwrap(ReleaseNotes.all.first)

        let unseen = ReleaseNotes.unseenNotes(
            in: ReleaseNotes.all,
            currentBuild: latest.build,
            lastSeenBuild: nil,
            firstInstall: false
        )

        XCTAssertEqual(unseen.map(\.build), [latest.build])
        XCTAssertEqual(unseen.first?.items.map(\.title), latest.items.map(\.title))
        XCTAssertEqual(unseen.first?.items.map(\.detail), latest.items.map(\.detail))
    }

    func testFreshInstallStillStartsWithoutReleaseNotes() {
        let latest = ReleaseNote(version: "1.0", build: 900001, date: "", items: [
            .init(symbol: "text.bubble", title: "Current build", detail: "Current details.")
        ])

        let unseen = ReleaseNotes.unseenNotes(
            in: [latest],
            currentBuild: 900001,
            lastSeenBuild: nil,
            firstInstall: true
        )

        XCTAssertTrue(unseen.isEmpty)
    }
}
