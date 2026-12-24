import XCTest
import OCore
@testable import OEngine

/// Spec 12 §5 and §11, "Following, in the headless engine with sources that take ticks to be ready": the rule
/// (`FollowRuleTests`) carried out on the channels, on pictures without sound. Over every tick of every test here,
/// "every output presents", and channel 1 never draws the file's poster but where the spec has it.
final class TimecodeFollowTests: XCTestCase {
    typealias E = EngineFixtures
    static let song = "sha256:" + String(repeating: "50f6", count: 16)
    static let bed = "sha256:" + String(repeating: "bed0", count: 16)
    static let ms: Int64 = 1_000_000

    /// `song`, a minute long, and `bed`, which follows nothing: both videos the fake sources play.
    final class Rig {
        let engine: HeadlessEngine
        let sources: FakeSourceFactory
        var posters = 0
        /// Where timecode is: its label's distance from 01:00:00:00 at a moment, in milliseconds.
        private var tape: (startNs: Int64, fromMs: Double)?
        private let file: StaticString, line: UInt

        init(_ change: (inout Library, inout Machine) -> Void = { _, _ in }, file: StaticString = #filePath, line: UInt = #line) throws {
            var library = try E.library(), machine = try E.spikeMachine()
            guard let dawn = library.mediaIndex.entries.first(where: { $0.id == E.dawn }) else { throw XCTSkip("no dawn") }
            for id in [TimecodeFollowTests.song, TimecodeFollowTests.bed] {
                library.mediaIndex.add(MediaEntry(id: id, path: dawn.path, kind: .video, size: 1, durationMs: 60_000, fps: FrameRate(num: 30),
                                                  width: 1920, height: 1080, hasAudio: false, codec: "avc1", poster: dawn.poster))
            }
            machine.clocks.timecode.input = .ltc(device: "BlackHole2ch_UID", channel: 1)
            change(&library, &machine)
            engine = try HeadlessEngine(library: library, machine: machine, media: E.media)
            sources = try XCTUnwrap(engine.fakeSources)
            sources.readyAfterTicks = 6
            (self.file, self.line) = (file, line)
            engine.tick(count: 3)
        }

        func send(_ text: String, line: UInt = #line) {
            if let rejection = engine.send(text, source: .ui) { XCTFail("\(text): \(rejection.message)", file: file, line: line) }
        }

        /// LTC from `label`, from now on.
        func play(_ label: String, at rate: TimecodeRate = .fps25, speed: Double = 1) {
            engine.timecode.play(label, at: rate, speed: speed)
            let start = TimecodeLabel(label) ?? .zero, hour = TimecodeLabel("01:00:00:00") ?? .zero
            tape = (engine.clock.now().nanoseconds, Double(rate.nanoseconds(from: hour, to: start)) / 1_000_000)
        }

        /// The spot of a file whose In is at 01:00:00:00, at the frame just built.
        var spot: Double {
            guard let tape else { return .nan }
            return tape.fromMs + Double(engine.control.timecodeHostNs(at: engine.control.model.frame) - tape.startNs) / 1_000_000
        }

        func tick(_ count: Int = 1, line: UInt = #line) {
            for _ in 0..<count {
                let before = engine.sinks.mapValues(\.presentedFrames.count)
                engine.tick()
                for (output, sink) in engine.sinks {
                    XCTAssertEqual(sink.presentedFrames.count, (before[output] ?? 0) + 1, "output \(output) presents every tick", file: file, line: line)
                }
                if case .texture(let t)? = pass()?.incoming.source, t == engine.posterHandle(for: TimecodeFollowTests.song) { posters += 1 }
            }
        }

