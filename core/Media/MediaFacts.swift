// OCore — Spec 13 §2, why a file is converted, and §5, what the check read.

import Foundation

/// Spec 13 §2 — "A video is converted for any of these reasons", in the
/// table's order.
public enum OptimizeReason: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// "Its transfer is HLG or PQ, as iPhone video's is".
    case hdr
    /// "It isn't HDR, and its primaries are BT.2020 or P3 (choice OP-4)".
    case wideColor
    /// "It says it is to be shown turned or mirrored, as portrait phone video does".
    case rotated
    /// "It is interlaced (choice OP-4)".
    case fields
    /// "Its pixels aren't square (choice OP-4)".
    case pixels
    /// "It is over 4096 pixels wide or tall".
    case size
    /// "It isn't ProRes, and this Mac has no hardware decoder for it".
    case decoder
    /// "It is a video Spec 8 §3 refuses that this Mac can read".
    case codec
    /// "Its picture takes over one bit per pixel, it is over 100 MB, and it has no alpha (choices OP-1 and OP-2)".
    case heavy
}

/// Spec 13 §5 — the color primaries a file says it has, by name. One this
/// version doesn't know is kept as it reads and is no reason to convert.
public struct MediaColorPrimaries: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let bt709 = MediaColorPrimaries(rawValue: "bt709")
    public static let bt601 = MediaColorPrimaries(rawValue: "bt601")
    public static let bt2020 = MediaColorPrimaries(rawValue: "bt2020")
    public static let p3 = MediaColorPrimaries(rawValue: "p3")
}

/// Spec 13 §5 — the transfer a file says it has, by name, kept as
/// `MediaColorPrimaries` is.
public struct MediaTransfer: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let bt709 = MediaTransfer(rawValue: "bt709")
    public static let hlg = MediaTransfer(rawValue: "hlg")
    public static let pq = MediaTransfer(rawValue: "pq")

    /// Spec 13 §2 — "Its transfer is HLG or PQ".
    public var isHDR: Bool { self == .hlg || self == .pq }
}

/// Spec 13 §5 — "the shape of the pixels", as a width to a height: 10 to 11
/// for NTSC DV, 1 to 1 for square.
public struct PixelShape: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public static let square = PixelShape(width: 1, height: 1)

    /// A shape with no width or no height says nothing of the picture.
    public var isSquare: Bool { width == height || width <= 0 || height <= 0 }
}

/// Spec 13 §5 — "What the check read is about the file and this Mac, so it is
/// kept with the file's record in `machine/media-cache.json`, on every Mac,
/// and never in the library: the color, the turn, the fields, the shape of
/// the pixels, the picture's bit rate, where the sound and the picture end,
/// and whether this Mac has a hardware decoder for it."
///
/// The size, the rate, the codec and the alpha are the entry's own (Spec 1
/// §7), so the reasons are worked out from the two together. What a file
/// doesn't say is nil, and is no reason to convert it.
public struct MediaFacts: Codable, Equatable, Sendable {
    public var primaries: MediaColorPrimaries?
    public var transfer: MediaTransfer?
    /// How far the picture is turned clockwise to be shown upright: 0, 90, 180 or 270.
    public var turn: Int
    /// Whether the picture is flipped left to right to be shown, once it is turned.
    public var mirrored: Bool
    /// Whether each frame is two fields.
    public var interlaced: Bool
    /// Nil when the file doesn't say, which is square.
    public var pixelShape: PixelShape?
    /// The picture's bits a second, its sound left out.
    public var bitRate: Int?
    /// Where the sound ends, "judged by the sound it decodes to, not by the
    /// length its track lists"; nil for a file with no sound.
    public var soundEndMs: Int?
    public var pictureEndMs: Int?
    /// Whether this Mac has a hardware decoder for the file; nil until it is asked.
    public var hardwareDecoder: Bool?
    public var extra: [String: JSONValue]

    public init(primaries: MediaColorPrimaries? = nil, transfer: MediaTransfer? = nil, turn: Int = 0, mirrored: Bool = false,
                interlaced: Bool = false, pixelShape: PixelShape? = nil, bitRate: Int? = nil, soundEndMs: Int? = nil, pictureEndMs: Int? = nil,
                hardwareDecoder: Bool? = nil, extra: [String: JSONValue] = [:]) {
        self.primaries = primaries
        self.transfer = transfer
        self.turn = turn
        self.mirrored = mirrored
        self.interlaced = interlaced
        self.pixelShape = pixelShape
        self.bitRate = bitRate
        self.soundEndMs = soundEndMs
        self.pictureEndMs = pictureEndMs
        self.hardwareDecoder = hardwareDecoder
        self.extra = extra
    }

    // MARK: - The reasons (Spec 13 §2)

