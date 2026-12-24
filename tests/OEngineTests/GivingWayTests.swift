import Foundation
import OCore
import XCTest
@testable import OEngine

/// Spec 13 §12, Giving way — "Each of §6's signs pauses the helper, five clear
/// seconds let it go on, and a hung helper is ended."
final class GivingWayTests: XCTestCase {
    private func at(_ seconds: Double) -> MonotonicTime { MonotonicTime(nanoseconds: Int64(seconds * 1e9)) }

    /// "at the first of these ... a tick the render thread missed, or a tick that started with the GPU behind; a late video
    /// frame, counted as a repeat; an audio underrun; the system's memory warning, or serious heat."
    func test_eachSignPausesItAndFiveClearSecondsLetItGoOn() {
        let calm = ShowStrain(missedTicks: 3, lateFrames: 40, underruns: 900)
        let signs: [(String, (inout ShowStrain) -> Void)] = [
            ("a tick missed", { $0.missedTicks += 1 }), ("the GPU behind", { $0.gpuBehind = true }), ("a late frame", { $0.lateFrames += 1 }),
            ("an underrun", { $0.underruns += 64 }), ("a memory warning", { $0.memory = .warning }), ("critical memory", { $0.memory = .critical }),
            ("serious heat", { $0.heat = .serious }), ("critical heat", { $0.heat = .critical }),
        ]
        for (name, change) in signs {
            var way = GivingWay()
            for second in 0..<3 { XCTAssertFalse(way.look(calm, at: at(Double(second))), "\(name): what was counted before is no sign") }
            var strained = calm
            change(&strained)
            _ = way.look(strained, at: at(3))
            XCTAssertTrue(way.look(strained, at: at(3.1)), name)
            XCTAssertFalse(way.signs.isEmpty, name)
            // The counts stay where they are, and the rest goes back.
            strained.gpuBehind = false
            strained.memory = .normal
            strained.heat = .fair
            XCTAssertTrue(way.look(strained, at: at(7.9)), name)
            XCTAssertFalse(way.look(strained, at: at(8.2)), name)
        }
    }

    /// Five seconds without one, not five from the first.
    func test_anotherSignStartsTheWaitAgain() {
        var way = GivingWay()
        var strain = ShowStrain()
        XCTAssertFalse(way.look(strain, at: at(0)))
        for second in 1...4 {
            strain.lateFrames += 1
            XCTAssertTrue(way.look(strain, at: at(Double(second) * 3)))
        }
        XCTAssertTrue(way.look(strain, at: at(16.9)))
        XCTAssertFalse(way.look(strain, at: at(17)))
    }

    /// A tick is reached a moment before it is counted: a look between the two is no miss, and one never run is.
    func test_aTickSeenBeforeItIsCountedIsNoMiss() {
        var way = GivingWay()
        XCTAssertFalse(way.look(ShowStrain(missedTicks: 5), at: at(0)))
        XCTAssertFalse(way.look(ShowStrain(missedTicks: 5), at: at(0.02)))
        XCTAssertFalse(way.look(ShowStrain(missedTicks: 6), at: at(0.04)))
        XCTAssertFalse(way.look(ShowStrain(missedTicks: 5), at: at(0.06)))
        XCTAssertFalse(way.look(ShowStrain(missedTicks: 6), at: at(0.08)))
        XCTAssertTrue(way.look(ShowStrain(missedTicks: 6), at: at(0.1)))
    }

    /// What happened to the show while nothing converted is no sign for the next file.
    func test_betweenFiles() {
        var way = GivingWay()
        XCTAssertFalse(way.look(ShowStrain(), at: at(0)))
        way.rest()
        XCTAssertFalse(way.look(ShowStrain(missedTicks: 9, lateFrames: 9, underruns: 9), at: at(10)))
    }

    /// The engine's own counters, as its control thread reads them: ticks that never ran, and what each look says.
    func test_theEnginesOwnCounters() throws {
        let media = try MediaFixture()
        media.engine.tick(count: 60)
        let calm = try XCTUnwrap(media.control.strain?())
        media.engine.tick(count: 60)
        XCTAssertEqual(media.control.strain?(), calm, "nothing grows in a show with nothing wrong")
        let render = media.engine.engine.render, now = render.lastConsumed
        render.tick(TickTime(tick: render.lastConsumedTick + 3, reference: now, wake: now))
        XCTAssertEqual(media.control.strain?().missedTicks, calm.missedTicks + 2)
    }

    /// The control thread's look, every tick while a file converts, and the helper told.
    func test_theHelperIsToldAsTheShowGoes() throws {
        let media = try MediaFixture()
        media.converter.behavior = .hold
        media.importPath(try media.stage("Clip.mov", "HDR clip"))
        let run = media.converter.runs[0]
        let late = Late(), calm = try XCTUnwrap(media.control.strain?())
        media.control.strain = {
            var now = calm
            now.lateFrames += late.count
            return now
        }
        media.engine.tick(count: 60)
        XCTAssertEqual(run.calls, [])
        late.count = 1
        media.engine.tick()
        XCTAssertEqual(run.calls, ["pause"], "at the first of these")
        media.engine.tick(count: 60 * 5 - 2)
        XCTAssertEqual(run.calls, ["pause"])
        media.engine.tick(count: 4)
        XCTAssertEqual(run.calls, ["pause", "resume"])
    }

    private final class Late: @unchecked Sendable { var count: Int64 = 0 }
}