        func seconds(_ s: Double, line: UInt = #line) { tick(Int((s * 60).rounded()), line: line) }

        func pass(_ channel: Int = 1) -> ChannelPass? { engine.lastPlan?.channelPasses.first { $0.channel == channel } }

        /// What a channel draws: whose picture, and at what time in it.
        func drawn(_ channel: Int = 1) -> (ref: String, ms: Double)? {
            guard case .instance(let handle, let ms)? = pass(channel)?.incoming.source,
                  let source = engine.engine.sources.source(handle) as? FakeSource else { return nil }
            return (source.request.entry.id, ms)
        }

        func state(_ channel: Int = 1) -> String? { engine.control.mediaTimings(at: engine.control.model.frame)[channel]?.follow?.state }

        /// The channel draws the song on its spot.
        func assertOnSpot(_ accuracy: Double = 0.01, channel: Int = 1, _ message: String = "", line: UInt = #line) {
            XCTAssertEqual(drawn(channel)?.ref, TimecodeFollowTests.song, message, file: file, line: line)
            XCTAssertEqual(drawn(channel)?.ms ?? .nan, spot, accuracy: accuracy, message, file: file, line: line)
        }

        /// The bed live on channel 1, then the song's cue.
        func fire(_ clauses: String = "timecode at 01:00:00:00") {
            send("channel 1 write media \(TimecodeFollowTests.bed)")
            tick(20)
            send("channel 1 write media \(TimecodeFollowTests.song) \(clauses)")
            posters = 0
        }

        var opened: [FakeSource] { sources.opened.filter { $0.request.entry.id == TimecodeFollowTests.song } }
        /// The readers open and not let go: one for each channel that plays, and no more.
        var live: [FakeSource] { sources.liveSources.filter { $0.request.entry.id == TimecodeFollowTests.song } }
    }

    // MARK: - Fired before its song

    /// "A file waits and starts on the right frame, from a track that begins on its start".
    func test_itWaitsAndStartsWithTheTrack() throws {
        let rig = try Rig()
        rig.fire()
        rig.seconds(1)
        XCTAssertEqual(rig.state(), "waiting")
        XCTAssertEqual(rig.drawn()?.ref, Self.song)
        XCTAssertEqual(rig.drawn()?.ms, 0, "its first frame")
        rig.play("01:00:00:00")
        rig.tick(4)
        XCTAssertEqual(rig.drawn()?.ms, 0, "no reading yet: LTC counts from its second frame")
        rig.tick(4)
        XCTAssertEqual(rig.state(), "following")
        rig.assertOnSpot()
        rig.seconds(20)
        rig.assertOnSpot()
        XCTAssertEqual(rig.opened.count, 1, "its reader, already at In, catches up")
    }

    /// MTC's readings are two frames apart, its rate named and then told: a file follows them as it does LTC's.
    func test_itFollowsMTC() throws {
        // 23.976 and 29.97 come named 24 and 30, and are told by their length while the file already follows.
        for rate in TimecodeRate.allCases {
            let rig = try Rig()
            rig.send("timecode follow off")
            rig.tick(2)
            rig.engine.timecode.pace = .mtc
            rig.send("timecode follow on")
            rig.tick(2)
            rig.fire()
            rig.seconds(1)
            XCTAssertEqual(rig.state(), "waiting")
            rig.play("01:00:00:00", at: rate)
            rig.seconds(1)
            XCTAssertEqual(rig.state(), "following", rate.name)
            rig.seconds(9)
            rig.assertOnSpot(1, rate.name)
            XCTAssertEqual(rig.engine.control.timecode.tracker.reading?.rate, rate)
            XCTAssertEqual(rig.opened.count, 1, rate.name)
        }
    }

    /// "and from one already well in".
    func test_furtherInItCutsFromItsFirstFrame() throws {
        let rig = try Rig()
        rig.fire()
        rig.seconds(1)
        rig.play("01:00:10:00")
        rig.tick(20)
        XCTAssertEqual(rig.drawn()?.ms, 0)
        XCTAssertEqual(rig.state(), "waiting")
        rig.tick(20)
        rig.assertOnSpot()
        XCTAssertEqual(rig.opened.map { $0.request.startMs ?? 0 }.count, 2)
        XCTAssertEqual(rig.live.count, 1, "the reader at In let go")
        XCTAssertEqual(rig.engine.log.recent.filter { $0.message.contains("dawn") && $0.message.contains("moved on 10.") }.count, 1)
    }

    /// A cue fired as the count-in runs: its first frame, then the song's first beat.
    func test_firedDuringTheCountIn() throws {
        let rig = try Rig()
        rig.play("00:59:57:00")
        rig.seconds(1)
        rig.fire()
        rig.seconds(1)
        XCTAssertEqual(rig.state(), "waiting")
        XCTAssertEqual(rig.drawn()?.ms, 0)
        rig.seconds(2)
        rig.assertOnSpot()
        XCTAssertEqual(rig.opened.count, 1)
    }

