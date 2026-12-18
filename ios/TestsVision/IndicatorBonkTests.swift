import AVFoundation
import RealityKit
import XCTest
@testable import TightbeamTunerVision

@MainActor
final class IndicatorBonkTests: XCTestCase {
    /// The bonk plays from the tapped indicator's entity itself, as a spatial point source.
    func testBonkPlaysAsASpatialSourceOnTheIndicatorEntity() async throws {
        let indicator = Entity()
        indicator.name = "indicator-agent:left"
        indicator.position = [-0.6, 1.5, -1]

        let played = await IndicatorBonk().playFromEntity(indicator)
        let playback = try XCTUnwrap(played)
        XCTAssertTrue(playback.entity === indicator)
        XCTAssertTrue(indicator.components.has(SpatialAudioComponent.self))
        playback.stop()
    }

    /// Each tap sounds once, from the entity it was played on.
    func testEachTapSoundsOnceFromItsIndicator() {
        var played: [Entity] = []
        let bonk = IndicatorBonk(player: { played.append($0) })
        let left = Entity()
        let right = Entity()
        bonk.play(on: left)
        bonk.play(on: right)
        bonk.play(on: left)
        XCTAssertEqual(played.count, 3)
        XCTAssertTrue(played[0] === left && played[1] === right && played[2] === left)
    }

    /// The shipped sound is a short mono clip, as spatial audio needs.
    func testBonkSoundIsAShortMonoClipInTheApp() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "IndicatorBonk", withExtension: "wav"))
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        XCTAssertEqual(seconds, 0.25, accuracy: 0.01)
    }
}
