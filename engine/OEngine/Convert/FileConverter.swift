// OEngine — Spec 13 §4, a whole file converted: every frame at its own time, and its sound beside it.

import AVFoundation
import CoreMedia
import Foundation
import OCore
import VideoToolbox

/// Spec 13 §6 — what lets the converter give way: "The helper stops before its
/// next frame; it isn't stopped from outside, so it can always see the engine
/// go". Each thread of the conversion passes it before each piece of work.
public final class ConversionGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var ended = false

    public init() {}

    public func pause() { set { $0.paused = true } }
    public func resume() { set { $0.paused = false } }
    /// Lets every thread go, to stop: the engine has gone, or one of the others failed.
    public func end() { set { $0.ended = true } }

    private func set(_ change: (ConversionGate) -> Void) {
        condition.lock()
        change(self)
        condition.broadcast()
        condition.unlock()
    }

    public var isPaused: Bool {
        condition.lock()
        defer { condition.unlock() }
        return paused
    }

    /// Waits while the conversion is paused; throws once it is to end.
    func pass() throws {
        condition.lock()
        defer { condition.unlock() }
        while paused, !ended { condition.wait() }
        if ended { throw CancellationError() }
    }
}

/// Spec 13 §5 — what a conversion made, for the entry and the check.
public struct ConversionResult: Codable, Equatable, Sendable {
    public var frames: Int
    /// Spec 13 §5, `silenceMs` — "how much silence was added after the sound".
    public var silenceMs: Int

    public init(frames: Int, silenceMs: Int) {
        self.frames = frames
        self.silenceMs = silenceMs
    }
}

/// Spec 13 §4 — "The new file": a `.mov` with the video as 10-bit HEVC at
/// quality 0.8, a keyframe every half second and no reordered frames, or
/// ProRes 4444 where there is alpha; "every frame the original shows, at its
/// own time in the original's own time scale"; and the sound the engine would
/// play, as 48 kHz 24-bit stereo, silence before it and up to the picture's
/// end where it has none, and kept whole where it is longer.
public final class FileConverter: @unchecked Sendable {
    let source: URL
    let destination: URL
    let gate: ConversionGate
    let progress: @Sendable (Double) -> Void

    /// `progress` is told how much of the picture is done, 0 to 1, as each frame is written.
    public init(source: URL, destination: URL, gate: ConversionGate = ConversionGate(), progress: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.source = source
        self.destination = destination
        self.gate = gate
        let reached = Reached()
        self.progress = { progress(reached.furthest($0)) }
    }

    /// How far it has come: loading, a sound that runs on after the picture, and the check say it again, never less.
    private final class Reached: @unchecked Sendable {
        private let lock = NSLock()
        private var share = 0.0

        func furthest(_ next: Double) -> Double {
            lock.lock()
            defer { lock.unlock() }
            share = max(share, next)
            return share
        }
    }

    /// Converts the file and checks what was made (Spec 13 §5, steps 3 and 4).
    /// Throws, with whatever was written removed, when it can't or it isn't right.
    public func run() throws -> ConversionResult {
        do {
            let made = try convert()
            try gate.pass()
            try ConvertCheck.check(made, original: source, converted: destination) {
                try gate.pass()
                progress(1)
            }
            return ConversionResult(frames: made.times.count, silenceMs: made.silenceMs)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// How long a file may take to be read through for its times: a tape's length of MPEG-2 has no table of them.
    static let loading = 600.0

    /// What was written, for the check to find in the file.
    struct Made {
        /// Each frame's time, as the original shows it.
        var times: [CMTime]
        /// Where the picture ends.
        var end: CMTime
        /// The copy's sound, in samples from the start; nil without one.
        var soundSamples: Int?
        var silenceMs: Int
        var size: PixelSize
    }

    private func convert() throws -> Made {
        let asset = try AssetLoading.loaded(source, timeout: Self.loading, precise: true) {
            try gate.pass()
            progress(0)
        }
        guard let track = asset.tracks(withMediaType: .video).first(where: \.isDecodable) ?? asset.tracks(withMediaType: .video).first,
              let first = track.formatDescriptions.first else { throw ConvertError.noPicture }
        // Every description of a video track is a format description; the array only isn't typed as one.
        let format = first as! CMFormatDescription
        let video = VideoDescription(format: format, transform: track.preferredTransform, bitRate: Double(track.estimatedDataRate))
        let frames = try FrameConverter(video: video)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: Self.readSettings(format: frames.readFormat, interlaced: video.interlaced))
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ConvertError.reading("this Mac can't decode \(video.codec)") }
        reader.add(output)

        try? FileManager.default.removeItem(at: destination)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = false
        // "at its own time in the original's own time scale".
        let scale = track.naturalTimeScale > 0 ? track.naturalTimeScale : 600
        writer.movieTimeScale = Self.movieScale(for: scale)
        let settings = Self.writeSettings(size: video.target, alpha: video.hasAlpha, matrix: frames.matrix)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw ConvertError.writing("this Mac can't encode a picture of \(video.target.width) by \(video.target.height)") }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = scale
        writer.add(input)

