// OEngine — Spec 4 §13, the soak thresholds as a pure function.

import Foundation

/// Spec 4 §13 — "Soak thresholds (a build fails on any)": the reasons a run
/// fails, each with the number that failed it.
public enum SoakFailure: Equatable, Sendable {
    /// "zero `dropped` or `displayedLate` on SDI over the run"
    case sdiDroppedOrLate(output: Int, count: Int)
    /// As corrected 2026-12-15 — "a display's frames held or lost, taken
    /// together, at or below the expected drift rate for unlocked vsync (about
    /// one per five minutes per display)", with the frames by kind.
    case displayHeldOrLost(output: Int, frames: HeldOrLost, allowed: Int)
    /// As corrected 2026-12-21 — "no tick whose GPU work was still running when
    /// the tick two after it started": the ticks that started so.
    case gpuTwoTicksBehind(ticks: Int)
    /// "zero `textLate` after the first minute"
    case textLateAfterFirstMinute(count: Int)
    /// "zero audio underruns"
    case audioUnderruns(count: Int)
    /// "memory flat to within 5% after the first ten minutes", on the resident
    /// size: "a record without the footprint is judged on resident size as
    /// before" (the black boxes of 2026-11-01 and 2026-11-02).
    case memoryNotFlat(baselineBytes: Int64, peakBytes: Int64)
    /// "judged on the footprint's sliding per-minute median ... against the
    /// median of the first window after minute ten", the footprint less its
    /// graphics-tagged part; the numbers are the two medians.
    case footprintNotFlat(baselineBytes: Int64, peakBytes: Int64)
    /// "and the same rule on the heap's live bytes, where a Swift-side leak
    /// shows first"
    case heapNotFlat(baselineBytes: Int64, peakBytes: Int64)
    /// "zero watchdog recoveries"
    case watchdogRecoveries(count: Int)
}

/// Spec 4 §13 as corrected 2026-12-15 — "A display's frames held or lost are
/// its re-presents and drops, the frames it skipped, and the frames macOS
/// showed late or never", by kind.
public struct HeldOrLost: Equatable, Sendable {
    public var rePresented: Int
    public var dropped: Int
    public var skipped: Int
    public var shownLate: Int
    public var neverShown: Int

    public init(rePresented: Int = 0, dropped: Int = 0, skipped: Int = 0, shownLate: Int = 0, neverShown: Int = 0) {
        self.rePresented = rePresented
        self.dropped = dropped
        self.skipped = skipped
        self.shownLate = shownLate
        self.neverShown = neverShown
    }

    /// "taken together".
    public var total: Int { rePresented + dropped + skipped + shownLate + neverShown }
}

/// Spec 4 §13 — one run's records, as read back from the black box.
public struct SoakRun: Sendable {
    public let tickNanoseconds: Int64
    public let sdiOutputs: Set<Int>
    public let displayOutputs: Set<Int>
    public private(set) var ticks: [TickRecord] = []
    public private(set) var presents: [PresentRecord] = []
    public private(set) var minutes: [MinuteRecord] = []
    /// Spec 4 §13 as corrected 2026-12-15 — the displays' screen records, the changes only.
    public private(set) var screens: [ScreenReport] = []

    public init(tickNanoseconds: Int64, sdiOutputs: [Int], displayOutputs: [Int]) {
        self.tickNanoseconds = tickNanoseconds
        self.sdiOutputs = Set(sdiOutputs)
        self.displayOutputs = Set(displayOutputs)
    }

    public mutating func add(_ record: TickRecord) { ticks.append(record) }
    public mutating func add(_ record: PresentRecord) { presents.append(record) }
    public mutating func add(_ record: MinuteRecord) { minutes.append(record) }
    public mutating func add(_ report: ScreenReport) { screens.append(report) }

    /// Spec 4 §13 as corrected 2026-12-15 — a display's frames held or lost
    /// over the run. A display's drop writes no record of its own: the records
    /// after it carry the sink's total, so the highest total is the count.
    public func heldOrLost(output: Int) -> HeldOrLost {
        var frames = HeldOrLost()
        var drops: Int64 = 0
        for record in presents where record.output == output {
            if record.rePresented { frames.rePresented += 1 }
            frames.skipped += Int(record.refresh?.skipped ?? 0)
            drops = max(drops, record.dropsSinceStart)
        }
        frames.dropped = Int(drops)
        var tracker = ScreenTracker()
        for report in screens where report.output == output { _ = tracker.add(report) }
        frames.shownLate = Int(tracker.shownLate)
        frames.neverShown = Int(tracker.neverShown)
        return frames
    }

    /// The run's length from the tick records' master time.
    public var durationNs: Int64 {
        guard let first = ticks.first?.masterTimeNs, let last = ticks.last?.masterTimeNs else { return 0 }
        return max(0, last - first)
    }
}

public enum SoakThresholds {
    public static let oneMinuteNs: Int64 = 60_000_000_000

