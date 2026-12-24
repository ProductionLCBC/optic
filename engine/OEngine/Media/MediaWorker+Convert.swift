// OEngine — Spec 13 §5–§7, the media worker's converting: the line, the helper, and what becomes of its file.

import Foundation
import OCore
import OFormats

extension MediaWorker {
    // MARK: - Joining the line (Spec 13 §5)

    /// Spec 13 §5 — "Files that need converting wait in line, in the order
    /// they came. Files that don't are copied past them." On the queue.
    func convert(_ item: ConversionItem) {
        line.join(item)
        event(item.job, item.file, "waiting", op: item.op)
        startNext()
    }

    /// Spec 13 §7 — `media optimize`: the item's own file joins the same line.
    public func optimize(job: String, id: String, source: CommandSource) {
        enqueue { [self] in
            let snap = current()
            guard let (entry, location) = optimizable(id, in: snap), let url = folders.url(for: location), let stat = LocalFiles.mediaStat(url) else {
                return report(.notOptimized(job: job, file: id, .changed, "\(id) went before it was converted"))
            }
            let reasons = snap.cache.facts(of: id)?.reasons(for: entry.metadata, size: entry.size) ?? []
            convert(ConversionItem(job: job, file: MediaLocation(location.folder, entry.path)?.name ?? entry.path, id: id, url: url, stat: stat, reasons: reasons,
                                   work: .optimizing(source: source)))
        }
    }

    /// An item that is there to be converted, itself and not what replaced it, and where its file is.
    private func optimizable(_ id: String, in snap: Snapshot) -> (entry: MediaEntry, location: MediaLocation)? {
        guard MediaResolver.chain(from: id, library: snap.library, machine: snap.machine).reached == id,
              let (entry, tier) = MediaResolver.entry(for: id, library: snap.library, machine: snap.machine), !entry.isDeleted,
              let location = MediaResolver.location(of: entry, tier: tier, overrides: snap.machine.overrides).location,
              MediaResolver.ownPresence(of: id, library: snap.library, machine: snap.machine, state: { snap.files[$0] ?? .absent }) == .ok else { return nil }
        return (entry, location)
    }

    // MARK: - One at a time

    /// The next file in line, once none is being converted. On the queue.
    func startNext() {
        while let item = line.next() {
            if begin(item) { return }
            _ = line.finish(item.number)
        }
    }

    /// Starts one, whose turn has come; false when there was nothing to
    /// convert after all, or it couldn't start, and it has been seen to.
    private func begin(_ item: ConversionItem) -> Bool {
        let snap = current()
        switch item.work {
        case .importing(_, let staged, _, _):
            // What was there when it joined may not be what is there now: another import of the same file has come in.
            switch place(for: item.id, original: false, in: snap) {
            case .done(let outcome):
                report(.decided(job: item.job, file: item.file, outcome))
                removeOriginal(item, staged: staged)
                return false
            case .takesPlace(let present, let gone):
                report(.takesPlace(job: item.job, file: item.file, id: present, of: gone))
                removeOriginal(item, staged: staged)
                return false
            case .copy(let place) where place.bringsBack != nil:
                bringOriginal(item, note: nil)
                return false
            case .copy:
                break
            }
        case .optimizing:
            guard optimizable(item.id, in: snap) != nil else {
                refuse(item, .changed, "\(item.id) was deleted or replaced while it waited")
                return false
            }
        }
        guard LocalFiles.mediaStat(item.url) == item.stat else {
            refuse(item, .changed, "it changed while it waited")
            return false
        }
        let folder = staging ?? FileManager.default.temporaryDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let free = seams.freeBytes(folder), free < Self.reserve {
            refuse(item, .diskFull, "its volume has under 1 GB free")
            return false
        }
        let destination = folder.appendingPathComponent(".converting-\(item.job)-\(item.number).mov")
        let why = item.reasons.isEmpty ? "asked for" : item.reasons.map(\.rawValue).joined(separator: ", ")
        log.info("media: converting \(item.file) (\(why)), \(Self.megabytes(item.stat.size)) MB")
        converting(item, ConversionLine.Standing(share: 0, secondsLeft: nil, paused: false))
        let looked = Looked()
        let started = seams.converter?.start(item.url, to: destination) { [weak self] news in
            guard let self else { return }
            switch news {
            case .progress(let share):
                // Heard on the helper's own thread, so a long hash on the queue never holds a row still.
                if let standing = line.progressed(share, number: item.number) { converting(item, standing) }
                // Spec 13 §5 — "A disk that would be left with under 1 GB stops it with `diskFull`".
                if looked.isDue(), let free = seams.freeBytes(folder), free < Self.reserve { line.stop(.diskFull, number: item.number) }
            case .done, .failed:
                enqueue { [self] in
                    ended(item, at: destination, news)
                    startNext()
                }
            }
        }
        guard let started else {
            unconverted(item, "the helper didn't start")
            return false
        }
        line.started(started, number: item.number)
        return true
    }

