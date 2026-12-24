// OEngine — Spec 12 §2, §3 and §6: this Mac's timecode as the control thread reads it, once a build.

import Foundation
import OCore

/// Spec 12 §6 — "`state` is `noInput`, `absent` (the device isn't there),
/// `notAllowed`, `silent` (nothing that reads as timecode since the input
/// opened), `stopped` or `running`."
public enum TimecodeState: String, Equatable, Sendable {
    case noInput, absent, notAllowed, silent, stopped, running
}

/// Spec 12 §6 — what the `timecode` topic says: the switch, the input, its
/// state, and the newest label as read, without this Mac's offset ("the offset
/// moves files only").
public struct TimecodeStatus: Equatable, Sendable {
    public var on = true
    public var state = TimecodeState.noInput
    public var input: TimecodeInput?
    public var offsetMs = 0
    /// The label timecode has reached; while it is stopped, "its last `tc`".
    public var label: TimecodeLabel?
    public var rate: TimecodeRate?
    public var levelDb: Double?

    public init() {}
}

/// The control loop's timecode: the source of the input that is set, the rule
/// that says what counts, and what this build made of it. The control thread's own.
struct TimecodeDesk {
    /// Spec 4 §14 — what makes a source for an input; nil makes none, and every input is then absent.
    var maker: TimecodeSourceMaker?
    /// This Mac's clock now, in nanoseconds: the one a reading's moment is on (Spec 12 §2). The engine sets it.
    var hostNow: (@Sendable () -> Int64)?
    /// The host time read at a frame, which later frames advance a tick each (as Spec 4 §11 reads the sound's).
    var lock: FrameLock?
    /// The input the tracker's readings are from; kept while timecode is off, so its last label stays.
    var input: TimecodeInput?
    var source: (any TimecodeSource)?
    var tracker = TimecodeTracker(pace: .ltc)
    /// Whether the input was open at the last look: opening again, nothing has been read yet (Spec 12 §6, `silent`).
    var wasOpen = false
    /// Whether anything read as timecode "since the input opened".
    var heard = false
    /// Spec 12 §3 — "A full-frame message says where timecode will start; the readout shows it, stopped, and nothing moves
    /// until it runs": the last one, which counts while it is newer than any reading.
    var located: TimecodeReading?
    /// What this build left.
    var status = TimecodeStatus()
    /// Spec 12 §6 — this build's OSC feedback: "`/o/timecode/state` `s` on change, and `/o/timecode/position` ... once a second while it runs".
    var feedback: [OSCMessage] = []
    var sentState = TimecodeState.noInput
    var sentSecond: Int?
    /// This Mac's offset as the files that follow last had it (`followTimecode`).
    var appliedOffsetMs: Int?
}

extension ControlLoop {
    /// Spec 12 §2 — the moment on this Mac's clock that `frame` stands for:
    /// read once, then a tick on for each frame, and read again only when it is
    /// half a tick out, so a build that runs late doesn't make timecode late.
    func timecodeHostNs(at frame: Int64) -> Int64 {
        let tickNs = pacing.millisecondsPerTick * 1_000_000
        let now = timecode.hostNow?() ?? Int64(Double(frame) * tickNs)
        if let lock = timecode.lock, frame >= lock.frame {
            let predicted = lock.hostNs + Int64((Double(frame - lock.frame) * tickNs).rounded())
            if Double(abs(predicted - now)) <= tickNs / 2 { return predicted }
        }
        timecode.lock = FrameLock(frame: frame, hostNs: now)
        return now
    }

    /// Spec 12 §2 — "At each frame it builds, the control thread takes the
    /// newest one": every frame the source has handed over, through the one
    /// rule. Before the build's commands, so a cue fired in it is judged by
    /// timecode as it is now.
    func readTimecode(frame: Int64) {
        let now = timecodeHostNs(at: frame)
        guard let source = timecode.source else { return }
        let standing = source.mailbox.standing
        // "nothing that reads as timecode since the input opened": it opened again.
        if standing == .open, !timecode.wasOpen { timecode.heard = false }
        if standing != .opening { timecode.wasOpen = standing == .open }
        while let read = source.mailbox.take() {
            guard !read.isLocate else {
                locate(read)
                continue
            }
            note(timecode.tracker.take(read))
        }
        if let stopped = timecode.tracker.check(at: now) { note([stopped]) }
    }

