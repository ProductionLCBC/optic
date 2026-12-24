import AVFoundation
import Foundation
import XCTest
import OCore
import OEngine
@testable import OApp

/// One connection's messages, on the main thread, as the supervisor hands them on.
@MainActor
private final class Conversation {
    private let link: EngineLink
    private let store: ShowStore
    private let wiring: SessionWiring
    private var session: EngineSession?

    init(link: EngineLink, store: ShowStore, wiring: SessionWiring) {
        self.link = link
        self.store = store
        self.wiring = wiring
    }

    func hear(_ incoming: Incoming) {
        guard case .hello(let hello) = incoming else { return session?.receive(incoming) ?? () }
        let session = EngineSession(link: link, hello: hello, store: store, clock: SystemAppClock())
        self.session = session
        session.start()
        wiring.connected(session)
    }
}

/// Spec 13 §12 — the app's import model against the real engine's API with its real media worker: files opened by the
/// real probe and converted by `oengine convert`, built beside these tests, in a process of its own. What the pool's rows,
/// the strip's offer, Optimize and a set go through from end to end, with no GPU, no screen and no sound device. They
/// convert for real, so the hosted runner skips them.
@MainActor
final class MediaAgainstTheEngineTests: XCTestCase {
    private var engine: RealEngine!
    private var link: EngineLink!
    private let store = ShowStore()
    private var model: ShowModel!
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oapp-media-\(UUID().uuidString)")

    /// Skipped on the hosted runner, and stopped at its first failure: each wait after one would only run its time out.
    override func setUp() async throws {
        continueAfterFailure = false
        if ProcessInfo.processInfo.environment["O_HOSTED_RUNNER"] != nil { throw XCTSkip("hosted runner: conversions run on the bench Mac") }
    }

    override func tearDown() async throws {
        await MainActor.run {
            link?.close()
            engine?.stop()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Called from the test itself: a set-up on the main actor holds the main queue, which the messages come by.
    private func start() throws {
        try CatalogFile.install()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let program = Bundle(for: MediaAgainstTheEngineTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("oengine")
        engine = try RealEngine(importing: MediaWorker.Seams(converter: ConvertProcess(executable: program)))
        model = ShowModel(store: store, clock: SystemAppClock())
        let roots = engine.folder
        model.imports.stager = FileStager(staging: engine.staging) { [roots.appendingPathComponent("library"), roots.appendingPathComponent("machine")] }
        link = EngineLink(transport: try UnixEngineConnector().connect(to: engine.socketURL).get())
        let wiring = SessionWiring(model: model, mach: MachLink(clock: SystemAppClock()), releaser: ScreenReleaser(clock: SystemAppClock()))
        let talk = Conversation(link: link, store: store, wiring: wiring)
        link.start { incoming in DispatchQueue.main.async { MainActor.assumeIsolated { talk.hear(incoming) } } }
        XCTAssertTrue(spin { self.store.hasState && self.store.hasMedia && self.store.catalog != nil && self.store.cannotSend == nil }, "connected")
    }

    /// Runs the main run loop until `condition` holds; false when it doesn't within `seconds`.
    private func spin(_ seconds: TimeInterval = 15, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        return true
    }

    /// A second and a half of video said to be shown turned, as portrait phone video is: Spec 13 §2's `rotated`.
    private func turned(_ name: String) throws -> String {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<45 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &buffer)
            let picture = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(picture, [])
            memset(CVPixelBufferGetBaseAddress(picture), Int32(40 + frame * 3 + name.count), CVPixelBufferGetDataSize(picture))
            CVPixelBufferUnlockBaseAddress(picture, [])
            while !input.isReadyForMoreMediaData { usleep(1_000) }
            XCTAssertTrue(adaptor.append(picture, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        XCTAssertEqual(writer.status, .completed)
        return url.path
    }

    private func song(_ name: String, seconds: Double) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(seconds * 48_000)))
        buffer.frameLength = buffer.frameCapacity
        for c in 0..<2 { for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![c][i] = Float(seconds) / 100 } }
        try file.write(from: buffer)
    }

    private func item(_ name: String) -> MediaItem? { store.media.first { MediaPool.name(of: $0.entry) == name } }

    /// Dropped on a channel's cell: its row says what happens to it, the cell offers it when it is ready, Go Live writes it,
    /// and the pool says what was done.
    func test_aFileDroppedOnAChannelIsConvertedAndGoesLiveWhenAsked() throws {
        try start()
        let clip = try turned("Baptism.mov")
        // Channel 3 shows the clock: content that stays as it is.
        XCTAssertNil(model.imports.importFile(clip, liveOn: 3))
        var states: [String] = []
        XCTAssertTrue(spin {
            if let row = self.model.imports.rows.first {
                let words = "\(row.state)".split(separator: "(").first.map(String.init) ?? ""
                if states.last != words { states.append(words) }
                if row.isConversion { XCTAssertEqual(row.reasons, [.rotated]) }
            }
            return self.model.imports.offers[3] != nil
        }, "\(model.imports.rows)")
        XCTAssertTrue(states.contains("converting"), "\(states)")
        XCTAssertEqual(model.imports.stripNotes[3], .ready(name: "Baptism.mov"))
        XCTAssertTrue(spin { self.item("Baptism.mov") != nil })
        let made = try XCTUnwrap(item("Baptism.mov"))
        XCTAssertEqual([made.entry.width, made.entry.height], [180, 320], "upright")
        XCTAssertEqual(made.needs, [], "and it needs nothing more")
        XCTAssertTrue(ImportWording.details(made).contains("converted from rotated"), ImportWording.details(made))
        model.imports.goLive(offerOn: 3)
        XCTAssertNil(model.imports.offers[3])
        XCTAssertTrue(spin { if case .media(let ref, _, _, _)? = self.store.channels[3]?.content?.kind { return ref == made.id } else { return false } })

        // The same original again: the item it made, at once.
        XCTAssertNil(model.imports.importFiles([clip]))
        XCTAssertTrue(spin { self.model.imports.rows.last?.state == .done(known: true) }, "\(model.imports.rows)")

        // Replace with… its own original brings that back (OP-6), and the pool then says what is wrong with it.
        XCTAssertNil(model.imports.importFile(clip, replacing: made.id))
        XCTAssertTrue(spin { self.store.media.first { $0.id == made.id }?.replacedBy != nil }, "\(model.imports.rows)")
        let original = try XCTUnwrap(store.media.first { $0.id == made.id }?.replacedBy)
        XCTAssertTrue(spin { self.store.media.first { $0.id == original }?.needs == [.rotated] })
        XCTAssertNil(store.media.first { $0.id == original }?.entry.optimized)
    }

