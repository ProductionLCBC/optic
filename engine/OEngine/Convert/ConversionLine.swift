// OEngine — Spec 13 §5 and §6, the files that need converting, in line, and the one being converted.

import Foundation
import OCore

/// One file that is to be converted.
struct ConversionItem: Sendable {
    enum Work: Sendable {
        /// Spec 13 §5 — an import. `playable` is whether Spec 8 §3 takes the file as it is; `format` names it where not.
        case importing(subfolder: String, staged: Bool, playable: Bool, format: String?)
        /// Spec 13 §7 — `media optimize`, with the source that asked.
        case optimizing(source: CommandSource)
    }

    var job: String
    /// The file as the job's events name it.
    var file: String
    /// Its id, and its size and date when it was hashed.
    var id: String
    var url: URL
    var stat: MediaFileStat
    var reasons: [OptimizeReason]
    var work: Work
    /// Its place in the line, given when it joins.
    var number = 0

    var op: String {
        if case .optimizing = work { return "optimize" }
        return "import"
    }

    /// Whether `media original` can bring it in as it is.
    var playable: Bool {
        if case .importing(_, _, let playable, _) = work { return playable }
        return false
    }
}

/// Spec 13 §5 — "One at a time. Files that need converting wait in line, in
/// the order they came." The line itself: which file is next, how the one
/// being converted is doing, and why it is being ended. Behind a lock, since
/// the media worker, the control thread and the helper's own thread each have
/// a part in it; nothing here waits for anything.
final class ConversionLine: @unchecked Sendable {
    /// Why a conversion under way was ended before it was done.
    enum Verdict: Equatable, Sendable {
        /// `media cancel`.
        case canceled
        /// `media original`.
        case original
        /// Spec 13 §5 — "makes no progress for thirty seconds while it isn't paused".
        case stuck
        /// Spec 13 §5 — "A disk that would be left with under 1 GB stops it with `diskFull`".
        case diskFull
        /// The engine is stopping: "The import is lost, as an import is today".
        case stopping
    }

    /// What tending the conversion changed.
    enum Change: Equatable, Sendable {
        case paused
        case resumed
        case stuck
    }

    private struct Running {
        var item: ConversionItem
        var run: (any ConversionRun)?
        var verdict: Verdict?
        var share = 0.0
        /// How long it has been converting, pauses left out, as the control thread has counted it.
        var spent = 0.0
        var paused = false
        var tended: MonotonicTime?
        /// Whether it has said anything since it was last looked at, and since when it hasn't.
        var heard = true
        var quietSince: MonotonicTime?
    }

    /// Spec 13 §5 — thirty seconds.
    static let patience = 30.0

    private let lock = NSLock()
    private var waiting: [ConversionItem] = []
    private var running: Running?
    private var joined = 0
    private var closed = false

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func join(_ item: ConversionItem) {
        locked {
            joined += 1
            var item = item
            item.number = joined
            waiting.append(item)
        }
    }

    /// The next file to convert, which is then the one being converted; nil while there is one, and when none waits.
    func next() -> ConversionItem? {
        locked {
            guard running == nil, !closed, !waiting.isEmpty else { return nil }
            let item = waiting.removeFirst()
            running = Running(item: item)
            return item
        }
    }

    /// The helper has started, or finished at once: whatever was asked meanwhile is passed on.
    func started(_ run: any ConversionRun, number: Int) {
        locked {
            guard var r = running, r.item.number == number else { return }
            r.run = run
            running = r
            if r.paused { run.pause() }
            if r.verdict != nil || closed { run.end() }
        }
    }

    /// The one being converted has ended: how it was ended, if it was, and how long it took.
    func finish(_ number: Int) -> (verdict: Verdict?, spent: Double) {
        locked {
            guard let was = running, was.item.number == number else { return (nil, 0) }
            running = nil
            return (was.verdict, was.spent)
        }
    }

    // MARK: - While it converts

    var isConverting: Bool { locked { running != nil } }

    /// Spec 13 §8 — how the one being converted is doing, as its `converting` event says it.
    struct Standing: Equatable, Sendable {
        var share: Double
        var secondsLeft: Int?
        var paused: Bool
    }

