import XCTest
import AVFoundation
import ImageIO
import OCore
@testable import OEngine

/// Spec 4 §6 — the video file source: trims, loops, layouts, the queue, end
/// of media; Spec 4 §16, Frame selection — "a loop with a pre-rolled second
/// reader shows no gap". The clips are synthetic (FixtureMedia): every frame
/// carries its index in bars the test reads back from the decoded buffer.
final class VideoSourceTests: XCTestCase {
    func open(_ clip: FixtureMedia.Clip, inMs: Double = 0, outMs: Double? = nil, loop: Bool = false, device: Bool = false) throws -> VideoFileSource {
        let url = try ClipFixtures.url(for: clip)
        let source = VideoFileSource(url: url, inMs: inMs, outMs: outMs, loop: loop, device: device ? MTLCreateSystemDefaultDevice() : nil,
                                     log: EngineLog(category: "test-video"))
        source.start()
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed }, "the first frame arrives")
        XCTAssertFalse(source.isFailed, "decoding started")
        return source
    }

    /// Pick at `ms` and read the frame index from the displayed buffer.
    func index(_ source: VideoFileSource, at ms: Double) -> (PickResult, Int?) {
        var picked = PickedFrame()
        let result = source.pick(mediaTimeMs: ms, into: &picked)
        guard let buffer = source.queue.displayedFrame?.pixelBuffer else { return (result, nil) }
        return (result, FixtureMedia.frameIndex(in: buffer))
    }

    func test_theFirstFrameIsFrameZeroAndFramesFollowMediaTime() throws {
        let source = try open(ClipFixtures.h264)
        defer { source.release() }
        XCTAssertEqual(source.layout, .nv12)
        XCTAssertEqual(source.size, PixelSize(width: 320, height: 180))
        XCTAssertEqual(index(source, at: 0).1, 0)
        // Half a second in at 30 fps is frame 15; let the decoder catch up as the queue drains.
        var seen: [Int] = []
        var holds = 0
        var repeats = 0
        for tick in 0...60 {
            let ms = Double(tick) * 1000 / 60
            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
            let (result, frame) = index(source, at: ms)
            if result == .held { holds += 1 }
            if result == .repeated { repeats += 1 }
            if let frame { seen.append(frame) }
        }
        XCTAssertEqual(seen.last, 30, "one second in is frame 30")
        XCTAssertEqual(seen, seen.sorted(), "frames never go backwards")
        // Spec 4 §6 as corrected 2026-12-15 — the clip's cadence holds a frame about every other tick, uncounted.
        XCTAssertGreaterThan(holds, 20, "a 30 fps clip on a 60 Hz tick holds about every other tick")
        XCTAssertEqual(repeats, 0, "the decoder kept ahead, so no frame was late")
        XCTAssertEqual(source.queue.repeats, 0)
        XCTAssertEqual(source.decodeErrors, 0)
    }

    func test_inPointTrimDropsTheFramesBeforeIt() throws {
        let source = try open(ClipFixtures.h264LongGOP, inMs: 1500)
        defer { source.release() }
        XCTAssertEqual(index(source, at: 1500).1, 45, "the pre-roll decoded from the keyframe and dropped the frames before the in-point")
        XCTAssertGreaterThanOrEqual(source.queue.displayedFrame?.presentationMs ?? 0, 1500)
    }

    /// Spec 4 §6 as corrected 2026-12-07, Trims — "A write starts on the first frame that starts at or after its
    /// in-point and shows no frame that starts at or after its out-point, to the millisecond". At 30 fps frame 46 starts at 1533.33 ms and frame 47 at 1566.67 ms: an
    /// in-point at 1533, frame 46's start rounded down to the millisecond, starts on frame 46 and one at 1534 on 47;
    /// an out-point at 1566, frame 47's start rounded down, ends on frame 46 and one at 1567 on 47. Area 26's
    /// inspector stores In and Out so, as frame boundaries rounded down to the millisecond.
    func test_aTrimStartsOnTheFirstFrameAtOrAfterItsInAndShowsNoneFromItsOut() throws {
        for (inMs, first) in [(1533.0, 46), (1534.0, 47)] {
            let source = try open(ClipFixtures.h264LongGOP, inMs: inMs)
            let shown = indicesPerTick(source, ticks: 4, startMs: inMs)
            source.release()
            XCTAssertEqual(shown.compactMap { $0 }.first, first, "in \(Int(inMs)): \(shown)")
        }
        for (outMs, last) in [(1566.0, 46), (1567.0, 47)] {
            let source = try open(ClipFixtures.h264LongGOP, inMs: 1400, outMs: outMs)
            let shown = indicesPerTick(source, ticks: 20, startMs: 1400)
            source.release()
            XCTAssertEqual(shown.compactMap { $0 }.first, 42, "out \(Int(outMs)): in at frame 42's start")
            XCTAssertEqual(shown.compactMap { $0 }.max(), last, "out \(Int(outMs)): \(shown)")
            XCTAssertEqual(shown.last, last, "out \(Int(outMs)): the last frame holds")
        }
    }

    func test_outPointEndsTheStream() throws {
        let source = try open(ClipFixtures.h264, outMs: 500)
        defer { source.release() }
        var last: Int?
        for tick in 0...40 {
            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
            if let f = index(source, at: Double(tick) * 1000 / 60).1 { last = f }
        }
        XCTAssertEqual(last, 14, "the last frame before the out-point holds")
        XCTAssertTrue(waitUntil(5) { source.queue.isEnded })
    }

    func test_loopShowsNoGap() throws {
        let source = try open(ClipFixtures.h264Loop, loop: true)
        defer { source.release() }
        var nothing = 0
        var indices: [Int] = []
        for tick in 0...150 {   // 2.5 s over a 1 s loop
            let ms = Double(tick) * 1000 / 60
            _ = waitUntil(2) { source.queueDepth > 0 }
            let (result, frame) = index(source, at: ms)
            if result == .nothing { nothing += 1 }
            if let frame { indices.append(frame) }
        }
        XCTAssertEqual(nothing, 0, "a looping clip always has a frame")
        XCTAssertGreaterThanOrEqual(source.loops, 2)
        XCTAssertEqual(indices.last, 15, "2.5 s into a 1 s loop is frame 15 of the third pass")
        XCTAssertTrue(indices.contains(29) && indices.contains(0), "the loop went through the out-point and back to the in-point")
    }

    /// Adam's try of 2026-11-24 — a clip looping back to an in point froze for about 0.2 s at every wrap: the reader
    /// waiting at the in point decoded its run from the keyframe only when the out point came, while the queue's six
    /// frames played out. Spec 4 §6 — "Seamless loops need the in-point ready before the out-point arrives." Read in
    /// real time, as the render thread reads, without waiting on the decoder.
    func test_aLoopBackToAnInPointMidGOPShowsNoFreeze() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["CI"] != nil, "read in real time: hosted CI's machines keep no time")
        let url = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        // In at 1.5 s, out at 2 s: each pass decodes 45 frames from the keyframe at 0 before its first, here 6 ms each.
        let source = VideoFileSource(url: url, inMs: 1500, outMs: 2000, loop: true, device: nil,
                                     demuxer: SlowPrerollDemuxer(msPerSample: 6), log: EngineLog(category: "test-video"))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady }, "the first frame arrives")
        _ = waitUntil(5) { source.queueDepth >= 5 }
        var runs: [Int] = []   // how many ticks each frame stayed up
        var last: Int?
        var run = 0
        let start = Date()
        for tick in 0..<150 {
            let wait = start.addingTimeInterval(Double(tick) / 60).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            let frame = index(source, at: 1500 + Double(tick) * 1000 / 60).1
            if frame == last {
                run += 1
            } else {
                if last != nil { runs.append(run) }
                run = 1
                last = frame
            }
        }
        XCTAssertGreaterThanOrEqual(source.loops, 4)
        XCTAssertLessThanOrEqual(runs.max() ?? 0, 3, "a 30 fps frame stays up two ticks, three at a clock's edge; a freeze stays longer: \(runs)")
    }

    func test_everyCodecDecodesToItsNativeLayout() throws {
        let expectations: [(FixtureMedia.Clip, SourceLayout)] = [
            (ClipFixtures.hevc, .nv12),
            (ClipFixtures.proRes, .yuv422p10),
            (ClipFixtures.proRes4444, .rgba16),
        ]
        for (clip, layout) in expectations {
            let source = try open(clip)
            XCTAssertEqual(source.layout, layout, clip.name)
            XCTAssertEqual(index(source, at: 0).1, 0, clip.name)
            source.release()
        }
    }

    func test_tenBitHEVCDecodesToP010() throws {
        let url: URL
        do {
            url = try ClipFixtures.url(for: ClipFixtures.hevc10)
        } catch {
            throw XCTSkip("this machine cannot encode HEVC Main 10: \(error)")
        }
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil)
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed })
        XCTAssertEqual(source.layout, .p010)
        XCTAssertEqual(index(source, at: 0).1, 0)
    }

    func test_metalTexturesWrapTheDecodedPlanes() throws {
        guard MetalBackend.isAvailable else { throw XCTSkip("no Metal device") }
        let source = try open(ClipFixtures.h264, device: true)
        defer { source.release() }
        var picked = PickedFrame()
        XCTAssertEqual(source.pick(mediaTimeMs: 0, into: &picked), .frame)
        XCTAssertNotNil(picked.plane0, "the luma plane as a Metal texture")
        XCTAssertNotNil(picked.plane1, "the chroma plane as a Metal texture")
        XCTAssertEqual(picked.layout, .nv12)
    }

    func test_releaseStopsTheDecoder() throws {
        let source = try open(ClipFixtures.h264)
        source.release()
        XCTAssertTrue(source.isReleased)
        let decoded = source.decodedFrames
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertLessThanOrEqual(source.decodedFrames, decoded + 8, "no more than what was already in flight")
    }

    /// The committed fixture clip of Spec 1 §9 decodes as well as the generated ones.
    func test_fixtureClipDecodes() throws {
        let url = EngineFixtures.mediaRoot.appendingPathComponent("backgrounds/dawn.mp4")
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: true, device: MTLCreateSystemDefaultDevice(), log: EngineLog(category: "test-video"))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed })
        XCTAssertFalse(source.isFailed, "dawn.mp4 decodes; errors \(source.decodeErrors)")
        XCTAssertEqual(source.size, PixelSize(width: 64, height: 36))
        var picked = PickedFrame()
        XCTAssertEqual(source.pick(mediaTimeMs: 0, into: &picked), .frame)
    }

    func test_demuxerReportsTheStream() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.proRes)
        let session = try AVAssetReaderDemuxer().open(url, startMs: 0)
        XCTAssertEqual(session.description.size, PixelSize(width: 320, height: 180))
        XCTAssertEqual(session.description.durationMs, 2000, accuracy: 1)
        XCTAssertEqual(session.description.codec, "apco")
        XCTAssertFalse(session.description.hasAudio)
        let first = try XCTUnwrap(session.nextVideoSample())
        XCTAssertEqual(first.presentationMs, 0, accuracy: 0.01)
        XCTAssertTrue(first.isKeyframe)
        session.close()
    }

    // MARK: - B-frames and edit lists (the playback found 2026-11-30)

    /// Every sample's times as the demuxer gives them, in the order the file stores them.
    func samples(_ clip: FixtureMedia.Clip) throws -> [CompressedSample] {
        let session = try AVAssetReaderDemuxer().open(try ClipFixtures.url(for: clip), startMs: 0)
        defer { session.close() }
        var all: [CompressedSample] = []
        while let sample = session.nextVideoSample() { all.append(sample) }
        return all
    }

    /// The clip's file stores frames out of presentation order, or the tests below prove nothing.
    func requireBFrames(_ clip: FixtureMedia.Clip) throws {
        let times = try samples(clip).map(\.presentationMs)
        XCTAssertNotEqual(times, times.sorted(), "\(clip.name) has B-frames: the file stores a frame before frames shown ahead of it")
    }

    /// The frame index on screen at each tick of a 60 Hz tick from `startMs`. It waits on the decoder, which the render
    /// thread never does, so what is under test is which frame is picked, not how fast it decodes.
    func indicesPerTick(_ source: VideoFileSource, ticks: Int, startMs: Double = 0) -> [Int?] {
        (0..<ticks).map { tick in
            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
            return index(source, at: startMs + Double(tick) * 1000 / 60 + 0.5).1
        }
    }

    /// Spec 4 §6, the frame queue — "the channel pass takes the newest frame at or before the instance's media time":
    /// a 60 fps clip on a 60 Hz tick shows frame N at tick N and never repeats one. Adam's message video (HEVC with
    /// B-frames, 59.94 fps) got a new frame on one tick in four, at uneven gaps: the decoder hands frames on in the
    /// order the file stores them, and the queue's pick stalled behind a frame shown later.
    func test_aClipWithBFramesShowsEveryFrameInOrder() throws {
        for clip in [ClipFixtures.h264BFrames, ClipFixtures.hevcBFrames] {
            try requireBFrames(clip)
            let source = try open(clip)
            defer { source.release() }
            let shown = indicesPerTick(source, ticks: 120)
            XCTAssertEqual(shown, (0..<120).map { $0 }, "\(clip.name): frame N at tick N")
            XCTAssertEqual(source.queue.repeats, 0, "\(clip.name): no frame repeated")
            XCTAssertEqual(source.decodeErrors, 0, clip.name)
        }
    }

    /// Spec 4 §6, Loops — "at the out-point the queue switches readers on the exact frame". With B-frames the file
    /// stores a frame shown after the out point before frames shown before it; every frame before it is still shown.
    func test_aLoopWithBFramesShowsEveryFrameUpToItsOutPoint() throws {
        try requireBFrames(ClipFixtures.h264BFrames)
        let source = try open(ClipFixtures.h264BFrames, outMs: 1000, loop: true)
        defer { source.release() }
        let shown = indicesPerTick(source, ticks: 150)
        XCTAssertEqual(shown, (0..<150).map { $0 % 60 }, "60 frames a pass, each once, through 2.5 passes")
        XCTAssertGreaterThanOrEqual(source.loops, 2)
    }

    /// Spec 4 §6, End of media — the last frame before the out point is the one that holds, B-frames or not.
    func test_anOutPointWithBFramesHoldsTheLastFrameBeforeIt() throws {
        try requireBFrames(ClipFixtures.h264BFrames)
        let source = try open(ClipFixtures.h264BFrames, outMs: 500)
        defer { source.release() }
        let shown = indicesPerTick(source, ticks: 45)
        XCTAssertEqual(shown, (0..<45).map { min($0, 29) }, "frames 0 to 29, then 29 holds")
        XCTAssertTrue(waitUntil(5) { source.queue.isEnded })
    }

    /// Spec 4 §6, the demuxer's samples carry their times on the file's timeline, where its edit list puts them (the
    /// decoder's frames carry the same), and their decode times. Adam's message video starts 333 ms into its media, his
    /// backgrounds 67 and 83 ms: on the media's own times the out point came that much early.
    func test_theDemuxersTimesAreOnTheFilesTimeline() throws {
        let leadIn = try samples(ClipFixtures.h264LeadIn)
        let media = try XCTUnwrap(rawMediaTimeOfFirstSample(ClipFixtures.h264LeadIn))
        XCTAssertEqual(media, 0, accuracy: 0.5, "the file's media starts with the 10 frames its edit list cuts")
        XCTAssertEqual(leadIn.first?.presentationMs ?? 0, -333.33, accuracy: 0.5,
                       "the first sample, the first frame cut, a third of a second before the timeline's start")
        XCTAssertEqual(leadIn.count, 40, "every sample, and no empty marker the reader puts at the edit")
        XCTAssertEqual(leadIn[10].presentationMs, 0, accuracy: 0.5, "the eleventh sample, the clip's frame 0, at the timeline's start")
        let reordered = try samples(ClipFixtures.h264BFrames)
        XCTAssertTrue(reordered.allSatisfy { $0.decodeMs != nil }, "every sample has its decode time")
        let decodeTimes = reordered.compactMap(\.decodeMs)
        XCTAssertEqual(decodeTimes, decodeTimes.sorted(), "decode times rise in the order the file stores the samples")
    }

    /// The first sample's own time in the media, before the file's edit list.
    func rawMediaTimeOfFirstSample(_ clip: FixtureMedia.Clip) throws -> Double? {
        let asset = try AssetLoading.loaded(try ClipFixtures.url(for: clip))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: asset.tracks(withMediaType: .video)[0], outputSettings: nil)
        reader.add(output)
        reader.startReading()
        defer { reader.cancelReading() }
        while let buffer = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(buffer) > 0 { return CMSampleBufferGetPresentationTimeStamp(buffer).seconds * 1000 }
        }
        return nil
    }

    /// Spec 4 §6, the frame queue — the demuxer reads a file's lead from its sample table: the most a sample is shown
    /// before its decode time. Apple's encoder writes B-frames shown up to two frames before their decode time.
    func test_theDemuxerReadsTheFilesLead() throws {
        let reordered = try AVAssetReaderDemuxer().open(try ClipFixtures.url(for: ClipFixtures.h264BFrames), startMs: 0)
        defer { reordered.close() }
        let all = try samples(ClipFixtures.h264BFrames)
        let lead = all.compactMap { sample in sample.decodeMs.map { $0 - sample.presentationMs } }.max() ?? 0
        XCTAssertGreaterThan(lead, 0, "some samples are shown before their decode time")
        XCTAssertEqual(reordered.description.leadMs ?? -1, lead, accuracy: 0.01, "the table's lead is what the samples show")
        let inOrder = try AVAssetReaderDemuxer().open(try ClipFixtures.url(for: ClipFixtures.proRes), startMs: 0)
        defer { inOrder.close() }
        XCTAssertEqual(inOrder.description.leadMs, 0, "a file without reordering has none")
    }

    /// Spec 4 §6, End of media and Loops — a file whose edit list cuts its first frames plays its timeline to the
    /// end: the out point is on the timeline, not on the media's own times, which run a third of a second ahead here.
    func test_aFileWithAnEditListPlaysToItsEndAndLoopsWhole() throws {
        let once = try open(ClipFixtures.h264LeadIn)
        let shown = indicesPerTick(once, ticks: 70)
        once.release()
        XCTAssertEqual(shown, (0..<70).map { min($0 / 2, 29) }, "frames 0 to 29 of a 30 fps clip, two ticks each, then 29 holds")
        let looping = try open(ClipFixtures.h264LeadIn, loop: true)
        defer { looping.release() }
        let loopShown = indicesPerTick(looping, ticks: 150)
        XCTAssertEqual(loopShown, (0..<150).map { ($0 / 2) % 30 }, "every pass whole, nothing the edit list cut")
    }

    /// The bench check, on a real file kept out of the repository (licensed media):
    /// `O_PLAYBACK_FILE=<path> swift test --filter VideoSourceTests/test_aRealFilePlaysEveryFrame`. Twenty seconds of
    /// a 60 Hz tick: every new frame the next one in presentation order, a new frame on as many ticks as the file's
    /// rate allows (59.94 fps: all but about one in a thousand), and no decode error.
    func test_aRealFilePlaysEveryFrame() throws {
        guard let path = ProcessInfo.processInfo.environment["O_PLAYBACK_FILE"] else {
            throw XCTSkip("set O_PLAYBACK_FILE to a video file to check its playback")
        }
        let url = URL(fileURLWithPath: path)
        let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: true, device: nil, log: EngineLog(category: "test-video"))
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(30) { source.isReady || source.isFailed })
        XCTAssertFalse(source.isFailed)
        let rate = try AssetLoading.loaded(url).tracks(withMediaType: .video).first.map { Double($0.nominalFrameRate) } ?? 0
        let ticks = 1200
        var newFrames = 0
        var times: [Double] = []
        for tick in 0..<ticks {
            _ = waitUntil(2) { source.queueDepth > 0 }
            var picked = PickedFrame()
            if source.pick(mediaTimeMs: Double(tick) * 1000 / 60 + 0.5, into: &picked) == .frame {
                newFrames += 1
                times.append(picked.presentationMs)
            }
        }
        let expected = Double(ticks) * min(1, rate / 60)
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        print("\(url.lastPathComponent): \(String(format: "%.3f", rate)) fps, new frames \(newFrames) of \(ticks) ticks (expected about " +
              "\(Int(expected))), gaps \(String(format: "%.2f", gaps.min() ?? 0)) to \(String(format: "%.2f", gaps.max() ?? 0)) ms, " +
              "decode errors \(source.decodeErrors)")
        XCTAssertEqual(Double(newFrames), expected, accuracy: max(3, expected * 0.01), "a new frame on every tick the rate allows")
        XCTAssertTrue(gaps.allSatisfy { $0 > 0 }, "frames only go forward")
        XCTAssertLessThan(gaps.max() ?? 0, 2.5 * 1000 / max(1, rate), "no frame skipped but at a loop's seam")
        XCTAssertEqual(source.decodeErrors, 0)
    }

    /// The bench check of how long real files take to start partway, on files kept out of the repository (licensed media):
    /// `O_START_FILES=<paths, one a line> swift test --filter VideoSourceTests/test_realFilesStartPartway`. For each file,
    /// the time from opening its reader to its first frame, and the frames decoded before that one, at the start and a
    /// third and two thirds of the way in (within its first thirty seconds): the median of three. A file is named by its
    /// codec and size alone.
    func test_realFilesStartPartway() throws {
        guard let list = ProcessInfo.processInfo.environment["O_START_FILES"], !list.isEmpty else {
            throw XCTSkip("set O_START_FILES to video files to time their starts")
        }
        for path in list.split(separator: "\n").map(String.init) {
            let url = URL(fileURLWithPath: path)
            let stream = try AVAssetReaderDemuxer().open(url, startMs: 0)
            let (length, name) = (min(30_000, stream.description.durationMs), "\(stream.description.codec) \(stream.description.size.width) x " +
                "\(stream.description.size.height), \(String(format: "%.2f", stream.description.rate)) fps")
            stream.close()
            var line = "start: \(name):"
            for start in [0, (length / 3).rounded(), (length * 2 / 3).rounded()] {
                let times = try (0..<3).map { _ -> (ms: Double, before: Int) in
                    let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil, startMs: start)
                    let began = DispatchTime.now().uptimeNanoseconds
                    source.start()
                    defer { source.release() }
                    while !source.isReady, !source.isFailed, DispatchTime.now().uptimeNanoseconds - began < 30_000_000_000 { usleep(200) }
                    let (ms, decoded) = (Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6, source.decodedFrames)
                    XCTAssertTrue(source.isReady, name)
                    return (ms, max(0, Int(decoded) - 1))
                }.sorted { $0.ms < $1.ms }
                line += String(format: " at %.1f s %.0f ms (%d frames first);", start / 1000, times[1].ms, times[1].before)
            }
            print(line)
        }
    }

    // MARK: - A start past the in-point (Spec 4 §6 as corrected 2026-11-30, Seeking)

    /// "The first frame the reader publishes is the one showing at the position, the latest at or before it": a
    /// reader started at 1.51 s of a 30 fps clip shows frame 45 there, then plays on.
    func test_aReaderStartedAtAPositionShowsTheFrameShowingThere() throws {
        for clip in [ClipFixtures.h264, ClipFixtures.h264BFrames] {
            let url = try ClipFixtures.url(for: clip)
            let source = VideoFileSource(url: url, inMs: 0, outMs: nil, loop: false, device: nil, log: EngineLog(category: "test-video"),
                                         startMs: 1510)
            source.start()
            defer { source.release() }
            XCTAssertTrue(waitUntil(15) { source.isReady })
            let fps = Double(clip.fps)
            let expected = Int((1510 / (1000 / fps)).rounded(.down))
            XCTAssertEqual(index(source, at: 1510).1, expected, "\(clip.name): the frame showing at 1.51 s")
            let shown = indicesPerTick(source, ticks: 20, startMs: 1510 + 1000 / 60)
            XCTAssertEqual(shown.compactMap { $0 }, shown.compactMap { $0 }.sorted(), "\(clip.name): on in order")
            XCTAssertGreaterThan(shown.last.flatMap { $0 } ?? 0, expected, "\(clip.name): and on")
        }
    }

    /// Spec 4 §6, Trims — "seeks the reader to the preceding keyframe and decodes forward to the in-point": from that
    /// keyframe and no earlier. Every frame of a ProRes clip is a keyframe, so a start at 10 s decodes a few frames; a
    /// clip with one every 60 decodes from the one before, 46 frames, never from the one before that. The reader had
    /// started 3 s early, 90 frames more. Counted once the queue is full: what is decoded beside what is published.
    func test_aStartPartwayDecodesFromTheKeyframeBeforeItAndNoEarlier() throws {
        for (clip, at, keyframe) in [(ClipFixtures.proResLong, 10_000.0, 300), (ClipFixtures.h264LongGOP, 3_500.0, 60)] {
            let url = try ClipFixtures.url(for: clip)
            let first = Int((at * Double(clip.fps) / 1000).rounded())
            for asSeek in [false, true] {
                let source = VideoFileSource(url: url, inMs: asSeek ? 0 : at, outMs: nil, loop: false, device: nil,
                                             log: EngineLog(category: "test-video"), startMs: asSeek ? at : nil)
                source.start()
                defer { source.release() }
                let what = "\(clip.name) \(asSeek ? "sought to" : "in at") \(Int(at)) ms"
                XCTAssertTrue(waitUntil(15) { !source.queue.hasRoom || source.queue.isEnded }, what)
                Thread.sleep(forTimeInterval: 0.05)
                XCTAssertEqual(index(source, at: at).1, first, what)
                let before = Int(source.decodedFrames) - Int(source.queue.pushed)
                XCTAssertLessThanOrEqual(before, first - keyframe + 4, "\(what): \(before) frames decoded beside those published")
            }
        }
    }

    /// The frame a start shows, at every kind of point of every kind of file: on a keyframe, a frame either side of it,
    /// between two frames and near the end; with B-frames and with an edit list. An in-point starts on the first frame
    /// at or after it, a seek on the frame showing there, and both go on frame by frame.
    func test_aStartAnywhereShowsTheRightFrameAndGoesOn() throws {
        for clip in [ClipFixtures.h264LongGOP, .init(name: "prores-2s", codec: .proRes422Proxy, seconds: 2), ClipFixtures.h264BFrames,
                     ClipFixtures.hevcBFrames, ClipFixtures.h264LeadIn, ClipFixtures.h264BFramesLeadIn] {
            let url = try ClipFixtures.url(for: clip)
            let (frameMs, count) = (1000 / Double(clip.fps), clip.frameCount)
            for frame in [1, clip.keyframeInterval - 1, clip.keyframeInterval, clip.keyframeInterval + 1, count / 2, count - 9] where frame > 0 && frame < count - 8 {
                for (offset, name) in [(0.0, "on"), (frameMs / 2, "past")] {
                    let at = (Double(frame) * frameMs + offset).rounded(.up)
                    for asSeek in [false, true] {
                        let source = VideoFileSource(url: url, inMs: asSeek ? 0 : at, outMs: nil, loop: false, device: nil,
                                                     log: EngineLog(category: "test-video"), startMs: asSeek ? at : nil)
                        source.start()
                        defer { source.release() }
                        XCTAssertTrue(waitUntil(15) { source.isReady || source.isFailed })
                        let first = asSeek || offset == 0 && at <= Double(frame) * frameMs + 0.001 ? frame : frame + 1
                        var shown: [Int] = []
                        for step in 0..<5 {
                            _ = waitUntil(2) { source.queueDepth > 0 || source.queue.isEnded }
                            if let read = index(source, at: Double(first + step) * frameMs + frameMs * 0.6).1 { shown.append(read) }
                        }
                        XCTAssertEqual(shown, (first..<first + 5).map { $0 }, "\(clip.name) \(asSeek ? "sought" : "in") \(name) frame \(frame), \(Int(at)) ms")
                        XCTAssertEqual(source.decodeErrors, 0, clip.name)
                    }
                }
            }
        }
    }

    /// A looping reader started past its in-point returns to the in-point at the out-point, its times rising on.
    func test_aLoopStartedPastItsInPointReturnsToTheInPoint() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.h264Loop)
        let source = VideoFileSource(url: url, inMs: 0, outMs: 1000, loop: true, device: nil, log: EngineLog(category: "test-video"), startMs: 700)
        source.start()
        defer { source.release() }
        XCTAssertTrue(waitUntil(15) { source.isReady })
        let shown = indicesPerTick(source, ticks: 40, startMs: 700)
        XCTAssertEqual(shown.first, 21, "frame 21 shows at 0.7 s")
        XCTAssertTrue(shown.contains(29) && shown.contains(0), "through the out-point and back to the in-point: \(shown)")
        XCTAssertEqual(shown.last, 10, "1.35 s on the rising time is frame 10 of the second pass")
    }

    /// Both at once, as in Adam's message video: B-frames in a file whose edit list cuts its first frames.
    func test_aClipWithBFramesAndAnEditListShowsEveryFrameInOrder() throws {
        try requireBFrames(ClipFixtures.h264BFramesLeadIn)
        let source = try open(ClipFixtures.h264BFramesLeadIn)
        defer { source.release() }
        let shown = indicesPerTick(source, ticks: 125)
        XCTAssertEqual(shown, (0..<125).map { min($0, 119) }, "frame N at tick N, to the last")
    }
}

