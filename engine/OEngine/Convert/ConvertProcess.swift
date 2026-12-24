// OEngine — Spec 13 §6, the helper started, told and seen out with the system's own calls.

import Darwin
import Foundation

/// Spec 13 §6 — the live `MediaConverting`: `oengine convert`, "its own
/// program again", one process for each file. "A codec that crashes ends the
/// helper and never the engine."
public struct ConvertProcess: MediaConverting {
    /// The program started; the engine's own unless a test names one.
    public var executable: URL
    let log: EngineLog?

    public init(executable: URL? = nil, log: EngineLog? = nil) {
        self.executable = executable ?? Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "oengine")
        self.log = log
    }

    public func start(_ source: URL, to destination: URL, told: @escaping @Sendable (ConversionNews) -> Void) -> (any ConversionRun)? {
        var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1]
        guard pipe(&input) == 0 else { return failed("no pipe, \(errno)") }
        guard pipe(&output) == 0 else {
            input.forEach { close($0) }
            return failed("no pipe, \(errno)")
        }
        // Nothing else this process starts may hold them: the helper reads its input's closing as the engine going.
        for end in input + output { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        // A helper that has gone is an error to read, never a signal that ends the engine; and saying `pause` never waits.
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(input[1], F_SETFL, O_NONBLOCK)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        // What a codec prints goes where the engine's own does, its console log.
        posix_spawn_file_actions_addinherit_np(&actions, 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Every descriptor but those three closed, every signal at its default and none blocked.
        posix_spawnattr_setflags(&attributes, Int16(truncatingIfNeeded: POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var defaults = sigset_t(), unblocked = sigset_t()
        sigfillset(&defaults)
        sigemptyset(&unblocked)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &unblocked)

        let words = [executable.path, "convert", source.path, destination.path]
        var argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) }
        argv.append(nil)
        defer { for word in argv { free(word) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable.path, &actions, &attributes, &argv, environ)
        close(input[0])
        close(output[1])
        guard code == 0 else {
            close(input[1])
            close(output[0])
            return failed("\(executable.path) didn't start, \(code)")
        }
        let run = Run(pid: pid, input: input[1], output: output[0], told: told)
        run.follow()
        return run
    }

    private func failed(_ why: String) -> (any ConversionRun)? {
        log?.error("oengine convert: \(why)")
        return nil
    }

    final class Run: ConversionRun, @unchecked Sendable {
        let pid: pid_t
        private let output: Int32
        private let told: @Sendable (ConversionNews) -> Void
        private let lock = NSLock()
        /// The pipe the helper reads, -1 once closed.
        private var input: Int32
        /// Whether the process has been waited for: its number may then be another's.
        private var gone = false
        /// Whether how it ended has been told: once, whoever knows it first.
        private var toldEnd = false

        /// How long a helper told to end may take before it is made to.
        static let patience: TimeInterval = 2.5
        /// And after that, before it is given up: a process held inside the system, by a volume that has gone, can't be ended
        /// until that lets it go, and the files behind it don't wait for that.
        static let lastPatience: TimeInterval = 5

        init(pid: pid_t, input: Int32, output: Int32, told: @escaping @Sendable (ConversionNews) -> Void) {
            self.pid = pid
            self.input = input
            self.output = output
            self.told = told
        }

        func pause() { say("pause\n") }
        func resume() { say("resume\n") }

        func end() {
            lock.lock()
            let closing = input
            input = -1
            lock.unlock()
            guard closing >= 0 else { return }
            close(closing)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.patience) { [self] in stop() }
        }

        private func say(_ line: String) {
            lock.lock()
            defer { lock.unlock() }
            guard input >= 0 else { return }
            let bytes = Array(line.utf8)
            _ = Darwin.write(input, bytes, bytes.count)
        }

        private func stop() {
            lock.lock()
            let there = !gone
            if there { kill(pid, SIGKILL) }
            lock.unlock()
            guard there else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.lastPatience) { [self] in tellEnd(.failed("the helper couldn't be ended")) }
        }

        private func tellEnd(_ news: ConversionNews) {
            lock.lock()
            let first = !toldEnd
            toldEnd = true
            lock.unlock()
            if first { told(news) }
        }

        /// Reads its lines on a thread of its own until it closes them, sees it out, and tells how it ended.
        func follow() {
            let thread = Thread { [self] in
                var last: ConvertCommand.Line?
                var pending = Data()
                var chunk = [UInt8](repeating: 0, count: 4096)
                while true {
                    let n = read(output, &chunk, chunk.count)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { break }
                    pending.append(contentsOf: chunk[0..<n])
                    while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                        let line = pending[pending.startIndex..<end]
                        pending = Data(pending[(end + 1)...])
                        guard let said = try? JSONDecoder().decode(ConvertCommand.Line.self, from: line) else { continue }
                        last = said
                        if case .progress(let share) = said { told(.progress(min(1, max(0, share)))) }
                    }
                    // No line of its is this long: it isn't the helper talking.
                    if pending.count > 65_536 { pending.removeAll() }
                }
                close(output)
                end()
                let status = reap()
                switch last {
                case .done(let result)? where status == 0: tellEnd(.done(result))
                case .failed(let why)?: tellEnd(.failed(why))
                default: tellEnd(.failed(status & 0x7f == 0 ? "the helper ended with status \((status >> 8) & 0xff)" : "the helper ended by signal \(status & 0x7f)"))
                }
            }
            thread.name = "o.convert.follow"
            thread.start()
        }

        /// The process's status, once it has ended.
        private func reap() -> Int32 {
            var status: Int32 = 0
            while true {
                lock.lock()
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid || (result == -1 && errno != EINTR) {
                    gone = true
                    lock.unlock()
                    return result == pid ? status : 0xff00
                }
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }
}
