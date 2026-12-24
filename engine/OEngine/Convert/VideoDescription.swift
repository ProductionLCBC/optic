// OEngine — Spec 13 §2 and §4, what a video says of itself: its color, its turn, its fields and the shape of its pixels.

import AVFoundation
import CoreMedia
import Foundation
import OCore
import VideoToolbox

/// Spec 13 §2 — "When the engine opens a file to find its kind (Spec 8 §3), it
/// also reads its color, turn, size, bit rate and where its sound and picture
/// end, and asks this Mac whether it has a hardware decoder for it." The probe
/// reads it for the reasons, and the converter to know what to do.
public struct VideoDescription: @unchecked Sendable {
    /// The file's own format, which the decoder is asked about ("about the
    /// file's own format, not just its codec's name").
    public let format: CMFormatDescription
    public let codec: String
    /// The picture as it is stored, before its turn.
    public let width: Int
    public let height: Int
    /// The picture as a player shows it, square pixels and any edge the file
    /// says to leave out left out, before its turn.
    public let shownWidth: Double
    public let shownHeight: Double
    /// Degrees clockwise the stored picture is turned to be shown, and whether it is then flipped left to right.
    public let turn: Int
    public let mirrored: Bool
    public let primaries: MediaColorPrimaries?
    public let transfer: MediaTransfer?
    /// Whether the file's own curve is sRGB's, which its colors keep.
    public let isSRGB: Bool
    /// The YCbCr matrix the file names; nil when it names none.
    public let matrix: ColorMatrix?
    public let interlaced: Bool
    public let pixelShape: PixelShape?
    public let hasAlpha: Bool
    /// Spec 13 §4 — "its peak from the file's own MaxCLL", in nits.
    public let maxCLL: Double?
    /// The picture's bits a second.
    public let bitRate: Int?

    public init(format: CMFormatDescription, transform: CGAffineTransform = .identity, bitRate: Double = 0) {
        self.format = format
        codec = AVMediaProbe.fourCC(CMFormatDescriptionGetMediaSubType(format))
        let stored = CMVideoFormatDescriptionGetDimensions(format)
        width = max(0, Int(stored.width))
        height = max(0, Int(stored.height))
        let shown = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true)
        shownWidth = shown.width.isFinite && shown.width > 0 ? shown.width : Double(width)
        shownHeight = shown.height.isFinite && shown.height > 0 ? shown.height : Double(height)
        (turn, mirrored) = Self.turn(of: transform)
        let extensions = CMFormatDescriptionGetExtensions(format) as? [CFString: Any] ?? [:]
        primaries = (extensions[kCMFormatDescriptionExtension_ColorPrimaries] as? String).map(Self.primaries)
        let transferName = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String
        transfer = transferName.map(Self.transfer)
        isSRGB = transferName == (kCMFormatDescriptionTransferFunction_sRGB as String)
        matrix = (extensions[kCMFormatDescriptionExtension_YCbCrMatrix] as? String).flatMap(Self.matrix)
        interlaced = (extensions[kCMFormatDescriptionExtension_FieldCount] as? Int) == 2
        let shape = extensions[kCMFormatDescriptionExtension_PixelAspectRatio] as? [CFString: Any]
        if let across = (shape?[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber)?.intValue,
           let down = (shape?[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber)?.intValue {
            pixelShape = PixelShape(width: across, height: down)
        } else {
            pixelShape = nil
        }
        hasAlpha = AVMediaProbe.hasAlpha(format, codec: codec)
        maxCLL = (extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo] as? Data).flatMap(Self.maxCLL)
        self.bitRate = bitRate.isFinite && bitRate > 0 && bitRate < 1e15 ? Int(bitRate.rounded()) : nil
    }

    // MARK: - What the names mean

    /// The turn a track's transform asks for, to the nearest quarter: which
    /// way across and down go. A scale or a slant in it is left out.
    static func turn(of t: CGAffineTransform) -> (degrees: Int, mirrored: Bool) {
        guard t.a.isFinite, t.b.isFinite, t.c.isFinite, t.d.isFinite else { return (0, false) }
        if abs(t.a) + abs(t.d) >= abs(t.b) + abs(t.c) {
            switch (t.a >= 0, t.d >= 0) {
            case (true, true): return (0, false)
            case (false, false): return (180, false)
            case (false, true): return (0, true)
            case (true, false): return (180, true)
            }
        }
        switch (t.b >= 0, t.c >= 0) {
        case (true, false): return (90, false)
        case (false, true): return (270, false)
        case (true, true): return (90, true)
        case (false, false): return (270, true)
        }
    }

