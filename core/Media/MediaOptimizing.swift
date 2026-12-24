// OCore — Spec 13 §7, Optimize by hand: what it takes, and the step it ends in.

import Foundation

/// Spec 13 §7 — "`media optimize HASH` converts an item already in the
/// library, whether or not §2 finds a reason".
public enum MediaOptimizing {
    /// What an accepted `media optimize` does.
    public enum Start: Equatable, Sendable {
        case convert
        /// Spec 13 §7 — after an undo, "Optimize on the old one again finds it
        /// and only replaces": the item an earlier conversion made.
        case replace(with: String)
    }

    /// Spec 13 §7 — "It is answered `ok` with a `job` once the item is a
    /// present video that was neither converted nor replaced already,
    /// `badValue` otherwise ... A read-only library's item is refused with
    /// `readOnlyLibrary`."
    public static func check(_ id: String, library: Library, machine: Machine, isPresent: (String) -> Bool) -> Result<Start, Rejection> {
        func refuse(_ reason: RejectionReason, _ message: String) -> Result<Start, Rejection> { .failure(Rejection(reason: reason, message: message)) }
        guard let (entry, tier) = MediaResolver.entry(for: id, library: library.mediaIndex, machine: machine.mediaLocal) else {
            return refuse(.unknownObject, "\(id) isn't in either media index")
        }
        if tier == .library, machine.settings.libraryMode != .writable {
            return refuse(.readOnlyLibrary, "\(id) is library media, which a readOnlyMasters machine doesn't change")
        }
        guard entry.kind == .video else { return refuse(.badValue, "only a video is converted") }
        guard !entry.isDeleted, isPresent(id) else { return refuse(.badValue, "its file isn't there to convert") }
        guard entry.optimized == nil else { return refuse(.badValue, "it was converted already") }
        guard !isReplaced(id, library: library, machine: machine) else { return refuse(.badValue, "it was replaced already") }
        // One conversion's file and a later one's: the newest, and the last made of those.
        let entries = tier == .library ? library.mediaIndex.entries : machine.mediaLocal.entries
        let done = entries.filter { made in
            made.optimized?.from == id && !made.isDeleted && isPresent(made.id) && !isReplaced(made.id, library: library, machine: machine)
        }
        let newest = done.max { a, b in (a.optimized?.by ?? 0, a.addedAt ?? "", a.id) < (b.optimized?.by ?? 0, b.addedAt ?? "", b.id) }
        return .success(newest.map { .replace(with: $0.id) } ?? .convert)
    }

    static func isReplaced(_ id: String, library: Library, machine: Machine) -> Bool {
        MediaResolver.chain(from: id, library: library.mediaIndex, machine: machine.mediaLocal).reached != id
    }

    /// What a finished Optimize replaces the item with.
    public enum Made: Equatable, Sendable {
        /// Spec 13 §7 — the converted file, checked and moved into the old one's folder: "in the index that holds the old one".
        case file(MediaImport.Copied)
        /// An item an earlier conversion made.
        case item(String)
    }

    /// Spec 13 §7 — "If the item is deleted or replaced meanwhile, or the
    /// replace is refused for any other reason, the job ends and keeps
    /// nothing, and its row says why": the reason its `done` event has, and
    /// what the log says.
    public struct Ended: Error, Equatable, Sendable {
        public var reason: MediaImportRefusal
        public var message: String

        public init(reason: MediaImportRefusal, message: String) {
            self.reason = reason
            self.message = message
        }
    }

    /// Spec 13 §7 — "the engine ... indexes it and runs `media replace OLD
    /// NEW` ... in one step": the roots with the new entry in them and every
    /// use of the old one moved to it.
    static func finish(old: String, made: Made, library: Library, machine: Machine, now: String) -> Result<MediaEdits.Outcome, Ended> {
        guard let (entry, tier) = MediaResolver.entry(for: old, library: library.mediaIndex, machine: machine.mediaLocal), !entry.isDeleted else {
            return .failure(Ended(reason: .changed, message: "\(old) was deleted while it was converted"))
        }
        guard !isReplaced(old, library: library, machine: machine) else {
            return .failure(Ended(reason: .changed, message: "\(old) was replaced while it was converted"))
        }
        if tier == .library, machine.settings.libraryMode != .writable {
            return .failure(Ended(reason: .readOnlyLibrary, message: "\(old) is library media, which a readOnlyMasters machine doesn't change"))
        }
        var roots = (library: library, machine: machine)
        var added: [LibraryChange] = []
        let new: String
        switch made {
        case .item(let id):
            new = id
        case .file(let copied):
            new = copied.file.id
            guard copied.tier == tier, let metadata = copied.metadata else {
                return .failure(Ended(reason: .changed, message: "\(old) moved between the library and this machine while it was converted"))
            }
            if MediaResolver.entry(for: new, library: library.mediaIndex, machine: machine.mediaLocal) == nil {
                var entry = MediaWalk.entry(id: new, location: copied.location, file: copied.file, metadata: metadata, addedAt: now)
                entry.poster = copied.poster
                entry.optimized = copied.optimized
                if tier == .library { roots.library.mediaIndex.add(entry) } else { roots.machine.mediaLocal.add(entry) }
                added.append(MediaIndexDiff.change(new))
            }
        }
        switch MediaEdits.replace(old: old, new: new, library: roots.library, machine: roots.machine) {
        case .failure(let rejection):
            return .failure(Ended(reason: rejection.reason == .readOnlyLibrary ? .readOnlyLibrary : .changed, message: rejection.message))
        case .success(var outcome):
            outcome.changes = added + outcome.changes
            return .success(outcome)
        }
    }
}
