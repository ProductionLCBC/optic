import CoreMIDI
import XCTest
import OCore
@testable import OEngine

/// Spec 12 §11, "Reading MTC" — "Each rate through a virtual MIDI source, the two frames made up, a full-frame message, a jump,
/// a stop": over CoreMIDI itself, from a source this test makes. No device is opened. On a Mac whose CoreMIDI doesn't answer,
/// as a runner's may not, it is skipped.
final class MIDIInputsTests: XCTestCase {
    /// A MIDI source of the test's own.
    private final class Player {
        var client = MIDIClientRef(), source = MIDIEndpointRef()
        var id = ""

        init?(_ name: String) {
            guard MIDIClientCreateWithBlock("O test" as CFString, &client, nil) == noErr, client != 0 else { return nil }
            guard make(name) else { return nil }
        }

        func make(_ name: String, id wanted: Int32? = nil) -> Bool {
            guard MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source) == noErr else { return false }
            if let wanted { MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, wanted) }
            var unique: Int32 = 0
            guard MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &unique) == noErr else { return false }
            id = String(unique)
            return true
        }

        func unplug() { MIDIEndpointDispose(source) }

        deinit { MIDIClientDispose(client) }

        /// Words in one event, stamped with a moment of the engine's clock: a source may stamp its messages ahead.
        func send(_ words: [UInt32], at hostNs: Int64) {
            var list = MIDIEventList()
            let packet = MIDIEventListInit(&list, ._1_0)
            let stamp = MIDITimeStamp(Double(hostNs) / HALOutputDevice.hostTicksToNanoseconds)
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, stamp, words.count, words)
            MIDIReceivedEventList(source, &list)
        }

        /// `quarters` quarter-frames of timecode running from `label`, the first at `hostNs`.
        func play(_ label: TimecodeLabel, at rate: TimecodeRate, quarters: Int, from hostNs: Int64) {
            let first = label.count(at: rate), frame = Double(rate.nanoseconds(frames: 1000)) / 1000
            for n in 0..<quarters {
                send([MTCMessages.quarter(TimecodeLabel(count: first + n / 8 * 2, at: rate), n % 8, at: rate)], at: hostNs + Int64(Double(n) * frame / 4))
            }
        }
    }

    private func label(_ text: String) -> TimecodeLabel { TimecodeLabel(text) ?? .zero }

    private func eventually(_ seconds: Double = 5, _ what: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if what() { return true }
            // CoreMIDI tells a process what comes and goes on the run loop its first client was made on: here, perhaps, this one's.
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        return what()
    }

    private func player(_ name: String = "O test timecode") throws -> Player {
        guard let player = Player(name) else { throw XCTSkip("this Mac's CoreMIDI doesn't answer") }
        return player
    }

    func test_theListHasEachSourceAndSaysWhenOneComesOrGoes() throws {
        let player = try player()
        let inputs = MIDIInputs(log: EngineLog(category: "test"))
        XCTAssertEqual(inputs.sources, [], "nothing is asked of CoreMIDI before it is wanted")
        let changes = Counter()
        inputs.watch { changes.add() }
        XCTAssertTrue(eventually { inputs.sources.contains { $0.id == player.id } })
        XCTAssertEqual(inputs.sources.first { $0.id == player.id }?.name, "O test timecode")
        let before = changes.count
        player.unplug()
        XCTAssertTrue(eventually { !inputs.sources.contains { $0.id == player.id } })
        XCTAssertGreaterThan(changes.count, before)
    }

    /// Each rate its messages name, its labels and moments as they were sent, and the label now made up from them.
    func test_eachRateIsReadFromTheSourceTheSettingsName() throws {
        let player = try player(), other = try self.player("O test, another")
        let inputs = MIDIInputs(log: EngineLog(category: "test"))
        for rate in [TimecodeRate.fps24, .fps25, .fps2997Drop, .fps30] {
            let source = inputs.timecode(from: player.id)
            source.start()
            XCTAssertTrue(eventually { source.mailbox.standing == .open }, rate.name)
            let start = label("01:00:59:00"), at = MonotonicClock.now().nanoseconds
            other.play(label("09:00:00:00"), at: rate, quarters: 80, from: at)
            player.play(start, at: rate, quarters: 80, from: at)
            var tracker = TimecodeTracker(pace: source.pace), read = 0
            XCTAssertTrue(eventually {
                while let frame = source.mailbox.take() {
                    _ = tracker.take(frame)
                    XCTAssertEqual(frame.label, TimecodeLabel(count: start.count(at: rate) + 2 * read, at: rate))
                    XCTAssertLessThan(abs(frame.hostNs - at - rate.nanoseconds(frames: 2 * read)), 200_000, rate.name)
                    read += 1
                }
                return read == 10
            }, "\\(rate.name): \\(read) of 10")
            XCTAssertTrue(tracker.isRunning)
            XCTAssertEqual(tracker.reading?.rate, rate)
            XCTAssertEqual(tracker.reading?.label(at: at + rate.nanoseconds(frames: 20) + 5_000_000), TimecodeLabel(count: start.count(at: rate) + 20, at: rate))
            source.stop()
        }
    }

    func test_aFullFrameComesThrough() throws {
        let player = try player()
        let source = MIDIInputs(log: EngineLog(category: "test")).timecode(from: player.id)
        source.start()
        XCTAssertTrue(eventually { source.mailbox.standing == .open })
        player.send(MTCMessages.full(label("02:00:00:00"), at: .fps25), at: MonotonicClock.now().nanoseconds)
        var frame: TimecodeFrame?
        XCTAssertTrue(eventually {
            frame = frame ?? source.mailbox.take()
            return frame != nil
        })
        XCTAssertEqual(frame?.label, label("02:00:00:00"))
        XCTAssertEqual(frame?.isLocate, true)
        source.stop()
    }

    /// Spec 12 §8 — "The input's device goes away | ... The reader opens it again when it returns."
    func test_oneThatGoesAndComesBack() throws {
        let player = try player()
        let inputs = MIDIInputs(log: EngineLog(category: "test"))
        let source = inputs.timecode(from: player.id), id = player.id
        source.start()
        XCTAssertTrue(eventually { source.mailbox.standing == .open })
        player.unplug()
        XCTAssertTrue(eventually { source.mailbox.standing == .absent })
        XCTAssertTrue(player.make("O test timecode", id: Int32(id)))
        XCTAssertEqual(player.id, id)
        XCTAssertTrue(eventually { source.mailbox.standing == .open })
        player.play(label("01:00:00:00"), at: .fps25, quarters: 16, from: MonotonicClock.now().nanoseconds)
        var read = 0
        XCTAssertTrue(eventually {
            while source.mailbox.take() != nil { read += 1 }
            return read == 2
        })
        source.stop()
        // Stopped, it hears nothing more.
        Thread.sleep(forTimeInterval: 0.2)
        player.play(label("01:00:10:00"), at: .fps25, quarters: 16, from: MonotonicClock.now().nanoseconds)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertNil(source.mailbox.take())
    }

    func test_oneThatIsntThere() throws {
        _ = try player()
        let source = MIDIInputs(log: EngineLog(category: "test")).timecode(from: "1")
        XCTAssertEqual(source.mailbox.standing, .opening)
        source.start()
        XCTAssertTrue(eventually { source.mailbox.standing == .absent })
        source.stop()
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }
}