/// Spec 4 §6 — stills: "Decoded once with ImageIO off the render thread,
/// downsampled to the channel render size, converted to RGBA16Float linear".
final class StillSourceTests: XCTestCase {
    func test_decodeFitsWithinTheChannelAndIsLinear() throws {
        let url = EngineFixtures.mediaRoot.appendingPathComponent("backgrounds/cross.png")
        let frame = try StillSource.decode(url: url, fitWithin: PixelSize(width: 1920, height: 1080))
        XCTAssertEqual(frame.width, 64)
        XCTAssertEqual(frame.height, 36)
        XCTAssertTrue(frame.pixels.allSatisfy { $0.a == 1 }, "an opaque PNG")
        let small = try StillSource.decode(url: url, fitWithin: PixelSize(width: 32, height: 32))
        XCTAssertEqual(small.width, 32)
        XCTAssertEqual(small.height, 18)
    }

    func test_stillSourceBecomesReadyWithATexture() throws {
        let backend = try MetalHarness.backend()
        let url = EngineFixtures.mediaRoot.appendingPathComponent("backgrounds/cross.png")
        let still = StillSource(url: url, fitWithin: PixelSize(width: 1920, height: 1080), backend: backend)
        XCTAssertFalse(still.isReady)
        try still.load()
        XCTAssertTrue(still.isReady)
        XCTAssertEqual(still.size, PixelSize(width: 64, height: 36))
        var picked = PickedFrame()
        XCTAssertEqual(still.pick(mediaTimeMs: 0, into: &picked), .frame)
        XCTAssertNotNil(picked.plane0)
        XCTAssertEqual(picked.layout, .linearRGBA16)
        let back = try XCTUnwrap(backend.readback(still.handle))
        XCTAssertEqual(back.width, 64)
    }