    /// The helper said how far it is. `say` is told how it stands, within the
    /// lock, so nothing is said of one that is being ended or has ended.
    func progressed(_ share: Double, number: Int, say: (Standing) -> Void) {
        locked {
            guard var r = running, r.item.number == number, r.verdict == nil else { return }
            r.share = max(r.share, share)
            r.heard = true
            running = r
            say(Self.standing(r))
        }
    }

    private static func standing(_ r: Running) -> Standing {
        // Known once there is enough of it done to say: at its own pace so far, pauses left out.
        let known = r.spent >= 2 && r.share >= 0.01
        return Standing(share: r.share, secondsLeft: known ? Int((r.spent * (1 - r.share) / r.share).rounded(.up)) : nil, paused: r.paused)
    }

    /// Spec 13 §6 — the control thread's look, every tick: the conversion is
    /// paused or let go on, its time counted, and one that has said nothing for
    /// thirty seconds of it ended. `say` is told what changed, within the lock.
    func tend(paused: Bool, now: MonotonicTime, say: (ConversionItem, Change, Standing) -> Void) {
        locked {
            guard var r = running, r.verdict == nil else { return }
            var change: Change?
            if !r.paused, let last = r.tended { r.spent += Double(max(0, now.nanoseconds - last.nanoseconds)) / 1e9 }
            r.tended = now
            if paused != r.paused {
                r.paused = paused
                if paused { r.run?.pause() } else { r.run?.resume() }
                change = paused ? .paused : .resumed
            }
            if r.heard || r.paused || r.quietSince == nil {
                r.heard = false
                r.quietSince = now
            } else if let since = r.quietSince, Double(now.nanoseconds - since.nanoseconds) / 1e9 >= Self.patience {
                r.verdict = .stuck
                r.run?.end()
                change = .stuck
            }
            running = r
            if let change { say(r.item, change, Self.standing(r)) }
        }
    }

    // MARK: - What is asked of it

    /// The files of a job still waiting or converting, or the one `file` names.
    func items(job: String, file: String?) -> [ConversionItem] {
        locked {
            let all = (running.map { $0.verdict == nil ? [$0.item] : [] } ?? []) + waiting
            return all.filter { $0.job == job && (file == nil || $0.file == file) }
        }
    }

    /// Whether an item's Optimize waits or converts: a second would only make the same file again.
    func isOptimizing(_ id: String) -> Bool {
        locked {
            func same(_ item: ConversionItem) -> Bool {
                if case .optimizing = item.work { return item.id == id }
                return false
            }
            return waiting.contains(where: same) || running.map { $0.verdict == nil && same($0.item) } == true
        }
    }

    /// Takes these files out of the line: the ones that waited are given back,
    /// and the one being converted is ended, `verdict` saying why when it has.
    func stop(_ verdict: Verdict, job: String, file: String?, where wanted: (ConversionItem) -> Bool = { _ in true })
        -> (waited: [ConversionItem], converting: ConversionItem?) {
        locked {
            func matches(_ item: ConversionItem) -> Bool { item.job == job && (file == nil || item.file == file) && wanted(item) }
            var ended: ConversionItem?
            if var r = running, r.verdict == nil, matches(r.item) {
                r.verdict = verdict
                running = r
                r.run?.end()
                ended = r.item
            }
            let out = waiting.filter(matches)
            waiting.removeAll(where: matches)
            return (out, ended)
        }
    }

    /// Ends the one being converted for a reason of the engine's own.
    func stop(_ verdict: Verdict, number: Int) {
        locked {
            guard var r = running, r.item.number == number, r.verdict == nil else { return }
            r.verdict = verdict
            running = r
            r.run?.end()
        }
    }

    /// Takes out the waiting imports of a file that has come in: they have nothing to wait for.
    func take(id: String) -> [ConversionItem] {
        locked {
            func same(_ item: ConversionItem) -> Bool {
                if case .importing = item.work { return item.id == id }
                return false
            }
            let out = waiting.filter(same)
            waiting.removeAll(where: same)
            return out
        }
    }

    /// What puts a converted file in the library, done only while the engine
    /// isn't stopping; false, and not done, once it is.
    func whileOpen(_ work: () -> Void) -> Bool {
        locked {
            if !closed { work() }
            return !closed
        }
    }

    /// The engine is stopping: nothing more is converted.
    func close() {
        locked {
            closed = true
            waiting.removeAll()
            guard var r = running else { return }
            r.verdict = .stopping
            running = r
            r.run?.end()
        }
    }
}
