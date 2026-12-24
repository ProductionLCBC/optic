import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 12 §5 and §11, "A clip with sound against the audio clock": what is heard, over the software audio device.
/// The file is a minute of sound whose samples say where in it they are, a line from −1 at its start to 1 at its end,
/// so each buffer pulled reads as a moment in the file, and nothing heard reads as silence.
final class TimecodeSoundTests: XCTestCase {
    static let song = "sha256:" + String(repeating: "50f7", count: 16)
    static let seconds = 60.0

    /// The file, written once a run, in a folder of its own.
    static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oengine-timecode-sound-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let count = Int(seconds * 48_000)
        var data = Data(capacity: 44 + count * 2)
        func text(_ word: String) { data.append(contentsOf: Array(word.utf8)) }
        func add(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func add(_ value: Int16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        // A WAV: PCM, one channel, 48,000 samples a second, 16 bits.
        text("RIFF"); add(UInt32(36 + count * 2)); text("WAVE"); text("fmt "); add(UInt32(16))
        add(Int16(1)); add(Int16(1)); add(UInt32(48_000)); add(UInt32(96_000)); add(Int16(2)); add(Int16(16))
        text("data"); add(UInt32(count * 2))
        for n in 0..<count {
            let line: Double = Double(n) / Double(count) * 2 - 1
            add(Int16(line * 32_000))
        }
        try? data.write(to: folder.appendingPathComponent("line.wav"))
        return folder
    }()

    override class func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private final class Rig {
        let engine: HeadlessEngine
        let sources: FakeSourceFactory
        /// How many frames the device takes each tick: 800 is a sixtieth of a second.
        var pull = 800.0
        private var owed = 0.0
        private var tape: (startNs: Int64, fromMs: Double)?
        /// The last sample heard, as a time in the file; nil for silence.
        var heard: Double?
        var heardAt: [Double?] = []

        init(syncOffsetMs: Int? = nil, kind: MediaKind = .video) throws {
            var library = try EngineFixtures.library()
            library.mediaIndex.add(MediaEntry(id: song, path: "line.wav", kind: kind, size: 1, durationMs: Int(seconds * 1000),
                                              fps: FrameRate(num: 30), width: 1920, height: 1080, hasAudio: true, codec: "avc1",
                                              defaults: MediaDefaults(syncOffsetMs: syncOffsetMs)))
            guard let index = library.channels.firstIndex(where: { $0.number == 1 }) else { throw XCTSkip("channel 1") }
            library.channels[index].audioOutputs = [1]
            var machine = try EngineFixtures.spikeMachine()
            machine.audioOutputs = [AudioOutput(number: 1, label: "A", device: .uid("A"), channels: [0, 1])]
            machine.clocks.timecode.input = .ltc(device: "BlackHole2ch_UID", channel: 1)
            let backend = RecordingBackend(), log = EngineLog(category: "harness")
            sources = FakeSourceFactory()
            sources.readyAfterTicks = 6
            engine = try HeadlessEngine(library: library, machine: machine, media: MediaFolders(mediaRoot: folder), backend: backend, sourceFactory: sources,
                                        posters: FakePosterProvider(backend: backend), text: FakeTextProvider(backend: backend),
                                        audio: AudioSystem(outputs: machine.audioOutputs, factory: SoftwareAudioDeviceFactory(), log: log), log: log)
            engine.engine.audio?.start()
            engine.tick(count: 2)
        }

        func send(_ text: String, line: UInt = #line) { XCTAssertNil(engine.send(text, source: .ui), text, line: line) }

        func play(_ label: String) {
            engine.timecode.play(label, at: .fps25)
            let start = TimecodeLabel(label) ?? .zero, hour = TimecodeLabel("01:00:00:00") ?? .zero
            tape = (engine.clock.now().nanoseconds, Double(TimecodeRate.fps25.nanoseconds(from: hour, to: start)) / 1_000_000)
        }

        var spot: Double {
            guard let tape else { return .nan }
            return tape.fromMs + Double(engine.control.timecodeHostNs(at: engine.control.model.frame) - tape.startNs) / 1_000_000
        }

        var media: MediaRuntime? { engine.control.model.channels[1]?.live.media }

        /// The decoders keep up, as they do on a Mac where a tick lasts a sixtieth of a second.
        private func settle() {
            let rt = engine.control.model.channels[1]
            var decoders: [any SoundDecoder] = rt?.soundTails.compactMap(\.media.audioDecoder) ?? []
            if let own = rt?.live.media?.audioDecoder { decoders.append(own) }
            if let next = rt?.current?.onItsWay?.decoder { decoders.append(next) }
            for decoder in decoders {
                let until = Date().addingTimeInterval(10)
                while !decoder.isFailed, !decoder.rings.allSatisfy({ $0.isEnded || $0.framesAvailable >= 4000 }) {
                    if Date() > until { return XCTFail("a decoder keeps up") }
                    Thread.sleep(forTimeInterval: 0.0005)
                }
            }
        }

        func tick(_ count: Int = 1) {
            for _ in 0..<count {
                settle()
                owed += pull
                let frames = Int(owed)
                owed -= Double(frames)
                let out = engine.pullAudio(frames: frames)
                let value = out.count >= 2 ? Double(out[out.count - 2]) : 0
                let place: Double = (value * 32_768 / 32_000 + 1) / 2
                heard = value == 0 ? nil : place * seconds * 1000
                heardAt.append(heard)
                engine.tick()
            }
        }

        var drawn: Double? {
            guard case .instance(_, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source else { return nil }
            return ms
        }
        var state: String? { engine.control.mediaTimings(at: engine.control.model.frame)[1]?.follow?.state }
        var opened: Int { sources.opened.count }
    }

    /// The picture and the sound at the spot; `apart` allows for the buffer the start fell in.
    private func assertTogether(_ rig: Rig, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(rig.drawn ?? .nan, rig.spot, accuracy: 40, "the picture \(message)", line: line)
        XCTAssertEqual(rig.heard ?? .nan, rig.drawn ?? .nan, accuracy: 18, "the sound \(message)", line: line)
    }

    /// "Its first frame, silent"; then picture and sound start together, the clock at the spot, the samples before it let go by.
    func test_itWaitsSilentAndStartsWithTheTrack() throws {
        let rig = try Rig()
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00")
        rig.tick(60)
        XCTAssertEqual(rig.state, "waiting")
        XCTAssertEqual(rig.heardAt.compactMap { $0 }, [])
        XCTAssertEqual(rig.drawn, 0)
        rig.play("01:00:00:00")
        rig.tick(8)
        XCTAssertEqual(rig.state, "following")
        XCTAssertNotNil(rig.heard)
        // Its sound comes up over 20 ms; a sample reads as its time from then.
        rig.tick(5)
        assertTogether(rig, "just after the start")
        rig.tick(600)
        assertTogether(rig, "ten seconds on")
        XCTAssertEqual(rig.opened, 1)
        XCTAssertEqual(rig.engine.engine.audio?.underruns, 0)
    }

    /// Started half a second in, more than its ring holds: the sound catches up while the picture plays.
    func test_itCatchesUpHalfASecond() throws {
        let rig = try Rig()
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00")
        rig.tick(30)
        rig.play("01:00:00:09")
        rig.tick(26)
        assertTogether(rig)
        XCTAssertEqual(rig.opened, 1, "with its own reader")
        XCTAssertEqual(rig.engine.engine.audio?.underruns, 0, "silent by design isn't an underrun")
    }

    func test_firedLateItsSoundLandsWithItsPicture() throws {
        for clauses in ["", " transition 2 0.5 once audiotransition 2 once"] {
            let rig = try Rig()
            rig.play("01:00:20:00")
            rig.tick(30)
            rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00" + clauses)
            rig.tick(17)
            XCTAssertEqual(rig.heardAt.compactMap { $0 }, [], "not before its picture")
            rig.tick(60)
            assertTogether(rig, clauses)
            rig.tick(300)
            assertTogether(rig, clauses)
            XCTAssertEqual(rig.opened, 1)
        }
    }

    /// "the file plays on, and the cut comes on the frame timecode gets there, the sound ramped as a seek's is."
    func test_aJumpMovesPictureAndSoundTogether() throws {
        let rig = try Rig()
        rig.play("01:00:00:00")
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00")
        rig.tick(120)
        rig.play("01:00:40:00")
        let from = rig.heardAt.count
        rig.tick(45)
        assertTogether(rig)
        let during = rig.heardAt[from...].compactMap { $0 }
        XCTAssertGreaterThanOrEqual(during.count, 44, "never a gap longer than its ramps")
        let cut = try XCTUnwrap(during.firstIndex { $0 > 30_000 })
        XCTAssertTrue(during[..<max(0, cut - 1)].allSatisfy { $0 < 5000 }, "the old spot until the cut")
        XCTAssertTrue(during[(cut + 3)...].allSatisfy { $0 > 39_000 })
        XCTAssertEqual(rig.engine.control.model.channels[1]?.soundTails.count, 0, "and its old sound let go")
    }

    func test_whenTimecodeStopsAFrozenOneIsSilent() throws {
        let rig = try Rig()
        rig.play("01:00:00:00")
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00 onstop freeze")
        rig.tick(120)
        rig.engine.timecode.silence()
        rig.tick(45)
        XCTAssertEqual(rig.state, "frozen")
        let picture = rig.drawn, from = rig.heardAt.count
        rig.tick(60)
        XCTAssertEqual(rig.heardAt[from...].compactMap { $0 }, [])
        XCTAssertEqual(rig.drawn, picture)
        rig.play("01:00:30:00")
        rig.tick(60)
        assertTogether(rig)
    }

    /// Spec 4 §11 — a sync offset puts the picture or the sound late; "the spot is compared with the file's own time,
    /// not the shifted picture's, or such a file would be moved for ever" (the area's plan).
    func test_aSyncOffsetIsNoReasonToMoveIt() throws {
        for offset in [-300, 300] {
            let rig = try Rig(syncOffsetMs: offset)
            rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00")
            rig.tick(30)
            XCTAssertEqual(rig.drawn, 0, "its first frame, never nothing")
            rig.play("01:00:00:00")
            rig.tick(600)
            XCTAssertEqual(rig.opened, 1, "\(offset) ms")
            XCTAssertEqual(rig.drawn ?? 0, rig.spot + Double(min(0, offset)), accuracy: 40, "\(offset) ms: the picture")
            XCTAssertEqual(rig.heard ?? 0, rig.spot - Double(max(0, offset)), accuracy: 40, "\(offset) ms: the sound")
            // And moved, it lands as it should be.
            rig.play("01:00:40:00")
            rig.tick(75)
            XCTAssertEqual(rig.opened, 2)
            XCTAssertEqual(rig.drawn ?? 0, rig.spot + Double(min(0, offset)), accuracy: 40, "\(offset) ms: the picture, moved")
            XCTAssertEqual(rig.heard ?? 0, rig.spot - Double(max(0, offset)), accuracy: 40, "\(offset) ms: the sound, moved")
        }
    }

    /// An audio device that runs a thousandth fast: moved when it is more than two frames off, and back on its spot.
    func test_aDeviceThatDrifts() throws {
        let rig = try Rig()
        rig.pull = 802
        rig.play("01:00:00:00")
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00")
        rig.tick(60 * 25)
        XCTAssertEqual(rig.opened, 1)
        XCTAssertGreaterThan((rig.drawn ?? 0) - rig.spot, 40)
        rig.tick(60 * 12)
        XCTAssertEqual(rig.opened, 2)
        assertTogether(rig)
    }

    /// "A sound file does, as a video does."
    func test_aSoundFileFollows() throws {
        let rig = try Rig(kind: .audio)
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:00:00")
        rig.tick(30)
        XCTAssertEqual(rig.heardAt.compactMap { $0 }, [])
        rig.play("01:00:00:00")
        rig.tick(60)
        XCTAssertEqual(rig.heard ?? 0, rig.spot, accuracy: 40)
        rig.play("01:00:30:00")
        rig.tick(60)
        XCTAssertEqual(rig.heard ?? 0, rig.spot, accuracy: 40)
    }

    /// Found building Area 30 — a negative sync offset put the picture's time before its first frame, and the channel
    /// drew nothing until it got there: at a cue, and at every seek. Its first frame shows until its time.
    func test_aDelayedPictureShowsItsFirstFrameUntilItsTime() throws {
        let rig = try Rig(syncOffsetMs: -200)
        rig.send("channel 1 write media \(Self.song)")
        rig.tick(8)
        XCTAssertEqual(rig.drawn, 0)
        rig.tick(60)
        rig.send("channel 1 seek 0:20")
        rig.tick(10)
        XCTAssertEqual(rig.drawn, 20_000)
    }
}
