import Foundation
import XCTest
import OCore
@testable import OEngine

/// Spec 4 §7 as corrected 2026-12-19, "A source drawn smaller than it is":
/// "Where the fit draws a source at less than two-thirds of its size, stage 1
/// takes for each channel pixel the mean, in linear light, of a grid of
/// bilinear taps spread evenly over the source pixels it covers, as many
/// across and down as the source is larger, rounded up (three by three for a
/// source 2.2 times larger), at most eight; nearer 1:1 it takes one tap. So
/// fine detail and moving edges don't alias, and a source exactly twice the
/// size is the mean of each two by two block. The blur's half-resolution
/// stage 1 takes its taps the same way."
final class FilteredDownscaleTests: XCTestCase {

    // MARK: - How many taps, and where (no GPU)

    func test_tapsAreAsManyAsTheSourceIsLargerRoundedUpAtMostEight() {
        XCTAssertEqual(MetalBackend.tapCount(source: 220, drawn: 100), 3, "three for a source 2.2 times larger")
        XCTAssertEqual(MetalBackend.tapCount(source: 200, drawn: 100), 2, "two for a source exactly twice the size")
        XCTAssertEqual(MetalBackend.tapCount(source: 160, drawn: 100), 2, "drawn at less than two-thirds of its size")
        XCTAssertEqual(MetalBackend.tapCount(source: 150, drawn: 100), 1, "drawn at exactly two-thirds: one tap")
        XCTAssertEqual(MetalBackend.tapCount(source: 100, drawn: 100), 1, "1:1")
        XCTAssertEqual(MetalBackend.tapCount(source: 50, drawn: 100), 1, "drawn larger than it is")
        XCTAssertEqual(MetalBackend.tapCount(source: 790, drawn: 100), 8, "7.9 times larger rounds up to eight")
        XCTAssertEqual(MetalBackend.tapCount(source: 2000, drawn: 100), 8, "at most eight")
        XCTAssertEqual(MetalBackend.tapCount(source: 220, drawn: 0), 1, "drawn at no size")
        XCTAssertEqual(MetalBackend.tapCount(source: 0, drawn: 100), 1, "no source")
        XCTAssertEqual(MetalBackend.tapCount(source: 220, drawn: .nan), 1)
        XCTAssertEqual(MetalBackend.tapCount(source: 220, drawn: -100), 1)
    }

    func test_tapsSpreadEvenlyOverTheSourcePixelsAChannelPixelCovers() {
        // A channel pixel covers 1/drawn of the source across; n taps sit at the centers of its n equal parts,
        // 1/(drawn × n) apart in the source's 0...1 coordinates.
        let taps = MetalBackend.taps(sourceWidth: 220, sourceHeight: 110, drawnWidth: 100, drawnHeight: 50)
        XCTAssertEqual(taps.x, 3)
        XCTAssertEqual(taps.y, 3)
        XCTAssertEqual(taps.z, 1 / 300, accuracy: 1e-7)
        XCTAssertEqual(taps.w, 1 / 150, accuracy: 1e-7)
        // Nearer 1:1, one tap: the uniform the shader has always had.
        XCTAssertEqual(MetalBackend.taps(sourceWidth: 1920, sourceHeight: 1080, drawnWidth: 1920, drawnHeight: 1080), SIMD4<Float>(1, 1, 0, 0))
        XCTAssertEqual(MetalBackend.taps(sourceWidth: 1280, sourceHeight: 720, drawnWidth: 1920, drawnHeight: 1080), SIMD4<Float>(1, 1, 0, 0))
        // Each axis by its own size: a source squeezed across only takes its taps across.
        let across = MetalBackend.taps(sourceWidth: 400, sourceHeight: 100, drawnWidth: 100, drawnHeight: 100)
        XCTAssertEqual(across.x, 4)
        XCTAssertEqual(across.y, 1)
        XCTAssertEqual(across.w, 0)
    }

