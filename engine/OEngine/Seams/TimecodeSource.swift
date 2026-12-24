// OEngine — Spec 4 §14, the `TimecodeSource` seam; Spec 12 §2 and §3, timecode as the engine reads it.

import Foundation
import OCore

/// Spec 12 §3 — one frame of timecode as a source read it: a label, its
/// drop-frame flag and the moment on this Mac's clock at which the label
/// began. "The reader sends each reading"; which ones count is `TimecodeTracker`'s
/// to say, "for LTC and MTC alike".
public struct TimecodeFrame: Equatable, Sendable {
    public var label: TimecodeLabel
    public var drop: Bool
    /// The moment the label began, in nanoseconds of the engine's monotonic clock (Spec 4 §2).
    public var hostNs: Int64
    /// How many labels a second the source says it counts: MTC's messages carry it, LTC's don't.
    public var labelsPerSecond: Int?
    /// Spec 12 §3 — MTC's "full-frame message says where timecode will start": a label that isn't running.
    public var isLocate: Bool
    /// How far the messages the label came in strayed from an even pace: what its moment may be out by, and its rate be told by.
    public var strayNs: Int64

    public init(label: TimecodeLabel, drop: Bool, hostNs: Int64, labelsPerSecond: Int? = nil, isLocate: Bool = false, strayNs: Int64 = 0) {
        self.label = label
        self.drop = drop
        self.hostNs = hostNs
        self.labelsPerSecond = labelsPerSecond
        self.isLocate = isLocate
        self.strayNs = strayNs
    }
}

/// Spec 12 §6 — what a source says of its input, apart from the timecode on it.
public enum TimecodeStanding: UInt8, Equatable, Sendable {
    /// The source is on its way: nothing is known of its input yet.
    case opening
    /// The input is open and heard.
    case open
    /// "`absent` (the device isn't there)".
    case absent
    /// "Until there is a yes the state is `notAllowed`, never a missing signal" (Spec 12 §3).
    case notAllowed
}

/// How a kind of timecode paces its labels, which the one rule is told
/// (Spec 12 §3, "The rules above for running, jumps, dropouts and stopping are the same").
public struct TimecodePace: Equatable, Sendable {
    /// How many labels on each frame a source hands over is from the last: 1 for LTC.
    public var step: Int
    /// How far a frame's moment may be from true, in nanoseconds.
    public var jitterNs: Int64
    /// Whether two frames in a row tell a rate from the one a thousandth off it: LTC's do. Where they don't, the frames
    /// name the rate, and "the length of its frames has to tell them apart" over as many as it takes.
    public var isExact: Bool

    public init(step: Int, jitterNs: Int64, isExact: Bool = true) {
        self.step = step
        self.jitterNs = jitterNs
        self.isExact = isExact
    }

    /// LTC, each of its frames timed by its edges and the device's own stamps.
    public static let ltc = TimecodePace(step: 1, jitterNs: 150_000)
    /// MTC, "a reading two frames on from the last", whose messages "come some milliseconds early or late": a sequencer that
    /// sends once an audio buffer of 1,024 samples puts a reading ten or so out.
    public static let mtc = TimecodePace(step: 2, jitterNs: 15_000_000, isExact: false)
}

/// Spec 4 §14 — `TimecodeSource`: "LTC through the timecode reader, and MTC
/// (Spec 12) | Art-Net, SDI timecode, the internal clock". Spec 12 §2 — "It
/// comes in through a seam of its own instead, which the engine only reads":
/// "Timecode never paces the screens. The engine reads it and never waits for it".
///
/// A source works on threads of its own and hands what it read over through
/// its mailbox. `start` and `stop` come from the control thread, between ticks,
/// so neither may wait on a device, a process or the system.
public protocol TimecodeSource: AnyObject, Sendable {
    var mailbox: TimecodeMailbox { get }
    var pace: TimecodePace { get }
    func start()
    func stop()
}

/// What makes the source an input names: the process's reader and MIDI
/// input, a test's scripted source, or nil for an input nothing here reads.
public typealias TimecodeSourceMaker = @Sendable (TimecodeInput) -> (any TimecodeSource)?