    /// Optimize on an item in the pool (Spec 13 §7): a row like any other's, and the item's cues have the new file.
    func test_optimizeConvertsAnItemInThePool() throws {
        try start()
        let clip = try turned("Lobby.mov")
        XCTAssertTrue(model.settingsEdit(Sending([.edit(EditCommand(.machine, .set(path: "optimizeOnImport", value: .bool(false))))])) { _ in })
        XCTAssertTrue(spin { self.store.catalog?.settings?.optimizesOnImport == false })
        XCTAssertNil(model.imports.importFiles([clip]))
        XCTAssertTrue(spin { self.item("Lobby.mov")?.needs == [.rotated] }, "in as it is, with its tag")
        let old = try XCTUnwrap(item("Lobby.mov")).id
        XCTAssertTrue(model.tileMenu(for: old).contains { $0.kind == .optimize && $0.isEnabled })
        model.optimize(media: old)
        XCTAssertTrue(spin { self.model.imports.rows.contains { $0.isOptimize } }, "\(model.imports.rows)")
        XCTAssertTrue(spin { self.store.media.first { $0.id == old }?.replacedBy != nil }, "\(model.imports.rows)")
        XCTAssertTrue(spin { self.model.imports.rows.contains { $0.isOptimize && ImportWording.row($0) == "Lobby.mov: optimized" } }, "\(model.imports.rows)")
        XCTAssertEqual(model.undoStep.map { EditWording.menuTitle(undo: true, step: $0) }, "Undo Change")
        XCTAssertTrue(model.undo())
        XCTAssertTrue(spin { self.store.media.first { $0.id == old }?.replacedBy == nil }, "one Undo puts it back")
    }

    /// A folder of songs as one set, in the Finder's order, edited as one group that undoes as one step, played and moved
    /// through.
    func test_aFolderOfSongsBecomesASetThatPlays() throws {
        try start()
        for (name, seconds) in [("Song 2", 3.0), ("Song 10", 4.0), ("Song 1", 2.0)] { try song("Walk-in/\(name).wav", seconds: seconds) }
        model.imports.askFolder = { name, songs, answer in
            XCTAssertEqual("\(name): \(songs)", "Walk-in: 3")
            answer(.oneSet)
        }
        XCTAssertNil(model.imports.importFiles([folder.appendingPathComponent("Walk-in").path]))
        XCTAssertTrue(spin { self.item("Walk-in") != nil }, "\(model.imports.rows)")
        XCTAssertTrue(spin { self.model.imports.rows.contains { $0.state == .setMade(known: false) } }, "\(model.imports.rows)")
        let set = try XCTUnwrap(item("Walk-in"))
        var draft = try XCTUnwrap(model.draft(ofSet: set.id))
        XCTAssertEqual(draft.rows(store.media).map(\.name), ["Song 1", "Song 2", "Song 10"])
        XCTAssertEqual(draft.lengthMs(store.media), set.entry.durationMs, "the app's length is the engine's")

        draft.name = "Prelude"
        draft.move(from: 0, toSlot: 3)
        draft.crossfadeMs = 1000
        XCTAssertNil(model.save(draft))
        XCTAssertTrue(spin { self.item("Prelude")?.entry.crossfadeMs == 1000 })
        let edited = try XCTUnwrap(item("Prelude"))
        let now = try XCTUnwrap(model.draft(ofSet: set.id))
        XCTAssertEqual(now.rows(store.media).map(\.name), ["Song 2", "Song 10", "Song 1"])
        XCTAssertEqual(now.lengthMs(store.media), edited.entry.durationMs)

        model.goLive(media: set.id, on: 1)
        XCTAssertTrue(spin { self.store.channels[1]?.content?.song != nil })
        let content = try XCTUnwrap(store.channels[1]?.content)
        XCTAssertEqual(content.song?.label, "Song 2")
        XCTAssertEqual(content.song?.of, 3)
        XCTAssertEqual(content.songStarts, [0, 2000, 5000])
        XCTAssertEqual(model.stripCells.first { $0.number == 1 }.map(ShowWording.content), "Song 2 · 1 of 3 · Prelude")
        model.send(Actions.song(.skip, channel: 1))
        XCTAssertTrue(spin { self.store.channels[1]?.content?.song?.place == 2 }, "\(String(describing: store.channels[1]?.content?.song))")

        XCTAssertTrue(spin { self.model.undoStep != nil })
        XCTAssertTrue(model.undo())
        XCTAssertTrue(spin { self.item("Walk-in")?.entry.crossfadeMs == 4000 }, "one Undo takes the whole Save back")
        XCTAssertEqual(model.draft(ofSet: set.id)?.rows(store.media).map(\.name), ["Song 1", "Song 2", "Song 10"])
    }
}
