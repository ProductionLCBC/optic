// OEngine — Spec 13 §9, one song of an audio set, read from its file.

import AVFoundation
import CoreMedia
import Foundation
import OCore

/// Spec 13 §9 — where a song's reader stands.
enum SongStanding: Equatable {
    case opening
    case ready
    /// Spec 13 §9 — "A song that can't be read".
    case failed
}

/// Spec 13 §9 — one song's sound, from a place in it to its Out: "cut or
/// filled to the length the index gives it, to the sample". A seam, so the
/// mixing is tested with tones for songs (Spec 13 §12). Opened on a queue of
/// its own; once `ready` it is the mixing thread's.
protocol SongReading: AnyObject {
    var standing: SongStanding { get }
    /// The next frames, interleaved, at least one and at most `most`; nil once it can't be read any further.
    func next(_ most: Int) -> [Float]?
    /// Lets it go, open or not.
    func close()
}

/// The real one: an `AVAssetReader` over the song's file, as Spec 4 §11
/// decodes any sound.
final class SongFileReader: SongReading, @unchecked Sendable {
    /// What is decoded as it opens, so its first second waits for no disk.
    private static let primed = 24_000
    /// How long after one that failed a file is tried again.
    private static let retry: TimeInterval = 0.5
    private static let queue = DispatchQueue(label: "o.engine.songs", qos: .userInitiated, attributes: .concurrent)

    private let song: AudioSet.Song
    private let offset: Int
    private let length: Int
    private let channels: Int
    private let find: @Sendable (String) -> [URL]
    private let lock = NSLock()
    private var stands = SongStanding.opening
    private var closed = false
    /// When one that hasn't opened by itself is given up: a volume that answers nothing holds an open for as long as it likes.
    private let givenUp: TimeInterval

    // The opening queue's until it is ready, then the mixing thread's.
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var held: [Float] = []
    /// A gap in the file still to be given as silence, and what stands after it.
    private var gap = 0
    private var after: [Float] = []
    /// Frames given so far, and frames read of the file so far, both from `offset`.
    private var given = 0
    private var read = 0

    /// `find` gives where the song's file may be, best first, each time it is
    /// asked: "Each file is found by its id when its turn comes, so a song moved
    /// in the Finder meanwhile still plays". It is tried again for `patience`
    /// seconds before it counts as one that can't be read, and an open that
    /// doesn't come back in `limit`, or a second past that, does too.
    init(song: AudioSet.Song, from offset: Int, length: Int, channels: Int, patience: TimeInterval, limit: TimeInterval = 4, find: @escaping @Sendable (String) -> [URL]) {
        self.song = song
        self.offset = max(0, offset)
        self.length = length
        self.channels = channels
        self.find = find
        let now = ProcessInfo.processInfo.systemUptime
        givenUp = now + max(patience + 1, limit)
        Self.queue.async { [weak self] in self?.open(until: now + patience) }
    }

    var standing: SongStanding {
        lock.lock()
        defer { lock.unlock() }
        if stands == .opening, ProcessInfo.processInfo.systemUptime > givenUp {
            stands = .failed
            closed = true
        }
        return stands
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    deinit { reader?.cancelReading() }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    // MARK: - Opening

    private func open(until end: TimeInterval) {
        guard !isClosed else { return }
        for url in find(song.ref) {
            guard (try? start(url)) != nil, prime() else { continue }
            settle(.ready)
            return
        }
        reader = nil
        output = nil
        guard ProcessInfo.processInfo.systemUptime < end else { return settle(.failed) }
        Self.queue.asyncAfter(deadline: .now() + Self.retry) { [weak self] in self?.open(until: end) }
    }

    private func settle(_ standing: SongStanding) {
        lock.lock()
        if stands == .opening { stands = standing }
        lock.unlock()
    }

    private func start(_ url: URL) throws {
        // Exact times: a place in an MP3 is known only by reading up to it.
        let asset = try AssetLoading.loaded(url, precise: true)
        guard let track = asset.tracks(withMediaType: .audio).first else { throw DemuxError.cannotStart("\(url.lastPathComponent) has no sound") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
            AVChannelLayoutKey: AudioFileDecoder.layout(channels: channels), AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw DemuxError.cannotStart("\(url.lastPathComponent) can't be decoded") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(value: CMTimeValue(first), timescale: 48_000), duration: CMTime(value: CMTimeValue(max(1, length - offset)), timescale: 48_000))
        guard reader.startReading() else { throw DemuxError.cannotStart(reader.error.map { "\($0)" } ?? "unknown") }
        self.reader = reader
        self.output = output
        held = []
        read = 0
        gap = 0
        after = []
    }

    /// The frame of the file its first frame is. An in-point is held to eleven days, past any sound there is, whatever a
    /// damaged entry says.
    private var first: Int { min(max(0, song.inMs), 1_000_000_000) * AudioSetTimeline.samplesPerMs + offset }

    private func prime() -> Bool {
        while held.count < min(Self.primed, length - offset) * channels { if !more() { return false } }
        return true
    }

    // MARK: - Reading

    /// One more buffer of the file, in its place: silence where it has a gap,
    /// and after its end; false when it broke off.
    private func more() -> Bool {
        let left = length - offset - read
        guard left > 0 else { return true }
        func add(_ frames: [Float]) {
            let count = min((length - offset - read) * channels, frames.count)
            held.append(contentsOf: frames[..<count])
            read += count / channels
        }
        // However long a gap is, it is given a piece at a time.
        if gap > 0 {
            let piece = min(gap, Self.primed)
            gap -= piece
            add([Float](repeating: 0, count: piece * channels))
            if gap == 0 {
                add(after)
                after = []
            }
            return true
        }
        guard let sample = autoreleasepool(invoking: { output?.copyNextSampleBuffer() }) else {
            guard reader?.status == .completed else { return false }
            add([Float](repeating: 0, count: min(left, Self.primed) * channels))
            return true
        }
        let samples = autoreleasepool { AudioFileDecoder.samples(of: sample) }
        guard !samples.isEmpty else { return true }
        // A buffer's own time says where it belongs; a file whose rate isn't 48 kHz says so only this closely.
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard time.isNumeric, abs(time.seconds) < 1e9 else {
            add(samples)
            return true
        }
        let at = Int((time.seconds * 48_000).rounded()) - first
        if at > read + 48 {
            gap = min(left, at - read)
            after = samples
        } else if at < read - 48 {
            add(Array(samples.dropFirst((read - at) * channels)))
        } else {
            add(samples)
        }
        return true
    }

    func next(_ most: Int) -> [Float]? {
        while held.isEmpty {
            guard given < length - offset else { return [Float](repeating: 0, count: most * channels) }
            if !more() { return nil }
        }
        let count = min(held.count, most * channels)
        let out = Array(held[..<count])
        held.removeFirst(count)
        given += count / channels
        return out
    }
}
