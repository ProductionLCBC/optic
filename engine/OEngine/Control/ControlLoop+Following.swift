// OEngine — Spec 12 §5: files that follow timecode, as the control thread carries the rule out (`FollowRun`).

import Foundation
import OCore

/// Spec 12 §5 — a second reader and its sound, opened somewhere else in a file beside whatever the channel shows: made
/// ready silent and still, and put on by one cut or one transition.
struct FollowReader: Sendable {
    var source: any ContentSource
    var handle: InstanceHandle
    /// The file's own time it was opened at, and its picture's: earlier by a negative sync offset (Spec 4 §11).
    var targetMs: Double
    var pictureMs: Double
    var sound: AudioAttachment?
    var decoder: (any SoundDecoder)?
}

/// Spec 12 §5 — a write whose cue fired when timecode was already inside its file: "Until then the channel keeps what it
/// showed, for a cut as for any transition: never the file's poster". The whole write waits, its transition, sound,
/// grade and gain together, until its reader is put on.
struct Arrival: Sendable {
    var effect: TransitionEffect
    /// The file, with no reader or sound of its own yet: they are its `onItsWay`'s.
    var media: MediaRuntime
    /// What the channel showed, for the boxes that draw its text.
    var shown: ContentInstance
    /// What the same run of commands, and any after it, set on the channel meanwhile.
    var attributes: [Effect] = []
    /// A seek asked for meanwhile (G-306).
    var seekMs: Int?
}

/// Spec 12 §6 — what the `channels` event and OSC say of a file that follows.
public struct FollowReport: Equatable, Sendable {
    /// "`waiting`, `following`, `ended`, `runningOn`, `frozen`, `letGo` or `off`".
    public var state: String
    /// "`leftMs` while it runs on for a set time".
    public var leftMs: Int?
    /// "A file waiting, frozen or at its end reports `held` at `/o/channel/N/state`".
    public var isHeld: Bool
}

extension FollowState {
    /// The state's word on the API and in `last.json` (Spec 9 §4).
    var word: String {
        switch self {
        case .waiting: return "waiting"
        case .following: return "following"
        case .ended: return "ended"
        case .runningOn: return "runningOn"
        case .frozen: return "frozen"
        case .letGo: return "letGo"
        }
    }
}

extension ControlLoop {
    // MARK: - Timecode as a file sees it

    /// Spec 12 §5 — "Switched off", or "Removing the input acts as switching off".
    var timecodeIsOff: Bool { !model.state.timecode.on || machine.timecodeInput == nil }

    /// Spec 12 §5 — "**The spot** is timecode now less the start, from the file's In", with this Mac's offset (§2).
    private func followClock(_ setting: MediaTimecode, inMs: Double, now: Int64) -> FollowClock {
        guard !timecodeIsOff else { return .off }
        guard let reading = timecodeReading, let start = setting.start.label else { return .still(lastNs: timecode.tracker.reading?.hostNs) }
        let past = reading.nanoseconds(past: start, at: now, offsetMs: machine.clocks.timecode.offsetMs - setting.offsetMs)
        return .running(spotMs: inMs + Double(past) / 1_000_000, readingNs: reading.hostNs,
                        frameMs: Double(reading.rate.nanoseconds(frames: 1)) / 1_000_000)
    }

    /// Whether timecode is already inside the file `media` writes, or past its end: its write waits (Spec 12 §5, "When
    /// its cue fires"), and the next cue's clip isn't opened at its In (G-310).
    func timecodeIsInside(_ media: MediaInstance, inMs: Double, at frame: Int64) -> Bool {
        guard let setting = media.timecode, !setting.released, !media.missing,
              case .running(let spot, _, _) = followClock(setting, inMs: inMs, now: timecodeHostNs(at: frame)) else { return false }
        return spot >= inMs
    }