    /// Spec 4 §6 — a still is "kept for as long as the instance (and any
    /// outgoing transition) needs it", so one written again and again leaves
    /// no decoded copy behind. Drawn through a CGContext, every load left one
    /// in CoreGraphics' purgeable cache, the last 32 of each size (half a
    /// gigabyte for one 1920 by 1080 lower third), and Spec 4 §13's memory
    /// line failed on them in the soak of 2026-12-21.
    func test_aStillLoadedAgainAndAgainLeavesNoDecodedCopyBehind() throws {
        let url = try picture("again.png", width: 640, height: 360, space: CGColorSpace.sRGB, alpha: true)
        let fit = PixelSize(width: 640, height: 360)
        try autoreleasepool { _ = try StillSource.decode(url: url, fitWithin: fit) }
        let before = ProcessMemory.mallocZones().purgeableLive
        for _ in 0..<8 { try autoreleasepool { _ = try StillSource.decode(url: url, fitWithin: fit) } }
        let grown = ProcessMemory.mallocZones().purgeableLive - before
        XCTAssertLessThan(grown, 640 * 360 * 8, "eight loads grew the purgeable zone by \(grown) bytes, a decoded copy being \(640 * 360 * 8)")
    }

    /// Spec 4 §6 — stills "converted to RGBA16Float linear": whatever the file
    /// holds comes out as a CGContext in that format draws it, its colors
    /// outside sRGB held at sRGB's edge, within one step of a half float.
    func test_aStillsPixelsAreWhatADrawInTheChannelsFormatGives() throws {
        let kinds: [(String, CFString, Bool)] = [("srgb.png", CGColorSpace.sRGB, true), ("p3.png", CGColorSpace.displayP3, true),
                                                 ("gray.png", CGColorSpace.genericGrayGamma2_2, false), ("photo.jpg", CGColorSpace.sRGB, false),
                                                 ("wide.jpg", CGColorSpace.adobeRGB1998, false)]
        for (name, space, alpha) in kinds {
            let url = try picture(name, width: 160, height: 90, space: space, alpha: alpha)
            let expected = try drawn(url, width: 160, height: 90)
            let frame = try StillSource.decode(url: url, fitWithin: PixelSize(width: 160, height: 90))
            XCTAssertEqual([frame.width, frame.height], [160, 90], name)
            var worst: Float = 0
            for i in 0..<(160 * 90) {
                let pixel = frame.pixels[i]
                for (c, value) in [pixel.r, pixel.g, pixel.b, pixel.a].enumerated() { worst = max(worst, abs(value - Float(expected[i * 4 + c]))) }
            }
            XCTAssertLessThanOrEqual(worst, 1.0 / 1024, "\(name): the furthest value from the drawn one")
            XCTAssertTrue(expected.contains { $0 > 0.2 }, "\(name) has something in it")
        }
    }