    /// "stays waiting when timecode stops before the song".
    func test_itStaysWaitingWhenTimecodeStopsBeforeTheSong() throws {
        for stop in ["freeze", "runon 0:01", "play"] {
            let rig = try Rig()
            rig.play("00:59:50:00")
            rig.seconds(1)
            rig.fire("timecode at 01:00:00:00 onstop \(stop)")
            rig.seconds(1)
            rig.engine.timecode.silence()
            rig.seconds(15)
            XCTAssertEqual(rig.state(), "waiting")
            XCTAssertEqual(rig.drawn()?.ms, 0)
        }
    }

    // MARK: - Fired late

    /// "comes up mid-song on the right frame, with a cut ..., never through its poster". Until then "the channel keeps what it showed".
    func test_firedLateWithACut() throws {
        let rig = try Rig()
        rig.play("01:00:20:00")
        rig.seconds(1)
        rig.fire()
        var last = try XCTUnwrap(rig.drawn()).ms
        for tick in 0..<30 {
            rig.tick()
            let bed = try XCTUnwrap(rig.drawn(), "tick \(tick)")
            XCTAssertEqual(bed.ref, Self.bed, "tick \(tick)")
            XCTAssertEqual(bed.ms, last + 1000.0 / 60, accuracy: 0.01, "and it plays on")
            last = bed.ms
        }
        rig.tick(2)
        rig.assertOnSpot()
        XCTAssertNil(rig.pass()?.outgoing)
        XCTAssertEqual(rig.state(), "following")
        rig.seconds(10)
        rig.assertOnSpot()
        XCTAssertEqual(rig.opened.map { ($0.request.startMs ?? 0) - 21_000 }.first ?? 0, 500 + 1000.0 * 21 / 60, accuracy: 20)
        XCTAssertEqual(rig.opened.count, 1)
        XCTAssertEqual(rig.posters, 0)
    }

    /// "and with a dissolve": it starts on the frame timecode gets there, from what the channel showed.
    func test_firedLateWithADissolve() throws {
        let rig = try Rig()
        rig.play("01:00:20:00")
        rig.seconds(1)
        rig.fire("timecode at 01:00:00:00 transition 2 0.5 once")
        rig.tick(30)
        XCTAssertEqual(rig.drawn()?.ref, Self.bed)
        XCTAssertNil(rig.pass()?.transition)
        rig.tick(2)
        let first = try XCTUnwrap(rig.pass()?.transition)
        XCTAssertLessThan(first.progress, 0.08)
        rig.assertOnSpot()
        XCTAssertNotNil(rig.pass()?.outgoing)
        rig.tick(15)
        XCTAssertEqual(try XCTUnwrap(rig.pass()?.transition).progress, 0.5, accuracy: 0.07)
        rig.assertOnSpot()
        rig.tick(20)
        XCTAssertNil(rig.pass()?.transition)
        XCTAssertEqual(rig.posters, 0)
        XCTAssertEqual(rig.sources.liveSources.filter { $0.request.entry.id == Self.bed }.count, 0)
    }

    /// Its transition, grade and gain land together: until then the channel keeps its own.
    func test_whatItsCueSetsWaitsWithIt() throws {
        let rig = try Rig { library, _ in library.grades = [Grade(number: 7, label: "Dark", brightness: -0.5)] }
        rig.play("01:00:20:00")
        rig.seconds(1)
        rig.fire()
        // The same run: one before the write, one after it, and one on another channel.
        rig.engine.tick(count: 60)
        rig.send("channel 1 write media \(Self.bed)")
        rig.tick(10)
        XCTAssertNil(rig.engine.send(group: ["channel 1 gain -6", "channel 1 write media \(Self.song) timecode at 01:00:00:00", "channel 1 grade 7",
                                             "channel 2 gain -3"], source: .ui))
        rig.tick(10)
        XCTAssertEqual(rig.engine.state.channels[1]?.attributes.gain.value, -6, "the state has it at once")
        XCTAssertEqual(rig.engine.control.model.channels[1]?.gainDb, 0)
        XCTAssertEqual(rig.engine.control.model.channels[2]?.gainDb, -3)
        XCTAssertEqual(rig.pass()?.grade, .identity)
        rig.tick(24)
        XCTAssertEqual(rig.drawn()?.ref, Self.song)
        XCTAssertEqual(rig.engine.control.model.channels[1]?.gainDb, -6)
        XCTAssertNotEqual(rig.pass()?.grade, .identity)
        XCTAssertEqual(rig.engine.control.earlyAttributes.isEmpty, true)
    }

