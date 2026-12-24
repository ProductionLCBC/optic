@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
@testable import OEngine

/// Spec 13 §12, The conversion: "on made clips that carry their frame number in
/// the picture". Every frame has twelve bars for its number across the top, a
/// marker in its top left corner that a turn or a mirror would move, and eight
/// patches of known light, so a copy can be read back frame by frame. Nothing
/// here comes from anyone's footage.
struct ConvertClip {
    enum Color { case rec709, hlg, pq, bt2020, p3 }

    struct Sound {
        var start = 0.0
        var seconds: Double
        var rate = 48_000.0
        var channels = 2
        var format: AudioFormatID = kAudioFormatLinearPCM
    }

    var codec: AVVideoCodecType = .hevc
    /// As it is stored, before its turn.
    var width = 960
    var height = 540
    var turn = 0
    var mirrored = false
    var color = Color.rec709
    var times: [CMTime]
    var end: CMTime
    var reordering = false
    var alpha = false
    var tenBit = true
    var pixelShape: (Int, Int)?
    var bitRate = 12_000_000
    var sound: Sound?
    /// Two fields a frame, the lower half of the picture a bar that moves between them.
    var interlaced = false

    /// Phone timing: 600 ticks a second, about 30 frames of it, a tick of jitter here and there, and two dropped frames.
    static func phone(_ count: Int) -> ([CMTime], CMTime) {
        var times: [CMTime] = [], at: Int64 = 0
        for n in 0..<count {
            times.append(CMTime(value: at, timescale: 600))
            at += n % 7 == 3 ? 21 : (n % 7 == 5 ? 19 : 20)
            if n == 8 || n == 17 { at += 20 }
        }
        return (times, CMTime(value: at, timescale: 600))
    }

    static func steady(_ count: Int, _ scale: Int32 = 30_000, _ step: Int64 = 1001) -> ([CMTime], CMTime) {
        ((0..<count).map { CMTime(value: Int64($0) * step, timescale: scale) }, CMTime(value: Int64(count) * step, timescale: scale))
    }

    init(times: ([CMTime], CMTime) = ConvertClip.steady(24), _ change: (inout ConvertClip) -> Void = { _ in }) {
        (self.times, end) = times
        change(&self)
    }

    // MARK: - The picture

    /// Light where 1 is SDR white. The middle six are under about 90 nits, the level under which BT.2390 changes nothing.
    static let patches: [(name: String, light: SIMD3<Float>)] = [
        ("white", [1, 1, 1]), ("gray", [0.18, 0.18, 0.18]), ("red", [0.4, 0.03, 0.03]), ("green", [0.05, 0.35, 0.05]),
        ("blue", [0.03, 0.05, 0.4]), ("skin", [0.42, 0.24, 0.16]), ("yellow", [0.42, 0.35, 0.03]), ("dark", [0.02, 0.02, 0.02]),
    ]

    /// The picture as rectangles, upright, 0 to 1 across and down, each a color in light and its alpha.
    static func picture(_ n: Int) -> [(x: Float, y: Float, w: Float, h: Float, light: SIMD3<Float>, alpha: Float)] {
        var out: [(x: Float, y: Float, w: Float, h: Float, light: SIMD3<Float>, alpha: Float)] = [(0, 0, 1, 1, .zero, 1)]
        for bit in 0..<12 where (n >> bit) & 1 == 1 { out.append((Float(bit) / 12, 0, 1.0 / 12, 0.12, [1, 1, 1], 1)) }
        out.append((0, 0.12, 0.25, 0.12, [0.6, 0.03, 0.03], 1))
        out.append((0.25, 0.12, 0.25, 0.12, [0.05, 0.4, 0.05], 1))
        for (i, patch) in patches.enumerated() {
            out.append((Float(i % 4) / 4, 0.24 + 0.38 * Float(i / 4), 0.25, 0.38, patch.light, i == 7 ? 0.5 : 1))
        }
        return out
    }

