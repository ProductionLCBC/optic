import Foundation
import XCTest
import OCore
import OEngine
@testable import OApp

/// The command browser's pickers over the engine's recorded answers (`tests/fixtures/api-v1/`), and the editor the
/// engine checks its edits with over the roots they were recorded from (`tests/fixtures/library-v1/`), as the
/// recording's engine had them: writable, with its display outputs alone (`RealEngine`).
@MainActor
enum BrowserFixture {
    static let fixtureRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // Support
        .deletingLastPathComponent()   // OAppTests
        .deletingLastPathComponent()   // tests
        .appendingPathComponent("fixtures/library-v1")

    /// A screen, a DeckLink port with the fixture output's mode, and an audio device, as the `devices` query answers.
    static func devices(_ catalog: Catalog) -> DetectedDevices {
        let format = catalog.outputs.first?.format ?? VideoFormat(width: 1920, height: 1080, rate: .fps60)
        return DetectedDevices(
            screens: [DetectedScreen(device: "display:11111111-2222-3333-4444-555555555555", name: "Studio Display",
                                     frame: ScreenFrame(x: 1920, y: 0, width: 1920, height: 1080), mode: format)],
            ports: [DetectedPort(device: "decklink:154e100e", name: "DeckLink SDI 4K", modes: [format])],
            audio: [DetectedAudioDevice(uid: "BlackHole2ch_UID", name: "BlackHole 2ch", channels: 2)])
    }

    /// Everything the browser reads, as the queries answer it: the catalog, the pool, lists 42's and 7's cues, list 42's
    /// kept versions, the snapshots, the live playlist's items, and the devices.
    static func context() throws -> BrowserContext {
        let catalog = try Recorded.catalog()
        var context = BrowserContext(catalog: catalog, media: try Recorded.media() + sounds, devices: devices(catalog))
        for name in ["list-42", "list-7"] {
            let document = try Recorded.list(name)
            context.cues[document.list.number] = CueChoice.all(document.list)
        }
        context.versions[42] = KeptVersion.all(answer: try RecordedAPI.load("versions-42"))
        context.snapshots = SnapshotSummary.all(answer: try RecordedAPI.load("snapshots"))
        let live = try XCTUnwrap(catalog.playlist(uuid: Recorded.sunday)?.playlist)
        context.items = live.items.map { EditForms.itemWords($0, context) }
        return context
    }

    /// Three songs and a set of two of them, which the fixture library has none of (Spec 13 §9).
    static let sounds: [MediaItem] = (1...3).map { number in
        MediaItem(entry: MediaEntry(id: "sha256:" + String(format: "%064x", 9000 + number), path: "imports/Song \(number).m4a", kind: .audio, size: 1, durationMs: 200_000,
                                    hasAudio: true, codec: "aac"))
    } + [MediaItem(entry: MediaEntry(id: "set:5c1e0000-0000-4000-8000-000000000009", path: "", kind: .audioSet, size: 0, hasAudio: true, defaults: MediaDefaults(loop: true),
                                     folder: "imports", name: "Walk-in", tracks: [9001, 9002].map { "sha256:" + String(format: "%064x", $0) }, crossfadeMs: 4000))]

    /// The fixture's two roots, as the recording's engine held them: read once, as values every edit starts from.
    static func roots() throws -> (library: Library, machine: Machine) {
        if let loaded { return loaded }
        let roots = try LoadedRoots.load(libraryRoot: fixtureRoot.appendingPathComponent("library"),
                                         machineRoot: fixtureRoot.appendingPathComponent("machine"))
        var machine = roots.machine
        machine.outputs = machine.outputs.filter { $0.kind == .display }
        machine.settings.libraryMode = .writable
        machine.settings.startupMacro = nil
        var library = roots.library
        for item in sounds { library.mediaIndex.add(item.entry) }
        loaded = (library, machine)
        return (library, machine)
    }

    private static var loaded: (library: Library, machine: Machine)?

    /// What the engine's editor does with `edit` on the fixture, with a passcode set so the lock can be switched on.
    static func apply(_ edit: EditCommand) throws -> Result<[EditOutcome], Rejection> {
        let (library, machine) = try roots()
        return LibraryEditor.apply(edit, library: library, machine: machine,
                                   context: EditContext(today: "2026-12-08", timestamp: "2026-12-08T12:00:00Z", passcode: .set))
    }
}
