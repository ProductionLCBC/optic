import XCTest
import OCore
@testable import OEngine

/// Spec 4 §16, pacing — "With a software clock, a 60 Hz tick driving a 30 fps
/// and an interlaced output renders exactly the expected passes per tick,
/// reuses the plan on a simulated control stall, and skips aux passes when the
/// GPU hasn't done the tick before, whatever that tick's busy time (corrected
/// 2026-12-21 ...)." Spec 4 §3 — frame plan lifetime; §4 — the tick in order;
/// §13 — every tick writes one record.
final class TickPacingTests: XCTestCase {
    var engine: HeadlessEngine!
    var backend: RecordingBackend!

    override func setUpWithError() throws {
        engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.pacingMachine(),
                                    media: EngineFixtures.media)
        backend = try XCTUnwrap(engine.recording)
        engine.send("channel 1 write media \(EngineFixtures.dawn)")
        engine.send("channel 2 write text \"x\"")
    }

    func test_expectedPassesPerTick() throws {
        var rows: [(channels: Int, stacks: [Int], sinks: [Int])] = []
        for _ in 0..<4 {
            engine.tick()
            let encoded = try XCTUnwrap(backend.encoded.last)
            rows.append((encoded.channelPasses, encoded.stackPasses, encoded.sinkOutputs))
        }
        // Stack 1 feeds the 60p output and the interlaced output: due every tick. Stack 2 feeds the 30p output: every second tick.
        XCTAssertEqual(rows.map(\.stacks), [[1, 2], [1], [1, 2], [1]])
        XCTAssertEqual(rows.map(\.channels), [1, 1, 1, 1], "channel 1 is sampled by stack 1 every tick")
        // The interlaced output's frame is woven on its second field's tick (Spec 4 §10; Area 5 reading).
        XCTAssertEqual(rows.map(\.sinks), [[1, 2], [1, 3], [1, 2], [1, 3]])
    }

    func test_everyTickWritesOneMetricsRecord() throws {
        engine.tick(count: 5)
        let records = engine.drainMetrics()
        XCTAssertEqual(records.map(\.frame), [0, 1, 2, 3, 4])
        XCTAssertEqual(records.map(\.channelPasses), [1, 1, 1, 1, 1])
        XCTAssertEqual(records.map(\.stackPasses), [2, 1, 2, 1, 2])
        XCTAssertTrue(records.allSatisfy { !$0.planReused })
    }

    /// Spec 4 §3 — "If no new plan is ready at a tick (the control thread
    /// stalled), the render thread reuses the previous plan with the frame
    /// counter advanced, so video keeps playing and the stall is logged".
    func test_controlStallReusesThePlanWithTheFrameAdvanced() throws {
        engine.tick(count: 2)
        engine.stallControl(ticks: 2)
        engine.tick()
        XCTAssertEqual(engine.lastPlan?.frame, 2)
        engine.tick()
        XCTAssertEqual(engine.lastPlan?.frame, 3)
        let records = engine.drainMetrics()
        XCTAssertEqual(records.map(\.planReused), [false, false, true, true])
        XCTAssertEqual(backend.encoded.last?.channelPasses, 1, "video keeps playing on the reused plan")
        engine.tick()
        XCTAssertEqual(engine.lastPlan?.frame, 4)
        XCTAssertEqual(engine.drainMetrics().map(\.planReused), [false])
    }

    /// Spec 4 §4 step 5 as corrected 2026-12-21 — "Encode aux passes only if
    /// the previous tick's GPU work was done when this tick started; otherwise
    /// skip them and count the skip." Previews are due every second tick at
    /// 60 Hz (Spec 4 §10, at most 30 a second).
    func test_auxPassesSkipWhenTheGPUHasntDoneTheTickBefore() throws {
        engine.tick(count: 3)
        XCTAssertEqual(backend.encoded.last?.auxPasses, 2)
        XCTAssertEqual(backend.encoded.last?.auxSkipped, 0)
        backend.pendingTicks = 1                // each tick's work still running when the next starts
        engine.tick()                           // frame 3 finds frame 2 running
        engine.tick()                           // frame 4: an aux frame, frame 3 running, skipped
        XCTAssertEqual(backend.encoded.last?.auxPasses, 0)
        XCTAssertEqual(backend.encoded.last?.auxSkipped, 2)
        XCTAssertEqual(engine.drainMetrics().last?.auxSkipped, 2)
        backend.pendingTicks = 0
        engine.tick(count: 2)                   // frame 6 finds frame 5 done
        XCTAssertEqual(backend.encoded.last?.auxSkipped, 0)
        XCTAssertEqual(backend.encoded.last?.auxPasses, 2)
    }

    /// Spec 4 §4 step 5 as corrected 2026-12-21 — the threads whose work is aux
    /// work too (the thumbnail job, the media worker, the API's previews) wait
    /// while the render thread skips its aux passes, and only while the GPU is
    /// still behind: once it has done the last tick's work the state reads
    /// clear with no tick since, so a job waiting on it can't wait forever when
    /// the ticks stop (a harness between its ticks, an engine stopping).
    func test_thePressureOtherThreadsReadEndsWhenTheGPUCatchesUpWithNoTickSince() throws {
        engine.tick()
        XCTAssertFalse(engine.renderLoop.isSkippingAux)
        backend.pendingTicks = 1                // each tick's work still running when the next starts
        engine.tick(count: 3)
        XCTAssertTrue(engine.renderLoop.isSkippingAux, "the last tick started with the GPU behind and its work still runs")
        backend.pendingTicks = 0                // the GPU has done every tick, and no tick comes
        XCTAssertFalse(engine.renderLoop.isSkippingAux, "the GPU has caught up, so nothing waits on it")
        engine.tick()
        XCTAssertFalse(engine.renderLoop.isSkippingAux)
    }

    /// Spec 4 §2 as corrected 2026-12-21 — "The GPU's busy time is recorded and
    /// not judged": the GPU slows its own clock when it isn't busy, so a busy
    /// time over half the tick, with each tick's work done before the next
    /// starts, sheds nothing.
    func test_aBusyTimeOverHalfTheTickShedsNothingWhenTheWorkIsDone() throws {
        backend.simulatedGPUMilliseconds = 14
        engine.tick(count: 6)
        XCTAssertTrue(backend.encoded.allSatisfy { $0.auxSkipped == 0 && !$0.dropExtras })
        XCTAssertEqual(backend.encoded.last?.auxPasses, 0, "frame 5 is no aux frame")
        XCTAssertEqual(backend.encoded[4].auxPasses, 2, "frame 4's previews were drawn")
        XCTAssertFalse(engine.renderLoop.pressure.droppingExtras)
        XCTAssertEqual(engine.drainMetrics().map(\.gpuBehind), [0, 0, 0, 0, 0, 0])
    }

    /// Spec 4 §12 as corrected 2026-12-21 — "GPU over budget | A tick starts
    /// before the GPU has done the tick before it | ... if three ticks in a row
    /// start so, drop blur passes and mip generation until one starts with the
    /// GPU done".
    func test_threeTicksInARowStartingBeforeTheGPUIsDoneDropBlurAndMips() throws {
        engine.tick()
        backend.pendingTicks = 1
        engine.tick(count: 2)
        XCTAssertFalse(engine.renderLoop.pressure.droppingExtras, "two in a row")
        engine.tick()
        XCTAssertTrue(engine.renderLoop.pressure.droppingExtras, "the third")
        XCTAssertTrue(backend.encoded.last?.dropExtras ?? false)
        backend.pendingTicks = 0
        engine.tick()
        XCTAssertFalse(engine.renderLoop.pressure.droppingExtras, "until one starts with the GPU done")
        XCTAssertFalse(backend.encoded.last?.dropExtras ?? true)
    }

    /// Spec 4 §13 as corrected 2026-12-21 — each tick's record says "how far
    /// behind the GPU was when the tick started (none, the tick before still
    /// running, or two ticks or more ...) and, when the GPU had done the tick
    /// before, how long after that tick's start it had".
    func test_theRecordSaysHowFarBehindTheGPUWasAndWhenItHadDoneTheTickBefore() throws {
        backend.simulatedGPUMilliseconds = 5
        engine.tick(count: 2)
        backend.pendingTicks = 1
        engine.tick()                           // frame 2 finds frame 1 running
        backend.pendingTicks = 2
        engine.tick()                           // frame 3 finds frames 2 and 1 running
        backend.pendingTicks = 0
        engine.tick()                           // frame 4 finds frame 3 done
        let records = engine.drainMetrics()
        XCTAssertEqual(records.map(\.gpuBehind), [0, 0, 1, 2, 0])
        XCTAssertEqual(records.map(\.gpuDoneNs), [0, 5_000_000, 0, 0, 5_000_000],
                       "done 5 ms after the tick before started; nothing while it runs, and nothing before the first tick")
    }

    /// Spec 4 §4 — the frame counter advances once per tick and the plan's
    /// frame is the tick (Spec 3 §6: "the engine frame the group lands on").
    func test_frameCounterIsTheTick() throws {
        engine.tick(count: 3)
        XCTAssertEqual(engine.frame, 2)
        XCTAssertEqual(engine.lastPlan?.frame, 2)
    }
}