    /// The file's own time: its sound's clock when it has one, before a sync offset shifts its picture (Spec 4 §11), or
    /// a shifted file would be moved for ever.
    private func ownTime(_ m: MediaRuntime, at frame: Int64) -> Double {
        if let pending = m.pendingSeek { return pending.targetMs }
        guard m.ready, m.transport != .stopped else { return m.startMs ?? m.inMs }
        if let attachment = m.audio { return audioMediaTime(attachment, at: frame) }
        return m.clock.mediaTime(at: frame, millisecondsPerTick: pacing.millisecondsPerTick)
    }

    /// A sound that would be heard at once, or a file with none.
    private func soundIsReady(_ sound: AudioAttachment?, _ decoder: (any SoundDecoder)?) -> Bool {
        guard let sound, decoder?.isFailed != true else { return true }
        return audio?.isReady(sound) ?? true
    }

    // MARK: - A cue fired while timecode is inside its file

    /// Whether a write waits for timecode to reach it.
    func arrivesLate(_ effect: TransitionEffect, frame: Int64) -> Bool {
        guard let media = effect.to.media, media.timecode != nil, !isRestoring,
              let resolved = MediaResolver.resolve(media.ref, library: library, machine: machine),
              mediaPark?.ids.contains(resolved.entry.id) != true, mediaURL(for: media.ref) != nil else { return false }
        return timecodeIsInside(media, inMs: ControlLoop.span(of: media, entry: resolved.entry).inMs, at: frame)
    }

    /// Spec 12 §5 — the write waits behind what the channel shows; this build's look opens its reader.
    func arrive(_ effect: TransitionEffect, frame: Int64) {
        let before = model.channels[effect.channel]?.arriving
        dropArrival(on: effect.channel, frame: frame)
        guard case .media(var m) = makeRuntime(for: effect.to, channel: effect.channel, frame: frame, opening: false) else { return }
        m.follow = FollowRun(state: .following, held: false)
        anyFollows = true
        var effect = effect
        // The same file written again over one still on its way: what the channel shows isn't it.
        if before != nil { effect.restart = false }
        let early = earlyAttributes.removeValue(forKey: effect.channel) ?? []
        model.channels[effect.channel, default: ChannelRuntime()].arriving = Arrival(effect: effect, media: m, shown: before?.shown ?? effect.from,
                                                                                     attributes: early)
    }

    /// Another write, or a clear, in its place: its reader let go, and what was set with it done now.
    func dropArrival(on channel: Int, frame: Int64) {
        guard var rt = model.channels[channel], var waiting = rt.arriving else { return }
        dropReader(of: &waiting.media, frame: frame)
        rt.arriving = nil
        model.channels[channel] = rt
        for effect in waiting.attributes { apply(effect, frame: frame) }
    }

    /// The channels whose write in `outcome` will wait: what the same run set on them before it waits with it.
    func lateChannels(in executed: [ExecutedCommand], frame: Int64) -> Set<Int> {
        guard timecodeReading != nil else { return [] }
        var late: Set<Int> = []
        for command in executed {
            for case .transition(let effect) in command.effects where arrivesLate(effect, frame: frame) { late.insert(effect.channel) }
        }
        return late
    }

    /// Spec 6 §3 — the state a box at offset 0 draws: the live one, but for a channel whose write still waits, which
    /// "keeps what it showed".
    var shownState: ShowState {
        guard anyFollows else { return model.state }
        var state = model.state
        for (channel, rt) in model.channels {
            if let waiting = rt.arriving { state.channels[channel]?.content = waiting.shown }
        }
        return state
    }

    // MARK: - Once a build

    /// Spec 12 §5 — every file set to follow asked where it stands and what to do, once a build, after its commands: a
    /// cue fired in it, Play, Pause and the switch are judged by timecode as it is at this frame.
    func followTimecode(frame: Int64, now: MonotonicTime) {
        let played = playPressed
        playPressed = []
        earlyAttributes = [:]
        lastFollowFeedback = []
        landedLate = []
        guard anyFollows || machine.timecodeInput != nil else { return }
        let offset = machine.clocks.timecode.offsetMs
        let offsetChanged = timecode.appliedOffsetMs.map { $0 != offset } ?? false
        timecode.appliedOffsetMs = offset
        for channel in model.channels.keys.sorted() {
            follow(channel, played: played.contains(channel), offsetChanged: offsetChanged, frame: frame, now: now)
        }
        anyFollows = model.channels.values.contains { $0.current?.follow != nil }
        updateFollowFeedback(frame: frame)
    }

