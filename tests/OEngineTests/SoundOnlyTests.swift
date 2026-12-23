import Foundation
import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 4 §11, Decode — "Audio-only media and audio sets use the same path without a video track"; Spec 4 §6, Reserved
/// sources — an audio-only source "contributes no texture". A sound with no picture plays as any timed media does: its
/// position moves with what is heard, a seek lands, it loops, and its end action comes.
///
/// Over Metal with the real source factory, the real sound decoder and the software audio device: a WAV of two seconds
/// with a click at one second, on channel 1. Its source had been a video reader, which fails on a file with no video
/// track and is never ready, so the item stood at its in-point for good.
final class SoundOnlyEngineTests: XCTestCase {
    static let bed = "sha256:" + String(repeating: "bed0a0d1", count: 8)

    func engine() throws -> HeadlessEngine {
        let metal = try MetalHarness.backend()
        let url = try ClipFixtures.wav("bed-2s", seconds: 2, clickAtMs: 1000)
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: Self.bed, path: url.lastPathComponent, kind: .audio, size: 1, durationMs: 2000, hasAudio: true))
        let index = try XCTUnwrap(library.channels.firstIndex { $0.number == 1 })
        library.channels[index].audioOutputs = [1]
        var machine = try EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270))
        machine.audioOutputs = [AudioOutput(number: 1, label: "A", device: .uid("A"), channels: [0, 1])]
        let engine = try HeadlessEngine(library: library, machine: machine, media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
        for sink in engine.sinks.values { sink.capture = nil }
        return engine
    }

    func media(_ engine: HeadlessEngine) -> MediaRuntime? { engine.control.model.channels[1]?.live.media }

    func position(_ engine: HeadlessEngine) -> Int? { engine.control.mediaTimings(at: engine.frame)[1]?.positionMs }

    /// `count` ticks, a tick's sound pulled before each once the reader has it; whether the click was heard.
    @discardableResult
    func play(_ engine: HeadlessEngine, ticks count: Int) -> Bool {
        var click = false
        for _ in 0..<count {
            if let ring = media(engine)?.audioDecoder?.ring { _ = waitUntil(5) { ring.framesAvailable >= 960 || ring.isEnded } }
            if engine.pullAudio(frames: 800).contains(where: { abs($0) > 0.3 }) { click = true }
            engine.tick()
        }
        return click
    }

    func write(_ engine: HeadlessEngine, _ rest: String = "") {
        XCTAssertNil(engine.send("channel 1 write media \(Self.bed)\(rest)"))
        engine.tick()
    }

    func test_itsPositionMovesWithItsSoundAndTheTopicSaysItPlays() throws {
        let engine = try engine()
        write(engine, " end hold")
        XCTAssertEqual(media(engine)?.ready, true, "ready at once: there is no first frame to wait for")
        play(engine, ticks: 30)
        XCTAssertEqual(Double(try XCTUnwrap(position(engine))), 500, accuracy: 35)
        XCTAssertEqual(engine.control.mediaTimings(at: engine.frame)[1]?.playing, true)
        XCTAssertTrue(play(engine, ticks: 34), "the click a second in is heard")
        play(engine, ticks: 80)
        XCTAssertEqual(position(engine), 2000, "held at its end")
    }

    func test_aSeekLandsAndASoundPausedStaysThere() throws {
        let engine = try engine()
        write(engine, " end hold")
        play(engine, ticks: 10)
        XCTAssertNil(engine.send("channel 1 seek 0.95"))
        engine.tick()
        XCTAssertEqual(position(engine), 950, "from the tick it lands")
        XCTAssertTrue(play(engine, ticks: 8), "the click 50 ms after the position sought is heard")
        XCTAssertEqual(Double(try XCTUnwrap(position(engine))), 1080, accuracy: 60, "and it plays on")
        XCTAssertNil(engine.send("channel 1 pause"))
        engine.tick()
        let paused = try XCTUnwrap(position(engine))
        play(engine, ticks: 20)
        XCTAssertEqual(position(engine), paused)
    }

    func test_itsClearComesAtItsEnd() throws {
        let engine = try engine()
        write(engine, " end clear")
        var cleared: Int?
        for tick in 1...160 where cleared == nil {
            play(engine, ticks: 1)
            if engine.lastExecuted.contains(where: { $0.source.kind == .engine && $0.command.cmd == "channel.clear" }) { cleared = tick }
        }
        XCTAssertEqual(Double(try XCTUnwrap(cleared, "the engine cleared it")), 120, accuracy: 4, "two seconds in")
        XCTAssertEqual(engine.state.channels[1]?.content, .empty)
    }

    func test_itLoops() throws {
        let engine = try engine()
        write(engine, " loop")
        play(engine, ticks: 150)
        XCTAssertEqual(Double(try XCTUnwrap(position(engine))), 500, accuracy: 35, "half a second into its second pass")
    }
}

/// The picture side over the fakes: a sound has none, so a channel it is on shows nothing, and what was there goes under
/// the transition as it does for a clear. `dawn` is a video; transition 2 dissolves in 500 ms, 3 fades through black. The
/// sound's entry names a file that is there, since one that is missing draws nothing anyway.
final class SoundOnlyPictureTests: XCTestCase {
    func engine() throws -> HeadlessEngine {
        var library = try EngineFixtures.library()
        library.mediaIndex.add(MediaEntry(id: SoundOnlyEngineTests.bed, path: "backgrounds/dawn.mp4", kind: .audio, size: 1, durationMs: 2000, hasAudio: true))
        return try HeadlessEngine(library: library, machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
    }

    func pass(_ engine: HeadlessEngine) -> ChannelPass? { engine.lastPlan?.channelPasses.first { $0.channel == 1 } }

    func test_aSoundWrittenOverAVideoTakesThePictureOutUnderItsTransition() throws {
        let engine = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(EngineFixtures.dawn)"))
        engine.tick(count: 5)
        let video = try XCTUnwrap(engine.fakeSources?.opened.last)
        XCTAssertNil(engine.send("channel 1 write media \(SoundOnlyEngineTests.bed) transition 2 once"))
        engine.tick(count: 15)
        let mid = try XCTUnwrap(pass(engine), "the video still dissolving out")
        XCTAssertEqual(mid.transition?.type, .dissolve)
        XCTAssertEqual(mid.incoming.source, .none, "to nothing")
        XCTAssertNotNil(mid.outgoing)
        engine.tick(count: 20)
        XCTAssertNil(pass(engine), "then nothing is drawn")
        XCTAssertTrue(video.released, "and the video's decoder is let go")
    }

    func test_aSoundOnAnEmptyChannelDrawsNothingWhateverItsTransition() throws {
        let engine = try engine()
        XCTAssertNil(engine.send("channel 1 write media \(SoundOnlyEngineTests.bed) transition 3 once"))
        for _ in 0..<70 {
            engine.tick()
            XCTAssertEqual(engine.state.channels[1]?.content.media?.missing, false)
            XCTAssertNil(pass(engine), "no flash of the fade's color over the stack below")
        }
    }
}