    /// Text the write takes the place of stays till then too.
    func test_theTextItReplacesStaysUntilItLands() throws {
        let rig = try Rig()
        func words() -> [String] { rig.engine.lastPlan?.stackPasses.first { $0.stack == 1 }?.boxes.compactMap(\.text) ?? [] }
        rig.send("channel 2 write text \"Amazing grace\"")
        rig.play("01:00:20:00")
        rig.seconds(1)
        XCTAssertEqual(words(), ["Amazing grace"])
        rig.send("channel 2 write media \(Self.song) timecode at 01:00:00:00")
        rig.tick(28)
        XCTAssertEqual(words(), ["Amazing grace"])
        rig.tick(8)
        XCTAssertEqual(words(), [])
        rig.assertOnSpot(channel: 2)
    }

    /// "A reader late once, and late every time."
    func test_aReaderThatMissesItsMoment() throws {
        let rig = try Rig()
        rig.play("01:00:10:00")
        rig.seconds(1)
        rig.sources.readyAfterTicks = 45
        rig.fire()
        rig.tick(70)
        XCTAssertEqual(rig.drawn()?.ref, Self.bed)
        rig.tick(35)
        rig.assertOnSpot()
        XCTAssertEqual(rig.opened.count, 2)
        XCTAssertEqual(rig.live.count, 1)

        let slow = try Rig()
        slow.play("01:00:10:00")
        slow.seconds(1)
        slow.sources.readyAfterTicks = 150
        slow.fire()
        slow.seconds(7)
        XCTAssertEqual(slow.opened.count, 3)
        slow.assertOnSpot()
        XCTAssertEqual(slow.live.count, 1)
        slow.sources.readyAfterTicks = 6
        slow.seconds(5)
        slow.assertOnSpot()
        XCTAssertEqual(slow.opened.count, 3, "and it isn't moved again")
        XCTAssertEqual(rig.posters + slow.posters, 0)
    }

    /// "or if timecode stops, jumps out of the file or is switched off first".
    func test_lateAndTimecodeGoes() throws {
        for (stop, state) in [("freeze", "frozen"), ("play", "runningOn")] {
            let rig = try Rig()
            rig.play("01:00:20:00")
            rig.seconds(1)
            rig.engine.timecode.silence()
            rig.tick(32)
            rig.sources.readyAfterTicks = 12
            rig.fire("timecode at 01:00:00:00 onstop \(stop)")
            // Its last reading still counts when the cue is fired, and doesn't when the reader is ready.
            if rig.engine.control.timecodeReading != nil {
                rig.tick(25)
                XCTAssertEqual(rig.state(), state)
                XCTAssertEqual(rig.drawn()?.ref, Self.song)
            }
            XCTAssertEqual(rig.posters, 0)
        }
        let rig = try Rig()
        rig.play("01:00:20:00")
        rig.seconds(1)
        rig.fire()
        rig.tick(3)
        rig.send("timecode follow off")
        rig.tick(5)
        XCTAssertEqual(rig.state(), "off")
        let up = try XCTUnwrap(rig.drawn())
        XCTAssertEqual(up.ref, Self.song)
        rig.tick(30)
        XCTAssertEqual(try XCTUnwrap(rig.drawn()).ms, up.ms + 500, accuracy: 0.01, "playing by itself")
        XCTAssertEqual(rig.posters, 0)
    }

    /// "The spot is past the end. With Hold, the write goes with its transition to the last frame. With Clear, the channel
    /// goes from what it showed to clear, with the clear's transition."
    func test_firedPastItsEnd() throws {
        let rig = try Rig()
        rig.play("01:01:10:00")
        rig.seconds(1)
        rig.fire()
        rig.tick(5)
        XCTAssertEqual(rig.drawn()?.ref, Self.bed)
        rig.tick(4)
        XCTAssertEqual(rig.drawn()?.ref, Self.song)
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 59_999, accuracy: 0.01)
        XCTAssertEqual(rig.state(), "ended")
        XCTAssertEqual(rig.posters, 0)