    /// Spec 13 §2 — the largest side the pipeline is sized for (Spec 4 §5).
    public static let largestSide = 4096
    /// Spec 13 §2 — "it is over 100 MB", as the Finder counts them.
    public static let heavyBytes = 100_000_000
    /// Spec 13 §2 — "ProRes is left out of `decoder` because Macs without a ProRes decoder play it in software": the
    /// 422 family and the 4444s, by the names files give them.
    public static let proResCodecs: Set<String> = ["apch", "apcn", "apcs", "apco", "ap4h", "ap4x"]

    /// Spec 13 §2 — every reason to convert a video of `size` bytes, in the
    /// table's order; none for a file that plays right, and none for audio
    /// and stills, which "are never converted". `taken` says whether it is one
    /// Spec 8 §3 takes: `codec` is for one it refuses.
    public func reasons(for video: MediaMetadata, size: Int, taken: Bool = true) -> [OptimizeReason] {
        guard video.kind == .video else { return [] }
        var out: [OptimizeReason] = []
        if transfer?.isHDR == true {
            out.append(.hdr)
        } else if primaries == .bt2020 || primaries == .p3 {
            out.append(.wideColor)
        }
        if turn != 0 || mirrored { out.append(.rotated) }
        if interlaced { out.append(.fields) }
        if let pixelShape, !pixelShape.isSquare { out.append(.pixels) }
        if max(video.width ?? 0, video.height ?? 0) > Self.largestSide { out.append(.size) }
        if hardwareDecoder == false, !Self.proResCodecs.contains(video.codec ?? "") { out.append(.decoder) }
        if !taken { out.append(.codec) }
        if !video.hasAlpha, size > Self.heavyBytes, takesOverOneBitPerPixel(video) { out.append(.heavy) }
        return out
    }

    /// Spec 13 §2 — "Its picture takes over one bit per pixel": its bits a
    /// second against the pixels it shows in one. False where either isn't
    /// known. Worked in floating point, which holds every real file exactly and
    /// can't overflow on a damaged one.
    func takesOverOneBitPerPixel(_ video: MediaMetadata) -> Bool {
        guard let bitRate, let width = video.width, let height = video.height, let fps = video.fps,
              width > 0, height > 0, fps.num > 0, fps.den > 0 else { return false }
        return Double(bitRate) * Double(fps.den) > Double(width) * Double(height) * Double(fps.num)
    }

    /// Spec 13 §8 — "`needs`: the reasons in §2 this Mac finds for it, but for
    /// `heavy` and `codec`, which is what the pool marks": what wouldn't play
    /// right here, for an item the index already holds.
    public func needs(of entry: MediaEntry) -> [OptimizeReason] {
        reasons(for: entry.metadata, size: entry.size).filter { $0 != .heavy && $0 != .codec }
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case primaries, transfer, turn, mirrored, interlaced, pixelShape, bitRate, soundEndMs, pictureEndMs, hardwareDecoder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        primaries = try c.decodeIfPresent(MediaColorPrimaries.self, forKey: .primaries)
        transfer = try c.decodeIfPresent(MediaTransfer.self, forKey: .transfer)
        turn = try c.value(.turn, default: 0)
        mirrored = try c.value(.mirrored, default: false)
        interlaced = try c.value(.interlaced, default: false)
        pixelShape = try c.decodeIfPresent(PixelShape.self, forKey: .pixelShape)
        bitRate = try c.decodeIfPresent(Int.self, forKey: .bitRate)
        soundEndMs = try c.decodeIfPresent(Int.self, forKey: .soundEndMs)
        pictureEndMs = try c.decodeIfPresent(Int.self, forKey: .pictureEndMs)
        hardwareDecoder = try c.decodeIfPresent(Bool.self, forKey: .hardwareDecoder)
        extra = try decoder.unknownKeys(besides: CodingKeys.known)
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: extra)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(primaries, forKey: .primaries)
        try c.encodeIfPresent(transfer, forKey: .transfer)
        try c.encode(turn, forKey: .turn)
        try c.encode(mirrored, forKey: .mirrored)
        try c.encode(interlaced, forKey: .interlaced)
        try c.encodeIfPresent(pixelShape, forKey: .pixelShape)
        try c.encodeIfPresent(bitRate, forKey: .bitRate)
        try c.encodeIfPresent(soundEndMs, forKey: .soundEndMs)
        try c.encodeIfPresent(pictureEndMs, forKey: .pictureEndMs)
        try c.encodeIfPresent(hardwareDecoder, forKey: .hardwareDecoder)
    }
}

extension MediaEntry {
    /// Spec 1 §7 — what an entry holds of its file's metadata, as reading the
    /// file gives it.
    public var metadata: MediaMetadata {
        MediaMetadata(kind: kind, durationMs: durationMs, fps: fps, width: width, height: height, hasAudio: hasAudio, hasAlpha: hasAlpha,
                      codec: codec)
    }
}
