// OEngine — the harness's timecode, on the harness's clock.

import Foundation
import OCore

/// Spec 12 §9 — "the seam with a scripted source": timecode a test starts,
/// stops, jumps and garbles by hand. The harness hands its frames over at each
/// tick, each once it is whole and a console's moment later, as the reader's
/// come (Spec 12 §3: "5.6 ms after its sound in the middle case").
public final class ScriptedTimecodeSource: TimecodeSource, @unchecked Sendable {
    /// The test's thread plays the tape while an engine on a thread of its own ticks: a lock over both, which no real
    /// source's mailbox has.
    private let lock = NSRecursiveLock()
    private var box = TimecodeMailbox()
    public var mailbox: TimecodeMailbox { locked { box } }
    /// LTC's, or MTC's when a test sets it before the engine asks for its source.
    public var pace: TimecodePace
    /// How long after its end a frame is known.
    public var latencyNs: Int64 = 6_000_000

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// The inputs the engine asked for, in order, and how many times it stopped one.
    public private(set) var asked: [TimecodeInput] = []
    public private(set) var stops = 0
    public private(set) var isStarted = false
    /// What the input's standing is once the source has started.
    public var standing: TimecodeStanding = .open {
        didSet { locked { if isStarted { box.post(standing: standing) } } }
    }

    private struct Tape {
        var first: Int
        var rate: TimecodeRate
        var startNs: Int64
        var speed: Double
        var next = 0
    }
    private var tape: Tape?
    private var nowNs: Int64 = 0

    public init(pace: TimecodePace = .ltc) {
        self.pace = pace
    }

    /// Spec 4 §14 — what the harness gives the engine: this source, for any input this version knows.
    public var maker: TimecodeSourceMaker {
        { [weak self] input in
            guard let self, input.isKnown else { return nil }
            return self.locked {
                self.asked.append(input)
                // A new source starts with nothing in its mailbox, as a new reader's connection does.
                self.box = TimecodeMailbox()
                return self
            }
        }
    }

    public func start() {
        locked {
            isStarted = true
            box.post(standing: standing)
        }
    }

    public func stop() {
        locked {
            isStarted = false
            stops += 1
        }
    }

    // MARK: - The tape

    /// Timecode from `label` on, its first frame beginning now, or `after` nanoseconds from now.
    public func play(_ label: String, at rate: TimecodeRate = .fps25, speed: Double = 1, after: Int64 = 0) {
        guard let label = TimecodeLabel(label) else { return }
        locked { tape = Tape(first: label.count(at: rate), rate: rate, startNs: nowNs + after, speed: speed) }
    }

    /// Nothing on the input from now on.
    public func silence() { locked { tape = nil } }

    /// The input's level, as the reader reports it.
    public func say(levelDb: Double?) { locked { box.post(levelDb: levelDb) } }

    /// One frame by hand: a damaged one, a stray one.
    public func post(_ frame: TimecodeFrame) { locked { _ = box.post(frame) } }

    /// The label timecode is at now, and by how much of a frame; nil while nothing plays.
    public func label(at now: Int64) -> TimecodeLabel? {
        guard let tape = locked({ tape }), now >= tape.startNs else { return nil }
        let length = Double(tape.rate.nanoseconds(frames: 1)) / tape.speed
        return TimecodeLabel(count: tape.first + Int(Double(now - tape.startNs) / length), at: tape.rate)
    }

    /// The harness's clock has reached `now`: every frame that is whole by then goes over.
    func advance(to now: Int64) {
        lock.lock()
        defer { lock.unlock() }
        nowNs = now
        guard var tape else { return }
        func begins(_ n: Int) -> Int64 { tape.startNs + Int64(Double(tape.rate.nanoseconds(frames: n)) / tape.speed) }
        while begins(tape.next + pace.step) + latencyNs <= now {
            if isStarted {
                box.post(TimecodeFrame(label: TimecodeLabel(count: tape.first + tape.next, at: tape.rate), drop: tape.rate.drop,
                                       hostNs: begins(tape.next), labelsPerSecond: pace.isExact ? nil : tape.rate.labelsPerSecond))
            }
            tape.next += pace.step
        }
        self.tape = tape
    }
}
