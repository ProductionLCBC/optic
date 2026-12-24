// OEngine — Spec 12 §3, "MTC": the MIDI sources of this Mac, and the one whose timecode the engine reads.

import CoreMIDI
import Foundation
import OCore

/// Spec 12 §3 — this Mac's MIDI sources, as CoreMIDI has them: listed for the
/// `devices` query (Spec 10 §3), and one listened to while this Mac's timecode
/// input is MTC.
///
/// CoreMIDI is another process, and a call to it can take as long as that
/// process does. Every call is made on a thread of this object's own, so a
/// CoreMIDI that doesn't answer holds up the list and nothing else: `sources`
/// answers at once with what was last read. The thread runs a run loop, since
/// CoreMIDI says what comes and goes on the one its first client was made on.
public final class MIDIInputs: @unchecked Sendable {
    private let thread = MIDIThread()
    private let log: EngineLog
    private let lock = NSLock()
    private var kept: [DetectedMIDISource] = []

    // The thread's own.
    private var client = MIDIClientRef()
    private var isWaiting = false
    private var onChange: (@Sendable () -> Void)?
    private var listeners: [ObjectIdentifier: MTCSource] = [:]

    public init(log: EngineLog) {
        self.log = log
    }

    /// The sources there are now, by CoreMIDI's names, as they were last read.
    public var sources: [DetectedMIDISource] {
        lock.lock()
        defer { lock.unlock() }
        return kept
    }

    /// Spec 10 §3, the `devices` topic — reads the sources, and again whenever one comes or goes; `onChange` follows each
    /// change, on this object's thread. For the process's life.
    public func watch(_ onChange: @escaping @Sendable () -> Void) {
        thread.run {
            self.onChange = onChange
            self.look()
        }
    }

    /// Spec 4 §14 — the source that reads the MTC of the MIDI source with this unique id.
    public func timecode(from id: String) -> any TimecodeSource {
        MTCSource(id: id, inputs: self)
    }

    fileprivate func open(_ source: MTCSource) {
        thread.run {
            self.listeners[ObjectIdentifier(source)] = source
            self.look()
        }
    }

    fileprivate func close(_ source: MTCSource) {
        thread.run {
            self.listeners[ObjectIdentifier(source)] = nil
            source.disconnect()
        }
    }

    // MARK: - On the thread

    /// The sources as they are now: the list kept, and each listener connected to its own or told it isn't there.
    private func look() {
        guard openClient() else {
            for source in listeners.values { source.lost() }
            return
        }
        var found: [(source: DetectedMIDISource, endpoint: MIDIEndpointRef)] = []
        for n in 0..<MIDIGetNumberOfSources() {
            let endpoint = MIDIGetSource(n)
            guard endpoint != 0, Self.number(endpoint, kMIDIPropertyOffline) != 1, let id = Self.number(endpoint, kMIDIPropertyUniqueID) else { continue }
            found.append((DetectedMIDISource(id: String(id), name: Self.name(endpoint)), endpoint))
        }
        for source in listeners.values {
            guard let its = found.first(where: { $0.source.id == source.id }) else {
                if source.lost() { log.info("timecode: the MIDI source \(source.id) isn't there") }
                continue
            }
            if source.connect(to: its.endpoint, client: client) { log.info("timecode: listens for MTC from \(its.source.name)") }
        }
        let list = found.map(\.source)
        lock.lock()
        let changed = kept != list
        kept = list
        lock.unlock()
        if changed { onChange?() }
    }

    /// CoreMIDI told this process something changed: many times at once when a device comes, looked at once.
    private func changed() {
        thread.run {
            guard !self.isWaiting else { return }
            self.isWaiting = true
            self.thread.run(after: 0.1) {
                self.isWaiting = false
                self.look()
            }
        }
    }

    /// The process's one MIDI client, made at the first look; tried again every five seconds while something waits for it.
    private func openClient() -> Bool {
        guard client == 0 else { return true }
        var made = MIDIClientRef()
        let status = MIDIClientCreateWithBlock("Project O" as CFString, &made) { [weak self] _ in self?.changed() }
        guard status == noErr, made != 0 else {
            log.warning("CoreMIDI didn't open: \(status)")
            thread.run(after: 5) { [weak self] in self?.look() }
            return false
        }
        client = made
        return true
    }

