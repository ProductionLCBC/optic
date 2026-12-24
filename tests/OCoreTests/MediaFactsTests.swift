import Foundation
import XCTest
@testable import OCore

/// Spec 13 §2 — why a video is converted, worked out from what a file says.
/// Spec 13 §12, The reasons: "Each of §2's rows alone and several together,
/// from made facts; one bit per pixel on both sides, at two sizes and two
/// rates; 100 MB on both sides; alpha never `heavy`; a clip with no reason;
/// the switch off." (The switch is the import's, `MediaImportTreatmentTests`.)
final class MediaFactsTests: XCTestCase {
    /// An ordinary 1080p clip: Rec. 709, upright, whole frames, square pixels, an everyday bit rate.
    static let plain = MediaFacts(primaries: .bt709, transfer: .bt709, bitRate: 20_000_000, soundEndMs: 30_000, pictureEndMs: 30_000,
                                  hardwareDecoder: true)
    static let hd = MediaMetadata(kind: .video, durationMs: 30_000, fps: FrameRate(num: 30), width: 1920, height: 1080, hasAudio: true,
                                  codec: "avc1")
    static let uhd = MediaMetadata(kind: .video, durationMs: 30_000, fps: FrameRate(num: 30), width: 3840, height: 2160, hasAudio: true,
                                   codec: "hvc1")
    /// Well over 100 MB, so only the bit rate decides `heavy`.
    static let large = 900_000_000

    func reasons(_ change: (inout MediaFacts) -> Void = { _ in }, _ video: MediaMetadata = MediaFactsTests.hd, size: Int = MediaFactsTests.large,
                 taken: Bool = true) -> [OptimizeReason] {
        var facts = Self.plain
        change(&facts)
        return facts.reasons(for: video, size: size, taken: taken)
    }

    func test_aClipThatPlaysRightHasNoReason() {
        XCTAssertEqual(reasons(), [])
        XCTAssertEqual(reasons({ _ in }, Self.uhd), [])
        // A file that says nothing of its color, its turn or its pixels is as the engine reads it.
        XCTAssertEqual(MediaFacts().reasons(for: Self.hd, size: Self.large, taken: true), [])
    }

    // MARK: - Each row alone

    func test_hdrIsItsTransfer() {
        XCTAssertEqual(reasons { $0.transfer = .hlg; $0.primaries = .bt2020 }, [.hdr], "HLG, as iPhone video's is; wide color is part of it")
        XCTAssertEqual(reasons { $0.transfer = .pq; $0.primaries = .bt2020 }, [.hdr])
        XCTAssertEqual(reasons { $0.transfer = .pq }, [.hdr], "whatever its primaries")
    }

    func test_wideColorIsBT2020OrP3WithoutHDR() {
        XCTAssertEqual(reasons { $0.primaries = .bt2020 }, [.wideColor])
        XCTAssertEqual(reasons { $0.primaries = .p3 }, [.wideColor])
        XCTAssertEqual(reasons { $0.primaries = .bt601 }, [], "an SD clip's own primaries are read as they are")
        XCTAssertEqual(reasons { $0.primaries = MediaColorPrimaries(rawValue: "film") }, [], "one a later version may know")
    }

    func test_rotatedIsTurnedOrMirrored() {
        for turn in [90, 180, 270] { XCTAssertEqual(reasons { $0.turn = turn }, [.rotated], "\(turn)°") }
        XCTAssertEqual(reasons { $0.mirrored = true }, [.rotated])
        XCTAssertEqual(reasons { $0.turn = 90; $0.mirrored = true }, [.rotated], "one reason")
    }

    func test_fieldsIsInterlaced() {
        XCTAssertEqual(reasons { $0.interlaced = true }, [.fields])
    }

    func test_pixelsIsAShapeThatIsntSquare() {
        XCTAssertEqual(reasons { $0.pixelShape = PixelShape(width: 10, height: 11) }, [.pixels], "NTSC DV")
        XCTAssertEqual(reasons { $0.pixelShape = PixelShape(width: 4, height: 4) }, [], "square, however it is written")
        XCTAssertEqual(reasons { $0.pixelShape = PixelShape(width: 0, height: 1) }, [], "a shape no pixel has says nothing")
    }

