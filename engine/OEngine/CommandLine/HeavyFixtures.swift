// OEngine — Spec 4 §13, the soak scenario's heavier show (corrected 2026-12-21 on Adam's answers at Area 21's third
// stop): "a background clip at a real service's sizes (1920 by 1080 ProRes and HEVC, and a 3840 by 2160 HEVC) ..., an
// overlay clip at half opacity over it on a second decoder, ..., a lower third of text on a bar on some cues, and a
// logo in a corner". The synthetic media `tests/fixtures/heavy/library/media-index.json` names.

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The clips and stills behind `tests/fixtures/heavy/library/media-index.json`. Like the spike's, they are generated,
/// not committed (the folder is ignored by git), and the index carries fixed ids, so the lists resolve on any machine.
public enum HeavyFixtures {
    /// The two stills, drawn here with alpha so they sit over the picture.
    public enum Still: String, Equatable, Sendable {
        /// A ring with a cross in it, for the corner.
        case logo
        /// A lower third: a name and a role on a translucent bar, full frame and clear elsewhere. One layer, as a
        /// v1 show would make it: a preset's boxes can't put a bar behind live text (Spec 6 §3).
        case lowerThird

        public var width: Int { self == .logo ? 512 : 1920 }
        public var height: Int { self == .logo ? 512 : 1080 }
    }

    public struct Item: Equatable, Sendable {
        public var path: String
        public var clip: FixtureMedia.Clip?
        public var still: Still?
    }

    /// The media at full length: twelve seconds a clip at 30 frames a second, looped by the cues, with grain so the
    /// files run at a real service's bit rates (HEVC at 10 Mb/s in 1080 and 40 in 2160; ProRes at its own).
    public static func items() -> [Item] {
        func clip(_ name: String, _ codec: FixtureMedia.Codec, _ width: Int, _ height: Int, bitRate: Int? = nil,
                  audio: FixtureMedia.Audio? = nil) -> FixtureMedia.Clip {
            FixtureMedia.Clip(name: name, codec: codec, width: width, height: height, fps: 30, seconds: 12, audio: audio, grain: true, bitRate: bitRate)
        }
        return [
            Item(path: "backgrounds/hd-prores.mov", clip: clip("hd-prores", .proRes422, 1920, 1080)),
            Item(path: "backgrounds/hd-hevc.mov", clip: clip("hd-hevc", .hevc, 1920, 1080, bitRate: 10_000_000, audio: .tone(hz: 220, gain: 0.1))),
            Item(path: "backgrounds/uhd-hevc.mov", clip: clip("uhd-hevc", .hevc, 3840, 2160, bitRate: 40_000_000, audio: .tone(hz: 330, gain: 0.1))),
            Item(path: "overlays/glow-hevc.mov", clip: clip("glow-hevc", .hevc, 1920, 1080, bitRate: 10_000_000)),
            Item(path: "stills/logo.png", still: .logo),
            Item(path: "stills/lower-third.png", still: .lowerThird),
        ]
    }

    /// Writes every item under `mediaFolder`, making the folders, or with `missingOnly` the items not there yet;
    /// returns what it wrote.
    @discardableResult
    public static func write(into mediaFolder: URL, missingOnly: Bool = false) throws -> [URL] {
        var written: [URL] = []
        for item in items() {
            let url = mediaFolder.appendingPathComponent(item.path)
            if missingOnly && FileManager.default.fileExists(atPath: url.path) { continue }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let clip = item.clip {
                try FixtureMedia.write(clip, to: url)
            } else if let still = item.still {
                try writeStill(still, to: url)
            }
            written.append(url)
        }
        return written
    }

    /// True when every item exists under `mediaFolder`.
    public static func exist(in mediaFolder: URL) -> Bool {
        items().allSatisfy { FileManager.default.fileExists(atPath: mediaFolder.appendingPathComponent($0.path).path) }
    }

    /// An sRGB PNG with alpha.
    static func writeStill(_ still: Still, to url: URL) throws {
        let width = still.width, height = still.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw FixtureMedia.WriteError.cannotMakeBuffer
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        let w = CGFloat(width), h = CGFloat(height)
        switch still {
        case .logo:
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
            context.setLineWidth(w * 0.07)
            context.strokeEllipse(in: CGRect(x: w * 0.1, y: h * 0.1, width: w * 0.8, height: h * 0.8))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
            context.fill(CGRect(x: w * 0.46, y: h * 0.25, width: w * 0.08, height: h * 0.5))
            context.fill(CGRect(x: w * 0.33, y: h * 0.52, width: w * 0.34, height: h * 0.08))
        case .lowerThird:
            // Core Graphics counts up from the bottom: the bar spans 12% to 26% of the height from the bottom edge.
            let bar = CGRect(x: w * 0.05, y: h * 0.12, width: w * 0.5, height: h * 0.14)
            context.setFillColor(CGColor(srgbRed: 0.02, green: 0.03, blue: 0.08, alpha: 0.65))
            context.fill(bar)
            context.setFillColor(CGColor(srgbRed: 0.95, green: 0.55, blue: 0.15, alpha: 1))
            context.fill(CGRect(x: bar.minX, y: bar.minY, width: w * 0.006, height: bar.height))
            drawText("Jordan Ellis", font: "HelveticaNeue-Bold", size: h * 0.05, gray: 1, at: CGPoint(x: bar.minX + w * 0.02, y: bar.minY + h * 0.075), in: context)
            drawText("Worship leader", font: "HelveticaNeue-Medium", size: h * 0.032, gray: 0.8, at: CGPoint(x: bar.minX + w * 0.02, y: bar.minY + h * 0.03), in: context)
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw FixtureMedia.WriteError.failed("png destination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FixtureMedia.WriteError.failed("png write") }
    }

    private static func drawText(_ text: String, font name: String, size: CGFloat, gray: CGFloat, at point: CGPoint, in context: CGContext) {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = point
        CTLineDraw(line, context)
    }
}
