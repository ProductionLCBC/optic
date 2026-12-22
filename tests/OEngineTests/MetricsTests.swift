import XCTest
import OCore
@testable import OEngine

/// Spec 4 §13 — "Every tick writes one record into a preallocated ring; a
/// utility thread drains the ring into the black box (JSON lines, rotated
/// daily)"; the soak thresholds; privacy ("numbers and ids, never text content").
final class MetricsTests: XCTestCase {
    func test_ringWritesAndDrainsInOrderWithoutAllocatingOnWrite() {
        let ring = MetricsRing(capacity: 4)
        for i in 0..<3 {
            var record = TickRecord()
            record.frame = Int64(i)
            XCTAssertTrue(ring.write(record))
        }
        var drained: [TickRecord] = []
        ring.drain { drained.append($0) }
        XCTAssertEqual(drained.map(\.frame), [0, 1, 2])
        ring.drain { _ in XCTFail("nothing left") }
    }

    func test_ringCountsOverflowInsteadOfBlocking() {
        let ring = MetricsRing(capacity: 2)
        XCTAssertTrue(ring.write(TickRecord()))
        XCTAssertTrue(ring.write(TickRecord()))
        XCTAssertFalse(ring.write(TickRecord()), "a full ring drops the record and counts it; the render thread never waits")
        XCTAssertEqual(ring.dropped, 1)
    }

    func test_blackBoxLineIsSortedNumbersAndIdsOnly() throws {
        var record = TickRecord()
        record.frame = 42
        record.masterTimeNs = 700_000
        record.cpuEncodeNs = 1_200_000
        record.gpuChannelNs = 3_000_000
        record.gpuStackNs = 1_000_000
        record.gpuSinkNs = 500_000
        record.channelPasses = 2
        record.stackPasses = 2
        record.auxSkipped = 1
        record.planReused = true
        record.textLate = 1
        record.videoRepeatChannels = 0b10
        record.queueDepths = 0x34
        let line = BlackBox.line(for: record)
        XCTAssertTrue(line.hasPrefix("{\"auxSkipped\":1,\"channelPasses\":2,\"cpuEncodeNs\":1200000"), line)
        XCTAssertTrue(line.hasSuffix("}\n"))
        XCTAssertFalse(line.contains(" "))
        XCTAssertTrue(line.contains("\"kind\":\"tick\""))
        XCTAssertTrue(line.contains("\"videoRepeat\":[2]"), "channel numbers, from the bitmask")
        XCTAssertTrue(line.contains("\"queueDepths\":[4,3]"), "per instance, from the packed nibbles")
        XCTAssertTrue(line.contains("\"planReused\":true"))
    }

    func test_presentRecordLine() {
        let record = PresentRecord(output: 2, frame: 10, rePresented: true, latencyNs: 4_000_000, completion: .displayedLate, dropsSinceStart: 3)
        let line = BlackBox.line(for: record)
        XCTAssertEqual(line, "{\"completion\":\"displayedLate\",\"dropsSinceStart\":3,\"frame\":10,\"kind\":\"present\",\"latencyNs\":4000000,\"output\":2,\"rePresented\":true}\n")
    }

    /// Spec 4 §13 as Spec 9 §9 corrected it — "JSON lines in
    /// `machine/blackbox/`, a file an hour"; Spec 9 §7 — "512 MB in all,
    /// oldest first; only the current hour's file is spared, so the cap holds
    /// within a day". `BlackBoxFileTests` has the rest.
    func test_blackBoxRotatesHourlyAndCapsTotalSize() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("blackbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let box = BlackBox(folder: folder, maximumBytes: 2000)
        var hour = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(identifier: "UTC"), year: 2026, month: 11, day: 1, hour: 23).date!
        for i in 0..<12 {
            var record = TickRecord()
            record.frame = Int64(i)
            try box.append(record, at: hour)
            if i == 5 { hour = hour.addingTimeInterval(3600) }
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(files, ["blackbox-2026-11-02-00.jsonl"], "the cap removed the oldest hour first, within the day's turn")
    }

    func test_summaryTracksP99AndTotals() {
        var summary = MetricsSummary(tickNanoseconds: 16_666_667)
        for i in 0..<100 {
            var record = TickRecord()
            record.frame = Int64(i)
            record.gpuChannelNs = Int64(i) * 100_000   // 0 ... 9.9 ms
            record.textLate = i == 3 ? 1 : 0
            summary.add(record)
        }
        XCTAssertEqual(summary.ticks, 100)
        XCTAssertEqual(summary.p99GPUNanoseconds, 9_900_000)
        XCTAssertEqual(summary.textLate, 1)
        XCTAssertEqual(summary.planReused, 0)
    }
}

