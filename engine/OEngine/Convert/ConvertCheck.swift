// OEngine — Spec 13 §5, step 4: the new file opened again and held against the original.

import AVFoundation
import CoreMedia
import Foundation
import OCore

/// Spec 13 §5, step 4 — "Checked. The new file is opened again. It must have as
/// many frames as the original shows, each at the original's time; its first
/// and last frames must decode; and its sound must start where the original's
/// did and run to the end of the picture or of the original's sound,
/// whichever is later. Anything else is a failure".
///
/// The original's times are read from the file again, undecoded, so a frame
/// its decoder let go quietly is missed here too.
enum ConvertCheck {
    /// `each` is called for every sample looked at: a long file's check can be paused, and is seen to go on.
    static func check(_ made: FileConverter.Made, original: URL, converted: URL, each: () throws -> Void = {}) throws {
        let asset = try AssetLoading.loaded(converted, precise: true)
        guard let track = asset.tracks(withMediaType: .video).first else { throw ConvertError.check("it has no picture") }

        let wanted = try shownTimes(of: AssetLoading.loaded(original, timeout: FileConverter.loading, precise: true, each: each), each: each)
        guard wanted.count == made.times.count else {
            throw ConvertError.check("\(made.times.count) frames were read of the \(wanted.count) the original shows")
        }
        let times = try shownTimes(of: asset, each: each)
        guard times.count == wanted.count else { throw ConvertError.check("it has \(times.count) frames of \(wanted.count)") }
        let tick = CMTime(value: 1, timescale: max(1, track.naturalTimeScale))
        for (index, pair) in zip(times, wanted).enumerated() where CMTimeCompare(CMTimeAbsoluteValue(CMTimeSubtract(pair.0, pair.1)), tick) >= 0 {
            throw ConvertError.check(String(format: "frame %d is at %.4f s, not %.4f", index + 1, pair.0.seconds, pair.1.seconds))
        }
        // A frame each side of the two ends: the time of the last, to the end of the picture.
        for time in [times.first, times.last].compactMap({ $0 }) where !decodes(asset, track, at: time) {
            throw ConvertError.check(String(format: "its frame at %.4f s doesn't decode", time.seconds))
        }

        if let samples = made.soundSamples {
            guard let sound = asset.tracks(withMediaType: .audio).first else { throw ConvertError.check("it has no sound") }
            // A track's own range begins at 0 even where an empty edit holds its sound back: the first edit with sound says.
            let first = sound.segments.first { !$0.isEmpty }?.timeMapping.target.start ?? .zero
            let start = Int((first.seconds * Double(SoundCopy.rate)).rounded())
            let end = Int((sound.timeRange.end.seconds * Double(SoundCopy.rate)).rounded())
            guard start == 0 else { throw ConvertError.check("its sound starts \(start) samples late") }
            // The movie's own time scale rounds the end.
            guard abs(end - samples) <= SoundCopy.rate / 500 else { throw ConvertError.check("its sound ends at sample \(end), not \(samples)") }
        }
    }

    /// The time of every frame a file shows, in order, without decoding one:
    /// the samples its reader gives that are shown and not only decoded from.
    static func shownTimes(of asset: AVAsset, each: () throws -> Void = {}) throws -> [CMTime] {
        guard let track = asset.tracks(withMediaType: .video).first(where: \.isDecodable) ?? asset.tracks(withMediaType: .video).first else { throw ConvertError.noPicture }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ConvertError.reading("its samples can't be read") }
        reader.add(output)
        guard reader.startReading() else { throw ConvertError.reading("\(reader.error.map(String.init(describing:)) ?? "it didn't start")") }
        let range = track.timeRange
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            try each()
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            if attachments?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true { continue }
            let time = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            let length = CMSampleBufferGetOutputDuration(sample)
            // One before the start is there to decode from, unless it is still showing then.
            let end = length.isNumeric ? CMTimeAdd(time, length) : time
            guard time.isNumeric, CMTimeCompare(time, range.end) < 0, CMTimeCompare(time, range.start) >= 0 || CMTimeCompare(end, range.start) > 0 else { continue }
            times.append(CMTimeMaximum(time, range.start))
        }
        guard reader.status == .completed else { throw ConvertError.reading("\(reader.error.map(String.init(describing:)) ?? "it stopped partway")") }
        // Two at one time are one frame shown.
        return times.sorted { CMTimeCompare($0, $1) < 0 }.reduce(into: []) { if let last = $0.last, CMTimeCompare(last, $1) == 0 { return } else { $0.append($1) } }
    }

    /// Whether the frame at `time` comes out as a picture.
    private static func decodes(_ asset: AVAsset, _ track: AVAssetTrack, at time: CMTime) -> Bool {
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        guard reader.canAdd(output) else { return false }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: time, duration: CMTime(value: 1, timescale: 10))
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(sample) != nil { return true } }
        return false
    }
}
