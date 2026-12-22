import XCTest
import OCore
@testable import OEngine

/// Spec 4 §2 as corrected 2026-12-19 — "A channel pass that is due draws
/// nothing when its texture already holds the picture it would draw: a video
/// showing the same decoded frame of the same instance as when the pass last
/// drew it, into the same texture, under the same grade and at the same size,
/// with no transition running, so a 29.97 clip on a 60 Hz tick draws its
/// channel on half the ticks." Spec 4 §16, "Area 21's fixes" — "Over a
/// scripted show (a clip at 29.97 on a 60 Hz tick, a pause, a grade animation,
/// a dissolve, a seek, a still), every channel texture is the same bit for bit
/// with the unchanged passes skipped and with every pass drawn, and the record
/// counts half the channel passes for the clip alone."
final class UnchangedChannelPassTests: XCTestCase {
    /// A clip whose frames are decoded ahead, at 29.97: a pick takes the newest at or before the media time, as the
    /// frame queue does, and reports a frame shown before as held.
    final class ScriptedClip: ContentSource, @unchecked Sendable {
        let frames: [PickedFrame]
        private var shown = -1
        let layout: SourceLayout = .nv12
        let size: PixelSize
        var isReady: Bool { true }
        var queueDepth: Int { 3 }
        var isVideo: Bool { true }

        init(frames: [PickedFrame], size: PixelSize) {
            self.frames = frames
            self.size = size
        }

        static func index(atMs ms: Double) -> Int { Int((ms * 30 / 1001).rounded(.down)) }

        func pick(mediaTimeMs: Double, into frame: inout PickedFrame) -> PickResult {
            let k = min(frames.count - 1, max(0, ScriptedClip.index(atMs: mediaTimeMs)))
            frame = frames[k]
            frame.presentationMs = Double(k) * 1001 / 30
            if k == shown { return .held }
            shown = k
            return .frame
        }

        func release() {}
    }

    /// One tick of the show: what the channel pass is asked to draw.
    struct Step {
        enum Content { case clip(ms: Double), still }
        var content: Content
        var grade = GradeParameters.identity
        var dissolve: Float?
        var generateMips = false
        /// A new channel texture from this tick on, as a size change makes.
        var newTarget = false
    }

    static let clipSize = PixelSize(width: 128, height: 72)
    static let channelSize = PixelSize(width: 64, height: 36)
    static let instance = InstanceHandle(rawValue: 3)

    /// The show: a clip at 29.97 on a 60 Hz tick, a pause, a grade animation over the paused frame, a dissolve from
    /// a still into the clip playing again, a seek, the clip on, a still alone, then the clip paused under a blur,
    /// its mips asked for and not, and drawn into a new texture.
    static func show() -> [Step] {
        let tickMs = 1000.0 / 60
        var steps: [Step] = []
        for t in 0..<40 { steps.append(Step(content: .clip(ms: Double(t) * tickMs))) }                   // 0: playing
        let paused = 39 * tickMs
        for _ in 40..<56 { steps.append(Step(content: .clip(ms: paused))) }                                // 40: paused
        for t in 56..<68 {                                                                                // 56: a grade animates
            var grade = GradeParameters.identity
            grade.brightness = 0.02 * Float(t - 55)
            steps.append(Step(content: .clip(ms: paused), grade: grade))
        }
        for t in 68..<80 {                                                                                // 68: a dissolve
            steps.append(Step(content: .clip(ms: paused + Double(t - 67) * tickMs), dissolve: Float(t - 67) / 12))
        }
        let seek = paused + 12 * tickMs + 300
        for t in 80..<100 { steps.append(Step(content: .clip(ms: seek + Double(t - 80) * tickMs))) }       // 80: a seek
        for _ in 100..<112 { steps.append(Step(content: .still)) }                                         // 100: a still
        var blur = GradeParameters.identity
        blur.blur = 2
        let held = seek + 19 * tickMs
        for t in 112..<140 {                                                                              // 112: paused, blurred
            steps.append(Step(content: .clip(ms: held), grade: blur, generateMips: (120..<126).contains(t), newTarget: t == 132))
        }
        return steps
    }

    struct Run {
        var pictures: [CapturedFrame] = []
        var channelPasses: [Int32] = []
        /// Whether the tick picked a newly decoded frame, from its record (`videoNew`, Spec 4 §13).
        var newFrame: [Bool] = []
    }

