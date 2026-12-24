import Foundation
import OCore
@testable import OEngine

/// Spec 13 §12 — "The helper is behind a seam, so the import's tests run
/// without a codec": a converter whose conversions finish at once, fail, or
/// wait to be told, and which records what it was asked.
final class FakeConverter: MediaConverting, @unchecked Sendable {
    enum Behavior {
        /// Done at once, its file the original's text with `CONVERTED ` before it.
        case finish
        case fail
        /// Under way until the test says.
        case hold
        /// It doesn't start.
        case refuse
    }

    private let lock = NSLock()
    private var next = Behavior.finish
    private var started: [Run] = []

    var behavior: Behavior {
        get { lock.lock(); defer { lock.unlock() }; return next }
        set { lock.lock(); next = newValue; lock.unlock() }
    }

    /// Every conversion started, in order.
    var runs: [Run] {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    /// The files converted, by name.
    var sources: [String] { runs.map(\.source.lastPathComponent) }

    func start(_ source: URL, to destination: URL, told: @escaping @Sendable (ConversionNews) -> Void) -> (any ConversionRun)? {
        let run = Run(source: source, destination: destination, told: told)
        lock.lock()
        let behavior = next
        if case .refuse = behavior {} else { started.append(run) }
        lock.unlock()
        switch behavior {
        case .finish: run.finish()
        case .fail: run.fail("made to fail")
        case .hold: break
        case .refuse: return nil
        }
        return run
    }

    final class Run: ConversionRun, @unchecked Sendable {
        let source: URL
        let destination: URL
        private let told: @Sendable (ConversionNews) -> Void
        private let lock = NSLock()
        private var said: [String] = []
        private var over = false
        /// Whether `end` is answered: a hung helper's isn't, until it is made to.
        var answersEnd = true

        init(source: URL, destination: URL, told: @escaping @Sendable (ConversionNews) -> Void) {
            self.source = source
            self.destination = destination
            self.told = told
        }

        /// What it was told, in order.
        var calls: [String] {
            lock.lock()
            defer { lock.unlock() }
            return said
        }

        private func note(_ call: String) {
            lock.lock()
            said.append(call)
            lock.unlock()
        }

        private func end(_ news: ConversionNews) {
            lock.lock()
            let first = !over
            over = true
            lock.unlock()
            if first { told(news) }
        }

        func pause() { note("pause") }
        func resume() { note("resume") }

        func end() {
            note("end")
            try? FileManager.default.removeItem(at: destination)
            if answersEnd { end(.failed("ended")) }
        }

        func progress(_ share: Double) { told(.progress(share)) }

        /// The bytes a conversion of `source` makes.
        static func made(of text: String) -> String { "CONVERTED " + text }

        func finish(silenceMs: Int = 0) {
            let text = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
            try? Data(Self.made(of: text).utf8).write(to: destination)
            finished(silenceMs: silenceMs)
        }

        /// Done, with whatever the test wrote at the destination.
        func finished(silenceMs: Int = 0) { end(.done(ConversionResult(frames: 300, silenceMs: silenceMs))) }

        /// Done, with these bytes, whatever has become of the original.
        func finished(text: String) {
            try? Data(text.utf8).write(to: destination)
            finished()
        }

        func fail(_ why: String) {
            // Part of a file, as a helper that crashed leaves it.
            try? Data("PART".utf8).write(to: destination)
            end(.failed(why))
        }
    }
}