    func test_sizeIsOver4096EitherWay() {
        var video = Self.uhd
        video.width = 4096
        video.height = 4096
        XCTAssertEqual(reasons({ _ in }, video), [], "4096 is what the pipeline is sized for (Spec 4 §5)")
        video.width = 4097
        XCTAssertEqual(reasons({ _ in }, video), [.size])
        video.width = 2160
        video.height = 5120
        XCTAssertEqual(reasons({ _ in }, video), [.size], "tall counts as wide does")
    }

    func test_decoderIsAskedOfThisMacAndNeverOfProRes() {
        XCTAssertEqual(reasons { $0.hardwareDecoder = false }, [.decoder])
        XCTAssertEqual(reasons { $0.hardwareDecoder = nil }, [], "not asked yet")
        for codec in ["apch", "apcn", "apcs", "apco", "ap4h", "ap4x"] {
            var proRes = Self.hd
            proRes.codec = codec
            XCTAssertEqual(reasons({ $0.hardwareDecoder = false }, proRes), [], "\(codec) plays in software where there is no decoder")
        }
    }

    func test_codecIsOneSpec8Refuses() {
        var av1 = Self.hd
        av1.codec = "av01"
        XCTAssertEqual(reasons({ _ in }, av1, taken: false), [.codec])
        XCTAssertEqual(reasons({ $0.hardwareDecoder = false }, av1, taken: false), [.decoder, .codec])
    }

    /// "One bit per pixel is 249 Mb/s at 3840 × 2160 and 30 fps, and 62 at 1920 × 1080".
    func test_heavyIsOverOneBitPerPixelAndOver100MB() {
        let perPixel: [(MediaMetadata, Int)] = [(Self.hd, 62_208_000), (Self.uhd, 248_832_000)]
        for (video, bits) in perPixel {
            XCTAssertEqual(reasons({ $0.bitRate = bits }, video), [], "one bit exactly")
            XCTAssertEqual(reasons({ $0.bitRate = bits + 1 }, video), [.heavy])
        }
        // Twice the rate, twice the pixels a second.
        var fast = Self.uhd
        fast.fps = FrameRate(num: 60_000, den: 1001)
        XCTAssertEqual(reasons({ $0.bitRate = 497_166_833 }, fast), [], "59.94 fps: 497,166,833.1 bits a second")
        XCTAssertEqual(reasons({ $0.bitRate = 497_166_834 }, fast), [.heavy])
        // 100 MB as the Finder counts.
        XCTAssertEqual(reasons({ $0.bitRate = 795_000_000 }, Self.uhd, size: 100_000_000), [], "a short ProRes stinger stays as it is")
        XCTAssertEqual(reasons({ $0.bitRate = 795_000_000 }, Self.uhd, size: 100_000_001), [.heavy])
        // What isn't known isn't heavy.
        XCTAssertEqual(reasons({ $0.bitRate = nil }, Self.uhd), [])
        var rateless = Self.uhd
        rateless.fps = nil
        XCTAssertEqual(reasons({ $0.bitRate = 795_000_000 }, rateless), [])
    }

    /// Choice OP-1 — "A very large clip with alpha ... Left as it is".
    func test_alphaIsNeverHeavy() {
        var alpha = Self.uhd
        alpha.hasAlpha = true
        alpha.codec = "ap4h"
        XCTAssertEqual(reasons({ $0.bitRate = 1_600_000_000 }, alpha), [])
        XCTAssertEqual(reasons({ $0.bitRate = 1_600_000_000; $0.turn = 90 }, alpha), [.rotated], "another reason still is one")
    }

    // MARK: - Several together, and what is never converted

