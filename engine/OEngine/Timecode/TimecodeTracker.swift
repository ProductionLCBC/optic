// OEngine — Spec 12 §3, "LTC, and when it counts": the one rule that says which frames count, what is a jump, and
// when timecode has stopped, for LTC and MTC alike.

import Foundation
import OCore

/// Spec 12 §3 — takes every frame a source read, in order, and keeps the
/// newest **reading** (§2) and whether timecode runs:
///
/// - "**Running.** Two frames in a row whose labels follow each other, at a
///   standard rate within a fifth of a percent."
/// - "**A jump.** A frame that doesn't follow the last one counts only when
///   the next follows it, so one damaged frame moves nothing."
/// - "**A dropout** of less than half a second is ridden through."
/// - "**Stopped.** Half a second with no good frame, the same label over and
///   over, labels running backward, or a speed that isn't standard."
///
/// The last three make frames that never count, so all four are the first one.
///
/// A value of the control thread's; it reads no clock, and `now` is an argument.
struct TimecodeTracker: Equatable, Sendable {
    /// What the engine log has a line for (Spec 12 §6: "when timecode starts,
    /// stops, jumps or changes rate").
    enum Event: Equatable, Sendable {
        case started(TimecodeReading)
        /// `by`: how far, in nanoseconds of timecode; negative for back.
        case jumped(TimecodeReading, by: Int64)
        case changedRate(TimecodeReading, from: TimecodeRate)
        case stopped(TimecodeReading)
    }

    /// Spec 12 §3 — "at a standard rate within a fifth of a percent".
    static let speedTolerance = 0.002
    /// Spec 12 §3 — "Half a second with no good frame".
    static let stopNs: Int64 = 500_000_000
    /// How many frames a run's speed is taken over: a second of LTC, near enough.
    static let window = 32

    /// Frames in a row whose labels follow each other, and how fast they came.
    private struct Run: Equatable, Sendable {
        struct Mark: Equatable, Sendable {
            var count: Int
            var hostNs: Int64
        }
        var rate: TimecodeRate
        var last: TimecodeFrame
        /// The newest frames, each by how many labels it is past the run's first.
        var marks: [Mark]
        /// When the run began.
        var sinceNs: Int64
    }

    let pace: TimecodePace
    /// Spec 12 §2 — the newest reading that counted; the last one, once timecode has stopped (§6: "A stopped one keeps its last `tc`").
    private(set) var reading: TimecodeReading?
    private(set) var isRunning = false
    private var run: Run?
    /// The last frame that didn't follow, which counts if the next follows it.
    private var pending: TimecodeFrame?

    init(pace: TimecodePace) {
        self.pace = pace
    }

    // MARK: - Frames

    /// One frame, in the order it was read; what it changed.
    mutating func take(_ frame: TimecodeFrame) -> [Event] {
        if var run, follow(&run, frame) {
            pending = nil
            let was = run.rate
            settleRate(&run)
            self.run = run
            guard hasStandardSpeed(run) else { return [] }
            var events = count(frame, at: run.rate)
            // Told apart in the first second, 23.976 and 24, or 29.97 and 30, are the same source read better.
            if was != run.rate, frame.hostNs - run.sinceNs > 1_000_000_000, let reading { events.append(.changedRate(reading, from: was)) }
            return events
        }
        guard let first = pending, let rate = rate(from: first, to: frame) else {
            pending = frame
            return []
        }
        pending = nil
        run = Run(rate: rate, last: frame, marks: [Run.Mark(count: 0, hostNs: first.hostNs), Run.Mark(count: pace.step, hostNs: frame.hostNs)],
                  sinceNs: first.hostNs)
        return count(frame, at: rate)
    }

    /// Whether timecode has stopped by `now`: said once.
    mutating func check(at now: Int64) -> Event? {
        // A frame is known only once it is whole, so the next good one is due a frame after the last one's end.
        if let last = run?.last, let rate = run?.rate, now - last.hostNs > silence(at: rate) { run = nil }
        if let first = pending, now - first.hostNs > Self.stopNs { pending = nil }
        guard isRunning, let reading, now - reading.hostNs > silence(at: reading.rate) else { return nil }
        isRunning = false
        return .stopped(reading)
    }

    /// Nothing listens any more: timecode has stopped, its last reading kept.
    mutating func halt() -> Event? {
        run = nil
        pending = nil
        guard isRunning, let reading else { return nil }
        isRunning = false
        return .stopped(reading)
    }

    private func silence(at rate: TimecodeRate) -> Int64 {
        Self.stopNs + rate.nanoseconds(frames: 2 * pace.step)
    }

    // MARK: - The rule