    private func follow(_ channel: Int, played: Bool, offsetChanged: Bool, frame: Int64, now: MonotonicTime) {
        guard var rt = model.channels[channel] else { return }
        let arriving = rt.arriving != nil
        guard var m = rt.arriving?.media ?? rt.live.media, !m.missing, !m.parkedOpen,
              let instance = model.state.channels[channel]?.content.media, instance.ref == m.ref else { return }
        guard m.follow != nil || instance.timecode != nil else { return }
        func store() {
            if arriving { rt.arriving?.media = m } else { rt.live = .media(m) }
            model.channels[channel] = rt
        }

        guard let setting = instance.timecode ?? (arriving ? MediaTimecode(start: TimecodeStart(TimecodeLabel.zero), released: true) : nil) else {
            // Set to follow no more, by a cue fired with `state`: it plays on by itself.
            dropReader(of: &m, frame: frame)
            m.follow = nil
            store()
            syncTransport(channel: channel, frame: frame)
            return
        }
        // One already on the channel when it was set to follow plays on until timecode runs.
        var run = m.follow ?? .playing
        if setting.released, run.state != .letGo {
            if run.letGo(arriving: arriving) == .drop { dropReader(of: &m, frame: frame) }
        }
        if offsetChanged { run.offsetChanged() }

        let clear = EndClear.of(instance, channel: channel, in: model.state, library: library, machine: machine)
        var sight = FollowSight(nowNs: timecodeHostNs(at: frame), clock: followClock(setting, inMs: m.inMs, now: timecodeHostNs(at: frame)),
                                inMs: m.inMs, endMs: clear.map { $0.startMs(inMs: m.inMs, outMs: m.outMs) } ?? m.outMs,
                                lastMs: max(m.inMs, m.outMs - 1), ownMs: ownTime(m, at: frame))
        sight.clears = clear != nil
        sight.stop = setting.stop
        sight.isReady = m.ready && m.pendingSeek == nil && m.transport != .stopped && soundIsReady(m.audio, m.audioDecoder)
        sight.tripReady = m.onItsWay.map { $0.source.isReady && soundIsReady($0.sound, $0.decoder) } ?? false
        sight.arriving = arriving
        sight.played = played && !setting.released
        sight.wasStanding = m.transport != .playing
        sight.wasStopped = m.transport == .stopped
        let act = run.look(sight)
        m.follow = run

        switch act {
        case nil:
            store()
        case .drop?:
            dropReader(of: &m, frame: frame)
            store()
        case .open?:
            openReader(for: &m, channel: channel, arriving: arriving, frame: frame)
            store()
        case .start(let ms)?:
            start(&m, atMs: ms, frame: frame)
            store()
        case .land(let ms)?:
            if arriving {
                rt.arriving?.media = m
                model.channels[channel] = rt
                land(channel, atMs: ms, instance: instance, frame: frame)
            } else {
                noteMove(m, channel: channel, from: ownTime(m, at: frame), to: ms)
                put(&m, atMs: ms, channel: channel, in: &rt, frame: frame)
                store()
            }
        case .clear?:
            // "One to past the end ... starts its Clear", and "With Clear, the channel goes from what it showed to clear,
            // with the clear's transition": Spec 4 §6's own command, source `engine`, once.
            let isNew = !m.clearIssued
            m.clearIssued = true
            store()
            if isNew {
                issue(Command.channelClear(channel: .number(channel), transition: clear?.own), frame: frame, now: now)
            }
        }
        syncTransport(channel: channel, frame: frame)
    }

