import XCTest
import OCore
@testable import OApp

/// Spec 12 §7, Settings ▸ Timecode — "the input (None, LTC with a device and a channel, or MTC with a MIDI source); the
/// signal ...; the offset; the first song's hour; and macOS's permission ... The rows keep their places".
@MainActor
final class TimecodeSettingsPageTests: XCTestCase {
    override func setUp() async throws {
        try await MainActor.run { try CatalogFile.install() }
    }

    private func devices() throws -> DetectedDevices {
        try JSONCoding.decode(DetectedDevices.self, from: try JSONValue.parse(Data("""
        {"screens": [], "ports": [], "audio": [],
         "audioInputs": [{"uid": "BuiltIn", "name": "MacBook Microphone", "channels": 1}, {"uid": "2i2", "name": "Scarlett 2i2 USB", "channels": 2}],
         "midiSources": [{"id": "midi:12", "name": "Tracks"}]}
        """.utf8)))
    }

    private func page(_ input: TimecodeInput?, _ state: TimecodeStatus.State = .running, on: Bool = true, db: Double? = nil, devices: DetectedDevices? = nil,
                      readsLTC: Bool = true) -> TimecodeSettingsPage {
        var clocks = Clocks()
        clocks.timecode.input = input
        return TimecodeSettingsPage.make(clocks: clocks, status: TimecodeStatus(on: on, state: state, input: input, levelDb: db), devices: devices, readsLTC: readsLTC)
    }

    /// "Until Area 34 is built ... None shows the MIDI source's row", and an input of LTC a command has set stays as it is.
    func test_beforeLTCIsBuilt() throws {
        XCTAssertFalse(TimecodeSettingsPage.readsLTC)
        XCTAssertTrue(page(nil, .noInput, readsLTC: false).asksMIDI)
        XCTAssertFalse(page(nil, .noInput).asksMIDI, "with LTC, the audio device's comes first")
        XCTAssertTrue(page(.mtc(device: "1"), readsLTC: false).asksMIDI)
        let set = page(.ltc(device: "2i2", channel: 2), .absent, devices: try devices(), readsLTC: false)
        XCTAssertEqual(set.kind, .ltc)
        XCTAssertFalse(set.asksMIDI)
        XCTAssertEqual(Strings.text(.settingsTimecodeLtcLater), "LTC comes in a later version")
    }

    func test_eachInputsDevicesAndChannels() throws {
        let devices = try devices()
        let ltc = page(.ltc(device: "2i2", channel: 2), db: -12, devices: devices)
        XCTAssertEqual(ltc.kind, .ltc)
        XCTAssertEqual(ltc.devices.map(\.name), ["MacBook Microphone", "Scarlett 2i2 USB"])
        XCTAssertEqual(ltc.device, "2i2")
        XCTAssertEqual(ltc.channel, 2)
        XCTAssertEqual(ltc.channelChoices, [1, 2])
        XCTAssertEqual(try XCTUnwrap(ltc.level), 0.8, accuracy: 0.001)
        let mtc = page(.mtc(device: "midi:12"), db: -12, devices: devices)
        XCTAssertEqual(mtc.devices.map(\.name), ["Tracks"])
        XCTAssertNil(mtc.channel)
        XCTAssertNil(mtc.level, "with MTC there is no level")
        XCTAssertEqual(mtc.microphone, .notNeeded)
        let none = page(nil, .noInput, devices: devices)
        XCTAssertEqual(none.kind, .none)
        XCTAssertEqual(none.devices, [])
        XCTAssertEqual(none.firstHour, 1)
        // One this Mac doesn't have now stays chosen, as it is written.
        let gone = page(.ltc(device: "AirPods", channel: 3), .absent, devices: devices)
        XCTAssertEqual(gone.devices.first, TimecodeSettingsPage.Device(id: "AirPods", name: "AirPods", channels: 3))
        XCTAssertEqual(gone.channelChoices, [1, 2, 3])
    }

    func test_whatMacOSHasSaid() {
        let input = TimecodeInput.ltc(device: "2i2", channel: 1)
        for (state, on, said) in [(.running, true, .allowed), (.stopped, true, .allowed), (.silent, true, .allowed), (.notAllowed, true, .notAllowed),
                                  (.absent, true, .notKnown), (.silent, false, .notKnown)] as [(TimecodeStatus.State, Bool, TimecodeSettingsPage.Microphone)] {
            XCTAssertEqual(page(input, state, on: on).microphone, said, "\(state) \(on)")
        }
    }

    /// Choosing LTC or MTC starts at the first device; with none, there is nothing to choose.
    func test_aKindStartsAtItsFirstDevice() throws {
        let devices = try devices()
        XCTAssertEqual(TimecodeSettingsPage.input(.ltc, devices: devices), .some(.ltc(device: "BuiltIn", channel: 1)))
        XCTAssertEqual(TimecodeSettingsPage.input(.mtc, devices: devices), .some(.mtc(device: "midi:12")))
        XCTAssertEqual(TimecodeSettingsPage.input(.none, devices: devices), .some(nil))
        XCTAssertNil(TimecodeSettingsPage.input(.ltc, devices: nil))
    }

    /// Spec 12 §6 — each control's edit.
    func test_theEdits() {
        func sent(_ sending: Sending) -> [String] { sending.commands.compactMap(CommandText.print) }
        XCTAssertEqual(sent(SettingsEdits.timecodeInput(.ltc(device: "2i2", channel: 2))),
                       ["edit clocks timecode.input { \"channel\": 2, \"device\": \"2i2\", \"kind\": \"ltc\" }"])
        XCTAssertEqual(sent(SettingsEdits.timecodeInput(nil)), ["edit clocks timecode.input null"])
        XCTAssertEqual(sent(SettingsEdits.timecode("offsetMs", " −50 ")), ["edit clocks timecode.offsetMs -50"])
        XCTAssertEqual(sent(SettingsEdits.timecode("firstHour", "2")), ["edit clocks timecode.firstHour 2"])
        XCTAssertEqual(sent(SettingsEdits.timecode("firstHour", "two")), ["edit clocks timecode.firstHour \"two\""], "for the engine to refuse, with its reason")
    }

    /// "Changing the input while a file follows asks first."
    func test_changingItWhileAFileFollowsAsksFirst() {
        var facts = SettingsFacts()
        XCTAssertNil(SettingsAskFirst.timecodeInput(facts: facts))
        facts.following = SettingsFacts.Following(file: "Doxology.mov", channel: 1)
        let question = SettingsAskFirst.timecodeInput(facts: facts)
        XCTAssertEqual(question, .timecodeInput(file: "Doxology.mov", channel: 1))
        XCTAssertEqual(question?.words.title, "Change the timecode input?")
        XCTAssertEqual(question?.words.body, "Doxology.mov on channel 1 follows it. It does what it is set to do when timecode stops, until the new input reads.")
        XCTAssertEqual(question?.goAhead, "Change")
    }

    /// Ask Again is a request, not an edit: it works under the lock (Spec 10 §11).
    func test_askAgain() throws {
        let rig = try ShowModelTests.Rig()
        rig.model.askTimecode()
        XCTAssertEqual(rig.sent, [EngineRequest(type: "askTimecode")])
    }
}
