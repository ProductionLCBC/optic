import XCTest
import OCore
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
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 10, isComplete: complete), .present(8))
        XCTAssertEqual(state.lastSkipped, 0, "the first present skips nothing")
        XCTAssertTrue(state.lastPresentWasFirst)
        XCTAssertEqual(state.refresh(newestPublished: 11, masterAtVsync: 11, isComplete: complete), .present(9))
        XCTAssertEqual(state.lastSkipped, 0)
        XCTAssertFalse(state.lastPresentWasFirst)
        // The sink's thread was held off for four vsyncs: the master moved four ticks, and frames 10 to 12 never show.
        XCTAssertEqual(state.refresh(newestPublished: 15, masterAtVsync: 15, isComplete: complete), .present(13))
        XCTAssertEqual(state.lastSkipped, 3)
        XCTAssertEqual(state.skipped, 3)
        XCTAssertEqual(state.rePresented, 0, "a skip is not a re-present: the soak's old display line missed it")
    }

    func test_aSinkFarBehindJumpsAndCountsEveryFrameItJumped() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 11, masterAtVsync: 11, isComplete: complete), .present(9))
        // Starved: the ring is nine frames on; the sink takes the frame two behind its vsync.
        XCTAssertEqual(state.refresh(newestPublished: 20, masterAtVsync: 20, isComplete: complete), .present(18))
        XCTAssertEqual(state.lastSkipped, 8, "frames 10 to 17")
        XCTAssertEqual(state.skipped, 8)
    }

    func test_noSkipIsCountedAtTheFirstPresentAfterAResume() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 10, isComplete: complete), .present(8))
        XCTAssertEqual(state.refresh(newestPublished: 11, masterAtVsync: 11, isComplete: complete), .present(9))
        state.screenChanged(available: false)
        state.screenChanged(available: true)
        // Thirty frames went by while the screen was away: the pause is logged, not counted as skips.
        XCTAssertEqual(state.refresh(newestPublished: 40, masterAtVsync: 40, isComplete: complete), .present(38))
        XCTAssertEqual(state.lastSkipped, 0)
        XCTAssertTrue(state.lastPresentWasFirst, "the screen reports' baseline starts again")
        XCTAssertEqual(state.skipped, 0)
    }

    func test_aSlowerOutputCountsItsOwnFramesNotTicks() {
        // A 30 fps output on a 60 Hz master and a 60 Hz screen: every other refresh holds, by design.
        var state = running(ticksPerFrame: 2)
        state.screenMatchesOutput = false
        XCTAssertEqual(state.refresh(newestPublished: 20, masterAtVsync: 20, isComplete: complete), .present(18))
        XCTAssertEqual(state.refresh(newestPublished: 20, masterAtVsync: 21, isComplete: complete), .hold)
        XCTAssertEqual(state.refresh(newestPublished: 22, masterAtVsync: 22, isComplete: complete), .present(20))
        XCTAssertEqual(state.lastSkipped, 0, "the cadence skips nothing")
        XCTAssertEqual(state.refresh(newestPublished: 28, masterAtVsync: 28, isComplete: complete), .present(26))
        XCTAssertEqual(state.lastSkipped, 2, "frames 22 and 24 of the output, not four ticks")
        XCTAssertEqual(state.skipped, 2)
    }

    func test_aFrameLeftOnTheGPUAndPassedOverCountsAsSkipped() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 10, isComplete: complete), .present(8))
        // Frame 10 is still on the GPU at the next vsync but one: the refresh falls back to 9, then the next moves on to 11.
        XCTAssertEqual(state.refresh(newestPublished: 12, masterAtVsync: 12, isComplete: { $0 != 10 }), .present(9))
        XCTAssertEqual(state.lastSkipped, 0)
        XCTAssertEqual(state.refresh(newestPublished: 13, masterAtVsync: 13, isComplete: complete), .present(11))
        XCTAssertEqual(state.lastSkipped, 1, "frame 10 never showed")
    }

    func test_aSlipAsTwoClocksCrossIsOneRePresentOrOneSkip() {
        var state = running()
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 10, isComplete: complete), .present(8))
        // The screen ran a little fast: a refresh fell within the same master tick, so frame 8 shows twice.
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 10.4, isComplete: complete), .rePresent)
        XCTAssertEqual(state.refresh(newestPublished: 11, masterAtVsync: 11.4, isComplete: complete), .present(9))
        XCTAssertEqual(state.skipped, 0)
        XCTAssertEqual(state.rePresented, 1)
        // Then a little slow: two master ticks in one refresh, so frame 10 never shows.
        XCTAssertEqual(state.refresh(newestPublished: 13, masterAtVsync: 13.0, isComplete: complete), .present(11))
        XCTAssertEqual(state.skipped, 1)
        XCTAssertEqual(state.rePresented, 1)
    }

    // MARK: - Spec 4 §10 as corrected 2026-12-19 and 2026-12-21: two ticks behind the link's deadline

    /// The race that decided 16.7 or 33.3 ms: the render thread publishes tick k a millisecond after vsync k, and the
    /// link's call on the same vsync reads the ring before or after it. On the master's timeline both read the same
    /// position at the link's deadline, the next vsync, so both show the same frame, two ticks behind it, and the
    /// drawable is shown at the vsync after the deadline (Spec 4 §10 as corrected 2026-12-21).
    func test_aDisplayShowsTheFrameTwoTicksBehindWhicheverSideOfTheRaceItsFirstRefreshFalls() {
        let tickNs: Int64 = 16_666_667
        func vsyncNs(_ vsync: Int64) -> Int64 { 1_000_000_000 + vsync * tickNs }
        // The display link master: tick k's reference is the vsync after the one it is made on.
        func reference(_ tick: Int64) -> Int64 { vsyncNs(tick + 1) }
        func master(newest: Int64, deadline vsync: Int64) -> Double {
            DisplaySink.masterTick(atNs: vsyncNs(vsync), newestTick: newest, newestReferenceNs: reference(newest), masterRate: FrameRate(num: 60))
        }
        var masterFirst = running()
        var sinkFirst = running()
        // The call on vsync 10 has its deadline at vsync 11; tick 10 is published (master first) or not yet (sink first).
        XCTAssertEqual(master(newest: 10, deadline: 11), 10, accuracy: 1e-6)
        XCTAssertEqual(master(newest: 9, deadline: 11), 10, accuracy: 1e-6)
        XCTAssertEqual(masterFirst.refresh(newestPublished: 10, masterAtVsync: master(newest: 10, deadline: 11), isComplete: complete), .present(8))
        XCTAssertEqual(sinkFirst.refresh(newestPublished: 9, masterAtVsync: master(newest: 9, deadline: 11), isComplete: complete), .present(8))
        // And on from there, whichever way each vsync's race goes: the frame shown began two refreshes before the call.
        for vsync: Int64 in 11...40 {
            let newestA: Int64 = vsync % 3 == 0 ? vsync - 1 : vsync
            let newestB: Int64 = vsync % 2 == 0 ? vsync - 1 : vsync
            XCTAssertEqual(masterFirst.refresh(newestPublished: newestA, masterAtVsync: master(newest: newestA, deadline: vsync + 1), isComplete: complete),
                           .present(vsync - 2))
            XCTAssertEqual(sinkFirst.refresh(newestPublished: newestB, masterAtVsync: master(newest: newestB, deadline: vsync + 1), isComplete: complete),
                           .present(vsync - 2))
        }
        XCTAssertEqual(masterFirst.rePresented + masterFirst.skipped + sinkFirst.rePresented + sinkFirst.skipped, 0)
        // Present latency (Spec 4 §13): the vsync the drawable is shown at, a refresh after the deadline, less the
        // frame's reference: the call on vsync 40 shows frame 38 at vsync 42, 50 ms.
        XCTAssertEqual(DisplaySink.presentLatency(targetNs: vsyncNs(42), referenceNs: reference(38)), 3 * tickNs)
        // Read at the vsync the drawable is shown at instead, the frame would be 39, begun a single refresh before the
        // call: under load it is still on the GPU, as it was on Adam's screens on 2026-12-20.
        var atShown = running()
        XCTAssertEqual(atShown.refresh(newestPublished: 40, masterAtVsync: master(newest: 40, deadline: 42), isComplete: complete), .present(39))
    }

    /// A vsync timestamp's jitter, here up to a quarter of a tick either way, never moves the frame shown.
    func test_twoTicksBehindHoldsThroughVsyncJitter() {
        var state = running()
        let jitter: [Double] = [0.2, -0.24, 0.25, -0.1, 0.0, 0.18, -0.25, 0.07]
        for (index, offset) in jitter.enumerated() {
            let vsync = Int64(20 + index)
            XCTAssertEqual(state.refresh(newestPublished: vsync, masterAtVsync: Double(vsync) + offset, isComplete: complete), .present(vsync - 2))
        }
        XCTAssertEqual(state.rePresented, 0)
        XCTAssertEqual(state.skipped, 0)
    }

    /// A screen twice as fast as the tick shows each frame for two refreshes, the second a hold by design: the
    /// allowance is half its refresh, so a vsync's jitter on the half tick between frames never shows a frame early.
    func test_onAScreenTwiceAsFastEachFrameShowsForTwoRefreshes() {
        var state = running()
        state.screenMatchesOutput = false
        let jitter: [Double] = [0.1, -0.1, 0.08, -0.09, 0.0, 0.1, -0.1, 0.05]
        var actions: [DisplaySinkState.Action] = []
        for (index, offset) in jitter.enumerated() {
            let master = 20 + Double(index) * 0.5 + offset
            actions.append(state.refresh(newestPublished: Int64(master.rounded(.down)), masterAtVsync: master, allowance: 0.25, isComplete: complete))
        }
        XCTAssertEqual(actions, [.present(18), .hold, .present(19), .hold, .present(20), .hold, .present(21), .hold])
        XCTAssertEqual(state.rePresented, 0)
        XCTAssertEqual(state.skipped, 0)
    }

    /// The master's timeline ahead of what the render thread has published (it fell behind): the newest frame shows.
    /// A callback so late that the frame due has left the ring: the oldest frame still in it shows. A master position
    /// that isn't a number (a device's timestamp) shows the newest, never a trap.
    func test_whatTheRingHoldsBoundsTheFrameShown() {
        var ahead = running()
        XCTAssertEqual(ahead.refresh(newestPublished: 10, masterAtVsync: 15, isComplete: complete), .present(10))
        var late = running()
        XCTAssertEqual(late.refresh(newestPublished: 12, masterAtVsync: 10, isComplete: complete), .present(10))
        var nonsense = running()
        XCTAssertEqual(nonsense.refresh(newestPublished: 12, masterAtVsync: .nan, isComplete: complete), .present(12))
        XCTAssertEqual(nonsense.refresh(newestPublished: 13, masterAtVsync: -.infinity, isComplete: complete), .rePresent,
                       "the oldest frame in the ring, 11, is older than the one shown")
        var before = running()
        XCTAssertEqual(before.refresh(newestPublished: 0, masterAtVsync: 0, isComplete: complete), .rePresent,
                       "before the first frame is due: nothing shown yet, nothing counted")
        XCTAssertEqual(before.rePresented, 0)
    }

    /// "Allowing half a refresh of the screen, at most half a tick": in ticks, from the screen's refresh interval.
    func test_theAllowanceIsHalfARefreshAtMostHalfATick() {
        let sixty = FrameRate(num: 60)
        XCTAssertEqual(DisplaySink.allowance(intervalNs: 16_666_667, masterRate: sixty), 0.5, accuracy: 1e-6)
        XCTAssertEqual(DisplaySink.allowance(intervalNs: 8_333_333, masterRate: sixty), 0.25, accuracy: 1e-6, "a 120 Hz screen")
        XCTAssertEqual(DisplaySink.allowance(intervalNs: 16_683_350, masterRate: sixty), 0.5, "a 59.94 Hz screen: half a tick at most")
        XCTAssertEqual(DisplaySink.allowance(intervalNs: 16_683_350, masterRate: FrameRate(num: 30)), 0.25, accuracy: 1e-3,
                       "a 30 Hz master's tick is two refreshes")
        XCTAssertEqual(DisplaySink.allowance(intervalNs: 0, masterRate: sixty), 0.5, "no interval: half a tick")
    }

    // MARK: - Spec 4 §10 as corrected 2026-12-19: the oldest frame in the ring is the slot written next

    /// Every field of a tick's frame made from its tick, so a frame read half from one tick and half from another shows.
    private static func frame(_ tick: Int64) -> CompletedFrame {
        CompletedFrame(tick: tick, stack: TextureHandle(rawValue: Int32(tick % 1_000)), second: .stack(TextureHandle(rawValue: Int32(tick % 999))),
                       mix: Float(tick % 512), destination: Int(tick % 997), receipt: EncodeReceipt(tick: tick, token: tick * 3),
                       referenceNs: tick * 7 + 1)
    }

    func test_aSlotTheRenderThreadHasBegunToRewriteReadsAsGone() {
        let ring = FrameRing()
        for tick: Int64 in 10...12 { ring.publish(Self.frame(tick)) }
        XCTAssertEqual(ring.frame(forTick: 10), Self.frame(10), "two before the newest, still whole")
        ring.mark(13)   // the render thread has begun writing tick 13 into 10's slot
        XCTAssertNil(ring.frame(forTick: 10), "never half of one tick and half of another")
        XCTAssertEqual(ring.frame(forTick: 11), Self.frame(11), "the other slots are untouched")
        XCTAssertEqual(ring.newest, Self.frame(12))
        ring.write(Self.frame(13))
        XCTAssertEqual(ring.newest, Self.frame(13))
        XCTAssertNil(ring.frame(forTick: 10))
    }

    /// The render thread publishing as fast as it can while a sink reads the three frames in the ring, the oldest
    /// of them the slot written next: every frame read is whole.
    func test_aFrameReadAsItsSlotIsRewrittenIsNeverTorn() {
        let ring = FrameRing()
        ring.publish(Self.frame(0))
        let last: Int64 = 400_000
        let writer = Thread {
            for tick in 1...last { ring.publish(DisplayRefreshTests.frame(tick)) }
        }
        writer.start()
        var whole = 0
        var gone = 0
        var torn = 0
        while (ring.newest?.tick ?? 0) < last {
            guard let newest = ring.newest?.tick else { continue }
            for behind: Int64 in 0...2 {
                guard let read = ring.frame(forTick: max(0, newest - behind)) else {
                    gone += 1
                    continue
                }
                if read == Self.frame(read.tick) { whole += 1 } else { torn += 1 }
            }
        }
        XCTAssertEqual(torn, 0, "whole \(whole), gone \(gone)")
        XCTAssertGreaterThan(whole, 0, "gone \(gone)")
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

    /// Spec 4 §10 and §13 as corrected 2026-12-20 and 2026-12-21 — the link calls two refreshes before the vsync its
    /// drawable is shown at, with that vsync's time and its deadline, the vsync between (as the link did on Adam's
    /// V247Y E: 0.67 ms after a vsync, its deadline the next, the drawable shown at the one after). The master is read
    /// at the deadline; the call's lateness counts from the vsync a refresh before the deadline; a refresh macOS had
    /// no drawable for is a gap of two refreshes between the vsyncs two calls' drawables are shown at; and a second
    /// call for one vsync is marked, to do nothing.
    func test_aLinksCallIsTimedFromItsDeadline() {
        let vsync: Int64 = 16_666_667
        let deadline: Int64 = 1_033_333_334
        let shownAt = deadline + vsync
        let wake: Int64 = 1_017_336_667   // 0.67 ms after the vsync before the deadline
        // The first call: nothing before it to count from.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: wake, deadlineNs: deadline, presentationNs: shownAt, previousPresentationNs: 0, intervalNs: vsync),
                       DisplaySink.LinkCall(lateNs: 670_000, missedVsyncs: 0, sameVsync: false, masterAtNs: deadline))
        // On every refresh: no vsync passed without a call.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: wake + vsync, deadlineNs: deadline + vsync, presentationNs: shownAt + vsync,
                                            previousPresentationNs: shownAt, intervalNs: vsync),
                       DisplaySink.LinkCall(lateNs: 670_000, missedVsyncs: 0, sameVsync: false, masterAtNs: deadline + vsync))
        // macOS had no drawable for one refresh: the link didn't call for it, and the next call counts it.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: wake + 3 * vsync, deadlineNs: deadline + 3 * vsync, presentationNs: shownAt + 3 * vsync,
                                            previousPresentationNs: shownAt + vsync, intervalNs: vsync).missedVsyncs, 1)
        // A second call for a vsync already handled, on its time or within its jitter.
        XCTAssertTrue(DisplaySink.linkCall(wakeNs: wake + vsync, deadlineNs: deadline + vsync, presentationNs: shownAt + vsync,
                                           previousPresentationNs: shownAt + vsync, intervalNs: vsync).sameVsync)
        XCTAssertTrue(DisplaySink.linkCall(wakeNs: wake + vsync, deadlineNs: deadline + vsync, presentationNs: shownAt + vsync + 100_000,
                                           previousPresentationNs: shownAt + vsync, intervalNs: vsync).sameVsync)
        // Called ahead of the vsync before the deadline: never negative.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: 1_016_000_000, deadlineNs: deadline, presentationNs: shownAt, previousPresentationNs: 0,
                                            intervalNs: vsync).lateNs, 0)
        // Jitter in the vsync times is not a missed vsync.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: wake + vsync, deadlineNs: deadline + vsync, presentationNs: shownAt + vsync + 900_000,
                                            previousPresentationNs: shownAt, intervalNs: vsync).missedVsyncs, 0)
        // No deadline given: the vsync a refresh before the one the drawable is shown at stands for it.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: wake, deadlineNs: 0, presentationNs: shownAt, previousPresentationNs: 0, intervalNs: vsync),
                       DisplaySink.LinkCall(lateNs: 670_000, missedVsyncs: 0, sameVsync: false, masterAtNs: deadline))
        // Times that aren't times (a device's numbers) count nothing, are late by nothing, and read no master.
        XCTAssertEqual(DisplaySink.linkCall(wakeNs: wake, deadlineNs: 0, presentationNs: 0, previousPresentationNs: shownAt, intervalNs: vsync),
                       DisplaySink.LinkCall(lateNs: 0, missedVsyncs: 0, sameVsync: false, masterAtNs: 0))
    }

    /// Spec 4 §10 as corrected 2026-12-20, checked where drawables are taken, since a display link needs a screen
    /// and a test opens none: nothing in the engine asks a layer for a drawable, which waits for one, and the display
    /// sink's drawables come from a `CAMetalDisplayLink` with a frame latency of one.
    func test_noDisplayWaitsForADrawable() throws {
        let root = EngineFixtures.repoRoot.appendingPathComponent("engine/OEngine")
        var asks: [String] = []
        var links: [String] = []
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                if trimmed.contains("nextDrawable(") { asks.append(url.lastPathComponent + ": " + trimmed) }
                if trimmed.contains("CAMetalDisplayLink(metalLayer:") || trimmed.contains("preferredFrameLatency = 1") {
                    links.append(url.lastPathComponent)
                }
            }
        }
        XCTAssertEqual(asks, [], "a drawable asked of a layer")
        XCTAssertEqual(links, ["DisplaySink.swift", "DisplaySink.swift"], "the sink's link, with a frame latency of one")
    }

    /// The screen's refresh, from its current mode's rate (59.94 Hz when it runs at 59.94), else the fastest macOS
    /// reports for it, else 60 Hz: the link hands no interval of its own.
    func test_aScreensRefreshComesFromItsModeThenItsFastestRate() {
        XCTAssertEqual(DisplaySink.refreshRate(modeRate: 60_000.0 / 1_001.0, maximumFramesPerSecond: 60), 60_000.0 / 1_001.0, accuracy: 1e-9)
        XCTAssertEqual(DisplaySink.refreshRate(modeRate: 0, maximumFramesPerSecond: 120), 120, "a built-in screen reports no mode rate")
        XCTAssertEqual(DisplaySink.refreshRate(modeRate: .nan, maximumFramesPerSecond: 0), 60, "nothing reported: 60 Hz")
        XCTAssertEqual(DisplaySink.intervalNs(rate: 60_000.0 / 1_001.0), 16_683_333)
        XCTAssertEqual(DisplaySink.intervalNs(rate: 60), 16_666_667)
        XCTAssertEqual(DisplaySink.intervalNs(rate: 0), 16_666_667, "never a division by zero")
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
