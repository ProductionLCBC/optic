// OEngine — Spec 13 §5, where a file's sound ends.

import AVFoundation
import CoreMedia

/// Spec 13 §5 — "Where a sound ends is judged by the sound it decodes to, not
/// by the length its track lists: four of Adam's clips list their sound 44 ms
/// short of the picture and decode to 19 to 22 ms short".
///
/// Its last two seconds are decoded, as the engine decodes a sound (Spec 4
/// §11), and its last thirty where those hold none; one that lists still more
/// than it has is taken at its word, so that no file is decoded whole.
enum SoundEnd {
    static func ms(of track: AVAssetTrack, listed range: CMTimeRange, in asset: AVAsset) -> Int? {
        guard range.end.isNumeric, range.start.isNumeric else { return nil }
        for back in [2.0, 30.0] {
            let start = max(range.start.seconds, range.end.seconds - back)
            if let end = decodedEnd(of: track, from: start, in: asset) { return AVMediaProbe.milliseconds(end) }
            if start <= range.start.seconds { break }
        }
        return AVMediaProbe.milliseconds(range.end)
    }

    private static func decodedEnd(of track: AVAssetTrack, from start: Double, in asset: AVAsset) -> CMTime? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SoundCopy.rate, AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: AudioFileDecoder.layout(channels: 2), AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000), duration: .positiveInfinity)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }
        var end: CMTime?
        while let sample = output.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sample), time = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            guard count > 0, time.isNumeric else { continue }
            end = CMTimeAdd(time, CMTime(value: CMTimeValue(count), timescale: CMTimeScale(SoundCopy.rate)))
        }
        return end
    }
}