    /// Light in this clip's primaries and curve, as its Y'CbCr.
    func code(_ light: SIMD3<Float>) -> SIMD3<Float> {
        func rows(_ m: [SIMD3<Float>]) -> SIMD3<Float> { SIMD3((m[0] * light).sum(), (m[1] * light).sum(), (m[2] * light).sum()) }
        let to2020: [SIMD3<Float>] = [[0.6274039, 0.3292830, 0.0433131], [0.0690973, 0.9195404, 0.0113623], [0.0163914, 0.0880133, 0.8955953]]
        let toP3: [SIMD3<Float>] = [[0.8224621, 0.1775379, 0], [0.0331942, 0.9668058, 0], [0.0170826, 0.0723974, 0.9105199]]
        func each(_ v: SIMD3<Float>, _ f: (Float) -> Float) -> SIMD3<Float> { SIMD3(f(v.x), f(v.y), f(v.z)) }
        func rec709(_ l: Float) -> Float { l < 0.018 ? 4.5 * l : 1.099 * pow(l, 0.45) - 0.099 }
        var e: SIMD3<Float>
        var k: (Float, Float) = (0.2126, 0.0722)
        switch color {
        case .rec709: e = each(light, rec709)
        case .p3: e = each(rows(toP3), rec709)
        case .bt2020:
            e = each(rows(to2020), rec709)
            k = (0.2627, 0.0593)
        case .hlg:
            // SDR white at 203 nits on a 1,000-nit display with a system gamma of 1.2: display light back to the scene's.
            let display = rows(to2020) * 0.203
            let scene = display * pow(max(1e-6, (display * SIMD3(0.2627, 0.6780, 0.0593)).sum()), (1 - 1.2) / 1.2)
            let a: Float = 0.17883277, b = 1 - 4 * a, c = 0.5 - a * log(4 * a)
            e = each(scene) { $0 <= 1.0 / 12 ? sqrt(3 * max(0, $0)) : a * log(12 * $0 - b) + c }
            k = (0.2627, 0.0593)
        case .pq:
            e = each(rows(to2020) * 0.0203) { l in
                let p = pow(max(0, l), 0.1593017578125)
                return pow((0.8359375 + 18.8515625 * p) / (1 + 18.6875 * p), 78.84375)
            }
            k = (0.2627, 0.0593)
        }
        let y = k.0 * e.x + (1 - k.0 - k.1) * e.y + k.1 * e.z
        return [y, (e.z - y) / (2 * (1 - k.1)), (e.x - y) / (2 * (1 - k.0))]
    }

    var tags: (primaries: String, transfer: String, matrix: String) {
        switch color {
        case .rec709: return (AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_709_2)
        case .hlg: return (AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrix_ITU_R_2020)
        case .pq: return (AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_SMPTE_ST_2084_PQ, AVVideoYCbCrMatrix_ITU_R_2020)
        case .bt2020: return (AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_2020)
        case .p3: return (AVVideoColorPrimaries_P3_D65, AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_709_2)
        }
    }

    /// Where an upright point is in the stored picture, both 0 to 1: the mirror undone, then the turn.
    func stored(_ u: Float, _ v: Float) -> (Float, Float) {
        let u = mirrored ? 1 - u : u
        switch turn {
        case 90: return (v, 1 - u)
        case 180: return (1 - u, 1 - v)
        case 270: return (1 - v, u)
        default: return (u, v)
        }
    }

