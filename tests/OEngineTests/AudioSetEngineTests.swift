import AVFoundation
import Foundation
import OCore
import OFormats
import XCTest
@testable import OEngine

/// Spec 13 §12, A set playing — in the engine, over Metal with the real sound
/// decoder and the software audio device: what a write takes, where the set
/// says it is as its sound is heard, `skip` and `back` from every place, its end
/// actions, what is on air, an edit, a file that goes and one that moves, and a
/// relaunch. Three songs of 3, 2 and 2 seconds, each a steady level of its own,
/// crossing over half a second: they start at 0, 2.5 and 4, the set ends at 6,
/// and with Loop its first song comes in again at 5.5.
final class AudioSetEngineTests: XCTestCase {
    static let set = "set:5c1e0000-0000-4000-8000-000000000001"
    static func song(_ n: Int) -> String { "sha256:" + String(repeating: String(format: "%08x", 0x50e0 + n), count: 8) }
    static let names = ["Morning", "Tide", "Ocean", "Harbor"]
    static let levels: [Float] = [0.1, 0.2, 0.4, 0.3]

    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("o-sets-\(UUID().uuidString)")
    private let events = TopicRecorder()

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func wav(_ name: String, seconds: Double, level: Float) throws {
        let file = try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
        let count = AVAudioFrameCount(seconds * 48_000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        for c in 0..<2 { for i in 0..<Int(count) { buffer.floatChannelData![c][i] = level } }
        try file.write(from: buffer)
    }

    private func engine(sound: Bool = true, songs: [Double] = [3, 2, 2], gain: Double? = nil, songGains: [Double?] = [],
                        files: Set<Int>? = nil) throws -> HeadlessEngine {
        var library = try EngineFixtures.library()
        for (i, seconds) in songs.enumerated() {
            let name = Self.names[i] + ".wav"
            if files?.contains(i) ?? true { try wav(name, seconds: seconds, level: Self.levels[i]) }
            library.mediaIndex.add(MediaEntry(id: Self.song(i), path: name, kind: .audio, size: 1, durationMs: Int(seconds * 1000), hasAudio: true,
                                              defaults: MediaDefaults(gain: i < songGains.count ? songGains[i] : nil)))
        }
        library.mediaIndex.add(MediaEntry(id: Self.set, path: "", kind: .audioSet, size: 0, hasAudio: true, defaults: MediaDefaults(loop: true, gain: gain),
                                          name: "Walk-in", tracks: songs.indices.map(Self.song), crossfadeMs: 500))
        let index = try XCTUnwrap(library.channels.firstIndex { $0.number == 1 })
        library.channels[index].audioOutputs = sound ? [1] : []
        var machine = try EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270))
        machine.settings.libraryMode = .writable
        machine.audioOutputs = [AudioOutput(number: 1, label: "A", device: .uid("A"), channels: [0, 1])]
        let engine = try HeadlessEngine(library: library, machine: machine, media: MediaFolders(mediaRoot: folder), metal: try MetalHarness.backend())
        for sink in engine.sinks.values { sink.capture = nil }
        engine.engine.publisher.subscribe(["channels"]) { [events] in events.record($0) }
        return engine
    }

    private func media(_ engine: HeadlessEngine) -> MediaRuntime? { engine.control.model.channels[1]?.live.media }
    private func timing(_ engine: HeadlessEngine) -> MediaTiming? { engine.control.mediaTimings(at: engine.frame)[1] }
    private func position(_ engine: HeadlessEngine) -> Double { Double(timing(engine)?.positionMs ?? -1) / 1000 }
    private func song(_ engine: HeadlessEngine) -> String? { timing(engine)?.song?.label }

    /// `seconds` of ticks, a tick's sound taken before each once there is some; the left channel heard.
    @discardableResult
    private func play(_ engine: HeadlessEngine, _ seconds: Double) -> [Float] {
        var heard: [Float] = []
        for _ in 0..<Int((seconds * 60).rounded()) {
            if let m = media(engine), let ring = m.audioDecoder?.ring, m.transport == .playing { _ = waitUntil(5) { ring.framesAvailable >= 960 || ring.isEnded } }
            let pulled = engine.pullAudio(frames: 800)
            heard += stride(from: 0, to: pulled.count, by: 2).map { pulled[$0] }
            engine.tick()
        }
        return heard
    }

    @discardableResult
    private func run(_ engine: HeadlessEngine, _ text: String, line: UInt = #line) -> CommandResultKind? {
        XCTAssertNil(engine.send(text, source: .ui), text, line: line)
        engine.tick()
        return engine.lastExecuted.last.map { CommandResultKind($0.result) }
    }

    enum CommandResultKind { case ok, noop, other
        init(_ result: CommandResult) { switch result { case .ok: self = .ok; case .noop: self = .noop; default: self = .other } }
    }

    // MARK: - Playing

    /// "one long sound": its position moves with what is heard, each song at its own level, and the topic and OSC say which.
    func test_itPlaysItsSongsInTurnAndSaysWhich() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        XCTAssertEqual(timing(engine)?.durationMs, 5500, "with Loop, to where the first song starts again")
        XCTAssertEqual(timing(engine)?.song, SetTiming(place: 1, of: 3, label: "Morning", ref: Self.song(0), startMs: 0, endMs: 3000, starts: [0, 2500, 4000]))
        XCTAssertEqual(engine.control.lastSongs, [OSCFeedback.channelSong(1, name: "Morning", place: 1, of: 3)])
        XCTAssertEqual(engine.control.answerVariables(query: "/o/channel/1/song"), OSCFeedback.channelSong(1, name: "Morning", place: 1, of: 3))
        var heard = play(engine, 2)
        XCTAssertEqual(position(engine), 2, accuracy: 0.05)
        XCTAssertEqual(heard.last ?? 0, 0.1, accuracy: 0.001)
        // "The song playing is the last to have come halfway through its crossfade."
        heard = play(engine, 0.7)
        XCTAssertEqual(song(engine), "Morning")
        heard = play(engine, 0.15)
        XCTAssertEqual(song(engine), "Tide")
        heard = play(engine, 0.65)
        XCTAssertEqual(position(engine), 3.5, accuracy: 0.05)
        XCTAssertEqual(heard.last ?? 0, 0.2, accuracy: 0.001)
        play(engine, 1.5)
        XCTAssertEqual(song(engine), "Ocean")
        // Over the seam, "its position back to 0 as the first song starts".
        heard = play(engine, 1.5)
        XCTAssertEqual(position(engine), 1, accuracy: 0.05)
        XCTAssertEqual(song(engine), "Morning")
        XCTAssertEqual(heard.last ?? 0, 0.1, accuracy: 0.001)
        let songs = events.all.compactMap { $0["content"]?.objectValue?["song"]?.objectValue?["label"]?.stringValue }.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        XCTAssertEqual(songs, ["Morning", "Tide", "Ocean", "Morning"])
        let last = try XCTUnwrap(events.all.last?["content"]?.objectValue)
        XCTAssertEqual(last["songStarts"], .array([.number(0), .number(2500), .number(4000)]))
        XCTAssertEqual(last["song"]?.objectValue?["of"], .number(3))
        XCTAssertEqual(last["label"], .string("Walk-in"))
        XCTAssertNil(media(engine)?.source?.isVideo == true ? 1 : nil)
    }

    /// "Each song's gain, the set's and the channel's add, in dB."
    func test_theGainsAdd() throws {
        let engine = try engine(gain: -6, songGains: [-6, nil, nil])
        run(engine, "channel 1 gain -6")
        run(engine, "channel 1 write media \(Self.set)")
        XCTAssertEqual(play(engine, 1).last ?? 0, 0.1 * AudioGraph.linear(-18), accuracy: 0.0005)
        XCTAssertEqual(play(engine, 2.5).last ?? 0, 0.2 * AudioGraph.linear(-12), accuracy: 0.0005)
    }

    /// On a channel no audio output is named by, it goes on by the tick, silent, and says the same.
    func test_withNoSoundItGoesOnByTheTick() throws {
        let engine = try engine(sound: false)
        run(engine, "channel 1 write media \(Self.set)")
        XCTAssertNil(media(engine)?.audio)
        play(engine, 3.5)
        XCTAssertEqual(position(engine), 3.5, accuracy: 0.02)
        XCTAssertEqual(song(engine), "Tide")
        run(engine, "channel 1 skip")
        XCTAssertEqual(position(engine), 4, accuracy: 0.02)
        play(engine, 2)
        XCTAssertEqual(position(engine), 0.5, accuracy: 0.04, "over the seam")
        run(engine, "channel 1 end hold")
        play(engine, 8)
        XCTAssertEqual(position(engine), 6, accuracy: 0.001)
        run(engine, "channel 1 end loop")
        play(engine, 1)
        XCTAssertEqual(position(engine), 1, accuracy: 0.05, "once held at its end, from its first song")
    }

    // MARK: - Its end

    func test_holdStaysAtItsEndAndClearClears() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set) end hold")
        XCTAssertEqual(timing(engine)?.durationMs, 6000)
        let heard = play(engine, 7)
        XCTAssertEqual(position(engine), 6)
        XCTAssertEqual(heard.last, 0)
        XCTAssertEqual(song(engine), "Ocean")
        run(engine, "channel 1 write media \(Self.set) end clear transition 1 offset 0")
        var cleared: Double?
        for tick in 1...480 where cleared == nil {
            play(engine, 1.0 / 60)
            if engine.lastExecuted.contains(where: { $0.source.kind == .engine && $0.command.cmd == "channel.clear" }) { cleared = Double(tick) / 60 }
        }
        XCTAssertEqual(try XCTUnwrap(cleared, "the engine cleared it"), 6, accuracy: 0.05)
        XCTAssertEqual(engine.state.channels[1]?.content, .empty)
    }

    /// "Loop changed to Hold while the first song is already coming in plays the whole set once more".
    func test_theEndActionChangedOnBothSidesOfTheSeam() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 5.4)
        run(engine, "channel 1 end hold")
        XCTAssertEqual(timing(engine)?.durationMs, 6000)
        play(engine, 2)
        XCTAssertEqual(position(engine), 6, "before the seam: it ends")
        run(engine, "channel 1 end loop")
        play(engine, 5.6)
        XCTAssertEqual(position(engine), 0.1, accuracy: 0.06)
        run(engine, "channel 1 end hold")
        let heard = play(engine, 2)
        XCTAssertEqual(position(engine), 2.1, accuracy: 0.08, "past it: the set once more")
        XCTAssertEqual(heard.last ?? 0, 0.1, accuracy: 0.001)
        play(engine, 5)
        XCTAssertEqual(position(engine), 6)
    }

    // MARK: - Moving

    func test_aSeekIntoASongAndIntoACrossfade() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 0.5)
        run(engine, "channel 1 seek 3.2")
        XCTAssertEqual(position(engine), 3.2, accuracy: 0.001)
        XCTAssertEqual(song(engine), "Tide")
        var heard = play(engine, 0.3)
        XCTAssertEqual(heard.last ?? 0, 0.2, accuracy: 0.001)
        XCTAssertEqual(position(engine), 3.5, accuracy: 0.05)
        run(engine, "channel 1 seek 2.75")
        heard = play(engine, 0.05)
        XCTAssertEqual(heard.last ?? 0, (0.1 + 0.2) * 0.7071, accuracy: 0.03, "both songs, in the middle of it")
        run(engine, "channel 1 seek 99")
        XCTAssertEqual(position(engine), 5.499, accuracy: 0.002, "a seek never ends it")
    }

    /// Spec 13 §9, the table of moves, playing.
    func test_skipAndBackWhilePlaying() throws {
        let engine = try engine(songs: [5, 5, 5])
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 1)
        XCTAssertEqual(run(engine, "channel 1 skip"), .ok)
        XCTAssertEqual(song(engine), "Tide", "after a move, the song moved to, at once")
        XCTAssertEqual(position(engine), 4.5, accuracy: 0.01)
        var heard = play(engine, 1.5)
        XCTAssertEqual(heard.last ?? 0, 0.2, accuracy: 0.001)
        // The file opens in real time while the test's device takes sound as fast as it comes.
        XCTAssertEqual(position(engine), 6, accuracy: 0.25)
        XCTAssertGreaterThan(heard.map { abs($0) }.min() ?? 0, 0.09, "never silent between them")
        // Not three seconds in: the one before. More than three: its own beginning.
        run(engine, "channel 1 back")
        XCTAssertEqual(song(engine), "Morning")
        play(engine, 3.5)
        run(engine, "channel 1 back")
        XCTAssertEqual(song(engine), "Morning")
        XCTAssertEqual(position(engine), 0, accuracy: 0.01)
        play(engine, 0.5)
        run(engine, "channel 1 back")
        XCTAssertEqual(position(engine), 0, accuracy: 0.01, "on the first song, its beginning")
        // "So two quick presses of Next go two songs on"; on the last with Loop, the first.
        play(engine, 0.3)
        run(engine, "channel 1 skip")
        run(engine, "channel 1 skip")
        XCTAssertEqual(song(engine), "Ocean")
        heard = play(engine, 1.5)
        XCTAssertEqual(heard.last ?? 0, 0.4, accuracy: 0.001)
        run(engine, "channel 1 skip")
        XCTAssertEqual(song(engine), "Morning")
        // And without it, nothing.
        run(engine, "channel 1 skip")
        run(engine, "channel 1 skip")
        run(engine, "channel 1 end hold")
        play(engine, 1)
        let before = position(engine)
        run(engine, "channel 1 skip")
        play(engine, 0.1)
        XCTAssertEqual(position(engine), before + 0.1, accuracy: 0.05)
        XCTAssertEqual(song(engine), "Ocean")
    }

    /// "The same place, paused": where a song starts, with nothing of the one before it when it plays.
    func test_skipAndBackWhilePausedAndStopped() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 1)
        run(engine, "channel 1 pause")
        run(engine, "channel 1 skip")
        XCTAssertEqual(position(engine), 2.5, accuracy: 0.001)
        XCTAssertEqual(song(engine), "Tide")
        XCTAssertEqual(engine.state.channels[1]?.content.media?.transport, .paused)
        XCTAssertEqual(play(engine, 0.5).filter { $0 != 0 }, [], "and quiet")
        XCTAssertEqual(position(engine), 2.5, accuracy: 0.001)
        run(engine, "channel 1 play")
        let heard = play(engine, 0.4)
        let sounding = heard.drop { $0 == 0 }
        XCTAssertEqual(sounding.dropFirst(2_000).first ?? 0, 0.2, accuracy: 0.001, "Tide alone, at its own level")
        run(engine, "channel 1 stop")
        XCTAssertEqual(position(engine), 0)
        run(engine, "channel 1 skip")
        XCTAssertEqual(engine.state.channels[1]?.content.media?.transport, .paused)
        XCTAssertEqual(position(engine), 2.5, accuracy: 0.001)
        run(engine, "channel 1 back")
        XCTAssertEqual(position(engine), 0, accuracy: 0.001)
        run(engine, "channel 1 play")
        XCTAssertEqual(play(engine, 0.5).last ?? 0, 0.1, accuracy: 0.001)
    }

    /// `stop` then `skip` goes on from the first song, in one group too; and `play` after a `skip` that had nowhere to go still
    /// sounds.
    func test_stopThenSkip() throws {
        let engine = try engine(songs: [5, 5, 5])
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 5.5)
        XCTAssertEqual(song(engine), "Tide")
        XCTAssertNil(engine.send(group: ["channel 1 stop", "channel 1 skip"], source: .ui))
        engine.tick()
        XCTAssertEqual(song(engine), "Tide", "the second, not the third")
        XCTAssertEqual(position(engine), 4.5, accuracy: 0.001)
        XCTAssertEqual(engine.state.channels[1]?.content.media?.transport, .paused)
        let one = try self.engine(songs: [5])
        run(one, "channel 1 write media \(Self.set) end hold")
        play(one, 1)
        run(one, "channel 1 stop")
        run(one, "channel 1 skip")
        XCTAssertEqual(position(one), 0)
        run(one, "channel 1 play")
        XCTAssertEqual(play(one, 0.5).last ?? 0, 0.1, accuracy: 0.001)
        XCTAssertEqual(position(one), 0.5, accuracy: 0.06)
    }

    func test_pauseAndStop() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 3.2)
        run(engine, "channel 1 pause")
        let paused = position(engine)
        play(engine, 1)
        XCTAssertEqual(position(engine), paused, accuracy: 0.001)
        run(engine, "channel 1 play")
        XCTAssertEqual(play(engine, 0.3).last ?? 0, 0.2, accuracy: 0.001)
        XCTAssertEqual(position(engine), paused + 0.3, accuracy: 0.05)
        run(engine, "channel 1 stop")
        run(engine, "channel 1 play")
        XCTAssertEqual(play(engine, 0.5).last ?? 0, 0.1, accuracy: 0.001)
        XCTAssertEqual(position(engine), 0.5, accuracy: 0.06)
    }

    func test_onAnythingElseTheyAreNoop() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.song(0))")
        XCTAssertEqual(run(engine, "channel 1 skip"), .noop)
        XCTAssertNil(timing(engine)?.song)
        XCTAssertEqual(engine.control.lastSongs, [])
    }

    // MARK: - What it took, and what is on air

    /// "Editing the set changes the next write, never what is playing."
    func test_anEditWhileItPlays() throws {
        let engine = try engine(songs: [3, 2, 2, 2])
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 0.5)
        run(engine, "edit media \(Self.set) tracks [\"\(Self.song(3))\"]")
        play(engine, 0.5)
        XCTAssertEqual(song(engine), "Morning")
        XCTAssertEqual(timing(engine)?.song?.of, 4)
        // "one since taken out of the set included", and the set itself.
        for id in [Self.song(1), Self.song(3), Self.set] { XCTAssertTrue(engine.control.onAirIDs().contains(id), id) }
        run(engine, "channel 1 write media \(Self.set)")
        XCTAssertEqual(timing(engine)?.song?.of, 1)
        XCTAssertEqual(play(engine, 0.5).last ?? 0, 0.3, accuracy: 0.001)
        play(engine, 1)
        XCTAssertFalse(engine.control.onAirIDs().contains(Self.song(1)), "off once the write it was in has gone")
    }

    /// "A song that is missing ... is left out as the write lands", and a set with none is missing.
    func test_missingSongs() throws {
        let engine = try engine(files: [0, 2])
        run(engine, "channel 1 write media \(Self.set)")
        XCTAssertEqual(timing(engine)?.song?.of, 2)
        XCTAssertEqual(timing(engine)?.song?.starts, [0, 2500])
        XCTAssertEqual(play(engine, 3.5).last ?? 0, 0.4, accuracy: 0.001)
        for name in Self.names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".wav")) }
        let none = try self.engine(files: [])
        XCTAssertNil(none.send("channel 1 write media \(Self.set)"))
        none.tick(count: 3)
        XCTAssertNil(none.control.model.channels[1]?.live.media?.audio)
    }

    /// "A song that can't be read once it is playing is skipped as `skip` does, and the channel's `errors` badge names it."
    func test_aFileThatGoesWhileItPlays() throws {
        let engine = try engine()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Tide.wav"))
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 3.6)
        XCTAssertEqual(song(engine), "Ocean")
        XCTAssertEqual(play(engine, 0.3).last ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(position(engine), 5.4, accuracy: 0.1)
        XCTAssertTrue(engine.engine.log.recent.contains { $0.level == .error && $0.message.contains("Tide") && $0.message.contains("Walk-in") }, "\(engine.engine.log.recent)")
        XCTAssertEqual(timing(engine)?.soundFailed, false)
    }

    /// A song's file written over under the same name while the set plays is another file: the walk finds other bytes there,
    /// so what was put in its place is never heard (found in stage 3's review). It is skipped once five seconds of tries on
    /// the real clock have passed, as `test_aFileThatGoesWhileItPlays` has it, which this test's faster ticks don't wait for.
    func test_aSongWrittenOverUnderItsNameIsNotPlayed() throws {
        // The next song is opened ten seconds ahead, so the first is long enough for that to come after the write over.
        let engine = try engine(songs: [20, 2, 2])
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 0.5)
        try wav("Tide.wav", seconds: 2, level: 0.9)
        let place = try XCTUnwrap(MediaLocation(.mediaRoot, "Tide.wav"))
        engine.control.mediaFiles[place] = .holds("sha256:" + String(repeating: "9", count: 64))
        let heard = play(engine, 20.5)
        XCTAssertFalse(heard.contains { abs($0) > 0.45 }, "nothing of the other file, at \(heard.map { abs($0) }.max() ?? 0)")
    }

    func test_noneOfItsFilesCanBeRead() throws {
        let engine = try engine()
        for name in Self.names { try? Data("not sound".utf8).write(to: folder.appendingPathComponent(name + ".wav")) }
        run(engine, "channel 1 write media \(Self.set)")
        XCTAssertTrue(waitUntil(10) {
            engine.tick()
            return timing(engine)?.soundFailed == true
        })
        XCTAssertNil(media(engine)?.audio)
        let before = position(engine)
        play(engine, 1)
        XCTAssertEqual(position(engine), before + 1, accuracy: 0.1, "silent, and going on")
    }

    /// Spec 9 §4 — "A relaunch comes back in the same song at the same place".
    func test_aRelaunchInTheThirdSong() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 5)
        let kept = engine.control.playheads(at: engine.frame), state = engine.state
        XCTAssertEqual(Double(kept[1] ?? 0), 5000, accuracy: 60)
        let next = try self.engine()
        next.control.replaceState(state, frame: next.frame, playheads: kept)
        next.tick()
        XCTAssertEqual(song(next), "Ocean")
        XCTAssertEqual(play(next, 0.3).last ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(position(next), 5.3, accuracy: 0.12)
    }

    /// Spec 5 §2 — its audio output edited under it: it goes on where it was, on the new graph.
    func test_itsAudioOutputEditedWhileItPlays() throws {
        let engine = try engine()
        run(engine, "channel 1 write media \(Self.set)")
        play(engine, 3.2)
        run(engine, "edit audiooutput 1 delayMs 40")
        XCTAssertEqual(play(engine, 0.4).last ?? 0, 0.2, accuracy: 0.001)
        XCTAssertEqual(position(engine), 3.6, accuracy: 0.1)
        XCTAssertEqual(song(engine), "Tide")
    }
}
