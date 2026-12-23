import Foundation
import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §6, Trims and the first frame — "the control thread prefetches the media of the next cue (from the same
/// lookahead run that feeds the confidence stack), opening its reader and pre-rolling to the in-point so the eventual
/// write is instant". Built since the engine spike and called only by tests until 2026-12-23, so every clip was opened
/// as its cue fired.
///
/// The control side over the fakes, whose sources are ready three ticks after they open, as a decoder is a few ticks
/// after its own: `dawn` (2000 ms, loops by its pool default) and `hills` (4000 ms) are videos, `cross` a still.
final class NextCueMediaTests: XCTestCase {
    typealias E = EngineFixtures
    typealias S = StageFixtures
    static let hills = "sha256:" + String(repeating: "4111", count: 16)
    static let bed = "sha256:" + String(repeating: "bed0", count: 16)

    func clip(_ ref: String, channel: Int = 1, inMs: Int? = nil, outMs: Int? = nil, dissolving: Bool = false) -> Command {
        .channelWrite(ChannelWrite(channel: .number(channel), content: .media(MediaContent(ref: ref, inMs: inMs, outMs: outMs)),
                                   riders: dissolving ? Riders(transition: TransitionRider(ref: 2, ms: 500, scope: .once)) : Riders()))
    }

    /// An engine with list 60 of these cues, its first one fired and `ticks` run.
    func engine(cues: [[Command]], cap: Int = 2, ticks: Int = 6) throws -> (HeadlessEngine, FakeSourceFactory) {
        let engine = try S.engine(lists: [S.list(60, title: "Clips", cues: cues)], edit: { library, machine in
            machine.settings.libraryMode = .writable
            for (id, kind, ms) in [(Self.hills, MediaKind.video, 4000), (Self.bed, .audio, 3000)] {
                library.mediaIndex.add(MediaEntry(id: id, path: "backgrounds/dawn.mp4", kind: kind, size: 1, durationMs: ms, width: 1920, height: 1080,
                                                  hasAudio: kind == .audio, codec: "avc1"))
            }
            for i in library.channels.indices { library.channels[i].decoderCap = cap }
        })
        let sources = try XCTUnwrap(engine.fakeSources)
        sources.readyAfterTicks = 3
        XCTAssertNil(engine.send("list 60 cue 1"))
        engine.tick(count: ticks)
        return (engine, sources)
    }

    func next(_ engine: HeadlessEngine) {
        XCTAssertNil(engine.send("next"))
        engine.tick()
    }