    /// A picture of colored bars and discs, as a file of `name`'s type in a folder of the test's own.
    private func picture(_ name: String, width: Int, height: Int, space: CFString, alpha: Bool) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("still-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let color = try XCTUnwrap(CGColorSpace(name: space))
        let gray = color.numberOfComponents == 1
        let info: CGImageAlphaInfo = gray ? .none : alpha ? .premultipliedLast : .noneSkipLast
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: color, bitmapInfo: info.rawValue))
        for bar in 0..<16 {
            let v = CGFloat(bar) / 15
            let components: [CGFloat] = gray ? [v, 1] : [v, 1 - v, bar % 3 == 0 ? 1 : 0, alpha ? 0.3 + 0.7 * v : 1]
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: color, components: components)))
            context.fill(CGRect(x: CGFloat(bar * width) / 16, y: 0, width: CGFloat(width) / 16 + 1, height: CGFloat(height)))
            context.fillEllipse(in: CGRect(x: CGFloat(bar * width) / 17, y: CGFloat(bar * height) / 20, width: 23, height: 17))
        }
        let url = folder.appendingPathComponent(name)
        let type = name.hasSuffix(".jpg") ? "public.jpeg" : "public.png"
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// The file drawn through a CGContext in the channel's own format.
    private func drawn(_ url: URL, width: Int, height: Int) throws -> [Float16] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        var halves = [Float16](repeating: 0, count: width * height * 4)
        try halves.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8,
                                                  space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB)), bitmapInfo: info))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return halves
    }
}