    private func issue(_ command: Command, frame: Int64, now: MonotonicTime) {
        run(CommandGroup(id: GroupID.random(), source: CommandSource(kind: .engine), commands: [command]), frame: frame, now: now)
    }

    // MARK: - Carrying it out

    /// Spec 12 §5 — "A reader opens a little ahead of the spot", with its sound beside it, silent and still. Adam's
    /// answer to the plan, 2026-12-23 (G-309): "A move's reader isn't counted against the decoder cap, as a seek's isn't."
    private func openReader(for m: inout MediaRuntime, channel: Int, arriving: Bool, frame: Int64) {
        dropReader(of: &m, frame: frame)
        guard let trip = m.follow?.trip, let entry = m.entry, let url = mediaURL(for: m.ref) else {
            m.follow?.tripFailed()
            return
        }
        guard let handle = allocateHandle() else {
            log.error("no free instance slot for \(m.ref) on channel \(channel), which follows timecode")
            m.follow?.tripFailed()
            return
        }
        // Spec 4 §11 — a negative sync offset delays the picture: at the target it shows what comes that much before.
        let picture = trip.place == .ahead ? max(m.inMs, trip.targetMs + Double(min(0, m.syncOffsetMs))) : trip.targetMs
        let request = SourceRequest(url: url, entry: entry, inMs: m.inMs, outMs: m.outMs.isFinite ? m.outMs : nil, loop: false, handle: handle,
                                    startMs: picture, channel: channel)
        let source = sourceFactory.open(request)
        sources.install(source, at: handle)
        var reader = FollowReader(source: source, handle: handle, targetMs: trip.targetMs, pictureMs: picture)
        // An arriving file's sound comes in at the gain its write leaves; a move's at the channel's own.
        let gain = arriving ? model.state.channels[channel]?.attributes.gain.value : nil
        if let sound = makeSound(for: m, channel: channel, atMs: trip.targetMs, handle: handle, playing: false, channelGainDb: gain) {
            reader.sound = sound.attachment
            reader.decoder = sound.decoder
        }
        m.onItsWay = reader
    }

    /// A reader on its way let go: with the file, or when another takes its place.
    func dropReader(of m: inout MediaRuntime, frame: Int64) {
        guard let reader = m.onItsWay else { return }
        reader.source.release()
        pendingSourceRemovals.append((reader.handle, frame))
        silence(reader.sound, reader.decoder)
        m.onItsWay = nil
    }

    private func silence(_ sound: AudioAttachment?, _ decoder: (any SoundDecoder)?) {
        forgetFrameLock(of: sound)
        if let sound { audio?.detach(sound) }
        decoder?.stop()
        for ring in decoder?.rings ?? [] { ring.flush() }
    }

    /// Spec 12 §5 — "the file starts at once, its clock at the spot, and its reader, already at In, catches up".
    private func start(_ m: inout MediaRuntime, atMs ms: Double, frame: Int64) {
        m.clock = MediaClock(anchorFrame: frame, anchorMs: ms, playing: true)
        m.standsStill = false
        guard let sound = m.audio else { return }
        forgetFrameLock(of: sound)
        audio?.skip(ms: ms - m.inMs, for: sound)
        audio?.setPlaying(true, for: sound)
    }