    /// What a channel draws coming in on this frame: its media time, or nil for a poster or nothing.
    func drawnMs(_ engine: HeadlessEngine, channel: Int = 1) -> Double? {
        guard case .instance(_, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == channel })?.incoming.source else { return nil }
        return ms
    }

    func live(_ engine: HeadlessEngine, channel: Int = 1) -> FakeSource? {
        engine.control.model.channels[channel]?.live.media?.source as? FakeSource
    }

    /// The clips open and on no channel.
    func waiting(_ engine: HeadlessEngine) -> [FakeSource] {
        let used = engine.control.model.channels.values.flatMap { rt -> [FakeSource] in
            var held = [rt.live.media?.source, rt.live.media?.pendingSeek?.source]
            if case .content(let c)? = rt.outgoing { held.append(c.media?.source) }
            return held.compactMap { $0 as? FakeSource }
        }
        return (engine.fakeSources?.liveSources ?? []).filter { source in !used.contains { $0 === source } }
    }

    // MARK: - The next cue

    func test_theNextCuesClipIsOpenBeforeItsFireAndShowsOnTheFiresOwnFrame() throws {
        let (engine, sources) = try engine(cues: [[S.text("a")], [clip(Self.hills, inMs: 500, outMs: 1500)], [S.text("b")]])
        let ahead = try XCTUnwrap(waiting(engine).first, "open while the cue before it is live")
        XCTAssertEqual(ahead.request.entry.id, Self.hills)
        XCTAssertEqual([ahead.request.inMs, ahead.request.outMs], [500, 1500], "from its in-point to its out-point")
        XCTAssertTrue(ahead.isReady)
        XCTAssertNil(drawnMs(engine), "and nowhere on the channel yet")
        XCTAssertEqual(sources.opened.count, 1, "opened once, not on every tick")

        next(engine)
        XCTAssertEqual(drawnMs(engine), 500, "its first frame, on the frame it fires")
        XCTAssertTrue(live(engine) === ahead, "the reader that waited")
        engine.tick(count: 10)
        XCTAssertEqual(sources.opened.count, 1)
        XCTAssertEqual(waiting(engine).count, 0)
    }

    /// Nothing to open for text, a still, a sound, a clip that plays on, or past the end.
    func test_onlyAVideoTheNextCueWritesIsOpened() throws {
        let quiet: [(String, [[Command]])] = [
            ("text", [[S.text("a")], [S.text("b")]]),
            ("a still", [[S.text("a")], [clip(E.cross)]]),
            ("a sound", [[S.text("a")], [clip(Self.bed)]]),
            ("a clear", [[S.text("a")], [.channelClear(channel: .number(1))]]),
            ("no next cue", [[S.text("a")]]),
        ]
        for (what, cues) in quiet {
            let (_, sources) = try engine(cues: cues)
            XCTAssertEqual(sources.opened.count, 0, what)
        }
        for (what, command) in [("a clip that plays on", S.text("b")), ("its stop", .channelTransport(channel: .number(1), mode: .stop)),
                                ("its end action", .channelEndBehavior(channel: .number(1), mode: .hold))] {
            let (_, sources) = try engine(cues: [[clip(E.dawn)], [command]])
            XCTAssertEqual(sources.opened.count, 1, "\(what): the live clip's own reader alone")
        }
    }

    // MARK: - A next cue that changes, or repeats what is live

    func test_aChangedNextCueLetsTheOldClipGo() throws {
        let (engine, sources) = try engine(cues: [[S.text("a")], [clip(Self.hills)], [clip(E.dawn)], [S.text("b")]])
        let first = try XCTUnwrap(waiting(engine).first)
        // The next cue removed: the one after it is next.
        XCTAssertNil(engine.send("edit list 60 cue \(S.cueUuid(list: 60, 2).uuidString.lowercased()) remove"))
        engine.tick(count: 2)
        XCTAssertTrue(first.released, "the old clip is let go")
        XCTAssertEqual(waiting(engine).map(\.request.entry.id), [E.dawn], "and the new one opened")
        // Its in-point edited: opened again from there.
        XCTAssertNil(engine.send("edit list 60 cue \(S.cueUuid(list: 60, 3).uuidString.lowercased()) channel 1 write media \(E.dawn) in 0.5"))
        engine.tick(count: 2)
        XCTAssertEqual(waiting(engine).map(\.request.inMs), [500])
        // The operator jumps past it.
        XCTAssertNil(engine.send("list 60 cue 3"))
        engine.tick(count: 2)
        XCTAssertEqual(waiting(engine).count, 0)
        XCTAssertEqual(sources.liveSources.count, 0, "nothing left open")
    }

    /// "writing the media already on a channel restarts it from its in-point": the next pass of the same clip is a reader
    /// of its own, open beside the one playing, and the restart shows on its own frame.
    func test_aNextCueThatRepeatsTheLiveClipOpensASecondReader() throws {
        let (engine, _) = try engine(cues: [[clip(Self.hills)], [clip(Self.hills)], [S.text("b")]], ticks: 40)
        let playing = try XCTUnwrap(live(engine))
        let ahead = try XCTUnwrap(waiting(engine).first)
        XCTAssertFalse(ahead === playing)
        XCTAssertGreaterThan(try XCTUnwrap(drawnMs(engine)), 500)
        next(engine)
        XCTAssertEqual(drawnMs(engine), 0, "back at the start on the frame it fires")
        XCTAssertTrue(live(engine) === ahead)
        XCTAssertTrue(playing.released)
    }

    // MARK: - The decoder cap

    /// Spec 4 §6, Decoder count — "The channel's decoder cap (2 or 3) bounds concurrent sessions per channel": the clip
    /// waiting counts, and is the first to give way. At two, a dissolve between two clips has both; the next opens as it ends.
    func test_theWaitingClipCountsAgainstTheChannelsCap() throws {
        let cues = [[clip(E.dawn)], [clip(Self.hills, dissolving: true)], [clip(E.dawn, inMs: 100, dissolving: true)], [S.text("b")]]
        let (engine, sources) = try engine(cues: cues)
        XCTAssertEqual(waiting(engine).count, 1)
        next(engine)
        for _ in 0..<28 {
            engine.tick()
            XCTAssertEqual(sources.liveSources.count, 2, "the two clips of the dissolve")
        }
        engine.tick(count: 6)
        XCTAssertEqual(waiting(engine).map(\.request.inMs), [100], "the next clip opens when the dissolve ends")
        XCTAssertEqual(sources.liveSources.count, 2)

        // A clip written by hand under a dissolve takes the waiting one's place.
        let ahead = try XCTUnwrap(waiting(engine).first)
        XCTAssertNil(engine.send("channel 1 write media \(E.dawn) in 0.2 transition 2 once"))
        engine.tick()
        XCTAssertTrue(ahead.released)
        XCTAssertEqual(sources.liveSources.count, 2)
        // A seek doesn't: its reader, which lives only until its first frame, isn't counted (Adam, 2026-11-30).
        engine.tick(count: 45)
        let again = try XCTUnwrap(waiting(engine).first, "open again after the dissolve")
        XCTAssertNil(engine.send("channel 1 seek 1.0"))
        engine.tick()
        XCTAssertEqual(sources.liveSources.count, 3, "the clip playing, the seek's reader and the clip waiting")
        engine.tick(count: 8)
        XCTAssertEqual(sources.liveSources.count, 2)
        XCTAssertTrue(waiting(engine).first === again, "the same reader all along")

        // At three there is room for all of them.
        let (roomy, more) = try self.engine(cues: cues, cap: 3)
        next(roomy)
        roomy.tick(count: 10)
        XCTAssertEqual(waiting(roomy).count, 1, "open during the dissolve")
        XCTAssertEqual(more.liveSources.count, 3)
    }

    // MARK: - Whose clip it is

    func test_oneClipOnTwoChannelsHasAReaderForEach() throws {
        let (engine, _) = try engine(cues: [[S.text("a")], [clip(Self.hills, channel: 1), clip(Self.hills, channel: 3)], [S.text("b")]])
        XCTAssertEqual(waiting(engine).count, 2)
        next(engine)
        XCTAssertEqual(live(engine, channel: 1)?.isReady, true)
        XCTAssertEqual(live(engine, channel: 3)?.isReady, true)
        XCTAssertFalse(live(engine, channel: 1) === live(engine, channel: 3))
    }

    /// A reader ends at the out-point it was opened with, so a write with another opens its own.
    func test_aWriteWithAnotherOutPointOpensItsOwnReader() throws {
        let (engine, _) = try engine(cues: [[S.text("a")], [clip(Self.hills, outMs: 3000)], [S.text("b")]])
        XCTAssertNil(engine.send("channel 1 write media \(Self.hills) out 1.0"))
        engine.tick()
        XCTAssertEqual(live(engine)?.request.outMs, 1000)
        engine.tick(count: 4)
        XCTAssertEqual(waiting(engine).map(\.request.outMs), [3000], "the next cue's still waits")
    }
}

