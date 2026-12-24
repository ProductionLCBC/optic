// OEngine — Spec 13 §6, `oengine convert`: the helper, one process for one file.

import Darwin
import Foundation

/// Spec 13 §6 — the helper's side of its two pipes. It is told `pause`,
/// `resume` and `end` on its standard input, a line each, and that input
/// closing is the engine going: "the helper sees it go, paused or not, and
/// ends too". It says what it has done on its standard output, a line of JSON
/// each: `{"progress":0.42}` at most four times a second, then
/// `{"done":{"frames":750,"silenceMs":0}}` or `{"failed":"…"}`.
public enum ConvertCommand {
    enum Line: Codable, Equatable {
        case progress(Double)
        case done(ConversionResult)
        case failed(String)

        private enum CodingKeys: String, CodingKey { case progress, done, failed }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let result = try c.decodeIfPresent(ConversionResult.self, forKey: .done) {
                self = .done(result)
            } else if let why = try c.decodeIfPresent(String.self, forKey: .failed) {
                self = .failed(why)
            } else {
                self = .progress(try c.decode(Double.self, forKey: .progress))
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .progress(let share): try c.encode(share, forKey: .progress)
            case .done(let result): try c.encode(result, forKey: .done)
            case .failed(let why): try c.encode(why, forKey: .failed)
            }
        }
    }

    /// Spec 13 §8 — "Progress is sent at most four times a second."
    static let interval: TimeInterval = 0.25
    /// How long a conversion that has been told to end may take over it: a codec that never answers is left behind.
    static let patience: TimeInterval = 1.5

    /// `oengine convert SOURCE DESTINATION`: 0 once the new file is there and has passed its check.
    static func run(_ source: URL, to destination: URL) -> Int32 {
        // The engine may go between one line and the next: that is read from the input, never died of.
        signal(SIGPIPE, SIG_IGN)
        // Spec 13 §6 — "At background priority macOS gives the helper what the show leaves."
        setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG)
        let gate = ConversionGate()
        let output = Output()
        listen(gate) {
            // Told to end, or alone: the conversion stops at its next frame and removes its file. One that is stuck doesn't.
            Thread.sleep(forTimeInterval: patience)
            try? FileManager.default.removeItem(at: destination)
            _exit(1)
        }
        do {
            let result = try FileConverter(source: source, destination: destination, gate: gate, progress: output.progress).run()
            output.say(.done(result))
            return 0
        } catch {
            output.say(.failed("\(error)"))
            return 1
        }
    }

    /// Reads the input on a thread of its own, so it is heard while the conversion is paused.
    private static func listen(_ gate: ConversionGate, ending: @escaping @Sendable () -> Void) {
        let thread = Thread {
            while let line = readLine() {
                switch line {
                case "pause": gate.pause()
                case "resume": gate.resume()
                case "end":
                    gate.end()
                    return ending()
                default: break
                }
            }
            gate.end()
            ending()
        }
        thread.name = "o.convert.listen"
        thread.start()
    }

    /// The lines on the standard output, whole ones, from whichever thread has something to say.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var last = -Double.infinity

        func progress(_ share: Double) {
            lock.lock()
            defer { lock.unlock() }
            // Never the wall clock, which may be set back: silence is taken for stuck.
            let now = ProcessInfo.processInfo.systemUptime
            guard now - last >= ConvertCommand.interval else { return }
            last = now
            write(.progress((share * 10_000).rounded() / 10_000))
        }

        func say(_ line: Line) {
            lock.lock()
            defer { lock.unlock() }
            write(line)
        }

        private func write(_ line: Line) {
            guard var data = try? JSONEncoder().encode(line) else { return }
            data.append(UInt8(ascii: "\n"))
            data.withUnsafeBytes { bytes in
                var at = 0
                while at < bytes.count {
                    let n = Darwin.write(STDOUT_FILENO, bytes.baseAddress?.advanced(by: at), bytes.count - at)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { return }
                    at += n
                }
            }
        }
    }
}