    private static func number(_ object: MIDIObjectRef, _ property: CFString) -> Int32? {
        var value: Int32 = 0
        return MIDIObjectGetIntegerProperty(object, property, &value) == noErr ? value : nil
    }

    private static func name(_ object: MIDIObjectRef) -> String {
        for property in [kMIDIPropertyDisplayName, kMIDIPropertyName] {
            var value: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(object, property, &value) == noErr, let name = value?.takeRetainedValue() as String?, !name.isEmpty { return name }
        }
        return ""
    }
}

/// A thread with a run loop of its own, which runs what it is given in order.
private final class MIDIThread: @unchecked Sendable {
    private let loop: CFRunLoop

    init() {
        let ready = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var made: CFRunLoop?
        let thread = Thread {
            made = CFRunLoopGetCurrent()
            // Something to wait on, or the loop would end at once.
            var nothing = CFRunLoopSourceContext()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFRunLoopSourceCreate(nil, 0, &nothing), .commonModes)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "o.engine.midi"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
        loop = made ?? CFRunLoopGetMain()
    }

    deinit { CFRunLoopStop(loop) }

    func run(_ work: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(loop)
    }

    func run(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) { [weak self] in self?.run(work) }
    }
}

/// Spec 12 §3 — "The engine reads MTC itself, through CoreMIDI: the MIDI
/// source the settings name, by its unique id." Spec 4 §3 — "CoreMIDI's own
/// thread, reading MIDI timecode, handing readings over through a mailbox the
/// control thread reads."
///
/// `start` and `stop` only ask: the connecting is done on the inputs' thread.
/// A source that comes back is listened to again (Spec 12 §8).
final class MTCSource: TimecodeSource, @unchecked Sendable {
    let id: String
    let mailbox = TimecodeMailbox()
    let pace = TimecodePace.mtc
    private let inputs: MIDIInputs
    // The inputs' thread's own.
    private var port = MIDIPortRef()
    private var connected = MIDIEndpointRef()

    init(id: String, inputs: MIDIInputs) {
        self.id = id
        self.inputs = inputs
    }

    func start() { inputs.open(self) }
    func stop() { inputs.close(self) }

    /// True when this connected it: it wasn't already.
    fileprivate func connect(to endpoint: MIDIEndpointRef, client: MIDIClientRef) -> Bool {
        guard connected != endpoint else { return false }
        disconnect()
        let ear = Ear(mailbox: mailbox)
        var made = MIDIPortRef()
        guard MIDIInputPortCreateWithProtocol(client, "Timecode" as CFString, ._1_0, &made, { list, _ in ear.hear(list) }) == noErr else {
            mailbox.post(standing: .absent)
            return false
        }
        guard MIDIPortConnectSource(made, endpoint, nil) == noErr else {
            MIDIPortDispose(made)
            mailbox.post(standing: .absent)
            return false
        }
        (port, connected) = (made, endpoint)
        mailbox.post(standing: .open)
        return true
    }

    /// Its source isn't there. True when it was, or nothing was said of it yet.
    @discardableResult
    fileprivate func lost() -> Bool {
        let was = mailbox.standing
        disconnect()
        mailbox.post(standing: .absent)
        return was != .absent
    }

    fileprivate func disconnect() {
        if port != 0 { MIDIPortDispose(port) }
        (port, connected) = (0, 0)
    }

    /// What CoreMIDI's thread has: a reader of its own for each connection, so a new one starts with nothing half read. It
    /// asks for no memory, takes no lock and waits for nothing.
    private final class Ear: @unchecked Sendable {
        private let mailbox: TimecodeMailbox
        private var reader = MTCReader()
        /// CoreMIDI's moments are the Mac's own ticks; the engine's are nanoseconds (Spec 4 §2).
        private let ticks = HALOutputDevice.hostTicksToNanoseconds

        init(mailbox: TimecodeMailbox) {
            self.mailbox = mailbox
        }

        func hear(_ list: UnsafePointer<MIDIEventList>) {
            for packet in list.unsafeSequence() {
                // Its own moment, or none for "now" (CoreMIDI's own rule).
                let stamp = packet.pointee.timeStamp
                let at = stamp == 0 ? MonotonicClock.now().nanoseconds : Int64(Double(stamp) * ticks)
                for word in packet.words() {
                    if let frame = reader.take(word, at: at) { mailbox.post(frame) }
                }
            }
        }
    }
}