    func test_adamsLargePicturesInATenEightyChannelTakeThreeByThree() {
        // The 2026-12-13 report: 4032×2352 and 3696×2184 videos on a 1920×1080 output, pillarboxed by the fit.
        let channel = PixelSize(width: 1920, height: 1080)
        for source in [PixelSize(width: 4032, height: 2352), PixelSize(width: 3696, height: 2184)] {
            let rect = ControlLoop.contentRect(source: source, channel: channel)
            let taps = MetalBackend.taps(sourceWidth: source.width, sourceHeight: source.height,
                                         drawnWidth: Double(rect.width) * Double(channel.width), drawnHeight: Double(rect.height) * Double(channel.height))
            XCTAssertEqual(taps.x, 3, "\(source)")
            XCTAssertEqual(taps.y, 3, "\(source)")
        }
    }

    // MARK: - On the GPU

    static let white = LinearPixel(r: 1, g: 1, b: 1, a: 1)
    static let black = LinearPixel(r: 0, g: 0, b: 0, a: 1)

    /// One-pixel lines, black and white by turns: columns, or rows.
    static func grating(width: Int, height: Int, columns: Bool) -> CapturedFrame {
        var frame = CapturedFrame(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                frame[x, y] = (columns ? x : y) % 2 == 1 ? white : black
            }
        }
        return frame
    }

    /// Rings whose frequency rises from the center to the source's own limit (half a cycle a pixel) in the corners:
    /// the value at a point `dx`, `dy` source pixels from the center.
    static func zone(_ dx: Double, _ dy: Double, width: Int, height: Int) -> Float {
        let cx = Double(width) / 2
        let cy = Double(height) / 2
        let k = Double.pi * 0.5 / (cx * cx + cy * cy).squareRoot()
        return Float(0.5 + 0.5 * cos(k * (dx * dx + dy * dy)))
    }

    static func zonePlate(width: Int, height: Int) -> CapturedFrame {
        var frame = CapturedFrame(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let v = zone(Double(x) + 0.5 - Double(width) / 2, Double(y) + 0.5 - Double(height) / 2, width: width, height: height)
                frame[x, y] = LinearPixel(r: v, g: v, b: v, a: 1)
            }
        }
        return frame
    }

    func still(_ backend: MetalBackend, _ frame: CapturedFrame) -> SourceBinding {
        let handle = backend.makeStill(frame, label: "downscale source")
        return SourceBinding(source: .texture(handle), layout: .linearRGBA16, matrix: .bt709, range: .full,
                             size: PixelSize(width: frame.width, height: frame.height))
    }

    func render(_ backend: MetalBackend, _ binding: SourceBinding, into size: PixelSize, grade: GradeParameters = .identity,
                picks: PickedFrames = PickedFrames(capacity: 4)) -> CapturedFrame? {
        let target = backend.makeTexture(TextureDescriptor(role: .channel, size: size, mipmapped: true, label: "downscale target"))
        let pass = ChannelPass(channel: 1, target: target, size: size, incoming: binding, grade: grade)
        return MetalHarness.render(pass, picks: picks, backend: backend)
    }

    /// The lowest and highest red value and the lowest alpha of a frame.
    func extent(_ frame: CapturedFrame) -> (min: Float, max: Float, alpha: Float) {
        var low = Float.infinity
        var high = -Float.infinity
        var alpha = Float.infinity
        for p in frame.pixels {
            low = min(low, p.r)
            high = max(high, p.r)
            alpha = min(alpha, p.a)
        }
        return (low, high, alpha)
    }

    /// One bilinear tap of a single-row pattern at `u`, clamped at the edges, as the sampler takes it.
    func bilinear(_ values: [Float], _ u: Double) -> Float {
        let p = u * Double(values.count) - 0.5
        let x0 = Int(p.rounded(.down))
        let f = Float(p - Double(x0))
        let a = values[min(values.count - 1, max(0, x0))]
        let b = values[min(values.count - 1, max(0, x0 + 1))]
        return a * (1 - f) + b * f
    }

    func test_aFineGratingTwoPointTwoTimesLargerDrawsEvenGray() throws {
        let backend = try MetalHarness.backend()
        // 220×110 into 100×50: three by three taps. One tap a pixel would beat between black and white (0...1).
        for columns in [true, false] {
            let name = columns ? "columns" : "rows"
            let source = still(backend, Self.grating(width: 220, height: 110, columns: columns))
            guard let frame = render(backend, source, into: PixelSize(width: 100, height: 50)) else { return XCTFail(name) }
            let e = extent(frame)
            XCTAssertGreaterThan(e.min, 0.4, name)
            XCTAssertLessThan(e.max, 0.6, name)
            XCTAssertEqual(e.alpha, 1, accuracy: 0.001, "the fit fills the channel: \(name)")
        }
    }

    /// For a still in linear light the single tap drawn before, at the corner its four pixels share, was this mean
    /// already; the video below is where the taps change the picture.
    func test_aSourceExactlyTwiceTheSizeIsTheMeanOfEachTwoByTwoBlock() throws {
        let backend = try MetalHarness.backend()
        var source = CapturedFrame(width: 128, height: 72)
        var seed: UInt32 = 0x9E37_79B9
        func next() -> Float {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            return Float(seed % 1001) / 1000
        }
        for i in 0..<source.pixels.count {
            source.pixels[i] = LinearPixel(r: next(), g: next(), b: next(), a: 1)
        }
        guard let frame = render(backend, still(backend, source), into: PixelSize(width: 64, height: 36)) else { return XCTFail() }
        // The still is half floats on the GPU: the expected means are of the values as stored.
        func stored(_ v: Float) -> Float { Float(Float16(v)) }
        var worst: Float = 0
        for y in 0..<36 {
            for x in 0..<64 {
                var r: Float = 0
                var g: Float = 0
                var b: Float = 0
                for dy in 0..<2 {
                    for dx in 0..<2 {
                        let p = source[2 * x + dx, 2 * y + dy]
                        r += stored(p.r) / 4
                        g += stored(p.g) / 4
                        b += stored(p.b) / 4
                    }
                }
                let got = frame[x, y]
                worst = max(worst, abs(got.r - r), abs(got.g - g), abs(got.b - b), abs(got.a - 1))
            }
        }
        XCTAssertLessThan(worst, 0.003, "every channel pixel is the mean of its two by two block")
    }

    func test_theMeanIsInLinearLightForAVideo() throws {
        let backend = try MetalHarness.backend()
        // An NV12 picture twice the channel's size whose luma alternates black (16) and white (235) columns. The mean in
        // linear light of each two by two block is mid-gray, 0.5; a mean of the codes would be the sRGB curve of 0.5, 0.214,
        // and so was the one tap at the block's corner drawn before.
        let size = PixelSize(width: 128, height: 72)
        var luma = Data(count: 128 * 72)
        for y in 0..<72 {
            for x in 0..<128 { luma[y * 128 + x] = x % 2 == 0 ? 16 : 235 }
        }
        let chroma = Data(repeating: 128, count: 64 * 36 * 2)
        guard let planes = backend.makePlanes(layout: .nv12, size: size, planes: [luma, chroma]) else { return XCTFail("planes") }
        let picks = PickedFrames(capacity: 4)
        picks[0] = planes
        picks.setResult(.frame, at: 0)
        let binding = SourceBinding(source: .instance(InstanceHandle(rawValue: 0), mediaTimeMs: 0), layout: .nv12, matrix: .bt709,
                                    range: .limited, size: size)
        guard let frame = render(backend, binding, into: PixelSize(width: 64, height: 36), picks: picks) else { return XCTFail() }
        for (x, y) in [(0, 0), (1, 1), (31, 17), (32, 18), (63, 35)] {
            MetalHarness.assertPixel(frame[x, y], LinearPixel(r: 0.5, g: 0.5, b: 0.5, a: 1), accuracy: 0.01, "(\(x), \(y))")
        }
        let e = extent(frame)
        XCTAssertGreaterThan(e.min, 0.49)
        XCTAssertLessThan(e.max, 0.51)
    }

    func test_nearOneToOneTakesOneTap() throws {
        let backend = try MetalHarness.backend()
        // 1:1: a one-pixel grating stays exactly black and white.
        guard let same = render(backend, still(backend, Self.grating(width: 100, height: 50, columns: true)),
                                into: PixelSize(width: 100, height: 50)) else { return XCTFail() }
        for x in 0..<100 { XCTAssertEqual(same[x, 25].r, Float(x % 2), accuracy: 0.001, "column \(x)") }
        // Drawn at exactly two-thirds of its size (150×75 into 100×50): still one bilinear tap a pixel, which this grating
        // beats against between a quarter and three quarters.
        guard let third = render(backend, still(backend, Self.grating(width: 150, height: 75, columns: true)),
                                 into: PixelSize(width: 100, height: 50)) else { return XCTFail() }
        let row = (0..<150).map { Float($0 % 2) }
        for x in 0..<100 {
            let expected = bilinear(row, (Double(x) + 0.5) / 100)
            XCTAssertEqual(third[x, 25].r, expected, accuracy: 0.01, "column \(x)")
        }
        XCTAssertEqual(extent(third).min, 0.25, accuracy: 0.01)
        XCTAssertEqual(extent(third).max, 0.75, accuracy: 0.01)
    }

    func test_theBlurTakesItsHalfResolutionTapsTheSameWay() throws {
        let backend = try MetalHarness.backend()
        // The blur's stage 1 draws the source into a scratch half the channel's size: 220×110 into 50×25 is 4.4 times
        // smaller, five by five taps. One tap there would beat between 0.1 and 0.9, which a blur of radius 1 barely softens.
        var grade = GradeParameters.identity
        grade.blur = 1
        for columns in [true, false] {
            let name = columns ? "columns" : "rows"
            let source = still(backend, Self.grating(width: 220, height: 110, columns: columns))
            guard let frame = render(backend, source, into: PixelSize(width: 100, height: 50), grade: grade) else { return XCTFail(name) }
            let e = extent(frame)
            XCTAssertGreaterThan(e.min, 0.4, name)
            XCTAssertLessThan(e.max, 0.6, name)
        }
    }

    func test_aZonePlateDrawnSmallerFadesToGrayWhereItsRingsAreFinerThanThePixelsAndMatchesTheGolden() throws {
        let backend = try MetalHarness.backend()
        let goldens = MetalHarness.goldens("channel")
        // 448×252 into 128×72: 3.5 times smaller, four by four taps.
        let width = 448
        let height = 252
        let source = Self.zonePlate(width: width, height: height)
        guard let frame = render(backend, still(backend, source), into: PixelSize(width: 128, height: 72)) else { return XCTFail() }
        var outerWorst: Float = 0
        var innerWorst: Float = 0
        for y in 0..<72 {
            for x in 0..<128 {
                // Where this channel pixel's center falls in the source, from the rings' center.
                let dx = (Double(x) + 0.5) * Double(width) / 128 - Double(width) / 2
                let dy = (Double(y) + 0.5) * Double(height) / 72 - Double(height) / 2
                let radius = (dx * dx + dy * dy).squareRoot()
                let v = frame[x, y].r
                if radius > 150 {
                    // Rings finer than the channel's pixels: one tap would draw false rings up to 0.36 from gray.
                    outerWorst = max(outerWorst, abs(v - 0.5))
                } else if radius < 30 {
                    // Rings coarser than the pixels keep their shape.
                    innerWorst = max(innerWorst, abs(v - Self.zone(dx, dy, width: width, height: height)))
                }
            }
        }
        XCTAssertLessThan(outerWorst, 0.15, "fine rings fade to gray instead of aliasing")
        XCTAssertLessThan(innerWorst, 0.06, "coarse rings are kept")
        try MetalHarness.assertGolden(goldens, "downscale-zone-plate", frame)
    }
}
