import AppKit
import XCTest
import OCore
@testable import OApp
@testable import OAppUI

/// The engine's timecode as the view tests feed it: the `timecode` topic, a file that follows on channel 1, and a machine
/// with an input.
@MainActor
extension DropsViewTests.Rig {
    static let ltc: JSONValue = .object(["kind": .string("ltc"), "device": .string("AppleUSBAudioEngine:Focusrite:2i2"), "channel": .number(2)])

    /// Spec 12 §6 — the topic's event.
    func timecode(_ state: String, _ tc: String? = nil, rate: TimecodeRate? = nil, on: Bool = true, levelDb: Double? = nil, input: JSONValue = ltc) {
        var event: [String: JSONValue] = ["topic": .string("timecode"), "on": .bool(on), "state": .string(state), "input": input, "offsetMs": .number(0)]
        if let tc { event["tc"] = .string(tc) }
        if let rate {
            event["rate"] = .object(["num": .number(Double(rate.rate.num)), "den": .number(Double(rate.rate.den))])
            event["drop"] = .bool(rate.drop)
        }
        if let levelDb { event["levelDb"] = .number(levelDb) }
        store.apply(event: "timecode", event, now: clock.now)
        settle()
    }

    /// Spec 12 §6 — the `channels` event of a file that follows, on channel 1; nil for a plain file.
    func file(_ state: String?, left: Int? = nil, typed: TimecodeRate? = nil, name: String = "Great Is Thy Faithfulness.mov", end: String = "hold", loop: Bool = false) {
        var content: [String: JSONValue] = ["kind": .string("media"), "ref": .string("sha256:a"), "label": .string(name), "missing": .bool(false),
                                            "hasPicture": .bool(true), "hasAudio": .bool(false), "loop": .bool(loop), "endBehavior": .string(end),
                                            "durationMs": .number(246_000), "positionMs": .number(72_000)]
        if let state {
            var code: [String: JSONValue] = ["state": .string(state), "startTc": .string("01:00:00:00")]
            if let left { code["leftMs"] = .number(Double(left)) }
            if let typed {
                code["rate"] = .object(["num": .number(Double(typed.rate.num)), "den": .number(Double(typed.rate.den))])
                if typed.drop { code["drop"] = .bool(true) }
            }
            content["timecode"] = .object(code)
        }
        let plays = ["following", "runningOn", "letGo", nil].contains(state)
        store.apply(event: "channels", ["topic": .string("channels"), "channel": .number(1), "state": .string(plays ? "playing" : "held"),
                                        "content": .object(content)], now: clock.now)
        settle()
    }

    /// The catalog with `clocks.json` holding an input, and the devices this Mac has.
    func input(_ input: JSONValue = ltc, offsetMs: Int = 0, firstHour: Int = 1) throws {
        var catalog = try ShowWindowTests.Rig.load("catalog")
        catalog["rev"] = .number(Double((catalog["rev"]?.intValue ?? 0) + 1))
        var machine = try XCTUnwrap(catalog["machine"]?.objectValue)
        machine["clocks"] = .object(["schemaVersion": .number(1), "timecode": .object(["input": input, "offsetMs": .number(Double(offsetMs)),
                                                                                      "firstHour": .number(Double(firstHour))])])
        catalog["machine"] = .object(machine)
        store.apply(catalog: catalog)
        settle()
    }

    func settle() {
        view.refreshAll()
        view.layoutSubtreeIfNeeded()
    }
}
