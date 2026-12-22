import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 4 §13 as corrected 2026-12-19 — "GPU time from command-buffer
/// timestamps (channel, stack and sink buffers separately, each from the
/// later of its own start and the end of the tick's buffers before it; their
/// sum is the tick's GPU time, which the budget and the soak judge". Spec 4
/// §16: "A tick's buffers whose spans overlap count each moment of GPU time
/// once: a buffer that waited for the one before counts only what it ran
/// after it, one inside another's span counts nothing, one after a gap counts
/// its own span, and a light stack pass queued behind a heavy channel pass
/// measures less than it."
final class GPUTimeTests: XCTestCase {

    /// A span in milliseconds, as the GPU's clock gives it in seconds.
    func span(_ startMs: Double, _ endMs: Double) -> GPUSpan { GPUSpan(start: startMs / 1000, end: endMs / 1000) }

    func assertMs(_ ns: [Int64], _ ms: [Double], _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ns.count, ms.count, message, file: file, line: line)
        for (got, want) in zip(ns, ms) {
            XCTAssertEqual(Double(got), want * 1_000_000, accuracy: 2, message, file: file, line: line)
        }
    }

    // MARK: - The rule (no GPU)

    func test_aBufferThatWaitedForTheOneBeforeCountsOnlyWhatItRanAfterIt() {
        // The probe of 2026-12-19: a pass of 0.19 ms alone, queued behind one of 1.70, spanned 1.84 ms.
        assertMs(MetalBackend.gpuNanoseconds([span(0, 1.70), span(0.03, 1.87)]), [1.70, 0.17])
        // Three buffers started together, each waiting for the one before: their sum is the tick's span.
        let three = MetalBackend.gpuNanoseconds([span(0, 2.0), span(0, 2.5), span(0.01, 4.0)])
        assertMs(three, [2.0, 0.5, 1.5])
        XCTAssertEqual(Double(three.reduce(0, +)), 4.0 * 1_000_000, accuracy: 3, "from the first start to the last end")
    }

    func test_oneInsideAnothersSpanCountsNothing() {
        assertMs(MetalBackend.gpuNanoseconds([span(0, 3), span(1, 2), span(1.5, 4)]), [3, 0, 1])
    }

    func test_oneAfterAGapCountsItsOwnSpan() {
        assertMs(MetalBackend.gpuNanoseconds([span(0, 1), span(2, 3), span(3.5, 3.75)]), [1, 1, 0.25])
    }

    func test_aMissingBufferCountsNothingAndHoldsBackNoOne() {
        assertMs(MetalBackend.gpuNanoseconds([nil, span(0, 1), span(0, 1.5)]), [0, 1, 0.5])
        assertMs(MetalBackend.gpuNanoseconds([span(0, 1), nil, span(0, 1.5)]), [1, 0, 0.5])
        assertMs(MetalBackend.gpuNanoseconds([nil, nil, nil]), [0, 0, 0])
    }

    func test_anEmptyOrBackwardSpanCountsNothing() {
        // An empty buffer reports the same time for its start and end; a span read backward never counts below zero.
        assertMs(MetalBackend.gpuNanoseconds([span(1, 1), span(1, 3)]), [0, 2])
        assertMs(MetalBackend.gpuNanoseconds([span(2, 1), span(0, 0.5)]), [0, 0.5])
    }

    // MARK: - On the GPU

    func test_aLightStackPassQueuedBehindAHeavyChannelPassMeasuresLessThanIt() throws {
        let backend = try MetalHarness.backend()
        // The channel pass: a 4032×2352 NV12 picture drawn at 1920×1080, three by three taps (Spec 4 §7), a few
        // milliseconds. The stack pass: one box drawing that channel's texture, a fraction of one. The stack's buffer
        // starts on the GPU with the channel's and waits for its texture, so its whole span is longer than the
        // channel's; what it ran after the channel finished is much shorter.
        let sourceSize = PixelSize(width: 4032, height: 2352)
        var luma = Data(count: 4032 * 2352)
        for i in 0..<luma.count { luma[i] = UInt8(16 + (i % 7) * 30) }
        let chroma = Data(repeating: 128, count: 2016 * 1176 * 2)
        guard let planes = backend.makePlanes(layout: .nv12, size: sourceSize, planes: [luma, chroma]) else { return XCTFail("planes") }
        let channelSize = PixelSize(width: 1920, height: 1080)
        let channelTarget = backend.makeTexture(TextureDescriptor(role: .channel, size: channelSize, label: "gpu time channel"))
        let stackTarget = backend.makeTexture(TextureDescriptor(role: .stack, size: channelSize, label: "gpu time stack"))
        let channel = ChannelPass(channel: 1, target: channelTarget, size: channelSize,
                                  incoming: SourceBinding(source: .instance(InstanceHandle(rawValue: 0), mediaTimeMs: 0), layout: .nv12,
                                                          matrix: .bt709, range: .limited, size: sourceSize))
        let frame = PixelRect(x: 0, y: 0, width: 1920, height: 1080)
        let quad = ControlLoop.fitQuad(texture: channelTarget, content: .full, contentPixels: channelSize, into: frame, fit: .fit)
        let stack = StackPass(stack: 1, target: stackTarget, size: channelSize, base: .black, gammaBlend: false,
                              boxes: [ResolvedBox(channel: 1, frame: frame, content: .pixels(quad), opacity: 1)])
        var completions: [GPUCompletion] = []
        for tick in Int64(0)..<6 {
            let picks = PickedFrames(capacity: 4)
            picks[0] = planes
            picks.setResult(.frame, at: 0)
            let plan = FramePlan(frame: tick, channelPasses: [channel], stackPasses: [stack])
            backend.prepare(plan)
            let receipt = backend.encode(TickTime(tick: tick, reference: .zero, wake: .zero), plan: plan, picks: picks, options: EncodeOptions(skipAux: true))
            backend.waitForCompletion(of: receipt)
            completions.append(try XCTUnwrap(backend.completion(of: receipt), "tick \(tick)"))
        }
        // The first ticks warm the GPU; the last three are judged.
        for (index, completion) in completions.suffix(3).enumerated() {
            XCTAssertFalse(completion.failed)
            XCTAssertGreaterThan(completion.channelNs, 0, "tick \(index + 3)")
            XCTAssertLessThan(completion.stackNs, completion.channelNs,
                              "tick \(index + 3): the stack's own \(completion.stackNs) ns against the channel's \(completion.channelNs) ns")
        }
    }
}