    /// Spec 12 §5 — "the cut comes on the frame timecode gets there, the sound ramped as a seek's is": the reader on its
    /// way takes the file over, its clock at `ms`, playing unless timecode holds it. Its old sound goes in the same ramp.
    private func put(_ m: inout MediaRuntime, atMs ms: Double, channel: Int, in rt: inout ChannelRuntime, frame: Int64) {
        guard let reader = m.onItsWay else { return }
        m.onItsWay = nil
        var old = m
        old.source = nil
        old.pendingSeek = nil
        dropPendingSeek(of: &m, frame: frame)
        if let source = m.source {
            source.release()
            pendingSourceRemovals.append((m.handle, frame))
        }
        adopt(reader.source, handle: reader.handle, startMs: reader.pictureMs, into: &m)
        m.ready = true
        m.clock = MediaClock(anchorFrame: frame, anchorMs: ms, playing: m.plays)
        m.standsStill = !m.plays
        m.audio = reader.sound
        m.audioDecoder = reader.decoder
        if let sound = reader.sound {
            if ms > reader.targetMs { audio?.skip(ms: ms - reader.targetMs, for: sound) }
            audio?.setPlaying(m.plays, for: sound)
        }
        if old.audio != nil || m.audio != nil {
            audio?.startTransition(outgoing: old.audio, incoming: m.audio, type: .crossfade, ms: ControlLoop.audioMoveRampMs, offsetMs: 0, easing: .linear)
        }
        if old.audio != nil {
            rt.soundTails.append(SoundTail(media: old, until: frame + pacing.frames(forMs: ControlLoop.audioMoveRampMs) + 1))
        }
    }

    /// Spec 12 §5 — "the write's transition starts on the frame timecode gets there": the write as if it landed now, its
    /// file ready.
    private func land(_ channel: Int, atMs ms: Double, instance: MediaInstance, frame: Int64) {
        guard var rt = model.channels[channel], let waiting = rt.arriving else { return }
        var m = waiting.media
        rt.arriving = nil
        put(&m, atMs: ms, channel: channel, in: &rt, frame: frame)
        m.endBehavior = instance.endBehavior
        model.channels[channel] = rt
        place(.media(m), for: waiting.effect, frame: frame)
        landedLate.append(waiting.effect)
        if waiting.effect.audioMs == 0, waiting.effect.audioOffsetMs <= 0, let sound = m.audio {
            // A cut's sound comes up in the middle of the file: ramped, as a seek's.
            audio?.startTransition(outgoing: nil, incoming: sound, type: .crossfade, ms: ControlLoop.audioMoveRampMs, offsetMs: 0, easing: .linear)
        }
        for effect in waiting.attributes { apply(effect, frame: frame) }
        if let seek = waiting.seekMs { self.seek(channel: channel, positionMs: Double(seek), frame: frame) }
    }

    /// The audio outputs changed while a reader waits: its sound made again on the devices as they now are.
    func remakeWaitingSounds() {
        for channel in model.channels.keys.sorted() {
            guard var rt = model.channels[channel], var m = rt.arriving?.media ?? rt.live.media, var reader = m.onItsWay else { continue }
            silence(reader.sound, reader.decoder)
            let gain = rt.arriving != nil ? model.state.channels[channel]?.attributes.gain.value : nil
            let sound = makeSound(for: m, channel: channel, atMs: reader.targetMs, handle: reader.handle, playing: false, channelGainDb: gain)
            reader.sound = sound?.attachment
            reader.decoder = sound?.decoder
            m.onItsWay = reader
            if rt.arriving != nil { rt.arriving?.media = m } else { rt.live = .media(m) }
            model.channels[channel] = rt
        }
    }

    // MARK: - A relaunch (Spec 9 §4)

    /// Spec 12 §5 — how a file comes on its channel: as a restore left it, or as its cue fires it.
    func newFollow(for media: MediaInstance, entry: MediaEntry?, channel: Int, frame: Int64) -> FollowRun? {
        guard media.timecode != nil, entry?.kind != .image else { return nil }
        guard let kept = restoreTimecode[channel] else {
            guard isRestoring else { return .fired(off: timecodeIsOff) }
            return media.timecode?.released == true ? FollowRun(state: .letGo, held: false) : .playing
        }
        let now = timecodeHostNs(at: frame)
        switch kept.state {
        case .waiting: return FollowRun(state: .waiting, held: true)
        case .ended: return FollowRun(state: .ended, held: true)
        case .frozen: return FollowRun(state: .frozen, held: true)
        case .letGo: return FollowRun(state: .letGo, held: false)
        case .following: return FollowRun(state: .following, held: false, graceUntilNs: now + FollowRun.relaunchNs)
        case .runningOn: return FollowRun(state: .runningOn(untilNs: kept.leftMs.map { now + Int64($0) * 1_000_000 }), held: false)
        }
    }

