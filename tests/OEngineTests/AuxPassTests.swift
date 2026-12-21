import XCTest
import IOSurface
import Metal
import OCore
@testable import OEngine

/// Spec 4 §10 — "Multiviewer and preview. Aux passes downscale the stack
/// textures into small BGRA8 sRGB textures at most 30 times a second, backed
/// by IOSurfaces." Spec 4 §5 — "a quarter-size multiviewer". Spec 4 §4 step 5
/// — "Encode aux passes only if the previous tick's GPU work was done when
/// this tick started; otherwise skip them and count the skip (corrected
/// 2026-12-21 from the previous tick's GPU time leaving headroom, section 2)."
/// Area 5 reading, approved on
/// 2026-11-03: the multiviewer is the app's arrangement of one quarter-size
/// preview per stack, and a stack no output feeds renders at the preview rate
/// as aux-only work.
final class PreviewPassTests: XCTestCase {
    var backend: MetalBackend!

    override func setUpWithError() throws {
        backend = try MetalHarness.backend()
    }

    /// A 96×52 stack: red left half, green right half, a band of pixel checks
    /// (white and black) across rows 24 to 27 that averages to mid gray.
    func picture() -> CapturedFrame {
        var frame = CapturedFrame(width: 96, height: 52)
        for y in 0..<52 {
            for x in 0..<96 {
                if (24..<28).contains(y) {
                    frame[x, y] = (x + y) % 2 == 0 ? LinearPixel(r: 1, g: 1, b: 1, a: 1) : LinearPixel(r: 0, g: 0, b: 0, a: 1)
                } else {
                    frame[x, y] = x < 48 ? LinearPixel(r: 1, g: 0, b: 0, a: 1) : LinearPixel(r: 0, g: 1, b: 0, a: 1)
                }
            }
        }
        return frame
    }

    func previewTarget() -> TextureHandle {
        backend.makeTexture(TextureDescriptor(role: .preview, size: PixelSize(width: 24, height: 13), label: "preview"))
    }

    func encode(_ plan: FramePlan, options: EncodeOptions = EncodeOptions()) {
        backend.prepare(plan)
        let receipt = backend.encode(TickTime(tick: plan.frame, reference: .zero, wake: .zero), plan: plan, picks: PickedFrames(capacity: 4), options: options)
        backend.waitForCompletion(of: receipt)
    }

    func test_previewIsAQuarterSizeAverageInASurfaceBackedTexture() throws {
        let goldens = MetalHarness.goldens("aux")
        let stack = backend.makeStill(picture(), label: "stack")
        let preview = previewTarget()
        let texture = try XCTUnwrap(backend.resources.object(preview) as? MTLTexture)
        XCTAssertNotNil(texture.iosurface, "Spec 4 §10: backed by an IOSurface")
        XCTAssertEqual(texture.pixelFormat, .bgra8Unorm_srgb)
        XCTAssertNotNil(backend.surfaceID(of: preview), "the surface id the app will map")
        encode(FramePlan(frame: 0, auxPasses: [AuxPass(kind: .preview, stack: 1, source: stack, target: preview)]))
        let frame = try XCTUnwrap(backend.readback8(preview))
        XCTAssertEqual(frame.width, 24)
        XCTAssertEqual(frame.height, 13)
        MetalHarness.assertPixel(frame[2, 3], LinearPixel(r: 1, g: 0, b: 0, a: 1), accuracy: 0.01, "left: red")
        MetalHarness.assertPixel(frame[21, 3], LinearPixel(r: 0, g: 1, b: 0, a: 1), accuracy: 0.01, "right: green")
        MetalHarness.assertPixel(frame[11, 6], LinearPixel(r: 0.5, g: 0.5, b: 0.5, a: 1), accuracy: 0.02, "the checks average to mid gray, in linear light")
        MetalHarness.assertPixel(frame[11, 9], LinearPixel(r: 1, g: 0, b: 0, a: 1), accuracy: 0.01, "below the band, left of the middle: red")
        MetalHarness.assertPixel(frame[12, 9], LinearPixel(r: 0, g: 1, b: 0, a: 1), accuracy: 0.01, "right of the middle: green")
        try MetalHarness.assertGolden(goldens, "preview-quarter", frame)
    }

