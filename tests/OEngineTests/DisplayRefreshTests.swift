import XCTest
@testable import OEngine

/// Spec 4 §16, "A display's refresh" (added 2026-12-15 for Area 21) — "With a
/// scripted refresh sequence, the sink's state counts the frames it skips when
/// it catches up and none at its first present or after a resume; its records
/// carry the callback's lateness, the drawable wait and the vsyncs with no
/// callback; a screen report sequence of on-time, late and never-shown
/// drawables yields the right counts and writes records only for the changes;
/// the soak's display line judges re-presents, drops, skips and the screen's
/// late and never-shown frames together; and a black box written before these
/// records reads them as zero."
final class DisplayRefreshTests: XCTestCase {
    private func running(ticksPerFrame: Int = 1) -> DisplaySinkState {
        var state = DisplaySinkState()
        state.ticksPerFrame = ticksPerFrame
        state.started(screenPresent: true)
        return state
    }

    private let complete: (Int64) -> Bool = { _ in true }

    // MARK: - Spec 4 §10: the frames a refresh passes over

    func test_aCatchUpCountsTheFramesItPassedOver() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, elapsedTicks: 1, isComplete: complete), .present(9))
        XCTAssertEqual(state.lastSkipped, 0, "the first present skips nothing")
        XCTAssertTrue(state.lastPresentWasFirst)
        XCTAssertEqual(state.refresh(newestPublished: 11, elapsedTicks: 1, isComplete: complete), .present(10))
        XCTAssertEqual(state.lastSkipped, 0)
        XCTAssertFalse(state.lastPresentWasFirst)
        // The sink's thread was held off for four vsyncs: it steps four ticks, and frames 11 to 13 never show.
        XCTAssertEqual(state.refresh(newestPublished: 15, elapsedTicks: 4, isComplete: complete), .present(14))
        XCTAssertEqual(state.lastSkipped, 3)
        XCTAssertEqual(state.skipped, 3)
        XCTAssertEqual(state.rePresented, 0, "a skip is not a re-present: the soak's old display line missed it")
    }

    func test_aSinkFarBehindJumpsAndCountsEveryFrameItJumped() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 11, elapsedTicks: 1, isComplete: complete), .present(10))
        // Starved: the ring is nine frames on; the sink takes the frame one behind the newest.
        XCTAssertEqual(state.refresh(newestPublished: 20, elapsedTicks: 1, isComplete: complete), .present(19))
        XCTAssertEqual(state.lastSkipped, 8, "frames 11 to 18")
        XCTAssertEqual(state.skipped, 8)
    }

    func test_noSkipIsCountedAtTheFirstPresentAfterAResume() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, elapsedTicks: 1, isComplete: complete), .present(9))
        XCTAssertEqual(state.refresh(newestPublished: 11, elapsedTicks: 1, isComplete: complete), .present(10))
        state.screenChanged(available: false)
        state.screenChanged(available: true)
        // Thirty frames went by while the screen was away: the pause is logged, not counted as skips.
        XCTAssertEqual(state.refresh(newestPublished: 40, elapsedTicks: 1, isComplete: complete), .present(39))
        XCTAssertEqual(state.lastSkipped, 0)
        XCTAssertTrue(state.lastPresentWasFirst, "the screen reports' baseline starts again")
        XCTAssertEqual(state.skipped, 0)
    }

    func test_aSlowerOutputCountsItsOwnFramesNotTicks() {
        // A 30 fps output on a 60 Hz master and a 60 Hz screen: every other refresh holds, by design.
        var state = running(ticksPerFrame: 2)
        state.screenMatchesOutput = false
        XCTAssertEqual(state.refresh(newestPublished: 20, elapsedTicks: 1, isComplete: complete), .present(18))
        XCTAssertEqual(state.refresh(newestPublished: 20, elapsedTicks: 1, isComplete: complete), .hold)
        XCTAssertEqual(state.refresh(newestPublished: 22, elapsedTicks: 1, isComplete: complete), .present(20))
        XCTAssertEqual(state.lastSkipped, 0, "the cadence skips nothing")
        XCTAssertEqual(state.refresh(newestPublished: 28, elapsedTicks: 6, isComplete: complete), .present(26))
        XCTAssertEqual(state.lastSkipped, 2, "frames 22 and 24 of the output, not four ticks")
        XCTAssertEqual(state.skipped, 2)
    }

    func test_aFrameLeftOnTheGPUAndPassedOverCountsAsSkipped() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, elapsedTicks: 1, isComplete: complete), .present(9))
        // Frame 11 is still on the GPU: the refresh falls back to frame 10, then the next one moves on to 12.
        XCTAssertEqual(state.refresh(newestPublished: 12, elapsedTicks: 2, isComplete: { $0 != 11 }), .present(10))
        XCTAssertEqual(state.lastSkipped, 0)
        XCTAssertEqual(state.refresh(newestPublished: 13, elapsedTicks: 1, isComplete: complete), .present(12))
        XCTAssertEqual(state.lastSkipped, 1, "frame 11 never showed")
    }

    func test_aSlipAsTwoClocksCrossIsOneRePresentOrOneSkip() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, elapsedTicks: 1, isComplete: complete), .present(9))
        // The screen ran a little fast: a refresh fell within the same master tick, so frame 9 shows twice.
        XCTAssertEqual(state.refresh(newestPublished: 10, elapsedTicks: 0.4, isComplete: complete), .rePresent)
        XCTAssertEqual(state.refresh(newestPublished: 11, elapsedTicks: 1, isComplete: complete), .present(10))
        XCTAssertEqual(state.skipped, 0)
        XCTAssertEqual(state.rePresented, 1)
        // Then a little slow: two master ticks in one refresh, so frame 11 never shows.
        XCTAssertEqual(state.refresh(newestPublished: 13, elapsedTicks: 1.6, isComplete: complete), .present(12))
        XCTAssertEqual(state.skipped, 1)
        XCTAssertEqual(state.rePresented, 1)
    }

    // MARK: - Spec 4 §13: the refresh's timing

    func test_theVsyncsWithNoCallbackComeFromTheVsyncTimestamps() {
        let vsync: Int64 = 16_666_667
        XCTAssertEqual(DisplaySink.missedVsyncs(timestampNs: 1_000_000_000, previousNs: 0, intervalNs: vsync), 0, "the first refresh")
        XCTAssertEqual(DisplaySink.missedVsyncs(timestampNs: 1_016_666_667, previousNs: 1_000_000_000, intervalNs: vsync), 0)
        XCTAssertEqual(DisplaySink.missedVsyncs(timestampNs: 1_017_900_000, previousNs: 1_000_000_000, intervalNs: vsync), 0, "jitter is not a missed vsync")
        XCTAssertEqual(DisplaySink.missedVsyncs(timestampNs: 1_050_000_000, previousNs: 1_000_000_000, intervalNs: vsync), 2)
        XCTAssertEqual(DisplaySink.missedVsyncs(timestampNs: 1_050_000_000, previousNs: 1_000_000_000, intervalNs: 0), 0, "no interval, no count")
        XCTAssertEqual(DisplaySink.callbackLateness(wakeNs: 1_001_500_000, vsyncNs: 1_000_000_000), 1_500_000)
        XCTAssertEqual(DisplaySink.callbackLateness(wakeNs: 999_000_000, vsyncNs: 1_000_000_000), 0, "never negative")
    }

    func test_aDisplaysRecordCarriesItsRefreshAndReadsBack() {
        let refresh = DisplayRefresh(lateNs: 1_500_000, drawableWaitNs: 52_000, missedVsyncs: 0, skipped: 3)
        let record = PresentRecord(output: 1, frame: 120, rePresented: false, latencyNs: 33_333_333, completion: .completed, dropsSinceStart: 0,
                                   refresh: refresh)
        let line = BlackBox.line(for: record)
        XCTAssertTrue(line.contains("\"drawableWaitNs\":52000"), line)
        XCTAssertTrue(line.contains("\"lateNs\":1500000"), line)
        XCTAssertTrue(line.contains("\"skipped\":3"), line)
        XCTAssertFalse(line.contains("missedVsyncs"), "a count of zero is left out, so a refresh on time stays short: \(line)")
        var run = SoakRun(tickNanoseconds: 16_666_667, sdiOutputs: [], displayOutputs: [1])
        BlackBoxReader.add(line: line, to: &run)
        XCTAssertEqual(run.presents, [record])

        let missed = PresentRecord(output: 1, frame: 121, rePresented: true, latencyNs: 0, completion: nil, dropsSinceStart: 0,
                                   refresh: DisplayRefresh(lateNs: 9_000_000, drawableWaitNs: 0, missedVsyncs: 2, skipped: 0))
        BlackBoxReader.add(line: BlackBox.line(for: missed), to: &run)
        XCTAssertEqual(run.presents.last, missed)

        // A card's records have no refresh, and a line written before 2026-12-15 reads as none.
        let card = PresentRecord(output: 2, frame: 120, rePresented: false, latencyNs: 50_000_000, completion: .completed, dropsSinceStart: 0)
        XCTAssertFalse(BlackBox.line(for: card).contains("lateNs"))
        let old = "{\"completion\":\"completed\",\"dropsSinceStart\":0,\"frame\":7,\"kind\":\"present\",\"latencyNs\":33333333,\"output\":1,\"rePresented\":false}\n"
        BlackBoxReader.add(line: old, to: &run)
        XCTAssertNil(run.presents.last?.refresh)
        XCTAssertEqual(run.heldOrLost(output: 1), HeldOrLost(rePresented: 1, skipped: 3))
    }

    // MARK: - Spec 4 §13: what macOS reports of the screen

    func test_aDrawablesVsyncsLateComeFromItsPresentedTime() {
        let vsync: Int64 = 16_666_667
        let target: Int64 = 1_000_000_000
        XCTAssertEqual(ScreenReport.vsyncsLate(presentedNs: 1_000_150_000, targetNs: target, intervalNs: vsync), 0, "on its vsync, give or take scan-out")
        XCTAssertEqual(ScreenReport.vsyncsLate(presentedNs: 999_900_000, targetNs: target, intervalNs: vsync), 0, "a hair early is on time")
        XCTAssertEqual(ScreenReport.vsyncsLate(presentedNs: 1_016_700_000, targetNs: target, intervalNs: vsync), 1)
        XCTAssertEqual(ScreenReport.vsyncsLate(presentedNs: 1_033_400_000, targetNs: target, intervalNs: vsync), 2)
        XCTAssertEqual(ScreenReport.vsyncsLate(presentedNs: 0, targetNs: target, intervalNs: vsync), -1, "never reached the screen")
        XCTAssertEqual(ScreenReport.vsyncsLate(presentedNs: 1_016_700_000, targetNs: target, intervalNs: 0), 0, "no interval: counted on time")
    }

    func test_theScreenTrackerCountsHoldsAndLossesAndKeepsOnlyTheChanges() {
        let script: [(late: Int32, first: Bool)] = [(0, true), (0, false), (0, false), (1, false), (1, false), (-1, false), (1, false),
                                                    (0, false), (0, false), (1, true), (2, false)]
        var tracker = ScreenTracker()
        var kept: [ScreenReport] = []
        for (index, step) in script.enumerated() {
            let report = ScreenReport(output: 1, frame: Int64(index), vsyncsLate: step.late, first: step.first)
            if tracker.add(report) { kept.append(report) }
        }
        // The baseline, the step to one vsync late, the drawable that never showed, the step back, the resume's
        // baseline and the step to two late: each frame on time, or as late as the one before it, adds nothing.
        XCTAssertEqual(kept.map(\.frame), [0, 3, 5, 7, 9, 10])
        XCTAssertEqual(tracker.shownLate, 2, "frames 3 and 10 each kept the frame before them up a vsync too long")
        XCTAssertEqual(tracker.neverShown, 1)
        // The reader sees only the kept records, and counts the same.
        var reread = ScreenTracker()
        for report in kept { _ = reread.add(report) }
        XCTAssertEqual(reread, tracker)
    }

    func test_aScreenRecordIsWrittenAndReadBack() {
        let report = ScreenReport(output: 1, frame: 12, vsyncsLate: 0, first: true)
        XCTAssertEqual(BlackBox.line(for: report), "{\"first\":true,\"frame\":12,\"kind\":\"screen\",\"output\":1,\"vsyncsLate\":0}\n")
        let lost = ScreenReport(output: 1, frame: 13, vsyncsLate: -1, first: false)
        XCTAssertEqual(BlackBox.line(for: lost), "{\"frame\":13,\"kind\":\"screen\",\"output\":1,\"vsyncsLate\":-1}\n")
        var run = SoakRun(tickNanoseconds: 16_666_667, sdiOutputs: [], displayOutputs: [1])
        BlackBoxReader.add(line: BlackBox.line(for: report), to: &run)
        BlackBoxReader.add(line: BlackBox.line(for: lost), to: &run)
        XCTAssertEqual(run.screens, [report, lost])
        XCTAssertEqual(run.heldOrLost(output: 1), HeldOrLost(neverShown: 1))
    }

    func test_theScreenRingKeepsReportsInOrderAndCountsWhatItCannotHold() {
        let ring = ScreenReportRing(capacity: 2)
        XCTAssertTrue(ring.write(ScreenReport(output: 1, frame: 1, vsyncsLate: 0, first: true)))
        XCTAssertTrue(ring.write(ScreenReport(output: 1, frame: 2, vsyncsLate: 1, first: false)))
        XCTAssertFalse(ring.write(ScreenReport(output: 1, frame: 3, vsyncsLate: 1, first: false)), "full: the report is dropped, never waited for")
        XCTAssertEqual(ring.dropped, 1)
        var read: [Int64] = []
        ring.drain { read.append($0.frame) }
        XCTAssertEqual(read, [1, 2])
        XCTAssertTrue(ring.write(ScreenReport(output: 1, frame: 4, vsyncsLate: 0, first: false)))
    }

    // MARK: - Spec 4 §13: the live summary and the recorder

    func test_theRecorderCountsAndWritesOnlyTheScreensChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-refresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let presents = PresentRing(capacity: 64)
        let recorder = BlackBoxRecorder(box: BlackBox(folder: folder), ticks: MetricsRing(capacity: 16), presents: [presents],
                                        tickNanoseconds: 16_666_667, sources: BlackBoxRecorder.MinuteSources(), log: EngineLog(category: "test"))
        for frame in 0..<6 {
            let skipped: Int32 = frame == 4 ? 2 : 0
            presents.write(PresentRecord(output: 1, frame: Int64(frame), rePresented: false, latencyNs: 33_333_333, completion: .completed,
                                         dropsSinceStart: 0, refresh: DisplayRefresh(lateNs: 1_000_000, drawableWaitNs: 40_000, missedVsyncs: 0,
                                                                                     skipped: skipped)))
            presents.screenReports.write(ScreenReport(output: 1, frame: Int64(frame), vsyncsLate: frame >= 3 ? 1 : 0, first: frame == 0))
        }
        presents.screenReports.write(ScreenReport(output: 1, frame: 6, vsyncsLate: -1, first: false))
        recorder.drain(now: Date(timeIntervalSince1970: 1_793_368_800))
        let output = try XCTUnwrap(recorder.snapshot(uptimeSeconds: 1).outputs.first)
        XCTAssertEqual(output.skipped, 2)
        XCTAssertEqual(output.shownLate, 1)
        XCTAssertEqual(output.neverShown, 1)
        let run = try BlackBoxReader.load(folder: folder, tickNanoseconds: 16_666_667, sdiOutputs: [], displayOutputs: [1])
        XCTAssertEqual(run.screens.map(\.frame), [0, 3, 6], "the baseline, the step to one vsync late, and the lost drawable")
        XCTAssertEqual(run.heldOrLost(output: 1), HeldOrLost(skipped: 2, shownLate: 1, neverShown: 1))
        let report = BlackBoxReader.report(run: run, failures: SoakThresholds.evaluate(run))
        XCTAssertTrue(report.contains("output 1 (display) refresh: skipped 2, shown late 1, never shown 1, vsyncs with no callback 0"), report)
        XCTAssertTrue(report.contains("callback late p99 1.00 ms"), report)
        XCTAssertTrue(report.contains("drawable wait p99 0.04 ms"), report)
    }

    func test_aDisplaysDropsCountFromItsRecordsDropTotal() {
        var run = SoakRun(tickNanoseconds: 16_666_667, sdiOutputs: [], displayOutputs: [1])
        for frame in 0..<4 {
            run.add(PresentRecord(output: 1, frame: Int64(frame), rePresented: false, latencyNs: 1, completion: .completed,
                                  dropsSinceStart: frame >= 2 ? 3 : 0))
        }
        XCTAssertEqual(run.heldOrLost(output: 1), HeldOrLost(dropped: 3), "a display drops with no record of its own; the next ones carry the total")
    }
}
