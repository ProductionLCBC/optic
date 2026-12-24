// OEngine — Spec 4 §14, the `Demuxer` seam's v1 implementation: AVAssetReader
// in passthrough mode.

import Foundation
import AVFoundation
import CoreMedia

public enum DemuxError: Error {
    case noVideoTrack
    case cannotStart(String)
}

/// Spec 4 §12 — a media open that never answers is a failure, not a wait:
/// AVFoundation's synchronous property loads (`tracks`, `duration`) block
/// until the media server answers, and on a machine whose media services are
/// stalled that is forever. The asset is loaded asynchronously and waited on
/// with a bound before any property is read.
public enum AssetLoading {
    /// `precise` asks for times worked out from every sample, which a stream with no table of them needs (Spec 13 §5): the
    /// whole of it is read, so `each` is called four times a second meanwhile, and may throw to give up.
    public static func loaded(_ url: URL, timeout seconds: Double = 20, precise: Bool = false, each: () throws -> Void = {}) throws -> AVURLAsset {
        let asset = AVURLAsset(url: url, options: precise ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil)
        let keys = ["tracks", "duration"]
        let done = DispatchSemaphore(value: 0)
        asset.loadValuesAsynchronously(forKeys: keys) { done.signal() }
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while done.wait(timeout: .now() + min(0.25, max(0, end - ProcessInfo.processInfo.systemUptime))) != .success {
            guard ProcessInfo.processInfo.systemUptime < end else { throw DemuxError.cannotStart("\(url.lastPathComponent) did not load within \(Int(seconds)) s") }
            try each()
        }
        for key in keys {
            var error: NSError?
            if asset.statusOfValue(forKey: key, error: &error) != .loaded {
                throw DemuxError.cannotStart("\(url.lastPathComponent): \(key) \(error?.localizedDescription ?? "not loaded")")
            }
        }
        return asset
    }
}

/// Spec 4 §6 — "Demux with AVFoundation's AVAssetReader in passthrough mode
/// (compressed samples out) ... Using Apple's demuxer with a direct decoder
/// session keeps the frame queue, the output pixel format and the seek
/// behavior under the engine's control".
public final class AVAssetReaderDemuxer: Demuxer, @unchecked Sendable {
    public let name = "avassetreader"

    public init() {}

    /// Spec 4 §12 — opening runs on a worker the caller waits on with a
    /// bound: the reader's own calls are synchronous and a stalled media
    /// service must fail the open, never hang the decode thread or a test.
    public func open(_ url: URL, startMs: Double) throws -> any DemuxSession {
        let outcome = OpenOutcome()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                outcome.session = try AVAssetReaderSession(url: url, startMs: startMs)
            } catch {
                outcome.error = error
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + 30) == .success else {
            throw DemuxError.cannotStart("\(url.lastPathComponent) did not open within 30 s")
        }
        if let error = outcome.error { throw error }
        guard let session = outcome.session else { throw DemuxError.cannotStart("no session") }
        return session
    }

    private final class OpenOutcome: @unchecked Sendable {
        var session: AVAssetReaderSession?
        var error: Error?
    }
}

final class AVAssetReaderSession: DemuxSession, @unchecked Sendable {
    let description: DemuxedStream
    let formatDescription: CMFormatDescription?
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var finished = false

    init(url: URL, startMs: Double) throws {
        let asset = try AssetLoading.loaded(url)
        let tracks = asset.tracks(withMediaType: .video)
        guard let track = tracks.first else { throw DemuxError.noVideoTrack }
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        // Spec 4 §6 — "A write with an in-point seeks the reader to the preceding keyframe": in passthrough the reader
        // backs up by itself, to the keyframe the frame showing at `startMs` decodes from, and hands every sample on
        // under its own time. It had been started three seconds earlier, every frame of which was decoded and dropped.
        reader.timeRange = CMTimeRange(start: CMTime(value: Int64(max(0, startMs)), timescale: 1000), duration: .positiveInfinity)
        let size = track.naturalSize
        let codec = (track.formatDescriptions.first.map { $0 as! CMFormatDescription }).map { CMFormatDescriptionGetMediaSubType($0) }
        formatDescription = track.formatDescriptions.first.map { $0 as! CMFormatDescription }
        description = DemuxedStream(size: PixelSize(width: Int(size.width.rounded()), height: Int(size.height.rounded())),
                                    durationMs: asset.duration.seconds * 1000, rate: Double(track.nominalFrameRate),
                                    hasAudio: !asset.tracks(withMediaType: .audio).isEmpty,
                                    codec: codec.map(AVAssetReaderSession.fourCC) ?? "", leadMs: AVAssetReaderSession.leadMs(of: track))
        guard reader.startReading() else { throw DemuxError.cannotStart(reader.error.map { "\($0)" } ?? "unknown") }
    }

    /// Spec 4 §6, the frame queue — the most a sample of `track` is shown
    /// before its decode time, read from the file's sample table without
    /// reading the media (about 10 ms for 125,000 samples, a 35-minute 59.94
    /// file); zero for a track that needs no reordering, nil when the file
    /// can't give a sample cursor. Runs where the reader opens, never on the
    /// render thread.
    static func leadMs(of track: AVAssetTrack) -> Double? {
        guard track.requiresFrameReordering else { return 0 }
        guard track.canProvideSampleCursors, let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return nil }
        var lead = 0.0
        repeat {
            let decode = cursor.decodeTimeStamp, presentation = cursor.presentationTimeStamp
            if decode.isNumeric, presentation.isNumeric { lead = max(lead, (decode - presentation).seconds * 1000) }
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        return lead
    }

    static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    /// Spec 4 §6 — the next sample, with its times on the file's timeline:
    /// where its edit list puts them, as the decoder stamps its frames and as
    /// the reader's time range and the asset's duration count, not the media's
    /// own times (a third of a second ahead in Adam's message video, the
    /// playback found 2026-11-30); and its decode time, which the frame order
    /// reads (`PresentationOrder`).
    func nextVideoSample() -> CompressedSample? {
        var next: CMSampleBuffer?
        while !finished, let candidate = output.copyNextSampleBuffer() {
            // The reader marks an edit's start with a buffer that holds no sample ("EditBoundary"); it is nothing to
            // decode, and the decoder counted it an error.
            if CMSampleBufferGetNumSamples(candidate) > 0 {
                next = candidate
                break
            }
        }
        guard let sample = next else {
            finished = true
            return nil
        }
        let pts = CMSampleBufferGetOutputPresentationTimeStamp(sample)
        let dts = CMSampleBufferGetOutputDecodeTimeStamp(sample)
        let duration = CMSampleBufferGetDuration(sample)
        var keyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first, let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            keyframe = !notSync
        }
        return CompressedSample(presentationMs: pts.seconds * 1000, decodeMs: dts.isNumeric ? dts.seconds * 1000 : nil,
                                durationMs: duration.isNumeric ? duration.seconds * 1000 : 0, isKeyframe: keyframe, payload: sample)
    }

    func close() {
        if reader.status == .reading { reader.cancelReading() }
        finished = true
    }
}