    /// Spec 4 §4 step 5 — skipped under pressure: the texture holds what it had.
    func test_previewIsSkippedUnderPressureAndTheTextureHolds() throws {
        let stack = backend.makeStill(picture(), label: "stack")
        let preview = previewTarget()
        let pass = AuxPass(kind: .preview, stack: 1, source: stack, target: preview)
        encode(FramePlan(frame: 0, auxPasses: [pass]), options: EncodeOptions(skipAux: true))
        let untouched = try XCTUnwrap(backend.readback8(preview))
        XCTAssertEqual(untouched[2, 3].a, 0, "a fresh surface, never drawn")
        encode(FramePlan(frame: 1, auxPasses: [pass]))
        let drawn = try XCTUnwrap(backend.readback8(preview))
        MetalHarness.assertPixel(drawn[2, 3], LinearPixel(r: 1, g: 0, b: 0, a: 1), accuracy: 0.01)
        encode(FramePlan(frame: 2, auxPasses: [AuxPass(kind: .preview, stack: 1, source: backend.makeStill(MetalHarness.solid(width: 8, height: 8, .black), label: "black"), target: preview)]),
               options: EncodeOptions(skipAux: true))
        let held = try XCTUnwrap(backend.readback8(preview))
        MetalHarness.assertPixel(held[2, 3], LinearPixel(r: 1, g: 0, b: 0, a: 1), accuracy: 0.01, "the previous preview holds under pressure")
    }
}

/// Spec 4 §16, Area 21's fixes (added 2026-12-21) — "Previews and channel
/// pictures read their source pixels in pairs and come out each block's mean
/// within one code value, for blocks even, odd and of a size that doesn't
/// divide the source." Every pixel of a preview and of a channel picture is
/// held to the mean, worked out here, of the block of source pixels it covers
/// (Spec 4 §10), over noise, so a pass that read a wrong pixel or weighed one
/// wrongly would be several code values off somewhere. A test can't count a
/// pass's reads; the time they save is the bench's to show.
final class BlockMeanTests: XCTestCase {
    var backend: MetalBackend!

    override func setUpWithError() throws {
        backend = try MetalHarness.backend()
    }

