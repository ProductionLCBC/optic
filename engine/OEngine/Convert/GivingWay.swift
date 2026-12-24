// OEngine — Spec 13 §6, when the converter gives way to the show.

import Foundation

/// Spec 13 §6 — what says the show needs the Mac to itself, read from "the
/// counters the engine already keeps". The counts are since the engine
/// started; the rest is how things are now.
public struct ShowStrain: Equatable, Sendable {
    /// "a tick the render thread missed".
    public var missedTicks: Int64
    /// "a tick that started with the GPU behind (Spec 4 §4)": whether the last one did.
    public var gpuBehind: Bool
    /// "a late video frame, counted as a repeat (Spec 4 §6)".
    public var lateFrames: Int64
    /// "an audio underrun", in samples.
    public var underruns: Int64
    /// "the system's memory warning, or serious heat".
    public var memory: MemoryPressureLevel
    public var heat: ThermalLevel

    public init(missedTicks: Int64 = 0, gpuBehind: Bool = false, lateFrames: Int64 = 0, underruns: Int64 = 0,
                memory: MemoryPressureLevel = .normal, heat: ThermalLevel = .nominal) {
        self.missedTicks = missedTicks
        self.gpuBehind = gpuBehind
        self.lateFrames = lateFrames
        self.underruns = underruns
        self.memory = memory
        self.heat = heat
    }
}

/// Spec 13 §6 — "It gives way. The engine tells the helper to pause at the
/// first of these, and to go on after five seconds without one." Looked at
/// every tick by the control thread while a file converts.
struct GivingWay: Equatable {
    static let clearNanoseconds: Int64 = 5_000_000_000

    private var last: ShowStrain?
    /// The missed ticks both of the last two looks had: one look can catch a tick reached and not counted yet.
    private var missed: Int64?
    private var lastSign: MonotonicTime?
    private(set) var isPaused = false
    /// The signs since it was last asked for, for the log.
    private(set) var signs: [String] = []

    /// Nothing converts: what happens to the show meanwhile is no sign for the next file.
    mutating func rest() {
        last = nil
        missed = nil
    }

    /// One look; whether the helper is to be paused now.
    mutating func look(_ strain: ShowStrain, at now: MonotonicTime) -> Bool {
        var found: [String] = []
        if let last {
            let both = min(strain.missedTicks, last.missedTicks)
            if let missed, both > missed { found.append("a missed tick") }
            missed = both
            if strain.lateFrames > last.lateFrames { found.append("a late frame") }
            if strain.underruns > last.underruns { found.append("an audio underrun") }
        }
        if strain.gpuBehind { found.append("the GPU behind") }
        if strain.memory == .warning || strain.memory == .critical { found.append("the system's memory warning") }
        if strain.heat == .serious || strain.heat == .critical { found.append("heat") }
        last = strain
        if !found.isEmpty {
            lastSign = now
            if !isPaused { signs = found }
            isPaused = true
        } else if isPaused, let lastSign, now.nanoseconds - lastSign.nanoseconds >= Self.clearNanoseconds {
            isPaused = false
        }
        return isPaused
    }
}