        let clearing = try Rig()
        clearing.play("01:01:10:00")
        clearing.seconds(1)
        clearing.fire("end clear transition 2 0.5 timecode at 01:00:00:00")
        clearing.tick(1)
        let lines = clearing.engine.lastExecuted.map { ($0.command.cmd, $0.source.kind) }
        XCTAssertEqual(lines.map(\.0), ["channel.write", "channel.clear"])
        XCTAssertEqual(lines.last?.1, .engine)
        XCTAssertEqual(clearing.engine.state.channels[1]?.content, .empty)
        clearing.tick(14)
        let pass = try XCTUnwrap(clearing.pass())
        XCTAssertEqual(try XCTUnwrap(pass.transition).progress, 0.5, accuracy: 0.07, "from what it showed")
        guard case .instance(let handle, _)? = pass.outgoing?.source else { return XCTFail() }
        XCTAssertEqual((clearing.engine.engine.sources.source(handle) as? FakeSource)?.request.entry.id, Self.bed)
        XCTAssertEqual(clearing.opened.count, 0)
        clearing.tick(30)
        XCTAssertNil(clearing.pass())
    }

    /// Another cue while one is on its way takes its place: from what the channel shows, which it never was.
    func test_aCueFiredOverOneOnItsWay() throws {
        let rig = try Rig()
        rig.play("01:00:20:00")
        rig.seconds(1)
        rig.fire()
        rig.tick(5)
        rig.send("channel 1 write media \(Self.song) timecode at 01:00:10:00")
        rig.tick(33)
        XCTAssertEqual(rig.drawn()?.ref, Self.song)
        XCTAssertEqual(rig.drawn()?.ms ?? 0, rig.spot - 10_000, accuracy: 0.01)
        XCTAssertEqual(rig.live.count, 1)
        rig.fire()
        rig.tick(5)
        rig.send("channel 1 clear")
        rig.tick(30)
        XCTAssertNil(rig.pass())
        XCTAssertEqual(rig.sources.liveSources.count, 0)
        rig.fire()
        rig.tick(5)
        rig.send("channel 1 write media \(E.cross)")
        rig.tick(30)
        XCTAssertEqual(rig.live.count, 0)
        XCTAssertNil(rig.state())
    }

    // MARK: - While it follows