    /// A frame that counts: the new reading, and what it means after the last.
    private mutating func count(_ frame: TimecodeFrame, at rate: TimecodeRate) -> [Event] {
        let old = reading
        let new = TimecodeReading(label: frame.label, rate: rate, hostNs: frame.hostNs)
        reading = new
        guard isRunning, let old else {
            isRunning = true
            return [.started(new)]
        }
        var events: [Event] = []
        if !Self.areTwins(old.rate, rate) { events.append(.changedRate(new, from: old.rate)) }
        // Where the last reading had timecode by now, at the rate it is read at now.
        let by = TimecodeReading(label: old.label, rate: rate, hostNs: old.hostNs).nanoseconds(past: new.label, at: new.hostNs)
        if abs(by) > rate.nanoseconds(frames: 1) / 2 { events.append(.jumped(new, by: -by)) }
        return events
    }

    /// The run with `frame` on it, when the frame goes on from it: labels on
    /// by as many frames as the time that passed, so a dropout is ridden through.
    private func follow(_ run: inout Run, _ frame: TimecodeFrame) -> Bool {
        guard run.rate.drop == drops(frame, at: run.rate.labelsPerSecond), frame.labelsPerSecond.map({ $0 == run.rate.labelsPerSecond }) ?? true else {
            return false
        }
        let labels = run.rate.frames(from: run.last.label, to: frame.label), elapsed = frame.hostNs - run.last.hostNs
        guard labels >= 1, fits(elapsed, labels, at: run.rate) else { return false }
        run.marks.append(Run.Mark(count: (run.marks.last?.count ?? 0) + labels, hostNs: frame.hostNs))
        if run.marks.count > Self.window { run.marks.removeFirst(run.marks.count - Self.window) }
        run.last = frame
        return true
    }

    /// The rate two frames in a row are at, when the second's label follows the first's: the nearest by how long the first lasted.
    private func rate(from a: TimecodeFrame, to b: TimecodeFrame) -> TimecodeRate? {
        let elapsed = b.hostNs - a.hostNs
        guard a.drop == b.drop, elapsed > 0 else { return nil }
        return TimecodeRate.allCases.filter { rate in
            rate.drop == drops(b, at: rate.labelsPerSecond) && b.labelsPerSecond.map { $0 == rate.labelsPerSecond } ?? true
                && rate.frames(from: a.label, to: b.label) == pace.step && fits(elapsed, pace.step, at: rate)
        }.min { abs(elapsed - $0.nanoseconds(frames: pace.step)) < abs(elapsed - $1.nanoseconds(frames: pace.step)) }
    }

    /// The drop-frame flag means something only where there are thirty labels a second.
    private func drops(_ frame: TimecodeFrame, at labelsPerSecond: Int) -> Bool { frame.drop && labelsPerSecond == 30 }

    /// Whether `elapsed` is `labels` frames' time, within a fifth of a percent and what the source's moments may be out by.
    private func fits(_ elapsed: Int64, _ labels: Int, at rate: TimecodeRate) -> Bool {
        let expected = rate.nanoseconds(frames: labels)
        return Double(abs(elapsed - expected)) <= Self.speedTolerance * Double(expected) + Double(pace.jitterNs)
    }

    // MARK: - The run's speed

    /// How long the window's frames lasted, over how many labels.
    private func span(_ run: Run) -> (elapsed: Int64, labels: Int) {
        guard let first = run.marks.first, let last = run.marks.last else { return (0, 0) }
        return (last.hostNs - first.hostNs, last.count - first.count)
    }

    /// Spec 12 §3 — "a speed that isn't standard": one frame can't tell a
    /// third of a percent from its own jitter, a second of them can.
    private func hasStandardSpeed(_ run: Run) -> Bool {
        let (elapsed, labels) = span(run)
        return labels > 0 && fits(elapsed, labels, at: run.rate)
    }

    /// Spec 12 §3 — "24 and 23.976, and 30 and 29.97, which differ by a
    /// thousandth, are told apart as soon as a few whole frames are in": the
    /// twin, once the run's frames say so by more than their jitter.
    private func settleRate(_ run: inout Run) {
        guard let twin = Self.twin(of: run.rate) else { return }
        let (elapsed, labels) = span(run)
        let mine = abs(elapsed - run.rate.nanoseconds(frames: labels)), its = abs(elapsed - twin.nanoseconds(frames: labels))
        if mine - its > pace.jitterNs { run.rate = twin }
    }

    /// The rate with the same labels, a thousandth faster or slower.
    static func twin(of rate: TimecodeRate) -> TimecodeRate? {
        switch rate {
        case .fps23976: return .fps24
        case .fps24: return .fps23976
        case .fps25: return nil
        case .fps2997: return .fps30
        case .fps2997Drop: return .fps30Drop
        case .fps30: return .fps2997
        case .fps30Drop: return .fps2997Drop
        }
    }

    private static func areTwins(_ a: TimecodeRate, _ b: TimecodeRate) -> Bool { a == b || twin(of: a) == b }
}