/// Spec 4 §13 — "Soak thresholds (a build fails on any)". The evaluator is a
/// pure function over black-box records so `scripts/soak.sh` and this test
/// share it.
final class SoakThresholdTests: XCTestCase {
    func clean(minutes: Int) -> SoakRun {
        var run = SoakRun(tickNanoseconds: 16_666_667, sdiOutputs: [2], displayOutputs: [1])
        let ticks = minutes * 60 * 60
        for i in 0..<ticks {
            var record = TickRecord()
            record.frame = Int64(i)
            record.masterTimeNs = Int64(i) * 16_666_667
            record.gpuChannelNs = 3_000_000
            run.add(record)
        }
        for minute in 0..<minutes {
            run.add(MinuteRecord(minute: minute, memoryBytes: 800_000_000, decoderSessions: 2, textCacheHitRate: 0.99,
                                 audioUnderruns: 0, watchdogEvents: 0, watchdogRecoveries: 0))
        }
        return run
    }

    func test_cleanRunPasses() {
        XCTAssertEqual(SoakThresholds.evaluate(clean(minutes: 12)), [])
    }

    func test_eachThresholdFailsOnItsOwn() {
        var run = clean(minutes: 12)
        run.add(PresentRecord(output: 2, frame: 5, rePresented: false, latencyNs: 0, completion: .dropped, dropsSinceStart: 1))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.sdiDroppedOrLate(output: 2, count: 1)])

        run = clean(minutes: 12)
        run.add(PresentRecord(output: 2, frame: 5, rePresented: false, latencyNs: 0, completion: .displayedLate, dropsSinceStart: 0))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.sdiDroppedOrLate(output: 2, count: 1)])

        run = clean(minutes: 12)
        for frame in 0..<4 { run.add(PresentRecord(output: 1, frame: Int64(frame), rePresented: true, latencyNs: 0, completion: nil, dropsSinceStart: 0)) }
        XCTAssertEqual(SoakThresholds.evaluate(run), [.displayHeldOrLost(output: 1, frames: HeldOrLost(rePresented: 4), allowed: 2)])

        run = clean(minutes: 12)
        var behind = TickRecord()
        behind.frame = 99_999
        behind.gpuBehind = 2
        run.add(behind)
        XCTAssertEqual(SoakThresholds.evaluate(run), [.gpuTwoTicksBehind(ticks: 1)])

        run = clean(minutes: 12)
        var late = TickRecord()
        late.frame = 5000
        late.masterTimeNs = 5000 * 16_666_667
        late.textLate = 1
        run.add(late)
        XCTAssertEqual(SoakThresholds.evaluate(run), [.textLateAfterFirstMinute(count: 1)])

        run = clean(minutes: 12)
        var early = TickRecord()
        early.frame = 100
        early.masterTimeNs = 100 * 16_666_667
        early.textLate = 1
        run.add(early)
        XCTAssertEqual(SoakThresholds.evaluate(run), [], "the first minute is warm-up")

        run = clean(minutes: 12)
        run.add(MinuteRecord(minute: 12, memoryBytes: 800_000_000, decoderSessions: 2, textCacheHitRate: 1, audioUnderruns: 2, watchdogEvents: 0, watchdogRecoveries: 0))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.audioUnderruns(count: 2)])

        run = clean(minutes: 12)
        run.add(MinuteRecord(minute: 12, memoryBytes: 900_000_000, decoderSessions: 2, textCacheHitRate: 1, audioUnderruns: 0, watchdogEvents: 0, watchdogRecoveries: 0))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.memoryNotFlat(baselineBytes: 800_000_000, peakBytes: 900_000_000)])

        run = clean(minutes: 12)
        run.add(MinuteRecord(minute: 12, memoryBytes: 800_000_000, decoderSessions: 2, textCacheHitRate: 1, audioUnderruns: 0, watchdogEvents: 1, watchdogRecoveries: 1))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.watchdogRecoveries(count: 1)])
    }

    /// Spec 4 §2 and §13 as corrected 2026-12-21 — "no tick whose GPU work was
    /// still running when the tick two after it started"; the busy time "is
    /// recorded and not judged": the GPU slows its own clock when it isn't
    /// busy, and three to six 5K previews a tick all read about 12 ms on the
    /// bench's iMac.
    func test_theSoakJudgesWhetherTheGPUKeptUpNotItsBusyTime() {
        var run = clean(minutes: 12)
        var busy = TickRecord()
        busy.frame = 99_999
        busy.gpuStackNs = 12_000_000    // over half the tick: read, not judged
        busy.gpuBehind = 1              // the tick before still running: aux work shed, no frame lost
        for _ in 0..<500 { run.add(busy) }
        XCTAssertEqual(SoakThresholds.evaluate(run), [])
        var late = TickRecord()
        late.frame = 100_000
        late.gpuBehind = 2
        run.add(late)
        run.add(late)
        XCTAssertEqual(SoakThresholds.evaluate(run), [.gpuTwoTicksBehind(ticks: 2)])
    }

    /// Spec 4 §13 as corrected 2026-12-21 — the record says "how far behind the
    /// GPU was when the tick started ... and, when the GPU had done the tick
    /// before, how long after that tick's start it had"; "records written
    /// before read as none behind".
    func test_theRecordCarriesHowFarBehindTheGPUWasAndWhenItHadDoneTheTickBefore() {
        var record = TickRecord()
        record.frame = 7
        record.gpuBehind = 1
        record.gpuDoneNs = 14_500_000
        let line = BlackBox.line(for: record)
        XCTAssertTrue(line.contains("\"gpuBehind\":1"), line)
        XCTAssertTrue(line.contains("\"gpuDoneNs\":14500000"), line)
        var run = SoakRun(tickNanoseconds: 16_666_667, sdiOutputs: [], displayOutputs: [])
        BlackBoxReader.add(line: line, to: &run)
        XCTAssertEqual(run.ticks.last?.gpuBehind, 1)
        XCTAssertEqual(run.ticks.last?.gpuDoneNs, 14_500_000)
        var caughtUp = TickRecord()
        caughtUp.frame = 8
        XCTAssertFalse(BlackBox.line(for: caughtUp).contains("gpuBehind"), "none behind stays off the line")
        let old = "{\"auxSkipped\":0,\"channelPasses\":1,\"cpuEncodeNs\":90000,\"frame\":9,\"gpuChannelNs\":180000,\"gpuSinkNs\":0,\"gpuStackNs\":1200000,\"kind\":\"tick\",\"masterTimeNs\":5,\"planReused\":false,\"queueDepths\":[],\"stackPasses\":2,\"textLate\":0,\"videoRepeat\":[]}"
        BlackBoxReader.add(line: old, to: &run)
        XCTAssertEqual(run.ticks.last?.frame, 9)
        XCTAssertEqual(run.ticks.last?.gpuBehind, 0, "a record written before reads as none behind")
        XCTAssertEqual(run.ticks.last?.gpuDoneNs, 0)
    }

    /// Spec 4 §13 as corrected 2026-12-15 — "a display's frames held or lost,
    /// taken together, at or below the expected drift rate": its re-presents
    /// and drops, the frames it skipped, and the frames macOS showed late or
    /// never. Adam's run of 2026-11-30 skipped 151 frames in 45 minutes with no
    /// re-present, and the old line passed it.
    func test_aDisplaysSkipsDropsAndScreenFramesAreJudgedWithItsRePresents() {
        var run = clean(minutes: 12)
        run.add(PresentRecord(output: 1, frame: 100, rePresented: false, latencyNs: 33_333_333, completion: .completed, dropsSinceStart: 0,
                              refresh: DisplayRefresh(lateNs: 2_000_000, drawableWaitNs: 30_000, missedVsyncs: 0, skipped: 3)))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.displayHeldOrLost(output: 1, frames: HeldOrLost(skipped: 3), allowed: 2)],
                       "skips alone fail the run")

        run = clean(minutes: 12)
        run.add(PresentRecord(output: 1, frame: 100, rePresented: true, latencyNs: 0, completion: nil, dropsSinceStart: 0))
        run.add(ScreenReport(output: 1, frame: 90, vsyncsLate: 0, first: true))
        run.add(ScreenReport(output: 1, frame: 120, vsyncsLate: -1, first: false))
        XCTAssertEqual(SoakThresholds.evaluate(run), [], "one re-present and one frame never shown: two, as allowed")

        run.add(ScreenReport(output: 1, frame: 150, vsyncsLate: 1, first: false))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.displayHeldOrLost(output: 1, frames: HeldOrLost(rePresented: 1, shownLate: 1, neverShown: 1),
                                                                         allowed: 2)])

        run = clean(minutes: 12)
        run.add(PresentRecord(output: 1, frame: 100, rePresented: false, latencyNs: 33_333_333, completion: .completed, dropsSinceStart: 3))
        XCTAssertEqual(SoakThresholds.evaluate(run), [.displayHeldOrLost(output: 1, frames: HeldOrLost(dropped: 3), allowed: 2)])
        XCTAssertEqual(BlackBoxReader.describe(.displayHeldOrLost(output: 1, frames: HeldOrLost(rePresented: 1, dropped: 3, skipped: 2), allowed: 2)),
                       "display output 1: 6 frames held or lost (re-presented 1, dropped 3, skipped 2, shown late 0, never shown 0), 2 allowed")
    }

    func test_memoryBaselineIsTheTenthMinute() {
        var run = clean(minutes: 12)
        run.add(MinuteRecord(minute: 3, memoryBytes: 2_000_000_000, decoderSessions: 2, textCacheHitRate: 1, audioUnderruns: 0, watchdogEvents: 0, watchdogRecoveries: 0))
        XCTAssertEqual(SoakThresholds.evaluate(run), [], "growth in the first ten minutes is start-up")
    }
}
