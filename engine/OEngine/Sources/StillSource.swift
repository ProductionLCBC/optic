// OEngine — Spec 4 §6, stills; Spec 4 §5, posters.

import Accelerate
import Foundation
import CoreGraphics
import ImageIO
import Metal
import OCore
import OFormats
import Synchronization

public enum StillError: Error {
    case cannotDecode(String)
    case cannotAllocate
}

/// Spec 4 §6 — "Stills. Decoded once with ImageIO off the render thread,
/// downsampled to the channel render size, converted to RGBA16Float linear
/// with mips, and kept for as long as the instance (and any outgoing
/// transition) needs it. A still is simply a source whose texture never
/// changes." The conversion happens in Core Graphics: the image is drawn into
/// a half-float, linear-sRGB, premultiplied bitmap at the fitted size, which
/// is exactly the texture the channel pass wants.
public final class StillSource: ContentSource, @unchecked Sendable {
    public let url: URL
    public let layout: SourceLayout = .linearRGBA16
    public private(set) var size = PixelSize(width: 0, height: 0)
    public private(set) var handle: TextureHandle = .none
    private let ready = Atomic<Bool>(false)
    private let releasedFlag = Atomic<Bool>(false)
    private let backend: MetalBackend
    private let fitWithin: PixelSize
    private var texture: MTLTexture?

    public init(url: URL, fitWithin: PixelSize, backend: MetalBackend) {
        self.url = url
        self.fitWithin = fitWithin
        self.backend = backend
    }

    public var isReady: Bool { ready.load(ordering: .acquiring) }
    public var queueDepth: Int { isReady ? 1 : 0 }
    public var isReleased: Bool { releasedFlag.load(ordering: .acquiring) }

    public func pick(mediaTimeMs: Double, into frame: inout PickedFrame) -> PickResult {
        guard isReady, let texture else { return .nothing }
        frame.plane0 = texture
        frame.plane1 = nil
        frame.layout = .linearRGBA16
        frame.presentationMs = 0
        return .frame
    }

    public func release() {
        releasedFlag.store(true, ordering: .releasing)
        // Spec 4 §5, §6 — the texture goes back once every plan that could name it was consumed.
        backend.resources.release(handle)
    }

    /// Decode and convert, on the calling (decode) thread.
    public func load() throws {
        let frame = try StillSource.decode(url: url, fitWithin: fitWithin)
        size = PixelSize(width: frame.width, height: frame.height)
        let handle = backend.makeStill(frame, label: "still " + url.lastPathComponent)
        guard !handle.isNone, let texture = backend.resources.object(handle) as? MTLTexture else { throw StillError.cannotAllocate }
        self.handle = handle
        self.texture = texture
        ready.store(true, ordering: .releasing)
    }

    /// The image as premultiplied linear pixels, fitted within `fitWithin`.
    public static func decode(url: URL, fitWithin: PixelSize) throws -> CapturedFrame {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw StillError.cannotDecode(url.lastPathComponent)
        }
        return try convert(image, fitWithin: fitWithin)
    }

    ///
    /// Spec 4 §6 — a still is "kept for as long as the instance (and any
    /// outgoing transition) needs it", so at its own size it is converted, not
    /// drawn: a CGContext's draw leaves the converted picture behind in
    /// CoreGraphics' purgeable cache, the last 32 of each size, whatever the
    /// image source is told about caching (half a gigabyte for one 1920 by
    /// 1080 lower third in the soak of 2026-12-21). A still over the channel's
    /// size is still drawn, smaller, as is one vImage has no conversion for.
    public static func convert(_ image: CGImage, fitWithin: PixelSize) throws -> CapturedFrame {
        let scale = min(1, min(Double(fitWithin.width) / Double(max(1, image.width)), Double(fitWithin.height) / Double(max(1, image.height))))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.linearSRGB) else { throw StillError.cannotDecode("no linear color space") }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        var halves = [Float16](repeating: 0, count: width * height * 4)
        let atItsSize = width == image.width && height == image.height
        if !(atItsSize && convert(image, into: &halves, space: space, info: info)) {
            let drawn = halves.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 16, bytesPerRow: width * 8,
                                              space: space, bitmapInfo: info.rawValue) else { return false }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { throw StillError.cannotDecode("cannot draw \(width)x\(height)") }
        }
        var frame = CapturedFrame(width: width, height: height)
        for i in 0..<(width * height) {
            frame.pixels[i] = LinearPixel(r: Float(halves[i * 4]), g: Float(halves[i * 4 + 1]), b: Float(halves[i * 4 + 2]), a: Float(halves[i * 4 + 3]))
        }
        return frame
    }

    /// The image at its own size into `halves`, premultiplied RGBA16Float in
    /// `space`, with nothing kept; false when vImage has no conversion for it.
    /// vImage leaves a color outside sRGB (a Display P3 picture's green) below
    /// zero or over its alpha where a CGContext holds it at the edge, so it is
    /// held there here too: the still comes out as it always has.
    private static func convert(_ image: CGImage, into halves: inout [Float16], space: CGColorSpace, info: CGBitmapInfo) -> Bool {
        guard var format = vImage_CGImageFormat(bitsPerComponent: 16, bitsPerPixel: 64, colorSpace: space, bitmapInfo: info) else { return false }
        let error = halves.withUnsafeMutableBytes { raw -> vImage_Error in
            var buffer = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(image.height), width: vImagePixelCount(image.width), rowBytes: image.width * 8)
            return vImageBuffer_InitWithCGImage(&buffer, &format, nil, image, vImage_Flags(kvImageNoAllocate))
        }
        guard error == kvImageNoError else {
            // The draw that follows goes over what is there: nothing.
            halves.withUnsafeMutableBytes { raw in raw.initializeMemory(as: UInt8.self, repeating: 0) }
            return false
        }
        halves.withUnsafeMutableBufferPointer { values in
            for pixel in stride(from: 0, to: values.count - 3, by: 4) {
                let alpha = values[pixel + 3]
                for c in pixel..<(pixel + 3) { values[c] = min(max(values[c], 0), alpha) }
            }
        }
        return true
    }
}

