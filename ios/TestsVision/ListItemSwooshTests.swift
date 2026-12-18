import AVFoundation
import RealityKit
import XCTest
import simd
@testable import TightbeamTunerVision

/// A list item flying in or out swooshes from a source that travels the item's own path.
@MainActor
final class ListItemSwooshTests: XCTestCase {
    private func event(
        _ list: ListItemMotionEvent.List,
        _ direction: ListItemMotionEvent.Direction,
        on entity: Entity?,
        from: SIMD3<Float> = [0, -0.04, 0],
        to: SIMD3<Float> = [0, 0.06, 0]
    ) -> ListItemMotionEvent {
        ListItemMotionEvent(
            list: list, direction: direction, entity: entity, from: from, to: to, duration: ListItemMotion.duration
        )
    }

    /// In the Immersive Space the swoosh plays from a new source on the list's own entity, placed
    /// where the item starts: in for an item appearing, out for one disappearing, one per item.
    func testEachItemSwooshesFromItsOwnSourceOnTheListWhereItStarts() throws {
        var played: [(sound: TunerSound, entity: Entity?, gain: Double)] = []
        let engine = SoundEngine(output: { played.append(($0, $1, $2)) })
        let searchField = Entity()
        searchField.name = "spotlight-panel"
        let armList = Entity()
        armList.name = "palm-list"

        // Three matches rise out of the search field, one after another.
        let rows: [SIMD3<Float>] = [[0, 0.05, 0], [0, 0.09, 0], [0, 0.13, 0]]
        for row in rows {
            ListItemSwoosh.play(event(.immersiveSearch, .appear, on: searchField, to: row), engine: engine)
        }
        XCTAssertEqual(played.map(\.sound), [.listIn, .listIn, .listIn])
        let sources = try played.map { try XCTUnwrap($0.entity) }
        XCTAssertEqual(Set(sources.map(ObjectIdentifier.init)).count, 3)
        for source in sources {
            XCTAssertTrue(source.parent === searchField)
            XCTAssertFalse(source === searchField)
            XCTAssertEqual(source.position, [0, -0.04, 0])
        }

        // A row of the arm list flies back into the arm: the out swoosh, from where the row was.
        played = []
        ListItemSwoosh.play(
            event(.armRecents, .disappear, on: armList, from: [0.12, 0.03, 0], to: [0, 0, 0]), engine: engine
        )
        XCTAssertEqual(played.map(\.sound), [.listOut])
        let leaving = try XCTUnwrap(played.first?.entity)
        XCTAssertTrue(leaving.parent === armList)
        XCTAssertEqual(leaving.position, [0.12, 0.03, 0])
    }

    /// The swoosh itself is a spatial source on that traveling entity, which is taken away again
    /// once the sound has finished.
    func testTheSwooshIsASpatialSourceThatLeavesWhenItHasPlayed() async throws {
        let searchField = Entity()
        ListItemSwoosh.play(event(.immersiveSearch, .appear, on: searchField))
        let source = try XCTUnwrap(searchField.children.first { $0.name == "list-item-swoosh" })

        // The take is synthesized and starts within a moment.
        let deadline = Date().addingTimeInterval(5)
        while !source.components.has(SpatialAudioComponent.self), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(source.components.has(SpatialAudioComponent.self))

        let finished = Date().addingTimeInterval(10)
        while source.parent != nil, Date() < finished {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(source.parent)
    }

    /// A sound from the window mixes with the user's music instead of stopping it.
    func testAWindowSoundMixesWithOtherAudio() async throws {
        let player = await SoundEngine().playFromWindow(.listIn).value
        XCTAssertNotNil(player)
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .ambient)
    }

    /// The Shared Space has no entity to carry the sound, so the swoosh plays from the window.
    func testASharedSpaceItemSwooshesFromTheWindow() {
        var played: [(sound: TunerSound, entity: Entity?)] = []
        let engine = SoundEngine(output: { sound, entity, _ in played.append((sound, entity)) })
        ListItemSwoosh.play(event(.sharedSpaceSearch, .appear, on: nil), engine: engine)
        ListItemSwoosh.play(event(.sharedSpaceSearch, .disappear, on: nil), engine: engine)
        XCTAssertEqual(played.map(\.sound), [.listIn, .listOut])
        XCTAssertTrue(played.allSatisfy { $0.entity == nil })
    }
}
