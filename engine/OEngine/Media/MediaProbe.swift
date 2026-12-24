// OEngine — Spec 8 §3, the kinds v1 takes, found by opening the file.

import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import OCore

/// Spec 8 §3 — "The kinds v1 takes (M6), found by opening the file, not from
/// its extension". A seam, so the walk and import tests run without
/// AVFoundation (Spec 8 §11).
public protocol MediaProbe: Sendable {
    /// What opening the file found: a kind v1 takes with its metadata, or a
    /// format v1 doesn't take, named; nil when the file doesn't open yet as a
    /// kind v1 takes, "such as a video still being exported" (Spec 8 §4).
    func read(_ url: URL) -> MediaRead?
}

/// Spec 8 §3 — the probe the engine uses: the file's first bytes say what it
/// is; ImageIO reads stills, AVFoundation reads video and audio (behind a
/// bounded wait, Spec 4 §12), and slides and templates are read for their
/// envelope (Spec 1 §7).
///
/// | Kind | Takes |
/// | --- | --- |
/// | Video | ProRes (the 422 family and 4444), HEVC (8- and 10-bit, with or without alpha) and H.264, in `.mov`, `.mp4` or `.m4v` |
/// | Image | PNG, JPEG, HEIC, TIFF; GIF as a still, its first frame |
/// | Audio | WAV, AIFF, M4A (AAC or ALAC), MP3 |
/// | Slide, template | `.oslide`, `.otemplate` |
///
/// "Anything else is refused with `unsupported`, so a `.mov` holding a codec
/// v1 can't play never reaches a cue."
///
/// As corrected 2026-12-23 (Spec 13 §2) — "a video Spec 8 §3 refuses that this
/// Mac can read: AV1, Motion JPEG, DV, MPEG-2, or a container such as `.avi`"
/// is read as one a conversion can bring in; and "When the engine opens a
/// file to find its kind (Spec 8 §3), it also reads its color, turn, size, bit
/// rate and where its sound and picture end, and asks this Mac whether it has a
/// hardware decoder for it", as the video's `facts`.
public struct AVMediaProbe: MediaProbe {
    /// Spec 4 §12 — "a media open that never answers is a failure, not a wait".
    public var timeout: Double

    public init(timeout: Double = 10) {
        self.timeout = timeout
    }

    /// The video codecs v1 plays (Spec 4 §6): the ProRes 422 family (Proxy,
    /// LT, 422, HQ), ProRes 4444 and 4444 XQ, HEVC and H.264.
    public static let videoCodecs: Set<String> = ["apco", "apcs", "apcn", "apch", "ap4h", "ap4x", "hvc1", "hev1", "avc1", "avc3"]
    /// The audio v1 plays: AAC and ALAC (in M4A), linear PCM (WAV, AIFF) and MP3.
    public static let audioCodecs: Set<String> = ["aac ", "alac", "lpcm", ".mp3", "sowt", "twos", "in24", "in32", "fl32", "fl64"]

    public func read(_ url: URL) -> MediaRead? {
        if MediaID.isSlideFile(url.lastPathComponent) { return slide(url) }
        guard let head = Self.head(of: url, count: 64) else { return nil }
        switch Self.signature(head) {
        case .image: return image(url)
        case .container: return media(url)
        case .other:
            // Spec 13 §2, `codec` — a container Spec 8 doesn't take: macOS says whether it can read a video from it.
            let name = Self.unknownName(url)
            guard let read = media(url, streamNamed: name) else { return .unsupported(name) }
            return read
        case .unknown(let name): return .unsupported(name ?? Self.unknownName(url))
        }
    }

    // MARK: - What the first bytes say

    enum Signature: Equatable {
        case image
        case container
        /// Something else that macOS may read a video from.
        case other
        case unknown(String?)
    }

