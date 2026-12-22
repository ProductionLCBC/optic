import XCTest
import AVFoundation
import CoreMedia
import OCore
@testable import OEngine

/// Spec 4 §16, Recovery — "Each row of section 12 is simulated in the harness
/// and produces the documented response and log line." Rows that need a
/// card, a screen or an audio device are covered by their sink's own state
/// tests; memory pressure and thermal state only log.
final class RecoveryTests: XCTestCase {
    /// "Decoder error on a frame: Skip the frame, repeat the previous, count
    /// it; after 10 consecutive errors, hold the last frame, mark the instance
    /// missing, log once."
    func test_decoderErrorsAreCountedAndTenInARowHoldTheLastFrame() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.h264)
        let log = EngineLog(category: "test-recovery")
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil, demuxer: GarbageAfterDemuxer(goodSamples: 3), log: log)
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady })
        XCTAssertTrue(waitUntil(15) { source.isFailed }, "ten bad frames in a row mark the instance failed")
        XCTAssertGreaterThanOrEqual(source.decodeErrors, 10)
        var picked = PickedFrame()
        _ = source.pick(mediaTimeMs: 0, into: &picked)
        XCTAssertNotEqual(source.pick(mediaTimeMs: 5000, into: &picked), .nothing, "the last good frame holds")
        XCTAssertTrue(log.contains("10 consecutive errors"), log.recent.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(log.recent.filter { $0.message.contains("10 consecutive errors") }.count, 1, "logged once")
    }

    /// "Frame not ready at tick: Repeat the previous channel texture; count videoRepeat for that channel." As
    /// corrected 2026-12-15: "no frame after the one shown is decoded, though the one shown has run its duration".
    func test_frameNotReadyRepeatsAndCountsVideoRepeat() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        engine.send("channel 1 write media \(EngineFixtures.dawn)")
        engine.tick()
        let source = try XCTUnwrap(engine.fakeSources?.liveSources.first)
        source.framesMs = [0]   // only the first frame is decoded, and the next is due a 30th of a second in
        engine.tick(count: 8)
        let records = engine.drainMetrics()
        XCTAssertEqual(records.last?.videoRepeat, [1], "channel 1 repeated a late frame")
        XCTAssertGreaterThan(engine.renderLoop.totalRepeats, 0)
        XCTAssertEqual(engine.lastPlan?.channelPasses.count, 1, "the pass still runs; the previous frame is sampled again")
    }

    /// Spec 4 §6 as corrected 2026-12-15 — "A frame shown on more than one tick because the clip's rate is slower
    /// than the tick's ... is the clip's own cadence and not counted": a 30 fps clip decoded ahead on a 60 Hz tick.
    func test_aSlowerClipsCadenceCountsNoVideoRepeat() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        engine.send("channel 1 write media \(EngineFixtures.dawn)")
        engine.tick()
        let source = try XCTUnwrap(engine.fakeSources?.liveSources.first)
        source.framesMs = (0..<60).map { Double($0) * 1000 / 30 }   // two seconds of frames, decoded ahead
        engine.tick(count: 30)
        let records = engine.drainMetrics()
        XCTAssertFalse(records.isEmpty)
        XCTAssertTrue(records.allSatisfy { $0.videoRepeat.isEmpty }, "no tick counted the cadence as a repeat")
        XCTAssertEqual(engine.renderLoop.totalRepeats, 0)
    }

    /// "Render thread misses a tick: Sinks present or re-schedule their last frame; count tickMissed."
    func test_sinkRePresentsWhenNoNewFrameArrived() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        engine.tick(count: 2)
        let sink = try XCTUnwrap(engine.sinks[1])
        XCTAssertEqual(sink.rePresentCount, 0)
        sink.present(now: engine.clock.now().advanced(by: 16_000_000))   // a refresh with nothing new
        XCTAssertEqual(sink.rePresentCount, 1)
        var records: [PresentRecord] = []
        sink.presents.drain { records.append($0) }
        XCTAssertEqual(records.last?.rePresented, true)
        let late = engine.livenessReading()
        XCTAssertEqual(Watchdog.check(late), [])
        var reading = late
        // Sink 1 refreshed 16 ms after the tick, so four ticks on it is past the two-and-a-half-tick sink rule too.
        reading.now = reading.now.advanced(by: 4 * reading.tickNanoseconds)
        XCTAssertEqual(Watchdog.check(reading).count, 3, "a render thread silent for four ticks is reported, and both sinks that waited on it")
    }

    /// "Metal device lost or command buffer error: Hold last frames on every
    /// sink from CPU copies ...; rebuild pipelines and heaps; resume; log as a
    /// severe event."
    func test_gpuErrorRebuildsPipelinesAndHoldsTheLastFrame() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        let backend = try XCTUnwrap(engine.recording)
        engine.tick(count: 2)
        let sink = try XCTUnwrap(engine.sinks[1])
        let presentedBefore = sink.presentedFrames.count
        backend.failNextCompletion = true
        engine.tick()   // this tick's work fails
        XCTAssertEqual(sink.presentedFrames.count, presentedBefore, "the failed frame is not presented; the previous one holds")
        engine.tick()   // the render thread sees the failure at its next tick
        XCTAssertEqual(engine.renderLoop.gpuFailures, 1)
        engine.tick()   // and the control side recovers when it builds the next plan
        XCTAssertEqual(backend.rebuilds, 1)
        XCTAssertEqual(engine.engine.recoveries, 1)
        XCTAssertEqual(engine.engine.watchdog.recoveries, 1)
        XCTAssertTrue(engine.log.recent.contains { $0.level == .severe && $0.message.contains("rebuilt") })
        engine.tick()
        XCTAssertGreaterThan(sink.presentedFrames.count, presentedBefore, "and presentation resumes")
    }

    /// "Display disconnected: Pause that sink, keep its ring; resume at the configured mode when it returns."
    func test_displaySinkStatePausesAndResumes() {
        var state = DisplaySinkState()
        let allComplete: (Int64) -> Bool = { _ in true }
        XCTAssertEqual(state.refresh(newestPublished: 2, masterAtVsync: 3, isComplete: allComplete), .skip, "stopped sinks do nothing")
        state.phase = .running
        XCTAssertEqual(state.refresh(newestPublished: 2, masterAtVsync: 3, isComplete: allComplete), .present(1),
                       "two ticks before the vsync it presents for")
        XCTAssertEqual(state.refresh(newestPublished: 2, masterAtVsync: 3, isComplete: allComplete), .rePresent,
                       "no master time passed: the same frame again")
        state.screenChanged(available: false)
        XCTAssertEqual(state.phase, .paused)
        XCTAssertEqual(state.refresh(newestPublished: 3, masterAtVsync: 4, isComplete: allComplete), .skip, "paused: the ring is kept, nothing is presented")
        state.screenChanged(available: true)
        XCTAssertEqual(state.phase, .running)
        XCTAssertEqual(state.refresh(newestPublished: 3, masterAtVsync: 4, isComplete: allComplete), .present(2))
        XCTAssertEqual(state.presented, 2)
        XCTAssertEqual(state.rePresented, 1)
    }

    /// Spec 4 §10 as corrected 2026-12-19 — "presents the frame two master
    /// ticks before the vsync it presents for", so neither the race between
    /// the sink's callback and the render thread on the same vsync nor the
    /// moment it started decides what shows; "if the due frame is still on the
    /// GPU the callback falls back to the newest completed frame before it";
    /// nothing new due is a re-present (Spec 4 §13) on a matched screen and a
    /// hold on a faster one.
    func test_displaySinkRefreshIsTwoTicksBehindAndDeterministic() {
        var state = DisplaySinkState()
        state.phase = .running
        // The render thread publishes tick k a little after vsync k, made for vsync k + 1; the GPU finishes later still.
        var completeThrough: Int64 = 9
        let complete: (Int64) -> Bool = { $0 <= completeThrough }
        // The callback on vsync 10, presenting for 11, after the render thread: 10 is published and on the GPU; 8 is shown.
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 10, isComplete: complete), .present(8))
        // Vsync 11, before the render thread: newest is still 10; where the master stands at 12 makes 9 due.
        completeThrough = 10
        XCTAssertEqual(state.refresh(newestPublished: 10, masterAtVsync: 11, isComplete: complete), .present(9))
        // Vsync 12, after it; the GPU has fallen behind, and 11 is still on it.
        XCTAssertEqual(state.refresh(newestPublished: 12, masterAtVsync: 12, isComplete: complete), .present(10))
        // Vsync 13: the frame due (11) is still on the GPU, and the one before it was shown: it stays, counted.
        XCTAssertEqual(state.refresh(newestPublished: 13, masterAtVsync: 13, isComplete: complete), .rePresent)
        XCTAssertEqual(state.rePresented, 1)
        // Vsync 14: it caught up; 12 is due and complete, and 11 never showed.
        completeThrough = 13
        XCTAssertEqual(state.refresh(newestPublished: 14, masterAtVsync: 14, isComplete: complete), .present(12))
        XCTAssertEqual(state.lastSkipped, 1)
        // The sink's thread was starved for six vsyncs: it catches up to two behind.
        completeThrough = 20
        XCTAssertEqual(state.refresh(newestPublished: 20, masterAtVsync: 20, isComplete: complete), .present(18))
        // Unlocked drift, the screen faster than the master: a vsync within the same master tick is a re-present.
        XCTAssertEqual(state.refresh(newestPublished: 20, masterAtVsync: 20.4, isComplete: complete), .rePresent)
        XCTAssertEqual(state.refresh(newestPublished: 21, masterAtVsync: 21.0, isComplete: complete), .present(19))
        XCTAssertEqual(state.presented, 6)
        XCTAssertEqual(state.rePresented, 2)

        // A 30p output on a 60 Hz screen: every other refresh holds, uncounted.
        var slow = DisplaySinkState()
        slow.phase = .running
        slow.ticksPerFrame = 2
        slow.screenMatchesOutput = false
        XCTAssertEqual(slow.refresh(newestPublished: 10, masterAtVsync: 10, isComplete: complete), .present(8))
        XCTAssertEqual(slow.refresh(newestPublished: 10, masterAtVsync: 11, isComplete: complete), .hold)
        XCTAssertEqual(slow.refresh(newestPublished: 12, masterAtVsync: 12, isComplete: complete), .present(10))
        XCTAssertEqual(slow.refresh(newestPublished: 12, masterAtVsync: 13, isComplete: complete), .hold)
        XCTAssertEqual(slow.rePresented, 0)
    }

    /// Spec 4 §10 as corrected 2026-12-19 — "a master on another clock"
    /// read on the master's own timeline; Spec 4 §2 — on a display not the
    /// master, drift "shows up as one repeated or skipped frame every few
    /// minutes". Ten minutes of a confidence screen at 60 Hz beside a card
    /// master 100 ppm slower, then 100 ppm faster: the clocks cross every 2.8
    /// minutes, and each crossing costs one repeat (the screen faster) or one
    /// skip (the card faster), never a stretch of every other frame shown twice
    /// as the runs of 2026-11-30 had.
    func test_aScreenBesideACardMasterSlipsOnceAsTheClocksCross() {
        func run(ppm: Double) -> (rePresented: Int64, skipped: Int64) {
            var state = DisplaySinkState()
            state.phase = .running
            let vsyncNs = 1_000_000_000.0 / 60
            let tickNs = vsyncNs * (1 + ppm * 1e-6)
            let firstTickNs = 3_000_000.0
            // A card master: a tick's reference is the card's frame boundary it starts on (Spec 4 §2).
            func reference(_ tick: Int64) -> Double { firstTickNs + Double(tick) * tickNs }
            for vsync in 1...36_000 {
                let now = Double(vsync) * vsyncNs
                // A tick's frame is published a millisecond after its reference.
                let newest = Int64(((now - 1_000_000 - firstTickNs) / tickNs).rounded(.down))
                // The callback presents for the next vsync.
                let master = DisplaySink.masterTick(atNs: Int64(now + vsyncNs), newestTick: newest, newestReferenceNs: Int64(reference(newest)),
                                                    masterRate: FrameRate(num: 60))
                // Every second tick also draws the previews (30 a second), so frames finish 1.5 and 5.5 ms after their tick in turn.
                _ = state.refresh(newestPublished: newest, masterAtVsync: master) { reference($0) + ($0 % 2 == 0 ? 1_500_000 : 5_500_000) <= now }
            }
            return (state.rePresented, state.skipped)
        }
        let cardSlower = run(ppm: 100)
        XCTAssertEqual(cardSlower.skipped, 0)
        XCTAssertTrue((3...4).contains(cardSlower.rePresented), "\(cardSlower)")
        let cardFaster = run(ppm: -100)
        XCTAssertEqual(cardFaster.rePresented, 0)
        XCTAssertTrue((3...4).contains(cardFaster.skipped), "\(cardFaster)")
    }

    /// Spec 4 §10 — a display frame is ready once its tick's channel and stack
    /// passes are, whatever the tick's sink buffer (a card's 4K encode, the
    /// previews) is still doing: beside a card at 2160p30 the confidence
    /// screen waited on that buffer and repeated on every tick the card was due.
    func test_aDisplayFrameIsReadyWithoutWaitingForTheCardsEncode() throws {
        let backend = try MetalHarness.backend()
        let device = backend.device
        guard let event = device.makeSharedEvent(), let held = device.makeCommandQueue(), let queue = device.makeCommandQueue(),
              let stack = queue.makeCommandBuffer(), let sink = held.makeCommandBuffer() else { throw XCTSkip("no command queue") }
        stack.commit()
        stack.waitUntilCompleted()
        sink.encodeWaitForEvent(event, value: 1)   // the card's encode, still running
        sink.commit()
        defer {
            event.signaledValue = 1
            sink.waitUntilCompleted()
        }
        var slot = ReceiptSlot(token: 9001)
        slot.stack = stack
        slot.sink = sink
        XCTAssertNotEqual(sink.status, .completed)
        XCTAssertTrue(MetalBackend.picturesReady(in: slot), "the display draws from the stack texture, which is done")

        guard let channel = held.makeCommandBuffer() else { throw XCTSkip("no command buffer") }
        channel.encodeWaitForEvent(event, value: 1)
        channel.commit()
        var waiting = ReceiptSlot(token: 9002)
        waiting.channel = channel
        waiting.stack = stack
        XCTAssertFalse(MetalBackend.picturesReady(in: waiting), "a channel pass still running is still the display's to wait for")
    }

    func test_theMasterTickIsReadFromAFramesReference() {
        XCTAssertEqual(DisplaySink.masterTick(atNs: 1_010_000_000, newestTick: 600, newestReferenceNs: 1_000_000_000, masterRate: FrameRate(num: 60)),
                       600.6, accuracy: 1e-9)
    }

    /// Spec 4 §12 — before the first tick, build or present there is nothing to have missed.
    func test_watchdogIgnoresWhatHasNotStarted() {
        let tick: Int64 = 16_666_667
        let fresh = LivenessReading(now: MonotonicTime(nanoseconds: 1_000_000_000_000), tickNanoseconds: tick,
                                    lastPlanConsumed: MonotonicTime(nanoseconds: 0), lastPlanBuilt: MonotonicTime(nanoseconds: 0),
                                    sinkLastPresent: [1: MonotonicTime(nanoseconds: 0)], queues: [])
        XCTAssertEqual(Watchdog.check(fresh), [])
    }

    /// "DeckLink card unplugged or mode unsupported: Pause that sink" — and with
    /// the stub, unavailable from the start; the engine runs on.
    func test_deckLinkUnavailableLeavesTheSinkPaused() throws {
        let backend = try MetalHarness.backend()
        let log = EngineLog(category: "test-decklink")
        let sink = DeckLinkSink(output: 2, persistentID: "decklink:none", format: VideoFormat(width: 1920, height: 1080, rate: .fps60), audioChannels: 2,
                                backend: backend, log: log)
        XCTAssertNoThrow(try sink.start())
        XCTAssertEqual(sink.currentPhase, DeckLinkSink.sdkAvailable ? sink.currentPhase : .unavailable)
        XCTAssertTrue(log.contains("unavailable") || DeckLinkSink.sdkAvailable)
        XCTAssertEqual(sink.scheduleAudio([0, 0], frames: 1, streamTime: 0), 0, "nothing is scheduled on an unavailable card")
        sink.stop()
        XCTAssertEqual(sink.currentPhase, .stopped)
    }

    /// "Media file disappears mid-play: Hold the last frame; mark missing; the next write replaces it."
    func test_mediaVanishingHoldsTheLastFrameAndMarksTheSourceFailed() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.h264Loop)
        let log = EngineLog(category: "test-recovery")
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: true, device: nil, demuxer: VanishingDemuxer(), log: log)
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady })
        // Play through the clip so the decoder reaches the loop point and tries to reopen the file.
        var picked = PickedFrame()
        for tick in 0...75 {
            _ = waitUntil(2) { source.queueDepth > 0 || source.isFailed }
            _ = source.pick(mediaTimeMs: Double(tick) * 1000 / 60, into: &picked)
        }
        XCTAssertTrue(waitUntil(15) { source.isFailed }, "the reader cannot reopen the file at the loop")
        XCTAssertNotEqual(source.pick(mediaTimeMs: 2500, into: &picked), .nothing, "the last frame holds")
        XCTAssertTrue(log.contains("cannot reopen"))
    }

    /// "Control thread stalls: ... watchdog logs after 500 ms" and the plan is reused: Spec 4 §3.
    func test_controlStallIsReportedByTheWatchdog() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        engine.tick(count: 2)
        engine.stallControl(ticks: 40)
        engine.tick(count: 40)
        let reading = engine.livenessReading()
        let findings = Watchdog.check(reading)
        XCTAssertTrue(findings.contains { if case .controlThreadStalled = $0 { return true } else { return false } }, "\(findings)")
        XCTAssertTrue(engine.drainMetrics().suffix(40).allSatisfy(\.planReused))
        engine.engine.watchdog.record(findings)
        XCTAssertTrue(engine.log.contains("control thread built no plan"))
    }
}