    /// Spec 9 §4 as corrected 2026-12-23 — "`timecode` gives, by channel, the state Spec 12 §5 has a file set to follow
    /// in and any time it has left to run on".
    func keptTimecode(at frame: Int64) -> [Int: KeptTimecode] {
        var out: [Int: KeptTimecode] = [:]
        for (channel, rt) in model.channels {
            guard let run = (rt.arriving?.media ?? rt.live.media)?.follow, model.state.channels[channel]?.content.media?.timecode != nil,
                  let state = KeptTimecode.State(rawValue: run.state.word) else { continue }
            out[channel] = KeptTimecode(state: state, leftMs: leftMs(run, at: frame))
        }
        return out
    }

    private func leftMs(_ run: FollowRun, at frame: Int64) -> Int? {
        guard case .runningOn(let until?) = run.state else { return nil }
        return max(0, Int((until - timecodeHostNs(at: frame) + 999_999) / 1_000_000))
    }

    // MARK: - What is said of it (Spec 12 §6)

    /// What the `channels` event says of the file on `channel`; nil for one that doesn't follow.
    func followReport(_ m: MediaRuntime, channel: Int, at frame: Int64) -> FollowReport? {
        guard let run = m.follow, model.state.channels[channel]?.content.media?.timecode != nil else { return nil }
        let isHeld: Bool
        switch run.state {
        case .waiting, .frozen, .ended: isHeld = true
        case .following, .runningOn, .letGo: isHeld = false
        }
        // One let go stays let go, with timecode on or off.
        return FollowReport(state: timecodeIsOff && run.state != .letGo ? "off" : run.state.word, leftMs: leftMs(run, at: frame), isHeld: isHeld)
    }

    /// The channels whose file timecode holds.
    var heldChannels: Set<Int> {
        guard anyFollows else { return [] }
        return Set(model.channels.compactMap { channel, rt in
            guard let m = rt.arriving?.media ?? rt.live.media, followReport(m, channel: channel, at: model.frame)?.isHeld == true else { return nil }
            return channel
        })
    }

    /// Spec 12 §6 — `/o/channel/N/state` when timecode, not a command, changed it: a command's own feedback says it for
    /// the channels it touched.
    private func updateFollowFeedback(frame: Int64) {
        let held = heldChannels
        guard held != followHeld else { return }
        var touched: Set<Int> = []
        for effect in lastExecuted.flatMap(\.effects) + lastReplaced {
            switch effect {
            case .transition(let e): touched.insert(e.channel)
            case .seek(let channel, _): touched.insert(channel)
            case .applied(.channelTransport(let target, _)), .applied(.channelEndBehavior(let target, _, _, _)):
                switch target {
                case .number(let n): touched.insert(n)
                case .all: touched.formUnion(model.channels.keys)
                }
            default: break
            }
        }
        for channel in held.symmetricDifference(followHeld).subtracting(touched).sorted() {
            guard let content = model.state.channels[channel]?.content else { continue }
            lastFollowFeedback.append(OSCFeedback.channelState(channel, OSCFeedbackDeriver.feedbackState(of: content, held: held.contains(channel))))
        }
        followHeld = held
    }

    /// Spec 12 §6 — "the engine log has a line ... when a file is moved, with how far".
    private func noteMove(_ m: MediaRuntime, channel: Int, from: Double, to: Double) {
        let name = m.entry.map { URL(fileURLWithPath: $0.path).lastPathComponent } ?? m.ref
        let hundredths = Int((abs(to - from) / 10).rounded())
        let seconds = "\(hundredths / 100).\(hundredths % 100 < 10 ? "0" : "")\(hundredths % 100) s"
        log.info("timecode: channel \(channel)'s \(name) moved \(to < from ? "back" : "on") \(seconds)")
    }
}