/// Spec 4 §6 — the real source factory with prefetch.
final class MediaSourceFactoryTests: XCTestCase {
    func test_prefetchedSourceIsAdoptedOnceAndOpenedOtherwise() throws {
        let backend = try MetalHarness.backend()
        let factory = MediaSourceFactory(backend: backend, log: EngineLog(category: "test"))
        let url = try ClipFixtures.url(for: ClipFixtures.h264)
        let entry = MediaEntry(id: "sha256:test", path: "h264.mov", kind: .video, size: 1, durationMs: 2000, width: 320, height: 180, codec: "avc1")
        let request = SourceRequest(url: url, entry: entry, inMs: 0, outMs: nil, loop: false, handle: InstanceHandle(rawValue: 0))
        factory.prefetch(request)
        factory.prefetch(request)
        XCTAssertEqual(factory.openedCount, 1, "the same media and in-point is prefetched once")
        let adopted = try XCTUnwrap(factory.adoptPrefetched(request))
        XCTAssertNil(factory.adoptPrefetched(request), "adopted once")
        XCTAssertTrue(waitUntil(15) { adopted.isReady })
        adopted.release()
        let fresh = factory.open(request)
        XCTAssertEqual(factory.openedCount, 2)
        fresh.release()
    }

    /// Spec 4 §6 — a clip the next cue no longer writes is let go; one whose file couldn't be opened ahead isn't handed to
    /// its write, which tries the file again; and an engine's end leaves no decoder of a waiting clip running.
    func test_whatIsNoLongerWantedIsReleasedAndAFailedReaderIsNotAdopted() throws {
        let backend = try MetalHarness.backend()
        var factory: MediaSourceFactory? = MediaSourceFactory(backend: backend, log: EngineLog(category: "test"))
        let url = try ClipFixtures.url(for: ClipFixtures.h264)
        let entry = MediaEntry(id: "sha256:test", path: "h264.mov", kind: .video, size: 1, durationMs: 2000, width: 320, height: 180, codec: "avc1")
        func request(_ url: URL, inMs: Double) -> SourceRequest {
            SourceRequest(url: url, entry: entry, inMs: inMs, outMs: nil, loop: false, handle: InstanceHandle(rawValue: -1), channel: 1)
        }
        factory?.prefetch(request(url, inMs: 0))
        factory?.prefetch(request(url, inMs: 500))
        let sources = try XCTUnwrap(factory?.prefetchedSources.compactMap { $0 as? VideoFileSource }.sorted { $0.inMs < $1.inMs })
        XCTAssertEqual(sources.map(\.inMs), [0, 500])
        factory?.dropPrefetched(except: [request(url, inMs: 500).prefetchKey])
        XCTAssertEqual(sources.map(\.isReleased), [true, false])

        let absent = request(ClipFixtures.folder.appendingPathComponent("absent.mov"), inMs: 0)
        factory?.prefetch(absent)
        let failing = try XCTUnwrap(factory?.prefetchedSources.compactMap { $0 as? VideoFileSource }.first { $0.url == absent.url })
        XCTAssertTrue(waitUntil(15) { failing.isFailed })
        XCTAssertNil(factory?.adoptPrefetched(absent))
        XCTAssertTrue(failing.isReleased)

        factory = nil
        XCTAssertEqual(sources.map(\.isReleased), [true, true])
    }
}