    /// The free space is asked for once a second.
    private final class Looked: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date.distantPast

        func isDue() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard Date().timeIntervalSince(last) >= 1 else { return false }
            last = Date()
            return true
        }
    }

    /// Spec 13 §8 — the `converting` event: "with `progress`, `for`, `secondsLeft` once it is known, and `paused`".
    private func converting(_ item: ConversionItem, _ standing: ConversionLine.Standing) {
        var more: [String: JSONValue] = ["for": .array(item.reasons.map { .string($0.rawValue) }), "paused": .bool(standing.paused)]
        if let left = standing.secondsLeft { more["secondsLeft"] = .number(Double(left)) }
        event(item.job, item.file, "converting", op: item.op, progress: standing.share, more: more)
    }

    // MARK: - What becomes of it

    /// The helper has gone: its file is brought in, or what was asked of it
    /// meanwhile is done, or it failed. On the queue.
    private func ended(_ item: ConversionItem, at destination: URL, _ news: ConversionNews) {
        let (verdict, spent) = line.finish(item.number)
        defer { try? FileManager.default.removeItem(at: destination) }
        switch (verdict, news) {
        case (.stopping?, _):
            return
        case (.canceled?, _):
            refuse(item, .canceled, nil)
        case (.original?, _):
            bringOriginal(item, note: nil)
        case (.diskFull?, _):
            refuse(item, .diskFull, "its volume came under 1 GB free")
        case (.stuck?, .failed), (.stuck?, .progress):
            unconverted(item, "it made no progress for \(Int(ConversionLine.patience)) seconds")
        case (nil, .failed(let why)):
            unconverted(item, why)
        case (_, .done(let result)):
            keep(item, at: destination, result, spent: spent)
        case (nil, .progress):
            break
        }
        settleTwins(of: item.id)
    }

    /// Spec 13 §5 — "A second import of a file that is being converted waits
    /// for the first and resolves to its item. If the first comes to nothing,
    /// the second takes its own turn."
    private func settleTwins(of id: String) {
        guard case .done(.known(let became)) = place(for: id, original: false, in: current()) else { return }
        for twin in line.take(id: id) {
            guard case .importing(_, let staged, _, _) = twin.work else { continue }
            report(.decided(job: twin.job, file: twin.file, .known(became)))
            removeOriginal(twin, staged: staged)
        }
    }

    /// Spec 13 §5, steps 4 and 5 — the new file has passed the helper's check:
    /// "The original must still have the size and date it had when it was
    /// hashed", and then "The new file is hashed, moved into the import folder
    /// under its name and indexed, with its poster and tile, as any import is."
    private func keep(_ item: ConversionItem, at made: URL, _ result: ConversionResult, spent: Double) {
        guard LocalFiles.mediaStat(item.url) == item.stat else { return refuse(item, .changed, "it changed while it was converted") }
        // On the disk before anything names it, as a copy is.
        if let handle = try? FileHandle(forUpdating: made) {
            try? handle.synchronize()
            try? handle.close()
        }
        countHash()
        guard let stat = LocalFiles.mediaStat(made), let id = MediaHashing.identity(of: made), case .media(let metadata)? = seams.probe.read(made) else {
            return unconverted(item, "the new file doesn't open")
        }
        let optimized = MediaOptimized(from: item.id, reasons: item.reasons.map(\.rawValue), silenceMs: result.silenceMs > 0 ? result.silenceMs : nil)
        log.info(String(format: "media: converted %@ in %.0f s, %@ MB to %@", item.file, spent, Self.megabytes(item.stat.size), Self.megabytes(stat.size))
            + (result.silenceMs > 0 ? ", \(result.silenceMs) ms of silence added after its sound" : ""))
        let name = MediaImport.convertedName(of: (item.file as NSString).lastPathComponent)
        let snap = current()
        switch item.work {
        case .importing(let subfolder, let staged, _, _):
            defer { removeOriginal(item, staged: staged) }
            switch place(for: item.id, original: false, in: snap) {
            // It came in as it is while it was converted, or the item it led to is back.
            case .done(let outcome): report(.decided(job: item.job, file: item.file, outcome))
            case .takesPlace(let present, let gone): report(.takesPlace(job: item.job, file: item.file, id: present, of: gone))
            case .copy(var place):
                // The new file's own item, whatever was there under the original's id.
                place.bringsBack = nil
                bringIn(Incoming(job: item.job, file: item.file, url: made, name: name, importFolder: snap.importFolder, subfolder: subfolder, isOurs: true,
                                 id: id, stat: stat, metadata: metadata, place: place, optimized: optimized))
            }
        case .optimizing(let source):
            guard let (entry, _) = optimizable(item.id, in: snap), let tier = MediaResolver.entry(for: item.id, library: snap.library, machine: snap.machine)?.tier else {
                return refuse(item, .changed, "\(item.id) was deleted or replaced while it was converted")
            }
            // Spec 13 §7 — "the engine puts it in the old one's folder, under a name numbered as any import's is".
            let place = Place(folder: tier == .library ? .mediaRoot : .machineMedia, tier: tier)
            switch put(Incoming(job: item.job, file: item.file, op: item.op, url: made, name: name, importFolder: entry.folder ?? "", isOurs: true, id: id, stat: stat,
                                metadata: metadata, place: place, optimized: optimized)) {
            case .success(let copied): report(.optimized(job: item.job, file: item.file, id: item.id, source: source, copied))
            case .failure(let refused): refuse(item, refused.reason, "its new file couldn't be put beside it")
            }
        }
    }

    /// Spec 13 §5, When it fails — "If the original is one Spec 8 takes it
    /// comes in as it is, and the row says so ... Otherwise the import is
    /// refused with `convertFailed`"; an Optimize keeps nothing.
    private func unconverted(_ item: ConversionItem, _ why: String) {
        log.warning("media: \(item.file) couldn't be converted: \(why)")
        if item.playable { return bringOriginal(item, note: "notConverted") }
        if case .importing(_, let staged, _, let format) = item.work {
            report(.decided(job: item.job, file: item.file, .refused(.convertFailed, format)))
            removeOriginal(item, staged: staged)
        } else {
            report(.notOptimized(job: item.job, file: item.file, .convertFailed, nil))
        }
    }

    /// Spec 13 §5 — the import as it would have been with nothing to convert it: "copies the original in as it is".
    private func bringOriginal(_ item: ConversionItem, note: String?) {
        guard case .importing(let subfolder, let staged, _, _) = item.work else { return }
        defer { removeOriginal(item, staged: staged) }
        let snap = current()
        switch place(for: item.id, original: true, in: snap) {
        case .done(let outcome): report(.decided(job: item.job, file: item.file, outcome))
        case .takesPlace(let present, let gone): report(.takesPlace(job: item.job, file: item.file, id: present, of: gone))
        case .copy(let place):
            guard LocalFiles.mediaStat(item.url) == item.stat else { return refuse(item, .changed, "it changed while it waited") }
            bringIn(Incoming(job: item.job, file: item.file, url: item.url, name: item.url.lastPathComponent, importFolder: snap.importFolder,
                             subfolder: subfolder, isOurs: staged, id: item.id, stat: item.stat,
                             metadata: place.bringsBack == nil ? seams.probe.read(item.url)?.metadata : nil, place: place, note: note))
        }
    }

    private func refuse(_ item: ConversionItem, _ reason: MediaImportRefusal, _ why: String?) {
        switch item.work {
        case .importing(_, let staged, _, _):
            if let why { log.info("media import of \(item.file): \(why)") }
            report(.decided(job: item.job, file: item.file, .refused(reason, nil)))
            removeOriginal(item, staged: staged)
        case .optimizing:
            report(.notOptimized(job: item.job, file: item.file, reason, why))
        }
    }

    /// Spec 13 §5, step 5 — "The staged original is removed", and the staged folder it came in once that is empty.
    private func removeOriginal(_ item: ConversionItem, staged: Bool) {
        guard staged, let staging else { return }
        try? FileManager.default.removeItem(at: item.url)
        let top = staging.standardizedFileURL.path
        var folder = item.url.deletingLastPathComponent().standardizedFileURL
        while folder.path != top, folder.path.hasPrefix(top + "/") {
            let rest = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
            guard rest.allSatisfy({ $0 == ".DS_Store" }), (try? FileManager.default.removeItem(at: folder)) != nil else { return }
            folder = folder.deletingLastPathComponent()
        }
    }

    private static func megabytes(_ bytes: Int) -> String {
        String(format: bytes < 10_000_000 ? "%.1f" : "%.0f", Double(bytes) / 1e6)
    }

    // MARK: - The control thread's side (Spec 13 §5, §6 and §8)

    /// The files of a job that wait or convert now, as `media original` and `media cancel` name them.
    func conversions(job: String, file: String?) -> [ConversionItem] {
        line.items(job: job, file: file)
    }

    /// Spec 13 §5 — "While a file waits or converts, `media original` drops
    /// the conversion and copies the original in as it is, when it is one Spec
    /// 8 takes": the others go on.
    public func useOriginal(job: String, file: String?) {
        let waited = line.stop(.original, job: job, file: file, where: \.playable)
        guard !waited.isEmpty else { return }
        enqueue { [self] in for item in waited { bringOriginal(item, note: nil) } }
    }

    /// Spec 13 §5 — "`media cancel` ... ends an import that is waiting or converting. Nothing comes in."
    public func cancel(job: String, file: String?) {
        let waited = line.stop(.canceled, job: job, file: file)
        guard !waited.isEmpty else { return }
        enqueue { [self] in for item in waited { refuse(item, .canceled, nil) } }
    }

    /// Whether a file is being converted now.
    var isConverting: Bool { line.isConverting }

    /// Spec 13 §6 — the control thread's look at the conversion, every tick:
    /// pauses it, lets it go on, and ends one that is stuck.
    func tendConversion(paused: Bool, why: @autoclosure () -> String, now: MonotonicTime) {
        guard let (item, change, standing) = line.tend(paused: paused, now: now) else { return }
        switch change {
        case .paused: log.info("media: \(item.file) waits for the show: \(why())")
        case .resumed: log.info("media: \(item.file) goes on converting")
        case .stuck: return
        }
        converting(item, standing)
    }

    /// Spec 13 §5 and §7 — a converted file the control thread had no use for, moved into its folder and named by no entry: it goes again.
    func discard(_ copied: MediaImport.Copied) {
        enqueue { [self] in
            if let url = folders.url(for: copied.location), LocalFiles.mediaStat(url)?.size == copied.file.size { try? FileManager.default.removeItem(at: url) }
            if let poster = copied.poster.flatMap({ MediaLocation(copied.location.folder, $0) }), let url = folders.url(for: poster) {
                try? FileManager.default.removeItem(at: url)
            }
            reportedIDs.remove(copied.file.id)
            claimed.remove(copied.location)
            memo[copied.location] = nil
            convertedIDs = convertedIDs.filter { $0.value != copied.file.id }
        }
    }

    /// The engine is stopping: the helper is told to end, and nothing more is converted.
    public func stopConverting() { line.close() }
}
