import XCTest
import OCore
@testable import OApp

/// Spec 12 §7 — the media inspector's Timecode and When it stops rows, on a cue's write and on an item's defaults, and
/// what each writes (Spec 12 §4: two parts, each whole, each falling back by itself).
@MainActor
final class InOutInspectorTimecodeTests: XCTestCase {
    private func item(_ timecode: TimecodeSetting? = nil, loop: Bool = false, kind: MediaKind = .video) -> MediaEntry {
        MediaEntry(id: "sha256:aa", path: "a.mov", kind: kind, size: 1, durationMs: 60_000, fps: FrameRate(num: 30), hasAudio: true, codec: "avc1",
                   defaults: MediaDefaults(loop: loop, timecode: timecode))
    }
    private func write(_ setting: TimecodeSetting? = nil, loop: Bool = false, on item: MediaEntry? = nil) -> InOutInspector {
        InOutInspector(write: MediaContent(ref: "sha256:aa", loop: loop, timecode: setting), entry: item ?? self.item())
    }
    private let song = TimecodeSetting(follow: .song(offsetMs: 12_000), stop: .runOn(ms: 5000))

    func test_aTimecodeAsItIsTyped() {
        for (typed, label) in [("01:02:10:00", "01:02:10:00"), (" 1:2:10:0 ", "01:02:10:00"), ("01:02:10;08", "01:02:10:08"), ("24:00:00:00", nil), ("3:00", nil), ("", nil),
                               ("a:b:c:d", nil), ("001:00:00:00", nil), ("1:60:00:00", nil)] {
            XCTAssertEqual(TimecodeEntry.label(typed)?.description, label, typed)
        }
        XCTAssertEqual(TimecodeEntry.start("1:00:00:00", comingIn: .fps25), TimecodeStart(TimecodeLabel("01:00:00:00") ?? .zero, typedAt: .fps25))
        XCTAssertNil(TimecodeEntry.start("1:00:00:00", comingIn: nil)?.rate)
    }

    // MARK: - A cue's write

    /// Opened and saved unchanged, a write says what it said.
    func test_aWriteComesBackAsItWas() {
        let at = TimecodeStart(TimecodeLabel("01:02:10:00") ?? .zero, typedAt: .fps2997Drop)
        for setting in [nil, song, TimecodeSetting(follow: .off), TimecodeSetting(stop: .freeze), TimecodeSetting(follow: .at(at), stop: .play),
                        TimecodeSetting(follow: .song(offsetMs: 0), extra: ["later": .number(1)])] {
            XCTAssertEqual(write(setting).media.timecode, setting)
            XCTAssertEqual(write(setting, on: item(song)).media.timecode, setting)
        }
    }

    /// "In the popover each starts with Item's Default", the item's value standing in each field.
    func test_theItemsDefault() {
        var inspector = write(on: item(song))
        XCTAssertNil(inspector.followChoice)
        XCTAssertTrue(inspector.followsTimecode)
        XCTAssertTrue(inspector.followIsItems)
        XCTAssertEqual([inspector.followText, inspector.followPlaceholder], ["", "0:12.00"])
        XCTAssertEqual([inspector.runOnText, inspector.runOnPlaceholder], ["", "0:05.00"])
        // A part typed makes the write's own, the other still the item's.
        XCTAssertNil(inspector.type(follow: "0:20"))
        XCTAssertEqual(inspector.media.timecode, TimecodeSetting(follow: .song(offsetMs: 20_000)))
        XCTAssertNil(inspector.type(runOn: "2"))
        XCTAssertEqual(inspector.media.timecode, TimecodeSetting(follow: .song(offsetMs: 20_000), stop: .runOn(ms: 2000)))
        // Off, the write's own, over an item that follows; and Item's Default again.
        inspector.choose(follow: .off)
        XCTAssertFalse(inspector.followsTimecode)
        XCTAssertEqual(inspector.media.timecode?.follow, .off)
        inspector.choose(follow: nil)
        XCTAssertNil(inspector.choose(stop: nil))
        XCTAssertNil(inspector.media.timecode)
    }

    func test_whatItFollows() {
        var inspector = write()
        XCTAssertFalse(inspector.followsTimecode)
        XCTAssertEqual(inspector.type(follow: "0:10"), .doesntFollow)
        XCTAssertEqual(inspector.choose(stop: .freeze), .doesntFollow)
        inspector.choose(follow: .song)
        XCTAssertEqual(inspector.media.timecode, TimecodeSetting(follow: .song(offsetMs: 0)))
        XCTAssertEqual([inspector.followText, inspector.followPlaceholder], ["", "0:00.00"])
        XCTAssertEqual(inspector.type(follow: "soon"), .notATime)
        XCTAssertNil(inspector.type(follow: "12"))
        XCTAssertEqual(inspector.followText, "0:12.00")
        XCTAssertNil(inspector.type(follow: ""))
        XCTAssertEqual(inspector.media.timecode?.follow, .song(offsetMs: 0))
        // At a timecode, which it needs before it can be saved; typed, it holds the rate coming in.
        inspector.choose(follow: .at)
        XCTAssertEqual(inspector.saveRefusal, .needsTimecode)
        XCTAssertFalse(inspector.isBroken, "its points are whole")
        XCTAssertEqual(inspector.followPlaceholder, "00:00:00:00")
        XCTAssertEqual(inspector.type(follow: "3:00"), .notATimecode)
        inspector.comingIn = .fps25
        XCTAssertNil(inspector.type(follow: "1:02:10:00"))
        XCTAssertNil(inspector.saveRefusal)
        XCTAssertEqual(inspector.media.timecode?.follow, .at(TimecodeStart(TimecodeLabel("01:02:10:00") ?? .zero, typedAt: .fps25)))
        inspector.comingIn = .fps30
        XCTAssertNil(inspector.type(follow: "01:02:10:00"))
        XCTAssertEqual(inspector.atStart?.typedRate, .fps25, "a value left as it was isn't written again")
        XCTAssertEqual(inspector.type(follow: ""), .needsTimecode)
    }