    /// Spec 12 §5 — the source follows the switch and the input: "Removing the
    /// input acts as switching off. Picking another counts as a stop until it
    /// reads." After the build's commands, which can change either; then what
    /// the topic and OSC say of it.
    func applyTimecode(frame: Int64) {
        let set = machine.timecodeInput, wanted = model.state.timecode.on ? set : nil
        if wanted == nil || wanted != timecode.input, let source = timecode.source {
            source.stop()
            timecode.source = nil
            timecode.wasOpen = false
            if let stopped = timecode.tracker.halt() { note([stopped]) }
        }
        if let set, set != timecode.input {
            timecode.input = set
            timecode.tracker = TimecodeTracker(pace: .ltc)
            timecode.located = nil
            timecode.heard = false
        } else if set == nil {
            timecode.input = nil
        }
        if let wanted, timecode.source == nil, let source = timecode.maker?(wanted) {
            timecode.source = source
            if source.pace != timecode.tracker.pace { timecode.tracker = TimecodeTracker(pace: source.pace) }
            source.start()
        }
        updateTimecodeStatus(frame: frame)
    }

    /// The engine is stopping: nothing listens after it.
    func stopTimecode() {
        timecode.source?.stop()
        timecode.source = nil
    }

    /// Spec 12 §2 — the newest reading while timecode runs and files may
    /// follow it; nil while it is off, stopped, or there is none.
    var timecodeReading: TimecodeReading? {
        timecode.source != nil && timecode.tracker.isRunning ? timecode.tracker.reading : nil
    }

    /// Spec 12 §3 — where a full-frame message says timecode will start, at the rate it last ran at when the message names
    /// that one too. It isn't a reading: no file moves, and timecode that was running goes on until it stops.
    private func locate(_ frame: TimecodeFrame) {
        guard let named = TimecodeTracker.named(frame) else { return }
        let last = timecode.tracker.reading?.rate
        timecode.located = TimecodeReading(label: frame.label, rate: last == named || last == TimecodeTracker.twin(of: named) ? last ?? named : named,
                                           hostNs: frame.hostNs)
        timecode.heard = true
    }

    // MARK: - What is said of it (Spec 12 §6)

    private func updateTimecodeStatus(frame: Int64) {
        let now = timecodeHostNs(at: frame)
        var status = TimecodeStatus()
        status.on = model.state.timecode.on
        status.input = machine.timecodeInput
        status.offsetMs = machine.clocks.timecode.offsetMs
        var reading = timecode.heard ? timecode.tracker.reading : nil
        if let located = timecode.located, timecodeReading == nil, timecode.heard, located.hostNs > reading?.hostNs ?? .min { reading = located }
        if status.input == nil {
            status.state = .noInput
        } else {
            switch timecode.source?.mailbox.standing {
            case .absent?: status.state = .absent
            case .notAllowed?: status.state = .notAllowed
            case .open?, .opening?: status.state = timecodeReading != nil ? .running : reading != nil ? .stopped : .silent
            // Switched off, its last label stays; on with nothing to read it with, there is no device.
            case nil: status.state = status.on ? .absent : reading != nil ? .stopped : .silent
            }
            status.label = status.state == .running ? reading?.label(at: now) : reading?.label
            status.rate = reading?.rate
            status.levelDb = timecode.source?.mailbox.levelDb
        }
        timecode.status = status

        timecode.feedback = []
        if status.state != timecode.sentState {
            timecode.sentState = status.state
            timecode.feedback.append(OSCFeedback.timecodeState(status.state.rawValue))
        }
        let second = status.state == .running ? status.label?.seconds : nil
        if let label = status.label, let second, second != timecode.sentSecond {
            timecode.feedback.append(OSCFeedback.timecodePosition(label))
        }
        timecode.sentSecond = second
    }

    /// Spec 12 §6 — "the engine log has a line when timecode starts, stops, jumps or changes rate".
    private func note(_ events: [TimecodeTracker.Event]) {
        for event in events {
            switch event {
            case .started(let reading):
                timecode.heard = true
                log.info("timecode: runs from \(reading.label) at \(reading.rate.name)")
            case .jumped(let reading, let by):
                log.info("timecode: jumped to \(reading.label), \(by < 0 ? "back" : "on") \(Self.seconds(abs(by)))")
            case .changedRate(let reading, let from):
                log.info("timecode: \(reading.rate.name) now, where it was \(from.name)")
            case .stopped(let reading):
                log.info("timecode: stopped after \(reading.label)")
            }
        }
    }

    private static func seconds(_ ns: Int64) -> String {
        let tenths = (ns + 50_000_000) / 100_000_000
        return "\(tenths / 10).\(tenths % 10) s"
    }
}