    /// Spec 4 §13 — every threshold checked; an empty result is a pass.
    public static func evaluate(_ run: SoakRun) -> [SoakFailure] {
        var failures: [SoakFailure] = []

        // SDI: zero dropped or displayedLate.
        for output in run.sdiOutputs.sorted() {
            let bad = run.presents.filter { $0.output == output && ($0.completion == .dropped || $0.completion == .displayedLate) }.count
            if bad > 0 { failures.append(.sdiDroppedOrLate(output: output, count: bad)) }
        }

        // Displays: frames held or lost, taken together, at or below one per five minutes (§13 as corrected 2026-12-15).
        let minutes = Int(run.durationNs / oneMinuteNs)
        let allowed = max(1, minutes / 5)
        for output in run.displayOutputs.sorted() {
            let frames = run.heldOrLost(output: output)
            if frames.total > allowed { failures.append(.displayHeldOrLost(output: output, frames: frames, allowed: allowed)) }
        }

        // §13 as corrected 2026-12-21 — "no tick whose GPU work was still running when the tick two after it started":
        // that tick started with the GPU two ticks behind. The busy time "is recorded and not judged" (§2).
        let behind = run.ticks.reduce(0) { $0 + ($1.gpuBehind >= 2 ? 1 : 0) }
        if behind > 0 { failures.append(.gpuTwoTicksBehind(ticks: behind)) }

        // textLate after the first minute.
        let start = run.ticks.first?.masterTimeNs ?? 0
        let late = run.ticks.filter { $0.masterTimeNs - start >= oneMinuteNs }.reduce(0) { $0 + Int($1.textLate) }
        if late > 0 { failures.append(.textLateAfterFirstMinute(count: late)) }

        // Audio underruns.
        let underruns = run.minutes.reduce(0) { $0 + $1.audioUnderruns }
        if underruns > 0 { failures.append(.audioUnderruns(count: underruns)) }

        // Memory flat within 5% after the first ten minutes (§13 as corrected on 2026-11-03).
        let settled = run.minutes.filter { $0.minute >= 10 }.sorted { $0.minute < $1.minute }
        if hasFootprint(settled) {
            // "judged on the footprint's sliding per-minute median ... against the median of the first window after minute ten"
            if let medians = slidingMedians(settled.map(\.judgedFootprintBytes), window: medianWindowMinutes),
               Double(medians.peak) > Double(medians.baseline) * 1.05 {
                failures.append(.footprintNotFlat(baselineBytes: medians.baseline, peakBytes: medians.peak))
            }
            // "and the same rule on the heap's live bytes"
            if settled.allSatisfy({ $0.heapLiveBytes > 0 }),
               let medians = slidingMedians(settled.map(\.heapLiveBytes), window: medianWindowMinutes),
               Double(medians.peak) > Double(medians.baseline) * 1.05 {
                failures.append(.heapNotFlat(baselineBytes: medians.baseline, peakBytes: medians.peak))
            }
        } else if let baseline = settled.first?.memoryBytes {
            // "a record without the footprint is judged on resident size as before"
            let peak = settled.map(\.memoryBytes).max() ?? baseline
            if Double(peak) > Double(baseline) * 1.05 { failures.append(.memoryNotFlat(baselineBytes: baseline, peakBytes: peak)) }
        }

        // Watchdog recoveries.
        let recoveries = run.minutes.reduce(0) { $0 + $1.watchdogRecoveries }
        if recoveries > 0 { failures.append(.watchdogRecoveries(count: recoveries)) }

        return failures
    }

    /// Spec 4 §13 — "a five-minute window until the first three-hour record
    /// with the breakdown sets it".
    public static let medianWindowMinutes = 5

    /// True when every settled minute carries the footprint, which the records
    /// written before 2026-11-03 do not.
    public static func hasFootprint(_ minutes: [MinuteRecord]) -> Bool {
        !minutes.isEmpty && minutes.allSatisfy { $0.footprintBytes > 0 }
    }

    /// The sliding per-minute medians of a series: the baseline is the median
    /// of the first window, the peak the highest median of any window. A
    /// series shorter than the window is one window, so it cannot fail.
    public static func slidingMedians(_ series: [Int64], window: Int) -> (baseline: Int64, peak: Int64)? {
        guard !series.isEmpty else { return nil }
        let width = max(1, min(window, series.count))
        var medians: [Int64] = []
        for end in (width - 1)..<series.count {
            medians.append(median(Array(series[(end - width + 1)...end])))
        }
        guard let baseline = medians.first, let peak = medians.max() else { return nil }
        return (baseline, peak)
    }

    static func median(_ values: [Int64]) -> Int64 {
        let sorted = values.sorted()
        let count = sorted.count
        return count % 2 == 1 ? sorted[count / 2] : (sorted[count / 2 - 1] + sorted[count / 2]) / 2
    }
}