    /// The show through the render loop and the Metal backend, each tick's channel texture read back.
    static func run(_ steps: [Step], backend: MetalBackend, skipping: Bool) throws -> Run {
        backend.skipsUnchangedChannels = skipping
        var frames: [PickedFrame] = []
        let width = clipSize.width
        let height = clipSize.height
        for k in 0..<60 {
            // Each frame its own: a luma ramp and chroma stripes, moved along by the frame's number.
            var luma = [UInt8](repeating: 0, count: width * height)
            for i in 0..<luma.count {
                let code: Int = 16 + (i % width + 3 * k) % 200
                luma[i] = UInt8(code)
            }
            var chroma = [UInt8](repeating: 0, count: width * height / 2)
            for i in 0..<chroma.count {
                let code: Int = 108 + (i / 2 + k) % 40
                chroma[i] = UInt8(code)
            }
            frames.append(try XCTUnwrap(backend.makePlanes(layout: .nv12, size: clipSize, planes: [Data(luma), Data(chroma)])))
        }
        let clip = ScriptedClip(frames: frames, size: clipSize)
        let still = backend.makeStill(MetalHarness.gradient(width: 64, height: 36, from: LinearPixel(r: 0.8, g: 0.1, b: 0.1, a: 1),
                                                            to: LinearPixel(r: 0.1, g: 0.1, b: 0.8, a: 1)), label: "still")
        let sources = SourceTable(capacity: 8)
        sources.install(clip, at: instance)
        let planRing = PlanRing()
        let metrics = MetricsRing(capacity: 1024)
        let loop = RenderLoop(backend: backend, planRing: planRing, sources: sources, metrics: metrics,
                              pacing: try Pacing(machine: EngineFixtures.spikeMachine()))
        func channelTexture() -> TextureHandle {
            backend.makeTexture(TextureDescriptor(role: .channel, size: channelSize, mipmapped: true, label: "channel 1"))
        }
        var target = channelTexture()
        let stillBinding = SourceBinding(source: .texture(still), layout: .linearRGBA16, matrix: .bt709, range: .full, size: channelSize)
        var result = Run()
        for (t, step) in steps.enumerated() {
            if step.newTarget { target = channelTexture() }
            let incoming: SourceBinding
            switch step.content {
            case .clip(let ms):
                incoming = SourceBinding(source: .instance(instance, mediaTimeMs: ms), layout: .nv12, matrix: .bt709, range: .limited, size: clipSize)
            case .still:
                incoming = stillBinding
            }
            let pass = ChannelPass(channel: 1, target: target, size: channelSize, incoming: incoming,
                                   outgoing: step.dissolve == nil ? nil : stillBinding,
                                   transition: step.dissolve.map { TransitionState(type: .dissolve, progress: $0, color: nil) },
                                   grade: step.grade, generateMips: step.generateMips)
            let plan = FramePlan(frame: Int64(t), channelPasses: [pass])
            backend.prepare(plan)
            planRing.publish(plan)
            loop.tick(TickTime(tick: Int64(t), reference: MonotonicTime(nanoseconds: 1_000_000_000 + Int64(t) * 16_666_667),
                               wake: MonotonicTime(nanoseconds: 1_000_000_000 + Int64(t) * 16_666_667)))
            result.pictures.append(try XCTUnwrap(backend.readback(target), "tick \(t)"))
        }
        metrics.drain { record in
            result.channelPasses.append(record.channelPasses)
            result.newFrame.append(record.videoNew.contains(1))
        }
        return result
    }

