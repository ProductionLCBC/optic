import XCTest
import OCore
@testable import OEngine

/// Spec 4 §13 as corrected 2026-12-19 — per tick, "`videoNew` per channel (a
/// newly decoded frame picked that tick, so a clip's cadence and the tick a
/// write's first frame showed read from the record)". Spec 4 §16, "Area 21's
/// fixes" — "A 29.97 clip on a 60 Hz tick marks `videoNew` on every second
/// tick, with the third tick every 500 frames."
final class VideoNewTests: XCTestCase {
    func test_aTickLineCarriesTheChannelsWithANewFrameAndReadsBack() {
        var record = TickRecord()
        record.frame = 12
        record.markNew(channel: 1)
        record.markNew(channel: 3)
        record.markRepeat(channel: 2)
        XCTAssertEqual(record.videoNew, [1, 3])
        let line = BlackBox.line(for: record)
        XCTAssertTrue(line.contains("\"videoNew\":[1,3],\"videoRepeat\":[2]"), line)
        var run = SoakRun(tickNanoseconds: 16_666_667, sdiOutputs: [], displayOutputs: [])
        BlackBoxReader.add(line: line, to: &run)
        XCTAssertEqual(run.ticks.last, record)

        // A tick with no new frame leaves the key out, so a line without one, and a line written before
        // 2026-12-19, read as none.
        var quiet = TickRecord()
        quiet.frame = 13
        let quietLine = BlackBox.line(for: quiet)
        XCTAssertFalse(quietLine.contains("videoNew"), quietLine)
        BlackBoxReader.add(line: quietLine, to: &run)
        XCTAssertEqual(run.ticks.last?.videoNew, [])
    }

    func test_a2997ClipOnA60HzTickMarksVideoNewEverySecondTickWithTheThirdEvery500Frames() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        engine.send("channel 1 write media \(EngineFixtures.dawn)")
        engine.tick()
        let source = try XCTUnwrap(engine.fakeSources?.liveSources.first)
        source.framesMs = (0..<1_200).map { Double($0) * 1001 / 30 }   // 40 seconds at 29.97, decoded ahead
        _ = engine.drainMetrics()
        engine.tick(count: 2_100)
        let records = engine.drainMetrics()
        XCTAssertGreaterThanOrEqual(records.count, 2_000)
        let newTicks = records.filter { $0.videoNew.contains(1) }.map(\.frame)
        XCTAssertTrue(records.allSatisfy { $0.videoNew.allSatisfy { $0 == 1 } }, "only channel 1 plays")
        let gaps = zip(newTicks.dropFirst(), newTicks).map { $0 - $1 }
        XCTAssertEqual(Set(gaps), [2, 3], "every second tick, sometimes the third")
        // The frames after which the third tick came: 500 apart, as 1,001 ticks hold 500 frames.
        let thirds = gaps.indices.filter { gaps[$0] == 3 }
        XCTAssertGreaterThanOrEqual(thirds.count, 2, "\(thirds)")
        for (later, earlier) in zip(thirds.dropFirst(), thirds) {
            XCTAssertTrue((499...501).contains(later - earlier), "\(thirds)")
        }
        XCTAssertTrue(records.allSatisfy { $0.videoRepeat.isEmpty }, "the cadence is no repeat")
    }

    func test_aStillMarksNoVideoNew() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        engine.send("channel 1 write media \(EngineFixtures.cross)")
        engine.tick(count: 10)
        let records = engine.drainMetrics()
        XCTAssertFalse(records.isEmpty)
        XCTAssertGreaterThan(records.last?.channelPasses ?? 0, 0, "the still is drawn")
        XCTAssertTrue(records.allSatisfy { $0.videoNew.isEmpty }, "a still decodes no frames")
    }
}