        let sound = try asset.tracks(withMediaType: .audio).first.flatMap { track in
            // Spec 13 §5, step 4 — a copy without its sound isn't right, so a sound macOS can't decode is a failure.
            guard track.isDecodable else { throw ConvertError.reading("this Mac can't decode its sound") }
            return try SoundCopy(asset: asset, track: track, writer: writer, gate: gate) { [progress] in progress(0) }
        }
        guard writer.startWriting() else { throw ConvertError.writing("\(writer.error.map(String.init(describing:)) ?? "it didn't start")") }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else { throw ConvertError.reading("\(reader.error.map(String.init(describing:)) ?? "it didn't start")") }

        // The sound goes on a thread of its own: the writer takes the two side by side.
        let pictureEnd = track.timeRange.end
        sound?.start(until: pictureEnd)
        var times: [CMTime] = []
        do {
            times = try copyPicture(output, reader: reader, writer: writer, input: input, frames: frames, end: pictureEnd,
                                    gaps: track.segments.filter(\.isEmpty).map(\.timeMapping.target))
        } catch {
            gate.end()
            _ = try? sound?.finish()
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        let heard = try sound?.finish()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        while done.wait(timeout: .now() + 0.25) != .success { progress(0) }
        guard writer.status == .completed else { throw ConvertError.writing("\(writer.error.map(String.init(describing:)) ?? "it didn't finish")") }
        return Made(times: times, end: pictureEnd, soundSamples: heard?.samples, silenceMs: heard?.silenceMs ?? 0, size: video.target)
    }

    /// Every frame, one at a time: the next one's time says how long each is
    /// shown. `gaps` are the file's edits with no picture in them, which the
    /// reader fills with black of its own; the engine reads the file's own
    /// frames, and so does this.
    private func copyPicture(_ output: AVAssetReaderTrackOutput, reader: AVAssetReader, writer: AVAssetWriter, input: AVAssetWriterInput,
                             frames: FrameConverter, end: CMTime, gaps: [CMTimeRange]) throws -> [CMTime] {
        var times: [CMTime] = []
        var held: (picture: CVPixelBuffer, time: CMTime)?
        let length = max(end.seconds, 0.001)
        func write(until next: CMTime) throws {
            guard let frame = held else { return }
            // Two at one time: the later is the one that is shown.
            guard CMTimeCompare(next, frame.time) > 0 else { return }
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw ConvertError.writing("\(writer.error.map(String.init(describing:)) ?? "it stopped")") }
                Thread.sleep(forTimeInterval: 0.0005)
            }
            var timing = CMSampleTimingInfo(duration: CMTimeSubtract(next, frame.time), presentationTimeStamp: frame.time, decodeTimeStamp: .invalid)
            var format: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame.picture, formatDescriptionOut: &format)
            var sample: CMSampleBuffer?
            if let format {
                CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame.picture, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
            }
            guard let sample, input.append(sample) else { throw ConvertError.writing("\(writer.error.map(String.init(describing:)) ?? "a frame was refused")") }
            times.append(frame.time)
            held = nil
            progress(min(1, max(0, frame.time.seconds / length)))
        }
        while true {
            try gate.pass()
            let more = try autoreleasepool { () throws -> Bool in
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let image = CMSampleBufferGetImageBuffer(sample) else { return true }
                let time = CMSampleBufferGetOutputPresentationTimeStamp(sample)
                if gaps.contains(where: { $0.containsTime(time) }) { return true }
                guard !FrameConverter.isEmpty(image) else { throw ConvertError.reading("this Mac's decoder makes nothing of a frame") }
                try write(until: time)
                held = (try frames.convert(image), time)
                return true
            }
            if !more { break }
        }
        guard reader.status == .completed else { throw ConvertError.reading("\(reader.error.map(String.init(describing:)) ?? "it stopped partway")") }
        if let last = held { try write(until: CMTimeCompare(end, last.time) > 0 ? end : CMTimeAdd(last.time, CMTime(value: 1, timescale: 30))) }
        input.markAsFinished()
        guard !times.isEmpty else { throw ConvertError.noPicture }
        return times
    }

    // MARK: - What the reader and the encoder are asked for

    /// The edits that place each track are timed in the movie's own ticks: as
    /// many of the picture's as it takes to say one sample of the sound too.
    static func movieScale(for scale: CMTimeScale) -> CMTimeScale {
        guard scale > 0, scale < 48_000 else { return max(scale, 1) }
        return scale * ((48_000 + scale - 1) / scale)
    }

    static func readSettings(format: OSType, interlaced: Bool) -> [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
    }

    /// Spec 13 §4, Video — "HEVC, 10-bit 4:2:0, quality 0.8, a keyframe every
    /// half second, no reordered frames. With alpha, ProRes 4444 instead".
    static func writeSettings(size: PixelSize, alpha: Bool, matrix: ColorMatrix) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: alpha ? AVVideoCodecType.proRes4444 : .hevc, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: matrix == .bt601 ? AVVideoYCbCrMatrix_ITU_R_601_4 : AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if !alpha {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String, AVVideoQualityKey: 0.8,
                AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalDurationKey: 0.5,
            ] as [String: Any]
        }
        return settings
    }
}