    func test_everyChannelTextureIsTheSameBitForBitWithTheUnchangedPassesSkipped() throws {
        let backend = try MetalHarness.backend()
        let steps = Self.show()
        let skipped = try Self.run(steps, backend: backend, skipping: true)
        let drawn = try Self.run(steps, backend: backend, skipping: false)
        XCTAssertEqual(skipped.pictures.count, steps.count)
        for t in steps.indices {
            XCTAssertEqual(skipped.pictures[t].pixels.map(\.bitPatterns), drawn.pictures[t].pixels.map(\.bitPatterns), "tick \(t)")
        }
        XCTAssertEqual(drawn.channelPasses, Array(repeating: 1, count: steps.count), "with the skip off, every pass draws")
        XCTAssertEqual(skipped.channelPasses.count, steps.count)

        // The clip alone, at 29.97 on a 60 Hz tick: the pass draws on the ticks that picked a new frame, half of them.
        let playing = 0..<40
        let newFrames = playing.filter { skipped.newFrame[$0] }
        XCTAssertEqual(playing.filter { skipped.channelPasses[$0] == 1 }, newFrames)
        XCTAssertEqual(newFrames.count, 20, "\(newFrames)")
        // Paused: nothing new to draw.
        XCTAssertEqual(Array(skipped.channelPasses[40..<56]), Array(repeating: 0, count: 16))
        // A grade animating, a dissolve running, a still: every tick draws.
        XCTAssertEqual(Array(skipped.channelPasses[56..<80]), Array(repeating: 1, count: 24))
        XCTAssertEqual(Array(skipped.channelPasses[100..<112]), Array(repeating: 1, count: 12))
        // The seek's first frame draws.
        XCTAssertEqual(skipped.channelPasses[80], 1)
        // Paused under a blur: the first tick draws (the still was last), then only a change of mips or of texture.
        let drawnTicks = (112..<140).filter { skipped.channelPasses[$0] == 1 }
        XCTAssertEqual(drawnTicks, [112, 120, 126, 132], "\(drawnTicks)")
    }

    /// The picture a pass left is one its next tick may keep only once the GPU has finished drawing it without an
    /// error; a pass the backend could not draw leaves nothing to keep.
    func test_aPassIsKeptOnlyAfterItsDrawFinished() throws {
        let backend = try MetalHarness.backend()
        let frames = [try XCTUnwrap(backend.makePlanes(layout: .nv12, size: Self.clipSize,
                                                       planes: [Data(repeating: 120, count: 128 * 72), Data(repeating: 128, count: 128 * 36)]))]
        let picks = PickedFrames(capacity: 4)
        let target = backend.makeTexture(TextureDescriptor(role: .channel, size: Self.channelSize, label: "channel 1"))
        let pass = ChannelPass(channel: 1, target: target, size: Self.channelSize,
                               incoming: SourceBinding(source: .instance(Self.instance, mediaTimeMs: 0), layout: .nv12, matrix: .bt709,
                                                       range: .limited, size: Self.clipSize))
        let plan = FramePlan(frame: 0, channelPasses: [pass])
        backend.prepare(plan)
        picks[0] = frames[0]
        picks.setResult(.frame, at: 0)
        _ = backend.encode(TickTime(tick: 0, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions())
        XCTAssertEqual(backend.unchangedChannelPasses, 0)
        // Held on the next tick, at once: the first draw may still be on the GPU, so it draws again.
        picks.setResult(.held, at: 0)
        let second = backend.encode(TickTime(tick: 1, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions())
        backend.waitForCompletion(of: second)
        // Held again, with that draw finished: kept.
        _ = backend.encode(TickTime(tick: 2, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions())
        XCTAssertEqual(backend.unchangedChannelPasses, 1)
        // Under pressure the blur and the mips are dropped (Spec 4 §12): the picture would differ, so it draws.
        _ = backend.encode(TickTime(tick: 3, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions(dropExtras: true))
        XCTAssertEqual(backend.unchangedChannelPasses, 0)
        // A rebuild after a GPU failure (Spec 4 §12) keeps nothing.
        let fourth = backend.encode(TickTime(tick: 4, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions())
        backend.waitForCompletion(of: fourth)
        backend.rebuild()
        backend.prepare(plan)
        _ = backend.encode(TickTime(tick: 5, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions())
        XCTAssertEqual(backend.unchangedChannelPasses, 0)
    }

    /// A handle the resource table hands out again names a new texture: its serial differs.
    func test_aHandleHandedOutAgainHasANewSerial() {
        let table = ResourceTable(capacity: 1)
        let descriptor = TextureDescriptor(role: .channel, size: Self.channelSize)
        let first = table.allocate(NSObject(), descriptor: descriptor)
        let serial = table.serial(first)
        XCTAssertGreaterThan(serial, 0)
        table.release(first, afterTick: 0)
        table.sweep(consumedTick: 10)
        let again = table.allocate(NSObject(), descriptor: descriptor)
        XCTAssertEqual(again, first, "the one handle, handed out again")
        XCTAssertNotEqual(table.serial(again), serial)
        XCTAssertEqual(table.serial(.none), 0)
    }
}

private extension LinearPixel {
    /// The pixel's four floats as bits, so a comparison is bit for bit.
    var bitPatterns: [UInt32] { [r.bitPattern, g.bitPattern, b.bitPattern, a.bitPattern] }
}
