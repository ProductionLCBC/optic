import XCTest
import OCore
import OFormats
@testable import OEngine

/// Spec 12 §5 with the real decoder: fake sources can't show a reader that starts on the wrong frame or a queue that
/// never catches up. A twelve-second H.264 clip with B-frames, a keyframe every two seconds and sound, over Metal and
/// the software audio device, ticked at its own speed; what is checked is the frame each tick showed, by its own time.
final class TimecodeRealFileTests: XCTestCase {
    static let clip = FixtureMedia.Clip(name: "timecode-12s-bframes", codec: .h264, seconds: 12, audio: .tone(hz: 440, gain: 0.1), keyframeInterval: 60,
                                        frameReordering: true)
    static let id = "sha256:" + String(repeating: "7c0de12a", count: 8)

    private final class Rig {
        let engine: HeadlessEngine
        private var tape: (startNs: Int64, fromMs: Double)?
        private var deadline = DispatchTime.now().uptimeNanoseconds

        init() throws {
            let metal = try MetalHarness.backend()
            let url = try ClipFixtures.url(for: clip)
            var library = try EngineFixtures.library()
            library.mediaIndex.add(MediaEntry(id: id, path: url.lastPathComponent, kind: .video, size: 1, durationMs: 12_000, fps: FrameRate(num: 30),
                                              width: 320, height: 180, hasAudio: true, codec: "avc1"))
            guard let index = library.channels.firstIndex(where: { $0.number == 1 }) else { throw XCTSkip("channel 1") }
            library.channels[index].audioOutputs = [1]
            var machine = try EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270))
            machine.audioOutputs = [AudioOutput(number: 1, label: "A", device: .uid("A"), channels: [0, 1])]
            machine.clocks.timecode.input = .ltc(device: "BlackHole2ch_UID", channel: 1)
            engine = try HeadlessEngine(library: library, machine: machine, media: MediaFolders(mediaRoot: ClipFixtures.folder), metal: metal)
            // No waiting on the GPU and no reading back, as the engine's own sinks: a tick that read its pixels back took a
            // quarter of a second, and a decoder given that long proves nothing.
            let configure: @Sendable (CapturingSink) -> Void = { [metal] sink in
                sink.isComplete = { receipt in metal.completion(of: receipt).map { !$0.failed } ?? false }
                sink.capture = nil
            }
            engine.sinkFactory.configure = configure
            for sink in engine.sinks.values { configure(sink) }
        }

        func play(_ label: String) {
            engine.timecode.play(label, at: .fps25)
            let start = TimecodeLabel(label) ?? .zero, hour = TimecodeLabel("01:00:00:00") ?? .zero
            tape = (engine.clock.now().nanoseconds, Double(TimecodeRate.fps25.nanoseconds(from: hour, to: start)) / 1_000_000)
        }

        var spot: Double {
            guard let tape else { return .nan }
            return tape.fromMs + Double(engine.control.timecodeHostNs(at: engine.control.model.frame) - tape.startNs) / 1_000_000
        }

        /// One tick: the file's time it drew at, and the own time of the frame it showed.
        struct Shown {
            var spot: Double
            var drawn: Double
            var frame: Double?
        }

        /// Ticks at 60 a second, a tick's worth of sound before each.
        /// A Mac too busy to keep that pace shows nothing either way.
        func run(_ seconds: Double) throws -> [Shown] {
            var out: [Shown] = []
            let began = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<Int((seconds * 60).rounded()) {
                deadline = max(deadline + 16_666_667, DispatchTime.now().uptimeNanoseconds)
                while DispatchTime.now().uptimeNanoseconds < deadline { usleep(500) }
                _ = engine.pullAudio(frames: 800)
                engine.tick()
                guard case .instance(let handle, let ms)? = engine.lastPlan?.channelPasses.first(where: { $0.channel == 1 })?.incoming.source,
                      let source = engine.engine.sources.source(handle) else { continue }
                var picked = PickedFrame()
                let result = source.pick(mediaTimeMs: ms, into: &picked)
                out.append(Shown(spot: spot, drawn: ms, frame: result == .nothing ? nil : picked.presentationMs))
                picked.clear()
            }
            let took = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
            guard took < seconds * 1.3 + 0.1 else { throw XCTSkip("the Mac was too busy to tick at 60 a second: \(seconds) s took \(took)") }
            return out
        }

        var state: String? { engine.control.mediaTimings(at: engine.control.model.frame)[1]?.follow?.state }
    }

    /// Every tick has a picture; each frame is the one for its time, but for a few ticks after a cut or a catch-up.
    private func check(_ shown: [Rig.Shown], onSpot: Bool = true, lateAllowed: Int = 6, _ what: String, line: UInt = #line) {
        XCTAssertFalse(shown.isEmpty, what, line: line)
        XCTAssertTrue(shown.allSatisfy { $0.frame != nil }, "\(what): never without a picture", line: line)
        let late = shown.filter { s in s.frame.map { s.drawn - $0 > 1000.0 / 30 + 1 || $0 > s.drawn + 0.01 } ?? true }
        XCTAssertLessThanOrEqual(late.count, lateAllowed, "\(what): \(late.prefix(4).map { ($0.drawn, $0.frame ?? -1) })", line: line)
        if onSpot { XCTAssertTrue(shown.allSatisfy { abs($0.drawn - $0.spot) < 80 }, "\(what): on its spot", line: line) }
    }

    func test_firedLateMovedFrozenAndBack() throws {
        let rig = try Rig()
        rig.play("01:00:01:00")
        _ = try rig.run(0.5)
        XCTAssertNil(rig.engine.send("channel 1 write media \(Self.id) timecode at 01:00:00:00 onstop freeze transition 2 0.3 once"))
        let landing = try rig.run(1.5)
        check(landing, "landed mid-song")
        XCTAssertEqual(landing.first?.drawn ?? 0, 2000, accuracy: 60, "a lead after it was fired")
        rig.play("01:00:07:10")
        let moved = try rig.run(1.5)
        XCTAssertTrue(moved.allSatisfy { $0.frame != nil })
        let cut = try XCTUnwrap(moved.firstIndex { $0.drawn > 7000 })
        XCTAssertGreaterThan(cut, 30, "it played on until then")
        check(Array(moved[..<cut]), onSpot: false, "the old spot until the cut")
        check(Array(moved[cut...]), "the new one from it")
        rig.engine.timecode.silence()
        _ = try rig.run(0.8)
        XCTAssertEqual(rig.state, "frozen")
        let frozen = try rig.run(0.3)
        XCTAssertEqual(Set(frozen.map(\.drawn)).count, 1)
        XCTAssertEqual(Set(frozen.compactMap(\.frame)).count, 1)
        rig.play("01:00:03:00")
        let back = try rig.run(1.2)
        let again = try XCTUnwrap(back.firstIndex { $0.drawn < 6000 })
        check(Array(back[again...]), "back on its spot")
    }

    func test_itWaitsAndCatchesUp() throws {
        let rig = try Rig()
        XCTAssertNil(rig.engine.send("channel 1 write media \(Self.id) timecode at 01:00:00:00"))
        let waiting = try rig.run(0.7).suffix(12)
        XCTAssertEqual(Set(waiting.map { $0.frame ?? -1 }), [0], "its first frame")
        // Eight frames in when it is first read: its own reader, already at In, catches up.
        rig.play("01:00:00:08")
        let started = try rig.run(1.6)
        XCTAssertEqual(rig.state, "following")
        let from = try XCTUnwrap(started.firstIndex { $0.drawn > 0 })
        XCTAssertLessThan(from, 10)
        check(Array(started[from...]), lateAllowed: 15, "started a little way in")
        check(started.suffix(60), lateAllowed: 0, "and caught up")
        XCTAssertEqual(rig.engine.engine.audio?.underruns, 0)
    }
}