/// A demuxer that hands over a few real samples, then garbage with a valid
/// format description, so the decoder reports errors.
final class GarbageAfterDemuxer: Demuxer, @unchecked Sendable {
    let name = "garbage"
    let goodSamples: Int
    private let inner = AVAssetReaderDemuxer()

    init(goodSamples: Int) {
        self.goodSamples = goodSamples
    }

    func open(_ url: URL, startMs: Double) throws -> any DemuxSession {
        GarbageSession(inner: try inner.open(url, startMs: startMs), goodSamples: goodSamples)
    }

    final class GarbageSession: DemuxSession, @unchecked Sendable {
        let inner: any DemuxSession
        let goodSamples: Int
        var delivered = 0
        var format: CMFormatDescription?

        init(inner: any DemuxSession, goodSamples: Int) {
            self.inner = inner
            self.goodSamples = goodSamples
        }

        var description: DemuxedStream { inner.description }

        func nextVideoSample() -> CompressedSample? {
            guard let sample = inner.nextVideoSample() else { return nil }
            delivered += 1
            guard delivered > goodSamples else { return sample }
            // Replace the bytes with noise but keep the timing and format.
            guard CFGetTypeID(sample.payload as CFTypeRef) == CMSampleBufferGetTypeID() else { return sample }
            let original = sample.payload as! CMSampleBuffer
            guard let format = CMSampleBufferGetFormatDescription(original) else { return sample }
            var block: CMBlockBuffer?
            let length = 256
            guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
                                                     offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block) == noErr, let block else { return sample }
            var noise = (0..<length).map { _ in UInt8.random(in: 0...255) }
            noise[0] = 0
            noise[1] = 0
            noise[2] = 0
            noise[3] = 1
            _ = noise.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) }
            var timing = CMSampleTimingInfo(duration: CMSampleBufferGetDuration(original), presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(original),
                                            decodeTimeStamp: CMSampleBufferGetDecodeTimeStamp(original))
            var sizes = length
            var garbage: CMSampleBuffer?
            guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                            sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sizes, sampleBufferOut: &garbage) == noErr,
                  let garbage else { return sample }
            return CompressedSample(presentationMs: sample.presentationMs, durationMs: sample.durationMs, isKeyframe: false, payload: garbage)
        }

        func close() { inner.close() }
    }
}

/// A demuxer whose file "vanishes": the first open works, every later open fails.
final class VanishingDemuxer: Demuxer, @unchecked Sendable {
    let name = "vanishing"
    private let inner = AVAssetReaderDemuxer()
    private var opens = 0
    private let lock = NSLock()

    func open(_ url: URL, startMs: Double) throws -> any DemuxSession {
        lock.lock()
        opens += 1
        let first = opens == 1
        lock.unlock()
        guard first else { throw DemuxError.cannotStart("file vanished") }
        return try inner.open(url, startMs: startMs)
    }
}