/// Spec 13 §4, Sound — "The track the engine would play, as 48 kHz 24-bit PCM
/// in stereo, which is what the engine decodes any sound to (Spec 4 §11).
/// Silence fills any gap before it, and from its end to the picture's. A sound
/// longer than the picture is kept whole."
final class SoundCopy: @unchecked Sendable {
    static let rate = 48_000
    private static let bytesPerFrame = 6
    /// Samples of one piece written at a time.
    private static let piece = 24_000
    /// A buffer's own time says where it belongs only this closely, a file's rate and 48 kHz not dividing: less is no gap.
    private static let slack = 48

    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let format: CMAudioFormatDescription
    private let gate: ConversionGate
    /// Told with every piece written.
    private let going: () -> Void
    private let done = DispatchSemaphore(value: 0)
    private var started = false
    private var outcome: Result<(samples: Int, silenceMs: Int), Error> = .success((0, 0))
    private var written = 0

    init(asset: AVAsset, track: AVAssetTrack, writer: AVAssetWriter, gate: ConversionGate, going: @escaping () -> Void = {}) throws {
        self.going = going
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: AudioFileDecoder.layout(channels: 2), AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ConvertError.reading("its sound can't be decoded") }
        reader.add(output)
        var description = AudioStreamBasicDescription(mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM,
                                                      mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 6,
                                                      mFramesPerPacket: 1, mBytesPerFrame: 6, mChannelsPerFrame: 2, mBitsPerChannel: 24, mReserved: 0)
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        var made: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &made)
        guard let made else { throw ConvertError.writing("no format for its sound") }
        format = made
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: made)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw ConvertError.writing("the new file takes no sound") }
        writer.add(input)
        self.writer = writer
        self.gate = gate
    }

    /// Copies the sound on a thread of its own, up to `end` with silence where it falls short.
    func start(until end: CMTime) {
        started = true
        let thread = Thread { [self] in
            outcome = Result { try copy(until: Int((end.seconds * Double(Self.rate)).rounded())) }
            if case .failure = outcome { gate.end() }
            input.markAsFinished()
            done.signal()
        }
        thread.name = "o.convert.sound"
        thread.start()
    }

    /// Waits for it: how many samples the copy has, and how much silence was added after the sound.
    func finish() throws -> (samples: Int, silenceMs: Int) {
        if started { done.wait() }
        return try outcome.get()
    }

    private func copy(until pictureEnd: Int) throws -> (samples: Int, silenceMs: Int) {
        guard reader.startReading() else { throw ConvertError.reading("its sound: \(reader.error.map(String.init(describing:)) ?? "it didn't start")") }
        while let sample = output.copyNextSampleBuffer() {
            try gate.pass()
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let at = Int((CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds * Double(Self.rate)).rounded())
            if at > written + Self.slack { try write(nil, count: at - written) }
            // One that starts before what is written is cut to where it goes on.
            let skipped = written > at + Self.slack ? min(count, written - at) : 0
            var bytes = [UInt8](repeating: 0, count: count * Self.bytesPerFrame)
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: min(bytes.count, CMBlockBufferGetDataLength(block)), destination: &bytes) == noErr else {
                throw ConvertError.reading("its sound came apart")
            }
            try bytes.withUnsafeBytes { try write($0.baseAddress.map { $0 + skipped * Self.bytesPerFrame }, count: count - skipped) }
        }
        guard reader.status == .completed else { throw ConvertError.reading("its sound: \(reader.error.map(String.init(describing:)) ?? "it stopped partway")") }
        let short = max(0, pictureEnd - written)
        if short > 0 { try write(nil, count: short) }
        return (written, Int((Double(short) / Double(Self.rate) * 1000).rounded()))
    }

    /// `count` samples, or that much silence.
    private func write(_ data: UnsafeRawPointer?, count: Int) throws {
        var left = count, offset = 0
        while left > 0 {
            try gate.pass()
            let n = min(left, Self.piece), length = n * Self.bytesPerFrame
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                               dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
            guard let block else { throw ConvertError.writing("no memory for its sound") }
            if let data {
                CMBlockBufferReplaceDataBytes(with: data + offset, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
            } else {
                CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
            }
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(Self.rate)),
                                                                 packetDescriptions: nil, sampleBufferOut: &sample)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw ConvertError.writing("\(writer.error.map(String.init(describing:)) ?? "it stopped")") }
                try gate.pass()
                Thread.sleep(forTimeInterval: 0.0005)
            }
            guard let sample, input.append(sample) else { throw ConvertError.writing("\(writer.error.map(String.init(describing:)) ?? "its sound was refused")") }
            going()
            written += n
            offset += length
            left -= n
        }
    }
}