/// The synthetic clips themselves: what the generator wrote reads back as
/// described, which the bench's capture analysis relies on (Spec 4 §15).
final class FixtureMediaTests: XCTestCase {
    func test_clipHasTheRequestedShape() throws {
        let url = try ClipFixtures.url(for: ClipFixtures.clapper)
        let asset = try AssetLoading.loaded(url)
        XCTAssertEqual(asset.duration.seconds, 3, accuracy: 0.05)
        XCTAssertEqual(asset.tracks(withMediaType: .video).count, 1)
        XCTAssertEqual(asset.tracks(withMediaType: .audio).count, 1)
        let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        XCTAssertEqual(track.naturalSize.width, 320)
        XCTAssertEqual(track.nominalFrameRate, 30, accuracy: 0.01)
    }

    func test_barsReadBackFromARenderedFrame() {
        var frame = CapturedFrame(width: 120, height: 60)
        for y in 0..<60 {
            for x in 0..<120 {
                let l = Float(FixtureMedia.luma(frameIndex: 1234, x: x, y: y, width: 120, height: 60, flash: false))
                frame[x, y] = LinearPixel(r: l, g: l, b: l, a: 1)
            }
        }
        XCTAssertEqual(FixtureMedia.frameIndex(in: frame), 1234)
    }