/// The same on the real decoder, over Metal, with the synthetic clip whose every frame carries its index: the picture on
/// the channel on the very tick the cue fires.
final class NextCueDecoderTests: XCTestCase {
    func test_theClipsFirstFrameIsOnTheChannelOnTheTickItsCueFires() throws {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.url(for: ClipFixtures.h264LongGOP)
        let id = "sha256:" + String(repeating: "4ea7c0e5", count: 8)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: 4000, fps: FrameRate(num: 30),
                                          width: 320, height: 180, hasAudio: false, codec: "avc1"))
        // In at 1.5 s, frame 45, with its keyframe a second and a half before.
        library.lists.append(StageFixtures.list(60, title: "Clips", cues: [
            [StageFixtures.text("a")],
            [.channelWrite(ChannelWrite(channel: .number(1), content: .media(MediaContent(ref: id, inMs: 1500))))],
        ]))
        let engine = try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
        for sink in engine.sinks.values { sink.capture = nil }
        func shown() -> Int? {
            guard engine.lastPlan?.channelPasses.contains(where: { $0.channel == 1 }) == true else { return nil }
            return metal.readback(engine.control.channelTextures[1] ?? .none).flatMap { FixtureMedia.frameIndex(in: $0) }
        }
        XCTAssertNil(engine.send("list 60 cue 1"))
        for _ in 0..<60 {
            engine.tick()
            Thread.sleep(forTimeInterval: 0.016)
        }
        XCTAssertNil(shown(), "nothing on the channel before the fire")
        XCTAssertEqual(engine.engine.decoderSessions, 1, "the minute record counts the clip waiting (Spec 4 §13)")
        XCTAssertEqual(engine.engine.decoderPoolBytes, 320 * 180 * 3 / 2 * VideoFileSource.poolDepth, "and its pool")
        XCTAssertNil(engine.send("next"))
        engine.tick()
        XCTAssertEqual(shown(), 45, "the frame at its in-point, on the tick it fires")
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.004)
            engine.tick()
        }
        XCTAssertEqual(Double(shown() ?? 0), 60, accuracy: 1, "and playing")
    }
}