    /// Opaque noise whose every value is a multiple of 1/1024, which a half
    /// float holds exactly, so the texture holds what the reference averages.
    func noise(width: Int, height: Int, seed: UInt64) -> CapturedFrame {
        var frame = CapturedFrame(width: width, height: height)
        var state = seed
        func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 33) % 1025) / 1024
        }
        for y in 0..<height {
            for x in 0..<width {
                frame[x, y] = LinearPixel(r: next(), g: next(), b: next(), a: 1)
            }
        }
        return frame
    }

    /// The code values of the mean of the `across` by `down` block of `source`
    /// centered on `center` (in the source's 0 to 1 coordinates), clamped at
    /// its edges, taken in linear light and sRGB-encoded as the target is.
    func blockMean(_ source: CapturedFrame, center: (x: Double, y: Double), across: Int, down: Int) -> [Int] {
        let firstX = Int((center.x * Double(source.width) - Double(across - 1) / 2).rounded(.down))
        let firstY = Int((center.y * Double(source.height) - Double(down - 1) / 2).rounded(.down))
        var sum = [0.0, 0.0, 0.0]
        for y in firstY..<(firstY + down) {
            for x in firstX..<(firstX + across) {
                let p = source[min(max(x, 0), source.width - 1), min(max(y, 0), source.height - 1)]
                sum[0] += Double(p.r)
                sum[1] += Double(p.g)
                sum[2] += Double(p.b)
            }
        }
        let count = Double(across * down)
        return sum.map { Int((Double(ColorMath.srgbEncode(Float($0 / count))) * 255).rounded()) }
    }

    /// The worst difference, in code values, between a BGRA8 readback and the
    /// expected red, green and blue of each pixel, and where it is; alpha must
    /// be opaque everywhere.
    func worstDifference(_ readback: (bytes: Data, width: Int, height: Int), expected: (Int, Int) -> [Int]) -> (codes: Int, x: Int, y: Int) {
        let bytes = [UInt8](readback.bytes)
        var worst = (codes: 0, x: 0, y: 0)
        for y in 0..<readback.height {
            for x in 0..<readback.width {
                let i = (y * readback.width + x) * 4
                let rgb = [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])]
                let want = expected(x, y)
                var codes = zip(rgb, want).map { abs($0 - $1) }.max() ?? 0
                if bytes[i + 3] != 255 { codes = max(codes, 255 - Int(bytes[i + 3])) }
                if codes > worst.codes { worst = (codes, x, y) }
            }
        }
        return worst
    }

    func draw(_ pass: AuxPass) {
        let plan = FramePlan(frame: 0, auxPasses: [pass])
        backend.prepare(plan)
        let receipt = backend.encode(TickTime(tick: 0, reference: .zero, wake: .zero), plan: plan, picks: PickedFrames(capacity: 4), options: EncodeOptions())
        backend.waitForCompletion(of: receipt)
    }

    /// Previews: a 96 by 52 stack in blocks of 4 by 4, a 75 by 39 one in
    /// blocks of 3 by 3, and a 100 by 70 one into 11 by 8, blocks of 10 by 9
    /// at a ratio that isn't whole.
    func test_aPreviewIsEachBlocksMeanWithinOneCodeValue() throws {
        let cases = [(source: (96, 52), target: (24, 13), taps: (4, 4)),
                     (source: (75, 39), target: (25, 13), taps: (3, 3)),
                     (source: (100, 70), target: (11, 8), taps: (10, 9))]
        for (index, item) in cases.enumerated() {
            let frame = noise(width: item.source.0, height: item.source.1, seed: UInt64(index + 1))
            let preview = backend.makeTexture(TextureDescriptor(role: .preview, size: PixelSize(width: item.target.0, height: item.target.1), label: "preview"))
            draw(AuxPass(kind: .preview, stack: 1, source: backend.makeStill(frame, label: "noise"), target: preview))
            let readback = try XCTUnwrap(backend.readbackBGRA8(preview))
            let worst = worstDifference(readback) { x, y in
                self.blockMean(frame, center: ((Double(x) + 0.5) / Double(item.target.0), (Double(y) + 0.5) / Double(item.target.1)),
                               across: item.taps.0, down: item.taps.1)
            }
            XCTAssertLessThanOrEqual(worst.codes, 1, "\(item.source) into \(item.target): \(worst.codes) code values off at (\(worst.x), \(worst.y))")
        }
    }

    /// Channel pictures, into 256 by 144: a 1024 by 576 channel in blocks of
    /// 4 by 4 filling the picture, and a 1000 by 600 one in blocks of 5 by 5
    /// (1000 into 240 isn't whole), pillarboxed with black sides.
    func test_aChannelPictureIsEachBlocksMeanWithinOneCodeValue() throws {
        let size = ControlLoop.pictureSize
        for (index, item) in [(source: (1024, 576), taps: 4), (source: (1000, 600), taps: 5)].enumerated() {
            let frame = noise(width: item.source.0, height: item.source.1, seed: UInt64(index + 11))
            let uniforms = MetalBackend.pictureUniforms(source: PixelSize(width: item.source.0, height: item.source.1), target: size)
            XCTAssertEqual(Int(uniforms.taps.x), item.taps)
            XCTAssertEqual(Int(uniforms.taps.y), item.taps)
            let fit = (x: Double(uniforms.fit.x), y: Double(uniforms.fit.y), width: Double(uniforms.fit.z), height: Double(uniforms.fit.w))
            let picture = backend.makeTexture(TextureDescriptor(role: .preview, size: size, label: "picture"))
            draw(AuxPass(kind: .picture, stack: 0, source: backend.makeStill(frame, label: "noise"), target: picture, channel: 1))
            let readback = try XCTUnwrap(backend.readbackBGRA8(picture))
            let worst = worstDifference(readback) { x, y in
                let local = (x: ((Double(x) + 0.5) / Double(size.width) - fit.x) / fit.width,
                             y: ((Double(y) + 0.5) / Double(size.height) - fit.y) / fit.height)
                guard (0...1).contains(local.x), (0...1).contains(local.y) else { return [0, 0, 0] }
                return self.blockMean(frame, center: local, across: item.taps, down: item.taps)
            }
            XCTAssertLessThanOrEqual(worst.codes, 1, "\(item.source): \(worst.codes) code values off at (\(worst.x), \(worst.y))")
        }
    }
}