    /// What the track says turns the stored picture upright: the turn, then the mirror.
    var transform: CGAffineTransform {
        let w = CGFloat(width), h = CGFloat(height)
        var t: CGAffineTransform
        switch turn {
        case 90: t = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 180: t = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: t = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: t = .identity
        }
        if mirrored { t = t.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: turn % 180 == 90 ? h : w, ty: 0)) }
        return t
    }

    var pixelFormat: OSType {
        alpha ? kCVPixelFormatType_4444AYpCbCr16 : interlaced ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    }

    /// Fills one frame, rectangle by rectangle.
    func paint(_ n: Int, into buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for r in Self.picture(n) { fill(buffer, r.x, r.y, r.w, r.h, code(r.light), r.alpha) }
        guard interlaced else { return }
        // Across the bottom half, a gray bar that the second field has moved on by a twentieth of the picture.
        fill(buffer, 0, 0.62, 1, 0.38, code([0.02, 0.02, 0.02]), 1)
        for field in 0..<2 {
            let x = 0.1 + 0.02 * Float(n % 20) + 0.05 * Float(field)
            fill(buffer, x, 0.7, 0.2, 0.2, code([0.4, 0.4, 0.4]), 1, field: field)
        }
    }

    /// A rectangle in upright coordinates; in one field alone when `field` says so.
    func fill(_ buffer: CVPixelBuffer, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ ycc: SIMD3<Float>, _ a: Float, field: Int? = nil) {
        let (x0, y0) = stored(x, y), (x1, y1) = stored(x + w, y + h)
        func span(_ a: Float, _ b: Float, _ size: Int) -> Range<Int> {
            let half = Float(size) / 2
            let low: Float = (min(a, b) * half).rounded(), high: Float = (max(a, b) * half).rounded()
            let from = max(0, Int(low) * 2), to = min(size, Int(high) * 2)
            return from..<max(from, to)
        }
        let across = span(x0, x1, width), down = span(y0, y1, height)
        guard !across.isEmpty else { return }
        if alpha {
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
            let luma: Float = (16 + 219 * ycc.x) * 256, blue: Float = (128 + 224 * ycc.y) * 256, red: Float = (128 + 224 * ycc.z) * 256
            var pixel: [UInt16] = [UInt16(a * 65535), UInt16(luma), UInt16(blue), UInt16(red)]
            for row in down { memset_pattern8(base + row * CVPixelBufferGetBytesPerRow(buffer) + across.lowerBound * 8, &pixel, across.count * 8) }
            return
        }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return }
        let y10 = UInt16(max(0, 64 + 876 * ycc.x + 0.5)) << 6
        var lumaPair: [UInt16] = [y10, y10], chromaPair: [UInt16] = [UInt16(512 + 896 * ycc.y + 0.5) << 6, UInt16(512 + 896 * ycc.z + 0.5) << 6]
        let halved = !interlaced
        for row in down where field == nil || row % 2 == field {
            memset_pattern4(luma + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) + across.lowerBound * 2, &lumaPair, across.count * 2)
            if halved, row % 2 == 1 { continue }
            memset_pattern4(chroma + (halved ? row / 2 : row) * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) + across.lowerBound * 2, &chromaPair, across.count * 2)
        }
    }

    // MARK: - Writing it

    private final class Failure: @unchecked Sendable { var error: Error? }

    func write(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // A sound's edit is timed in the movie's own ticks, so they are fine enough to say one sample.
        writer.movieTimeScale = sound == nil ? times.first?.timescale ?? 600 : 48_000
        let input: AVAssetWriterInput
        var encoded: [CMSampleBuffer] = []
        if interlaced {
            encoded = try encodeFields()
            input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: CMSampleBufferGetFormatDescription(encoded[0]))
        } else {
            var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height]
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: tags.primaries, AVVideoTransferFunctionKey: tags.transfer, AVVideoYCbCrMatrixKey: tags.matrix]
            if codec == .hevc || codec == .h264 {
                var compression: [String: Any] = [AVVideoAllowFrameReorderingKey: reordering, AVVideoAverageBitRateKey: bitRate]
                if codec == .hevc { compression[AVVideoProfileLevelKey] = (tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String }
                settings[AVVideoCompressionPropertiesKey] = compression
            }
            if let pixelShape {
                settings[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: pixelShape.0, AVVideoPixelAspectRatioVerticalSpacingKey: pixelShape.1]
            }
            input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        }
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = times.first?.timescale ?? 600
        input.transform = transform
        let adaptor = interlaced ? nil : AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        writer.add(input)
        let heard = try sound.map { try SoundWriter($0, writer: writer) }
        guard writer.startWriting() else { throw writer.error ?? ConvertError.writing("the test clip") }
        writer.startSession(atSourceTime: .zero)
        heard?.start()
        for (n, time) in times.enumerated() {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? ConvertError.writing("the test clip") }
                usleep(500)
            }
            if interlaced {
                guard input.append(encoded[n]) else { throw writer.error ?? ConvertError.writing("the test clip") }
                continue
            }
            var made: CVPixelBuffer?
            if let pool = adaptor?.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
            guard let buffer = made else { throw ConvertError.writing("no buffer for the test clip") }
            tag(buffer)
            paint(n, into: buffer)
            guard adaptor?.append(buffer, withPresentationTime: time) == true else { throw writer.error ?? ConvertError.writing("the test clip") }
        }
        input.markAsFinished()
        heard?.finish()
        let soundEnd = sound.map { CMTime(seconds: $0.start + $0.seconds, preferredTimescale: 48_000) } ?? .zero
        // The last frame lasts to the end of the picture, unless the sound runs past it.
        writer.endSession(atSourceTime: CMTimeMaximum(end, soundEnd))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? ConvertError.writing("the test clip") }
    }

    private func tag(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, tags.primaries as CFString, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, tags.transfer as CFString, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, tags.matrix as CFString, .shouldPropagate)
    }

    /// ProRes 422 with two fields a frame, which only the encoder's own session can be asked for.
    private func encodeFields() throws -> [CMSampleBuffer] {
        var made: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_AppleProRes422,
                                   // This Mac's hardware encoder takes no fields.
                                   encoderSpecification: [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false] as CFDictionary,
                                   imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard let session = made else { throw ConvertError.writing("no encoder for fields") }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_FieldCount, value: 2 as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_FieldDetail, value: kCMFormatDescriptionFieldDetail_SpatialFirstLineEarly)
        for (key, value) in [(kVTCompressionPropertyKey_ColorPrimaries, tags.primaries), (kVTCompressionPropertyKey_TransferFunction, tags.transfer),
                             (kVTCompressionPropertyKey_YCbCrMatrix, tags.matrix)] {
            VTSessionSetProperty(session, key: key, value: value as CFString)
        }
        final class Box: @unchecked Sendable { var samples: [CMSampleBuffer] = [] }
        let box = Box()
        for (n, time) in times.enumerated() {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, pixelFormat, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &buffer)
            guard let buffer else { throw ConvertError.writing("no buffer for fields") }
            tag(buffer)
            paint(n, into: buffer)
            let next = n + 1 < times.count ? times[n + 1] : end
            VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time, duration: CMTimeSubtract(next, time), frameProperties: nil, infoFlagsOut: nil) { _, _, sample in
                if let sample { box.samples.append(sample) }
            }
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        }
        VTCompressionSessionInvalidate(session)
        guard box.samples.count == times.count else { throw ConvertError.writing("\(box.samples.count) of \(times.count) frames with fields") }
        return box.samples
    }

    /// A click every half second over a quiet tone, so the sound's place can be read back to the sample.
    static func sample(_ k: Int, rate: Double) -> Float {
        k % Int(rate / 2) < Int(rate / 2000) ? 0.8 : 0.1 * Float(sin(2 * .pi * 440 * Double(k) / rate))
    }

    private final class SoundWriter: @unchecked Sendable {
        let sound: Sound
        let input: AVAssetWriterInput
        let done = DispatchSemaphore(value: 0)

        init(_ sound: Sound, writer: AVAssetWriter) throws {
            self.sound = sound
            var settings: [String: Any] = [AVFormatIDKey: sound.format, AVSampleRateKey: sound.rate, AVNumberOfChannelsKey: sound.channels,
                                           AVChannelLayoutKey: Self.layout(sound.channels)]
            if sound.format == kAudioFormatLinearPCM {
                settings.merge([AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]) { $1 }
            } else {
                settings[AVEncoderBitRateKey] = sound.channels > 2 ? 384_000 : 128_000
            }
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            writer.add(input)
        }

        static func layout(_ channels: Int) -> Data {
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : channels == 6 ? kAudioChannelLayoutTag_AAC_5_1 : kAudioChannelLayoutTag_Stereo
            return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        }

        func start() {
            let thread = Thread { [self] in
                write()
                input.markAsFinished()
                done.signal()
            }
            thread.start()
        }

        func finish() { done.wait() }

        private func write() {
            let channels = sound.channels, total = Int((sound.seconds * sound.rate).rounded())
            var description = AudioStreamBasicDescription(mSampleRate: sound.rate, mFormatID: kAudioFormatLinearPCM,
                                                          mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(2 * channels),
                                                          mFramesPerPacket: 1, mBytesPerFrame: UInt32(2 * channels), mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0)
            var format: CMAudioFormatDescription?
            let layout = Self.layout(channels)
            layout.withUnsafeBytes { bytes in
                _ = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: layout.count, layout: bytes.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self),
                                                   magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
            }
            guard let format else { return }
            var at = 0
            while at < total {
                let n = min(4096, total - at)
                var pcm = [Int16](repeating: 0, count: n * channels)
                for i in 0..<n {
                    let v = Int16(ConvertClip.sample(at + i, rate: sound.rate) * 32_767)
                    // The two front channels, the second quieter; center, low and surround silent.
                    pcm[i * channels + (channels == 6 ? 1 : 0)] = v
                    if channels > 1 { pcm[i * channels + (channels == 6 ? 2 : 1)] = v / 2 }
                }
                var block: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: pcm.count * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                   dataLength: pcm.count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
                guard let block else { return }
                CMBlockBufferReplaceDataBytes(with: pcm, blockBuffer: block, offsetIntoDestination: 0, dataLength: pcm.count * 2)
                var sample: CMSampleBuffer?
                let time = CMTimeAdd(CMTime(seconds: sound.start, preferredTimescale: 48_000), CMTime(value: CMTimeValue(at), timescale: CMTimeScale(sound.rate)))
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n, presentationTimeStamp: time,
                                                                     packetDescriptions: nil, sampleBufferOut: &sample)
                while !input.isReadyForMoreMediaData { usleep(500) }
                guard let sample, input.append(sample) else { return }
                at += n
            }
        }
    }
}

