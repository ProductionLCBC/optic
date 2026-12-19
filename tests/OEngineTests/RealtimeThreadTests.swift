import Foundation
import XCTest
import Synchronization
@testable import OEngine

/// Spec 4 §3 as corrected 2026-12-19 — the render thread, the master clock and each display sink run "real-time
/// (time-constraint policy)". On the dev Mac with every core busy, a user-interactive thread woke up to 14.8 ms late
/// where a real-time one woke within 0.01 ms (Area 21's stop).
final class RealtimeThreadTests: XCTestCase {
    /// A thread made by `RealtimeThread.spawn` reads back the time-constraint policy it asked for: the period given,
    /// a quarter of it to compute and half of it as the constraint.
    func test_aSpawnedThreadRunsUnderTheTimeConstraintPolicy() throws {
        let period: Int64 = 16_666_667
        let reading = Mutex<RealtimeThread.Policy?>(nil)
        let name = Mutex<String?>(nil)
        let done = DispatchSemaphore(value: 0)
        RealtimeThread.spawn(name: "o.engine.test.realtime", periodNs: period) {
            reading.withLock { $0 = RealtimeThread.currentPolicy() }
            name.withLock { $0 = Thread.current.name }
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        let policy = try XCTUnwrap(reading.withLock { $0 }, "the thread is not under the time-constraint policy")
        XCTAssertEqual(Double(policy.periodNs), Double(period), accuracy: Double(period) * 0.01)
        XCTAssertEqual(Double(policy.computationNs), Double(period / 4), accuracy: Double(period) * 0.01)
        XCTAssertEqual(Double(policy.constraintNs), Double(period / 2), accuracy: Double(period) * 0.01)
        XCTAssertEqual(name.withLock { $0 }, "o.engine.test.realtime")
    }

    /// The reading tells the two apart: an ordinary user-interactive thread, as the display sinks' were, has no such
    /// policy.
    func test_anOrdinaryThreadIsNotRealTime() {
        let reading = Mutex<RealtimeThread.Policy?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            reading.withLock { $0 = RealtimeThread.currentPolicy() }
            done.signal()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
        XCTAssertNil(reading.withLock { $0 })
    }

    /// Spec 4 §3's rows, checked where the threads are made, since a display link needs a screen and a test opens
    /// none: every thread the engine names for the render thread, the master clock or a display sink is made by
    /// `RealtimeThread.spawn`, and none is named any other way.
    func test_theRenderClockAndDisplaySinkThreadsAreMadeRealTime() throws {
        let root = EngineFixtures.repoRoot.appendingPathComponent("engine/OEngine")
        let names = ["o.engine.render\"", "o.engine.clock.", "o.engine.sink.display."]
        var spawned: [String] = []
        var otherwise: [String] = []
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                for name in names {
                    if trimmed.contains("RealtimeThread.spawn(name: \"" + name) {
                        spawned.append(url.lastPathComponent)
                    } else if trimmed.contains(".name = \"" + name) {
                        // A thread named by hand, as they all were before 2026-12-19, its priority its own choice.
                        otherwise.append(url.lastPathComponent + ": " + trimmed)
                    }
                }
            }
        }
        XCTAssertEqual(otherwise, [], "a render, clock or display sink thread named outside RealtimeThread.spawn")
        XCTAssertEqual(Set(spawned), ["TickScheduler.swift", "DisplayLinkClock.swift", "DeckLinkSink.swift", "DisplaySink.swift"])
        XCTAssertEqual(spawned.count, 5, "the render thread, three clocks and the display sink")
    }
}