/// The plan side of the previews: their rate, their source and the stacks no
/// output feeds (Spec 4 §2, §10; Area 5 reading).
final class PreviewPlanTests: XCTestCase {
    func test_previewsRunAtMostThirtyTimesASecondAndCarryTheirSource() throws {
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(), media: EngineFixtures.media)
        let backend = try XCTUnwrap(engine.recording)
        engine.tick(count: 4)
        XCTAssertEqual(backend.encoded.map(\.auxPasses), [2, 0, 2, 0], "at 60 Hz every other tick carries the two stacks' previews")
        engine.tick()   // frame 4
        let plan = try XCTUnwrap(engine.lastPlan)
        XCTAssertEqual(plan.auxPasses.map(\.kind), [.preview, .preview])
        for aux in plan.auxPasses {
            let stack = try XCTUnwrap(plan.stackPasses.first { $0.stack == aux.stack })
            XCTAssertEqual(aux.source, stack.target, "the preview downscales this tick's stack texture")
            XCTAssertEqual(aux.target, engine.control.previewSurfaces[aux.stack]?[aux.slot], "one of the stack's three preview surfaces (Spec 10 §2)")
        }
        // A 30 Hz master: every tick is a preview tick.
        let slow = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(rate: FrameRate(num: 30)), media: EngineFixtures.media)
        slow.tick(count: 3)
        XCTAssertEqual(try XCTUnwrap(slow.recording).encoded.map(\.auxPasses), [2, 2, 2])
    }

    /// Area 5 reading — "the preview counts as a consumer at the preview rate":
    /// a stack no output feeds renders on preview ticks only, as aux-only work
    /// the render thread drops first under pressure, with the channels only it
    /// samples.
    func test_anUnassignedStackRendersOnPreviewTicksAsAuxOnlyWork() throws {
        var machine = try EngineFixtures.spikeMachine()
        var library = try EngineFixtures.library()
        machine.outputs.removeLast()                           // stack 2 feeds no output
        machine.stacks[0].slots = [StackSlot(channel: 2)]       // the main stack samples channel 2 only
        // Spec 6 §3 — Preset 1's "2" layout has no pixel box, so channel 1's picture on stack 2 takes a preset of its own.
        library.presets.append(Preset(number: 8, label: "Picture", uuid: EngineFixtures.uuid("c0de", 8),
                                      layouts: [.any: Layout(boxes: [Box(binding: .pixels, fit: .pixels(.fit))])]))
        machine.stacks[1].slots = [StackSlot(channel: 1, preset: 8), StackSlot(channel: 2)]   // the unassigned stack samples both
        let engine = try HeadlessEngine(library: library, machine: machine, media: EngineFixtures.media)
        let backend = try XCTUnwrap(engine.recording)
        engine.send("channel 1 write media \(EngineFixtures.dawn)")
        engine.send("channel 2 write text \"x\"")
        engine.tick()   // frame 0: a preview tick
        var plan = try XCTUnwrap(engine.lastPlan)
        XCTAssertEqual(plan.stackPasses.map(\.stack), [1, 2])
        XCTAssertEqual(plan.stackPasses.map(\.auxOnly), [false, true], "stack 2 renders for its preview only")
        XCTAssertEqual(plan.channelPasses.map(\.channel), [1])
        XCTAssertEqual(plan.channelPasses.map(\.auxOnly), [true], "only the unassigned stack samples channel 1")
        XCTAssertEqual(plan.auxPasses.map(\.stack), [1, 2])
        XCTAssertEqual(plan.sinkPasses.map(\.output), [1])
        engine.tick()   // frame 1: not a preview tick
        plan = try XCTUnwrap(engine.lastPlan)
        XCTAssertEqual(plan.stackPasses.map(\.stack), [1])
        XCTAssertTrue(plan.channelPasses.isEmpty, "no due stack samples channel 1 this tick")
        XCTAssertTrue(plan.auxPasses.isEmpty)
        XCTAssertEqual(backend.encoded.map(\.stackPasses), [[1, 2], [1]])
        // With the GPU behind the aux-only work is skipped and counted (Spec 4 §4 step 5 as corrected 2026-12-21, §13).
        backend.pendingTicks = 1    // each tick's work still running when the next starts
        engine.tick()   // frame 2: finds frame 1 running
        engine.tick()   // frame 3: finds frame 2 running; not a preview tick
        engine.tick()   // frame 4: a preview tick, frame 3 running
        let encoded = try XCTUnwrap(backend.encoded.last)
        XCTAssertEqual(encoded.stackPasses, [1], "the aux-only stack pass was not encoded")
        XCTAssertEqual(encoded.channelPasses, 0, "nor the channel pass only it needed")
        XCTAssertEqual(encoded.auxSkipped, 4, "two previews, the aux-only stack pass and its channel pass")
        let record = try XCTUnwrap(engine.drainMetrics().last)
        XCTAssertEqual(record.stackPasses, 1)
        XCTAssertEqual(record.channelPasses, 0)
        XCTAssertEqual(record.auxSkipped, 4)
        XCTAssertTrue(engine.renderLoop.isSkippingAux, "other threads read the pressure state too (the thumbnail job waits on it)")
    }

    /// Spec 4 §10 — "those IOSurfaces are shared with it over a local Mach
    /// connection"; Spec 10 §2 — "each stack's preview as three IOSurfaces":
    /// the engine exposes three surface ids per stack for that.
    func test_theEngineExposesThreePreviewSurfacesPerStack() throws {
        let metal = try MetalHarness.backend()
        let engine = try HeadlessEngine(library: EngineFixtures.library(), machine: EngineFixtures.spikeMachine(mainSize: Size(width: 480, height: 270)),
                                        media: EngineFixtures.media, metal: metal)
        let surfaces = engine.engine.previewSurfaces
        XCTAssertEqual(Set(surfaces.keys), [1, 2])
        XCTAssertEqual(surfaces.values.map(\.count), [3, 3], "three a stack")
        XCTAssertEqual(Set(surfaces.values.flatMap { $0 }).count, 6, "distinct surfaces")
        engine.send("channel 2 write text \"Amen\"")
        engine.tick(count: 3)
        // The newest finished frame is in the surface the last planned preview wrote.
        let newest = try XCTUnwrap(engine.control.previewSlots[1])
        let preview = try XCTUnwrap(metal.readback8(engine.control.previewSurfaces[1]?[newest] ?? .none))
        XCTAssertEqual(preview.width, 120, "a quarter of the 480-wide main stack")
        XCTAssertGreaterThan(preview.pixels.filter { $0.r + $0.g + $0.b > 0.3 }.count, 10, "the text shows in the preview")
    }
}
