// OEngine — Spec 12 §2 and Spec 4 §3: readings from a source's thread to the control thread, without a lock.

import Foundation
import OCore
import Synchronization

/// Spec 12 §2 — "A source hands each reading over through a lock-free mailbox
/// (Spec 4 §3)": a ring one thread fills and the control thread empties at each
/// build, with the input's standing and level beside it. Preallocated; neither
/// side ever waits for the other. One thread posts at a time, which is the
/// source's to see to.
public final class TimecodeMailbox: @unchecked Sendable {
    /// Eight seconds of 30-frame timecode: far past any build's length.
    static let capacity = 256

    private let frames: UnsafeMutablePointer<TimecodeFrame>
    private let head = Atomic<Int64>(0)   // frames posted
    private let tail = Atomic<Int64>(0)   // frames taken
    private let standingValue = Atomic<UInt8>(TimecodeStanding.opening.rawValue)
    private let level = Atomic<Float>(.nan)

    public init() {
        frames = .allocate(capacity: Self.capacity)
        frames.initialize(repeating: TimecodeFrame(label: .zero, drop: false, hostNs: 0), count: Self.capacity)
    }

    deinit {
        frames.deinitialize(count: Self.capacity)
        frames.deallocate()
    }

    // MARK: - The source's side

    /// One frame read. False, and the frame dropped, when the control thread
    /// has taken none for as long as the ring holds: the tracker then meets a
    /// gap, as it does in a dropout.
    @discardableResult
    public func post(_ frame: TimecodeFrame) -> Bool {
        let at = head.load(ordering: .relaxed)
        guard at - tail.load(ordering: .acquiring) < Int64(Self.capacity) else { return false }
        frames[Int(at % Int64(Self.capacity))] = frame
        head.store(at + 1, ordering: .releasing)
        return true
    }

    /// What the source says of its input.
    public func post(standing: TimecodeStanding) {
        standingValue.store(standing.rawValue, ordering: .releasing)
    }

    /// Spec 12 §3 — "the input's level", in dBFS; nil when there is none to say (MTC).
    public func post(levelDb: Double?) {
        level.store(levelDb.map { Float($0) } ?? .nan, ordering: .releasing)
    }

    // MARK: - The control thread's side

    /// The oldest frame not yet taken.
    func take() -> TimecodeFrame? {
        let at = tail.load(ordering: .relaxed)
        guard at < head.load(ordering: .acquiring) else { return nil }
        let frame = frames[Int(at % Int64(Self.capacity))]
        tail.store(at + 1, ordering: .releasing)
        return frame
    }

    var standing: TimecodeStanding { TimecodeStanding(rawValue: standingValue.load(ordering: .acquiring)) ?? .opening }

    var levelDb: Double? {
        let value = level.load(ordering: .acquiring)
        return value.isNaN ? nil : Double(value)
    }
}