    func test_whatItDoesWhenTimecodeStops() {
        var inspector = write(TimecodeSetting(follow: .song(offsetMs: 0)))
        XCTAssertEqual(inspector.stopInForce, .play, "what a file that names nothing does (TC-4)")
        XCTAssertFalse(inspector.takesRunOn)
        XCTAssertNil(inspector.choose(stop: .runOn))
        XCTAssertEqual(inspector.runOnText, "0:05.00")
        for (typed, refused) in [("0.4", InOutInspector.Refusal.runOnRange), ("61:00", .runOnRange), ("x", .notATime)] { XCTAssertEqual(inspector.type(runOn: typed), refused, typed) }
        XCTAssertNil(inspector.type(runOn: "1:30"))
        XCTAssertEqual(inspector.media.timecode?.stop, .runOn(ms: 90_000))
        XCTAssertNil(inspector.choose(stop: .freeze))
        XCTAssertEqual(inspector.media.timecode?.stop, .freeze)
        XCTAssertNil(inspector.choose(stop: .play))
        XCTAssertEqual(inspector.media.timecode?.stop, .play)
    }

    /// "While it follows, At the end's Loop is disabled"; "`follow` with `loop` in one write is refused".
    func test_itDoesntLoop() {
        var inspector = write(loop: true)
        inspector.choose(follow: .song)
        XCTAssertEqual(inspector.endInForce, .hold)
        XCTAssertFalse(inspector.media.loop)
        XCTAssertEqual(inspector.choose(end: .loop), .followsTimecode)
        XCTAssertNil(inspector.choose(end: .clear))
        inspector.choose(follow: .off)
        XCTAssertNil(inspector.choose(end: .loop))
        // The item's Loop counts as Hold while the write follows, and is its own again when it doesn't.
        inspector = write(on: item(loop: true))
        XCTAssertEqual(inspector.itemEnd, .loop)
        inspector.choose(follow: .song)
        XCTAssertEqual(inspector.itemEnd, .hold)
        XCTAssertFalse(inspector.media.loop)
        XCTAssertNil(inspector.media.end, "Item's Default writes none of the end")
    }

    // MARK: - An item's defaults

    /// Off and Keep Playing are no defaults, and neither is written.
    func test_anItemsDefaults() {
        let entry = item()
        var inspector = InOutInspector(defaults: entry)
        XCTAssertEqual(inspector.followChoice, .off)
        XCTAssertEqual(inspector.stopChoice, .play)
        XCTAssertNil(inspector.defaults(from: entry.defaults).timecode)
        inspector.choose(follow: .song)
        XCTAssertEqual(inspector.defaults(from: entry.defaults).timecode, TimecodeSetting(follow: .song(offsetMs: 0)))
        XCTAssertNil(inspector.choose(stop: .freeze))
        XCTAssertEqual(inspector.defaults(from: entry.defaults).timecode, TimecodeSetting(follow: .song(offsetMs: 0), stop: .freeze))
        inspector.choose(follow: .off)
        XCTAssertEqual(inspector.defaults(from: entry.defaults).timecode, TimecodeSetting(stop: .freeze), "the other part stands alone")
        for setting in [song, TimecodeSetting(follow: .off), TimecodeSetting(follow: .song(offsetMs: 0), stop: .play)] {
            XCTAssertEqual(InOutInspector(defaults: item(setting)).defaults(from: item(setting).defaults).timecode, setting, "left as it was")
        }
    }

    /// "An item may hold both, and while it follows its Loop counts as Hold (choice TC-5)": shown as Hold, and kept.
    func test_anItemThatLoopsAndFollows() {
        let entry = item(song, loop: true)
        var inspector = InOutInspector(defaults: entry)
        XCTAssertEqual(inspector.shownEnd, .hold)
        XCTAssertEqual(inspector.defaults(from: entry.defaults), entry.defaults)
        XCTAssertNil(inspector.choose(end: .clear))
        XCTAssertFalse(inspector.defaults(from: entry.defaults).loop)
        inspector = InOutInspector(defaults: entry)
        inspector.choose(follow: .off)
        XCTAssertEqual(inspector.shownEnd, .loop)
    }

    /// "Stills, text, audio sets and missing files don't follow. A sound file does, as a video does."
    func test_whatTakesTimecode() {
        for (kind, takes) in [(MediaKind.video, true), (.audio, true), (.image, false), (.audioSet, false)] {
            var inspector = InOutInspector(defaults: item(song, kind: kind))
            XCTAssertEqual(inspector.takesTimecode, takes, "\(kind)")
            XCTAssertEqual(inspector.followsTimecode, takes)
            if !takes {
                inspector.choose(follow: .at)
                XCTAssertEqual(inspector.defaults(from: item(song, kind: kind).defaults).timecode, song, "kept as it is")
            }
        }
    }
}