    func test_severalReasonsComeInTheTablesOrder() {
        var video = Self.uhd
        video.width = 5120
        XCTAssertEqual(reasons({
            $0 = MediaFacts(primaries: .bt2020, transfer: .hlg, turn: 90, interlaced: true, pixelShape: PixelShape(width: 4, height: 3),
                            bitRate: 2_000_000_000, hardwareDecoder: false)
        }, video, taken: false), [.hdr, .rotated, .fields, .pixels, .size, .decoder, .codec, .heavy])
        XCTAssertEqual(OptimizeReason.allCases.map(\.rawValue),
                       ["hdr", "wideColor", "rotated", "fields", "pixels", "size", "decoder", "codec", "heavy"])
    }

    /// "Audio and stills are never converted."
    func test_onlyAVideoHasReasons() {
        for kind in [MediaKind.audio, .image, .slide, .template, .audioSet] {
            var other = Self.uhd
            other.kind = kind
            other.width = 12_000
            XCTAssertEqual(reasons({ $0.turn = 90 }, other, taken: false), [], kind.rawValue)
        }
    }

    /// Spec 13 §8 — "`needs`: the reasons in §2 this Mac finds for it, but for `heavy` and `codec`, which is what the
    /// pool marks".
    func test_needsLeavesOutHeavyAndCodec() {
        var facts = Self.plain
        facts.transfer = .hlg
        facts.bitRate = 2_000_000_000
        var entry = MediaEntry(id: MediaWalkTests.id("a"), path: "a.mov", kind: .video, size: Self.large, fps: FrameRate(num: 30), width: 3840,
                               height: 2160, codec: "hvc1")
        XCTAssertEqual(facts.needs(of: entry), [.hdr])
        XCTAssertEqual(Self.plain.needs(of: entry), [])
        entry.kind = .audio
        XCTAssertEqual(facts.needs(of: entry), [])
    }

    /// Numbers a damaged file may hold end in no reason, and never in a crash.
    func test_absurdNumbersAreAnswered() {
        var video = Self.uhd
        video.width = Int.max
        video.height = Int.max
        video.fps = FrameRate(num: Int.max, den: 0)
        XCTAssertEqual(reasons({ $0.bitRate = Int.max }, video, size: Int.max), [.size])
        video.width = -5
        video.height = 0
        video.fps = FrameRate(num: 30)
        XCTAssertEqual(reasons({ $0.bitRate = Int.max }, video, size: Int.max), [])
    }

    // MARK: - Kept in the cache (Spec 13 §5)

    func test_theFactsRoundTripWithWhatALaterVersionAdds() throws {
        var facts = MediaFacts(primaries: .bt2020, transfer: .hlg, turn: 90, mirrored: true, interlaced: true,
                               pixelShape: PixelShape(width: 10, height: 11), bitRate: 39_000_000, soundEndMs: 29_200, pictureEndMs: 30_000,
                               hardwareDecoder: true)
        let tree = try JSONCoding.encode(facts)
        XCTAssertEqual(JSONCanonical.line(tree),
                       #"{ "bitRate": 39000000, "hardwareDecoder": true, "interlaced": true, "mirrored": true, "pictureEndMs": 30000, "pixelShape": { "height": 11, "width": 10 }, "primaries": "bt2020", "soundEndMs": 29200, "transfer": "hlg", "turn": 90 }"#)
        XCTAssertEqual(try JSONCoding.decode(MediaFacts.self, from: tree), facts)
        facts.extra = ["maxCLL": .number(1000)]
        let later = try JSONCoding.encode(facts)
        XCTAssertEqual(later["maxCLL"], .number(1000))
        XCTAssertEqual(try JSONCoding.decode(MediaFacts.self, from: later), facts, "unknown keys survive")
        // What the file doesn't say is left out, and reads as not said.
        XCTAssertEqual(JSONCanonical.line(try JSONCoding.encode(MediaFacts())), #"{ "interlaced": false, "mirrored": false, "turn": 0 }"#)
        XCTAssertEqual(try JSONCoding.decode(MediaFacts.self, from: .object([:])), MediaFacts())
    }
}