    func test_aJumpMovesIt() throws {
        let rig = try Rig()
        rig.play("01:00:00:00")
        rig.fire()
        rig.seconds(5)
        rig.assertOnSpot()
        for label in ["01:00:40:00", "01:00:08:00"] {
            let opened = rig.opened.count, before = try XCTUnwrap(rig.drawn()).ms
            rig.play(label)
            rig.tick(20)
            XCTAssertEqual(try XCTUnwrap(rig.drawn()).ms, before + 20 * 1000.0 / 60, accuracy: 0.01, "it plays on")
            rig.tick(30)
            rig.assertOnSpot(0.01, label)
            XCTAssertEqual(rig.opened.count, opened + 1)
            XCTAssertEqual(rig.live.count, 1)
        }
        XCTAssertEqual(rig.engine.log.recent.filter { $0.message.contains(" moved ") }.count, 2)
        // Before In: its first frame, and it waits. Past its end: its last.
        rig.play("00:59:50:00")
        rig.tick(25)
        XCTAssertEqual(rig.state(), "waiting")
        XCTAssertEqual(rig.drawn()?.ms, 0)
        rig.play("01:05:00:00")
        rig.tick(25)
        XCTAssertEqual(rig.state(), "ended")
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 59_999, accuracy: 0.01)
        rig.play("01:00:30:00")
        rig.tick(50)
        rig.assertOnSpot()
    }

    /// "is moved after slow drift and not by two frames' difference".
    func test_slowDrift() throws {
        let rig = try Rig()
        rig.play("01:00:00:00", speed: 1.0015)
        rig.fire()
        rig.seconds(45)
        XCTAssertEqual(rig.opened.count, 1, "67 ms, at most, is less than two frames")
        rig.seconds(12)
        XCTAssertEqual(rig.opened.count, 2)
        XCTAssertEqual(rig.state(), "following")
    }

    func test_whatItDoesWhenTimecodeStops() throws {
        // Freeze: the picture it had, and back to its spot when timecode runs again.
        let rig = try Rig()
        rig.play("01:00:00:00")
        rig.fire("timecode at 01:00:00:00 onstop freeze")
        rig.seconds(5)
        rig.engine.timecode.silence()
        rig.seconds(0.4)
        XCTAssertEqual(rig.state(), "following", "a short dropout is ridden through")
        rig.seconds(0.3)
        XCTAssertEqual(rig.state(), "frozen")
        let frozen = try XCTUnwrap(rig.drawn()).ms
        rig.seconds(3)
        XCTAssertEqual(rig.drawn()?.ms, frozen)
        rig.play("01:00:20:00")
        rig.tick(20)
        XCTAssertEqual(rig.drawn()?.ms, frozen, "held until the cut (G-305)")
        rig.tick(30)
        rig.assertOnSpot()

        // Run on: five seconds from the last reading, then it freezes.
        let runs = try Rig()
        runs.play("01:00:00:00")
        runs.fire("timecode at 01:00:00:00 onstop runon 0:05")
        runs.seconds(5)
        let last = runs.spot
        runs.engine.timecode.silence()
        runs.seconds(1)
        XCTAssertEqual(runs.state(), "runningOn")
        let left = try XCTUnwrap(runs.engine.control.mediaTimings(at: runs.engine.control.model.frame)[1]?.follow?.leftMs)
        XCTAssertEqual(Double(left), 4000, accuracy: 60)
        runs.seconds(3.8)
        XCTAssertEqual(runs.state(), "runningOn")
        runs.seconds(0.3)
        XCTAssertEqual(runs.state(), "frozen")
        XCTAssertEqual(runs.drawn()?.ms ?? 0, last + 5000, accuracy: 130, "counted from the last reading")

        // Keep playing, which is what a file that names nothing does (TC-4), to its own end.
        let plays = try Rig()
        plays.play("01:00:50:00")
        plays.seconds(1)
        plays.fire()
        plays.seconds(1)
        plays.engine.timecode.silence()
        plays.seconds(3)
        XCTAssertEqual(plays.state(), "runningOn")
        plays.assertOnSpot()
        plays.seconds(6)
        XCTAssertEqual(plays.state(), "ended")
        XCTAssertEqual(plays.opened.count, 1)
    }

    /// Its own end while it follows: Hold on its last frame, and its Clear on the picture's own frame, once.
    func test_itsEnd() throws {
        let rig = try Rig()
        rig.play("01:00:55:00")
        rig.seconds(0.5)
        rig.fire("end clear transition 2 1.0 timecode at 01:00:00:00")
        rig.seconds(3.1)
        XCTAssertFalse(rig.engine.state.channels[1]?.content.isEmpty ?? true)
        rig.seconds(0.4)
        XCTAssertEqual(rig.engine.state.channels[1]?.content, .empty)
        XCTAssertEqual(try XCTUnwrap(rig.pass()?.outgoing).size.width, 1920)
        // "Once a Clear has started, the channel is empty, and a jump back doesn't bring the file back; its cue does."
        rig.play("01:00:10:00")
        rig.seconds(3)
        XCTAssertNil(rig.pass())
        rig.send("channel 1 write media \(Self.song) end clear timecode at 01:00:00:00")
        rig.seconds(1)
        rig.assertOnSpot()
        // A jump past the point where it starts starts it.
        rig.play("01:02:00:00")
        rig.seconds(0.3)
        XCTAssertEqual(rig.engine.state.channels[1]?.content, .empty)
    }

    /// "A channel's lock doesn't stop a file on it from following: moving isn't a write." Nor does it stop its Clear, which
    /// is the engine's own (Spec 3 §8, "from `cue` and `timeline` sources only").
    func test_aLockedChannelsFileFollows() throws {
        let rig = try Rig()
        rig.play("01:00:20:00")
        rig.fire("end clear timecode at 01:00:00:00")
        rig.seconds(1)
        rig.send("channel 1 lock")
        rig.play("01:00:40:00")
        rig.seconds(1)
        rig.assertOnSpot()
        rig.play("01:02:00:00")
        rig.seconds(0.5)
        XCTAssertEqual(rig.engine.state.channels[1]?.content, .empty)
    }

    /// Two channels at once, each on its own spot, and one beside them that follows nothing.
    func test_twoChannelsAtOnce() throws {
        let rig = try Rig()
        rig.send("channel 3 write media \(Self.bed)")
        rig.play("01:00:05:00")
        rig.seconds(1)
        XCTAssertNil(rig.engine.send(group: ["channel 1 write media \(Self.song) timecode at 01:00:00:00",
                                             "channel 2 write media \(Self.song) timecode at 01:00:04:00"], source: .ui))
        rig.seconds(1)
        for _ in 0..<2 {
            rig.assertOnSpot()
            XCTAssertEqual(rig.drawn(2)?.ms ?? 0, rig.spot - 4000, accuracy: 0.01)
            rig.play("01:00:30:00")
            rig.seconds(1)
        }
        XCTAssertEqual(rig.live.count, 2)
        let bed = rig.sources.opened.filter { $0.request.entry.id == Self.bed }
        XCTAssertEqual(bed.count, 1)
    }

    // MARK: - The operator, the switch and the input

    func test_pauseStopSeekAndPlay() throws {
        let rig = try Rig()
        rig.play("01:00:00:00")
        rig.fire()
        rig.seconds(5)
        rig.send("channel 1 pause")
        rig.tick()
        XCTAssertEqual(rig.state(), "letGo")
        let paused = try XCTUnwrap(rig.drawn()).ms
        rig.play("01:00:30:00")
        rig.seconds(2)
        XCTAssertEqual(rig.drawn()?.ms, paused, "Timecode no longer moves it")
        rig.send("channel 1 play")
        rig.tick(30)
        XCTAssertEqual(rig.drawn()?.ms, paused, "its picture held until the cut (G-305)")
        rig.tick(4)
        rig.assertOnSpot()

        rig.send("channel 1 seek 0:10")
        rig.tick(8)
        XCTAssertEqual(rig.state(), "letGo")
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 10_000, accuracy: 40, "plays on from there")
        rig.tick(60)
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 11_000, accuracy: 40)
        rig.send("channel 1 play")
        rig.tick(35)
        rig.assertOnSpot()

        rig.posters = 0
        rig.send("channel 1 stop")
        rig.tick(30)
        XCTAssertEqual(rig.posters, 30, "stopped, it shows its poster (Spec 4 §6)")
        rig.send("channel 1 play")
        rig.seconds(1)
        rig.assertOnSpot()
        XCTAssertEqual(rig.live.count, 1)
    }

    /// "It pauses, stops, or goes where it was sent and plays on from there", waiting and frozen as well.
    func test_lettingGoOneThatWaits() throws {
        let rig = try Rig()
        rig.fire()
        rig.seconds(1)
        rig.send("channel 1 seek 0:10")
        rig.tick(30)
        XCTAssertEqual(rig.state(), "letGo")
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 10_000 + 24 * 1000.0 / 60, accuracy: 40)
        // Pressed with a late one on its way: it comes up, then does what was asked (G-306).
        rig.play("01:00:20:00")
        rig.seconds(1)
        rig.fire()
        rig.tick(2)
        rig.send("channel 1 pause")
        rig.tick(8)
        XCTAssertEqual(rig.drawn()?.ref, Self.song)
        let up = rig.drawn()?.ms
        rig.seconds(1)
        XCTAssertEqual(rig.drawn()?.ms, up)
        XCTAssertEqual(rig.engine.state.channels[1]?.content.media?.transport, .paused)
        rig.fire()
        rig.tick(2)
        rig.send("channel 1 seek 0:05")
        rig.tick(20)
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 5000, accuracy: 200)
        XCTAssertEqual(rig.live.count, 1)
    }

    /// "With none running, it plays by itself from where it is ...: the way to go on when the band's timecode has died."
    func test_playWithNoTimecode() throws {
        let rig = try Rig()
        rig.fire()
        rig.seconds(1)
        XCTAssertEqual(rig.state(), "waiting")
        rig.send("channel 1 play")
        rig.seconds(1)
        XCTAssertEqual(rig.state(), "runningOn")
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 1000, accuracy: 20)
        rig.play("01:00:30:00")
        rig.seconds(1)
        rig.assertOnSpot()
    }

    func test_theSwitch() throws {
        let rig = try Rig()
        rig.play("01:00:00:00")
        rig.fire("timecode at 01:00:00:00 onstop freeze")
        rig.seconds(5)
        rig.send("timecode follow off")
        rig.seconds(2)
        XCTAssertEqual(rig.state(), "off")
        XCTAssertEqual(rig.drawn()?.ms ?? 0, rig.spot, accuracy: 0.01, "it goes on by itself")
        rig.play("01:00:40:00")
        rig.seconds(1)
        XCTAssertEqual(rig.drawn()?.ms ?? 0, 8333, accuracy: 40, "whatever timecode does")
        rig.send("timecode follow on")
        rig.seconds(1)
        rig.assertOnSpot()
        // "a cue fired meanwhile plays its file from In at once".
        rig.send("timecode follow off")
        rig.tick()
        rig.fire()
        rig.tick(8)
        XCTAssertEqual(rig.drawn()?.ref, Self.song)
        XCTAssertEqual(rig.drawn()?.ms ?? -1, 0, accuracy: 40)
        rig.seconds(1)
        XCTAssertEqual(rig.drawn()?.ms ?? -1, 1000, accuracy: 40)
        // One that waits stays as it is until Play (TC-8).
        let waits = try Rig()
        waits.fire()
        waits.seconds(1)
        waits.send("timecode follow off")
        waits.seconds(2)
        XCTAssertEqual(waits.drawn()?.ms, 0)
        waits.send("channel 1 play")
        waits.seconds(1)
        XCTAssertEqual(waits.drawn()?.ms ?? 0, 1000, accuracy: 20)
    }

    /// "Removing the input acts as switching off. Picking another counts as a stop until it reads." G-303, the offset.
    func test_theInputAndTheOffset() throws {
        let rig = try Rig { _, machine in machine.settings.libraryMode = .writable }
        rig.play("01:00:00:00")
        rig.fire("timecode at 01:00:00:00 onstop freeze")
        rig.seconds(5)
        rig.send("edit clocks timecode.offsetMs 50")
        rig.tick(34)
        XCTAssertEqual(rig.drawn()?.ms ?? 0, rig.spot + 50, accuracy: 0.01, "however small the change")
        XCTAssertEqual(rig.opened.count, 2)
        rig.send("edit clocks timecode.input null")
        rig.seconds(1)
        XCTAssertEqual(rig.state(), "off")
        XCTAssertEqual(rig.drawn()?.ms ?? 0, rig.spot + 50, accuracy: 0.01)
        rig.send(#"edit clocks timecode.input {"channel": 2, "device": "Other", "kind": "ltc"}"#)
        rig.engine.timecode.silence()
        rig.seconds(1)
        XCTAssertEqual(rig.state(), "runningOn")
    }

    /// Spec 3 §5 and Spec 12 §5 — firing with `state` "leaves a file that is already playing in its state, let go included".
    func test_firingWithState() throws {
        let uuid = UUID()
        let rig = try Rig { library, _ in
            library.lists.append(List(uuid: uuid, number: 777, title: "Follows", cues: [
                Cue(uuid: UUID(), commands: [GuardedCommand(.channelWrite(ChannelWrite(channel: .number(1), content: .media(
                    MediaContent(ref: TimecodeFollowTests.song, timecode: TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00"))))))))]),
                Cue(uuid: UUID(), commands: [GuardedCommand(.channelWrite(ChannelWrite(channel: .number(2), content: .text(fields: ["body": "Two"]))))]),
            ]))
        }
        rig.play("01:00:10:00")
        rig.seconds(1)
        rig.send("list 777 cue 1")
        rig.seconds(1)
        rig.assertOnSpot()
        rig.send("list 777 cue 2 state")
        rig.seconds(1)
        rig.assertOnSpot()
        XCTAssertEqual(rig.opened.count, 1, "it plays on")
        rig.send("channel 1 pause")
        rig.tick()
        let paused = rig.drawn()?.ms
        rig.send("list 777 cue 2 state")
        rig.seconds(1)
        XCTAssertEqual(rig.drawn()?.ms, paused)
        XCTAssertEqual(rig.state(), "letGo")
    }

    // MARK: - What the next cue opens (G-310)

    func test_theNextCuesClipIsNotOpenedInsideIt() throws {
        for (label, prefetched) in [("00:50:00:00", 1), ("01:00:10:00", 0)] {
            let rig = try Rig { library, _ in
                library.lists.append(List(uuid: UUID(), number: 777, title: "Follows", cues: [
                    Cue(uuid: UUID(), commands: []),
                    Cue(uuid: UUID(), commands: [GuardedCommand(.channelWrite(ChannelWrite(channel: .number(1), content: .media(
                        MediaContent(ref: TimecodeFollowTests.song, timecode: TimecodeSetting(follow: .at(TimecodeStart(tc: "01:00:00:00"))))))))]),
                ]))
            }
            rig.play(label)
            rig.seconds(1)
            rig.send("list 777 cue 1")
            rig.seconds(1)
            XCTAssertEqual(rig.sources.prefetchedIDs.contains(Self.song) ? 1 : 0, prefetched, label)
        }
    }
}
