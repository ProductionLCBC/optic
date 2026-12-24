// OEngine — Spec 4 §6, Trims and the first frame: the next cue's clips, opened before it fires.

import Foundation
import OCore

extension ControlLoop {
    /// Spec 4 §6 — "the control thread prefetches the media of the next cue (from the same lookahead run that feeds the
    /// confidence stack), opening its reader and pre-rolling to the in-point so the eventual write is instant". `next` is
    /// the state once the next cue has fired (Spec 3 §7), nil past the end. A clip waits for as long as the next cue
    /// writes it: one that changes lets it go, and so does a channel with no decoder to spare.
    ///
    /// Spec 4 §6, Decoder count — "The channel's decoder cap (2 or 3) bounds concurrent sessions per channel". The waiting
    /// clip is one of them and the first to give way: during a dissolve between two clips on a channel capped at two, none
    /// waits, and it opens when that ends. A seek's reader isn't counted, as it isn't when a clip is written (Adam,
    /// 2026-11-30: "it lives only until its first frame"), so the waiting clip stays through one.
    ///
    /// Spec 4 §12 — memory pressure "never touches decoder pools during playback", and a waiting clip's is one: it stays.
    /// The control thread, in each build that draws a stack.
    func openNextCueMedia(_ next: ShowState?) {
        var requests: [SourceRequest] = []
        for (channel, state) in next?.channels ?? [:] {
            guard decoders(onChannel: channel) < decoderCap(ofChannel: channel),
                  let request = request(forWriteOf: state.content.media, on: channel) else { continue }
            requests.append(request)
        }
        sourceFactory.dropPrefetched(except: Set(requests.map(\.prefetchKey)))
        for request in requests { sourceFactory.prefetch(request) }
    }

    /// What the next cue's write of `media` opens on `channel`, as `makeRuntime` will ask for it; nil when the cue
    /// leaves the channel's clip as it is, and for anything but a video whose file is there.
    private func request(forWriteOf media: MediaInstance?, on channel: Int) -> SourceRequest? {
        // A stop starts the instance's count again as a write does (Spec 3 §4), and shows the poster.
        guard let media, !media.missing, media.transport != .stopped else { return nil }
        // The same clip written again is a new instance, started on another frame; one that plays on is not.
        if let live = model.state.channels[channel]?.content.media, live.ref == media.ref, live.inMs == media.inMs, live.outMs == media.outMs,
           live.startedAtFrame == media.startedAtFrame { return nil }
        guard let resolved = MediaResolver.resolve(media.ref, library: library, machine: machine), resolved.entry.kind == .video,
              let url = resolved.location.flatMap({ self.media.url(for: $0) }),
              // Spec 8 §6 (plan) — a parked item's "file opens only when the park ends".
              mediaPark?.ids.contains(resolved.entry.id) != true else { return nil }
        let (inMs, outMs) = ControlLoop.span(of: media, entry: resolved.entry)
        // Spec 12 §5, G-310 — "The next cue's clip isn't opened ahead while timecode is already inside it: its In is the wrong place."
        if timecodeIsInside(media, inMs: inMs, at: model.frame) { return nil }
        return SourceRequest(url: url, entry: resolved.entry, inMs: inMs, outMs: outMs.isFinite ? outMs : nil, loop: media.endBehavior == .loop,
                             handle: InstanceHandle(rawValue: -1), channel: channel)
    }

    /// Where an instance's media starts and ends, in milliseconds: its in-point, and its out-point or the item's length,
    /// infinite when neither is known.
    static func span(of media: MediaInstance, entry: MediaEntry?) -> (inMs: Double, outMs: Double) {
        (Double(media.inMs ?? 0), media.outMs.map(Double.init) ?? entry?.durationMs.map(Double.init) ?? .infinity)
    }

    /// Spec 3 §4, Decoder budget — the channel's cap, else the machine's.
    private func decoderCap(ofChannel channel: Int) -> Int {
        max(1, library.channel(channel)?.decoderCap ?? machine.decoderCapDefault)
    }

    /// The video decoders a channel's clips hold now: its live clip's, and that of one it is dissolving from.
    private func decoders(onChannel channel: Int) -> Int {
        guard let rt = model.channels[channel] else { return 0 }
        // Spec 12 §5 — a write still on its way holds the decoder it will play with.
        var waiting = 0
        if let reader = rt.arriving?.media.onItsWay, reader.source.isVideo { waiting = 1 }
        var held = [rt.live.media]
        if case .content(let outgoing)? = rt.outgoing { held.append(outgoing.media) }
        return held.filter { $0?.source?.isVideo == true }.count + waiting
    }
}

extension Engine {
    /// Spec 4 §13 — "decoder sessions alive", for the minute record: the channels' sources and the clips waiting for the
    /// next cue. Any thread.
    public var decoderSessions: Int { sources.liveCount + control.sourceFactory.prefetchedSources.count }

    /// Spec 4 §13 — "the decoder pools' bytes", the waiting clips' among them. Any thread.
    public var decoderPoolBytes: Int { control.sourceFactory.prefetchedSources.reduce(sources.poolBytes) { $0 + $1.poolBytes } }
}