    static func head(of url: URL, count: Int) -> [UInt8]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: count) else { return nil }
        return [UInt8](data)
    }

    static func signature(_ b: [UInt8]) -> Signature {
        func at(_ offset: Int, _ text: String) -> Bool {
            let bytes = Array(text.utf8)
            return b.count >= offset + bytes.count && Array(b[offset..<offset + bytes.count]) == bytes
        }
        func starts(_ bytes: [UInt8]) -> Bool { b.count >= bytes.count && Array(b[0..<bytes.count]) == bytes }
        if starts([0x89, 0x50, 0x4E, 0x47]) || starts([0xFF, 0xD8, 0xFF]) || at(0, "GIF8") { return .image }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return .image }
        if at(4, "ftyp") {
            let brand = b.count >= 12 ? String(decoding: b[8..<12], as: UTF8.self) : ""
            if ["heic", "heix", "hevc", "heim", "heis", "mif1", "msf1"].contains(brand) { return .image }
            return .container
        }
        // QuickTime movies may start with any of these atoms; RIFF/WAVE, AIFF and MP3 are audio AVFoundation reads.
        for atom in ["moov", "mdat", "wide", "free", "skip", "pnot"] where at(4, atom) { return .container }
        if at(0, "RIFF") && at(8, "WAVE") { return .container }
        if at(0, "FORM") && (at(8, "AIFF") || at(8, "AIFC")) { return .container }
        if at(0, "ID3") || (b.count >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) { return .container }
        if at(0, "%PDF") { return .unknown("a PDF document") }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return .unknown("a zip archive") }
        if at(0, "RIFF") && !at(8, "AVI ") { return .unknown("a RIFF file that isn't WAVE audio") }
        return .other
    }

    static func unknownName(_ url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty ? "a file of a kind v1 doesn't take" : "a .\(ext) file of a kind v1 doesn't take"
    }

    // MARK: - Stills (ImageIO)

    func image(_ url: URL) -> MediaRead? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        guard CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        let type = (CGImageSourceGetType(source) as String?) ?? ""
        let codec: String
        switch type {
        case "public.png": codec = "png"
        case "public.jpeg": codec = "jpeg"
        case "com.compuserve.gif": codec = "gif"
        case "public.tiff": codec = "tiff"
        case "public.heic", "public.heif": codec = "heic"
        default: return .unsupported(type.isEmpty ? "an image of a kind v1 doesn't take" : "a \(type) image")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int
        let height = properties[kCGImagePropertyPixelHeight] as? Int
        let alpha = (properties[kCGImagePropertyHasAlpha] as? Bool) ?? false
        return .media(MediaMetadata(kind: .image, width: width, height: height, hasAlpha: alpha, codec: codec))
    }

    // MARK: - Video and audio (AVFoundation)

    /// Holds what the loading task found for the thread waiting on it.
    final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var held: MediaRead?

        var read: MediaRead? {
            get { lock.lock(); defer { lock.unlock() }; return held }
            set { lock.lock(); held = newValue; lock.unlock() }
        }
    }

    /// AVFoundation's loads are asynchronous; the worker waits on them with a
    /// bound (Spec 4 §12), and a file that doesn't answer in time doesn't open yet.
    /// `stream` names a container Spec 8 doesn't take. What Spec 13's check
    /// reads has a bound of its own, and a file is what it is without it.
    func media(_ url: URL, streamNamed stream: String? = nil) -> MediaRead? {
        let found = Found()
        let opened = DispatchSemaphore(value: 0), checked = DispatchSemaphore(value: 0)
        Task.detached {
            await Self.load(url, streamNamed: stream) { read in
                found.read = read
                opened.signal()
            }
            checked.signal()
        }
        guard opened.wait(timeout: .now() + timeout) == .success else { return nil }
        _ = checked.wait(timeout: .now() + timeout)
        return found.read
    }

    /// Reads a file's kind and metadata, and says it as soon as it is known; for a video, says it again with what the check reads.
    static func load(_ url: URL, streamNamed stream: String? = nil, say: @Sendable (MediaRead?) -> Void) async {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.load(.tracks), let duration = try? await asset.load(.duration) else { return say(nil) }
        let video = tracks.filter { $0.mediaType == .video }
        let audio = tracks.filter { $0.mediaType == .audio }
        let durationMs = milliseconds(duration)
        if let track = video.first {
            guard let (size, fps, descriptions) = try? await track.load(.naturalSize, .nominalFrameRate, .formatDescriptions),
                  let description = descriptions.first else { return say(nil) }
            let fourCC = fourCC(CMFormatDescriptionGetMediaSubType(description))
            let read = MediaMetadata(kind: .video, durationMs: durationMs, fps: rate(fps), width: side(size.width), height: side(size.height),
                                     hasAudio: !audio.isEmpty, hasAlpha: hasAlpha(description, codec: fourCC), codec: fourCC)
            // Spec 13 §2, `codec` — refused by Spec 8 §3 for its codec or its container.
            let refused = videoCodecs.contains(fourCC) ? stream : "\(fourCC.trimmingCharacters(in: .whitespaces)) video"
            if let refused, (try? await track.load(.isDecodable)) != true { return say(.unsupported(refused)) }
            let known: MediaRead = refused.map { .convertible(read, format: $0) } ?? .media(read)
            say(known)
            // Where its sound ends is kept with a file the library has, which one v1 can't play never is; and finding it in a
            // stream with no table of its samples means reading it through.
            if let facts = await facts(of: track, description, sound: refused == nil ? audio.first : nil, in: asset) { say(known.with(facts)) }
            return
        }
        // Spec 13 §2 — audio is never converted, so its containers are Spec 8's alone.
        if let stream { return say(.unsupported(stream)) }
        if let track = audio.first {
            guard let descriptions = try? await track.load(.formatDescriptions), let description = descriptions.first else { return say(nil) }
            let fourCC = fourCC(CMFormatDescriptionGetMediaSubType(description))
            guard audioCodecs.contains(fourCC) else { return say(.unsupported("\(fourCC.trimmingCharacters(in: .whitespaces)) audio")) }
            return say(.media(MediaMetadata(kind: .audio, durationMs: durationMs, hasAudio: true, codec: fourCC)))
        }
        return say(.unsupported("a movie with no video or audio"))
    }

    // MARK: - What Spec 13's check reads

    /// Spec 13 §5 — "the color, the turn, the fields, the shape of the
    /// pixels, the picture's bit rate, where the sound and the picture end, and
    /// whether this Mac has a hardware decoder for it".
    static func facts(of track: AVAssetTrack, _ description: CMFormatDescription, sound: AVAssetTrack?, in asset: AVAsset) async -> MediaFacts? {
        guard let (transform, bitRate, range) = try? await track.load(.preferredTransform, .estimatedDataRate, .timeRange) else { return nil }
        var soundEnd: Int?
        if let sound, let heard = try? await sound.load(.timeRange) { soundEnd = SoundEnd.ms(of: sound, listed: heard, in: asset) }
        return VideoDescription(format: description, transform: transform, bitRate: Double(bitRate))
            .facts(soundEndMs: soundEnd, pictureEndMs: milliseconds(range.end))
    }

    /// A time from a file in whole milliseconds; nil for one it doesn't give, or that a damaged file gives and no file could have.
    static func milliseconds(_ time: CMTime) -> Int? {
        guard time.isNumeric, abs(time.seconds) < 1e9 else { return nil }
        return Int((time.seconds * 1000).rounded())
    }

    /// One side of a picture, as a file gives it.
    static func side(_ length: CGFloat) -> Int? {
        length.isFinite && length >= 0 && length < 1e6 ? Int(length.rounded()) : nil
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Spec 1 §7 — `hasAlpha`: a ProRes 4444 at 32 bits deep, or a format
    /// that says it carries an alpha channel (HEVC with alpha).
    static func hasAlpha(_ description: CMFormatDescription, codec: String) -> Bool {
        let extensions = CMFormatDescriptionGetExtensions(description) as? [CFString: Any] ?? [:]
        if let contains = extensions[kCMFormatDescriptionExtension_ContainsAlphaChannel] as? Bool { return contains }
        if codec == "ap4h" || codec == "ap4x" { return (extensions[kCMFormatDescriptionExtension_Depth] as? Int) == 32 }
        return false
    }

    /// Spec 1 §5 — "frame rates are `{num, den}` (so 59.94 is `{60000, 1001}`)".
    static func rate(_ fps: Float) -> FrameRate? {
        guard fps > 0, fps < 1e6 else { return nil }
        let value = Double(fps)
        for base in [24.0, 30.0, 60.0, 120.0] where abs(value - base * 1000 / 1001) < 0.005 {
            return FrameRate(num: Int(base * 1000), den: 1001)
        }
        let rounded = value.rounded()
        if abs(value - rounded) < 0.01 { return FrameRate(num: Int(rounded), den: 1) }
        return FrameRate(num: Int((value * 1000).rounded()), den: 1000)
    }

    // MARK: - Slides and templates (Spec 1 §7)

    /// "Designed slides and templates are JSON files in the media root with
    /// the extensions `.oslide` and `.otemplate`. Their first-level keys are
    /// `uuid`, `schema`, `size` `{width, height}`, ...": one that doesn't
    /// parse yet isn't read.
    func slide(_ url: URL) -> MediaRead? {
        guard let data = try? Data(contentsOf: url), let tree = try? JSONValue.parse(data), MediaID.slideIdentity(of: data) != nil else { return nil }
        let kind: MediaKind = url.pathExtension.lowercased() == "otemplate" ? .template : .slide
        return .media(MediaMetadata(kind: kind, width: tree["size"]?["width"]?.intValue, height: tree["size"]?["height"]?.intValue,
                                    hasAlpha: true))
    }
}

private extension MediaRead {
    /// The same, with what Spec 13's check read.
    func with(_ facts: MediaFacts) -> MediaRead {
        switch self {
        case .media(var read):
            read.facts = facts
            return .media(read)
        case .convertible(var read, let format):
            read.facts = facts
            return .convertible(read, format: format)
        case .unsupported:
            return self
        }
    }
}