    func test_clickSitsAtTheRequestedSample() {
        let samples = FixtureMedia.audioSamples(.click(atMs: 1000), seconds: 2)
        XCTAssertEqual(samples[Int(47_999) * 2], 0)
        XCTAssertNotEqual(samples[48_000 * 2], 0)
        XCTAssertEqual(samples.count, 2 * 48_000 * 2)
    }
}

/// A demuxer whose reader takes `msPerSample` over each sample before the point it was opened at: the run from the
/// keyframe that a long-GOP pre-roll decodes and drops (Spec 4 §6), made slow enough to outlast the frame queue.
final class SlowPrerollDemuxer: Demuxer, @unchecked Sendable {
    let name = "slow-preroll"
    private let inner = AVAssetReaderDemuxer()
    private let msPerSample: Double

    init(msPerSample: Double) { self.msPerSample = msPerSample }

    func open(_ url: URL, startMs: Double) throws -> any DemuxSession {
        Session(inner: try inner.open(url, startMs: startMs), startMs: startMs, msPerSample: msPerSample)
    }

    final class Session: DemuxSession, @unchecked Sendable {
        private let inner: any DemuxSession
        private let startMs: Double
        private let msPerSample: Double

        init(inner: any DemuxSession, startMs: Double, msPerSample: Double) {
            self.inner = inner
            self.startMs = startMs
            self.msPerSample = msPerSample
        }

        var description: DemuxedStream { inner.description }

        func nextVideoSample() -> CompressedSample? {
            let sample = inner.nextVideoSample()
            if let sample, sample.presentationMs < startMs - 0.5 { Thread.sleep(forTimeInterval: msPerSample / 1000) }
            return sample
        }

        func close() { inner.close() }
    }
}