    static func primaries(_ name: String) -> MediaColorPrimaries {
        switch name as CFString {
        case kCMFormatDescriptionColorPrimaries_ITU_R_709_2: return .bt709
        case kCMFormatDescriptionColorPrimaries_SMPTE_C, kCMFormatDescriptionColorPrimaries_EBU_3213: return .bt601
        case kCMFormatDescriptionColorPrimaries_ITU_R_2020: return .bt2020
        case kCMFormatDescriptionColorPrimaries_P3_D65, kCMFormatDescriptionColorPrimaries_DCI_P3: return .p3
        default: return MediaColorPrimaries(rawValue: name)
        }
    }

    static func transfer(_ name: String) -> MediaTransfer {
        switch name as CFString {
        case kCMFormatDescriptionTransferFunction_ITU_R_709_2, kCMFormatDescriptionTransferFunction_ITU_R_2020: return .bt709
        case kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG: return .hlg
        case kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ: return .pq
        default: return MediaTransfer(rawValue: name)
        }
    }

    static func matrix(_ name: String) -> ColorMatrix? {
        switch name as CFString {
        case kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2: return .bt709
        case kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4: return .bt601
        case kCMFormatDescriptionYCbCrMatrix_ITU_R_2020: return .bt2020
        default: return nil
        }
    }

    /// MaxCLL, the first of the two numbers the light level box holds. A file
    /// that says 0 doesn't know.
    static func maxCLL(_ data: Data) -> Double? {
        let bytes = [UInt8](data.prefix(2))
        guard bytes.count == 2 else { return nil }
        let nits = Double(bytes[0]) * 256 + Double(bytes[1])
        return nits > 0 ? nits : nil
    }

    /// Spec 4 §7 — "BT.601 for SD-sized": the matrix the engine reads a
    /// picture of this size with, whatever its tags say.
    public static func enginesMatrix(width: Int, height: Int) -> ColorMatrix {
        width <= 720 && height <= 576 ? .bt601 : .bt709
    }

    // MARK: - This Mac (Spec 13 §2)

    /// Spec 13 §2, `decoder` — whether this Mac has a hardware decoder for the
    /// file: a session is asked for with nothing else allowed, and let go. Nil
    /// when macOS can't say now: one that is in use elsewhere is still there.
    public func hasHardwareDecoder() -> Bool? {
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                                  decoderSpecification: [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary,
                                                  imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &session)
        if let session { VTDecompressionSessionInvalidate(session) }
        switch status {
        case noErr: return true
        case kVTVideoDecoderNotAvailableNowErr, kVTVideoDecoderMalfunctionErr, kVTAllocationFailedErr: return nil
        default: return false
        }
    }

    // MARK: - The picture it makes (Spec 13 §4)

    /// Spec 13 §4, Picture — "Upright, square pixels, whole frames. No side
    /// over 4096, an even number each way, never enlarged": the new picture's
    /// size, turned.
    public var target: PixelSize {
        let (across, down) = unturnedTarget
        return turn % 180 == 90 ? PixelSize(width: down, height: across) : PixelSize(width: across, height: down)
    }

    /// The same before the turn.
    var unturnedTarget: (width: Int, height: Int) {
        let shrink = min(1, Double(MediaFacts.largestSide) / max(shownWidth, shownHeight, 1))
        func even(_ side: Double) -> Int { max(2, Int((side * shrink / 2).rounded()) * 2) }
        return (even(shownWidth), even(shownHeight))
    }

    /// The facts the check keeps (Spec 13 §5).
    public func facts(soundEndMs: Int?, pictureEndMs: Int?) -> MediaFacts {
        MediaFacts(primaries: primaries, transfer: transfer, turn: turn, mirrored: mirrored, interlaced: interlaced, pixelShape: pixelShape,
                   bitRate: bitRate, soundEndMs: soundEndMs, pictureEndMs: pictureEndMs, hardwareDecoder: hasHardwareDecoder())
    }
}