// MARK: - Reading a clip back

/// What one frame of a file holds, read as the engine reads it: its number, whether it is upright, each patch's code out
/// of 255 by the matrix its tags name, and the alpha of the last patch.
struct ReadFrame {
    var time: CMTime
    var number: Int
    var upright: Bool
    var patches: [SIMD3<Float>]
    var alpha: Float
}

struct ReadClip {
    var frames: [ReadFrame] = []
    var width = 0
    var height = 0
    var primaries: String?
    var transfer: String?
    var matrix: String?
    var codec = ""
    var bits: Int?
    var transform = CGAffineTransform.identity
    var end = CMTime.zero
    /// The longest a keyframe is shown before the next, in seconds, and whether any frame is stored out of order.
    var keyframeGap = 0.0
    var reordered = false

    init(_ url: URL, frame look: ((CVPixelBuffer) -> Void)? = nil) throws {
        let asset = try AssetLoading.loaded(url, precise: true)
        let track = asset.tracks(withMediaType: .video)[0]
        // Every description of a video track is a format description.
        let format = track.formatDescriptions[0] as! CMFormatDescription
        let extensions = CMFormatDescriptionGetExtensions(format) as? [CFString: Any] ?? [:]
        primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries] as? String
        transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String
        matrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix] as? String
        bits = extensions["BitsPerComponent" as CFString] as? Int
        codec = AVMediaProbe.fourCC(CMFormatDescriptionGetMediaSubType(format))
        transform = track.preferredTransform
        end = track.timeRange.end
        let k: (Float, Float) = matrix == AVVideoYCbCrMatrix_ITU_R_601_4 ? (0.299, 0.114) : (0.2126, 0.0722)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_4444AYpCbCr16])
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            look?(buffer)
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            width = CVPixelBufferGetWidth(buffer)
            height = CVPixelBufferGetHeight(buffer)
            let stride = CVPixelBufferGetBytesPerRow(buffer) / 2
            guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt16.self) else { continue }
            /// The middle of a place, averaged over a few pixels: R'G'B' 0 to 255 and alpha.
            func at(_ u: Float, _ v: Float) -> (SIMD3<Float>, Float) {
                var sum = SIMD4<Float>.zero, n: Float = 0
                let x = Int(u * Float(width)), y = Int(v * Float(height))
                for dy in -2...2 {
                    for dx in -2...2 {
                        let p = base + min(height - 1, max(0, y + dy)) * stride + min(width - 1, max(0, x + dx)) * 4
                        sum += SIMD4(Float(p[0]), Float(p[1]), Float(p[2]), Float(p[3]))
                        n += 1
                    }
                }
                sum /= n
                let luma = (sum.y / 256 - 16) / 219, cb = (sum.z / 256 - 128) / 224, cr = (sum.w / 256 - 128) / 224
                let r = luma + 2 * (1 - k.0) * cr, b = luma + 2 * (1 - k.1) * cb
                return (SIMD3(r, (luma - k.0 * r - k.1 * b) / (1 - k.0 - k.1), b) * 255, sum.x / 65535)
            }
            var number = 0
            for bit in 0..<12 where at((Float(bit) + 0.5) / 12, 0.06).0.y > 100 { number |= 1 << bit }
            let red = at(0.125, 0.18).0, green = at(0.375, 0.18).0, black = at(0.75, 0.18).0
            let patches = (0..<8).map { at((Float($0 % 4) + 0.5) / 4, 0.24 + 0.38 * (Float($0 / 4) + 0.5)).0 }
            frames.append(ReadFrame(time: CMSampleBufferGetOutputPresentationTimeStamp(sample), number: number,
                                    upright: red.x > red.y + 40 && green.y > green.x + 40 && black.y < 40, patches: patches, alpha: at(0.875, 0.81).1))
        }
        if let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() {
            var keys: [Double] = []
            repeat {
                if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue { keys.append(cursor.presentationTimeStamp.seconds) }
                if CMTimeCompare(cursor.presentationTimeStamp, cursor.decodeTimeStamp) != 0 { reordered = true }
            } while cursor.stepInDecodeOrder(byCount: 1) == 1
            keyframeGap = zip(keys, keys.dropFirst() + [end.seconds]).map { $1 - $0 }.max() ?? .infinity
        }
    }

    /// The left channel of a file's sound at 48 kHz, as the engine decodes it, and where its first sample is.
    static func sound(_ url: URL) throws -> (samples: [Float], start: Int)? {
        let asset = try AssetLoading.loaded(url, precise: true)
        guard let track = asset.tracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVChannelLayoutKey: AudioFileDecoder.layout(channels: 2),
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        reader.startReading()
        var samples: [Float] = [], start: Int?
        while let sample = output.copyNextSampleBuffer() {
            let n = CMSampleBufferGetNumSamples(sample)
            guard n > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            if start == nil { start = Int((CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds * 48_000).rounded()) }
            var both = [Float](repeating: 0, count: n * 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n * 8, destination: &both)
            samples.append(contentsOf: stride(from: 0, to: n * 2, by: 2).map { both[$0] })
        }
        return (samples, start ?? 0)
    }
}
