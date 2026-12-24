// OCore — Spec 13 §5, importing a file that needs converting: whether it is, its name, and the place it takes.

import Foundation

extension MediaImport {
    /// Spec 13 §5, step 2 — "Opened and checked (§2). With no reason to
    /// convert it, it is copied in as today."
    public enum Treatment: Equatable, Sendable {
        case copy
        /// Converted, for these of §2's reasons.
        case convert([OptimizeReason])
        /// Spec 8 §3 — "refused with `unsupported`, naming the format"; nil when the file didn't open at all.
        case refuse(String?)
    }

    /// Spec 13 §2 and §5 — what becomes of a file once it is opened:
    ///
    /// - one that brings a deleted or missing item back "comes back as it was,
    ///   not converted";
    /// - asked for as it is (`original`), or with `optimizeOnImport` off,
    ///   nothing is converted: "a file Spec 8 takes comes in as it is, and
    ///   `codec` is refused as today";
    /// - otherwise it is converted for whatever reasons it has, and copied in
    ///   when it has none.
    public static func treatment(of read: MediaRead?, size: Int, bringsBack: Bool, original: Bool, optimize: Bool) -> Treatment {
        if bringsBack { return .copy }
        guard let read, let metadata = read.metadata else { return .refuse(read?.refusedFormat) }
        let format = read.refusedFormat
        if original || !optimize { return format.map { .refuse($0) } ?? .copy }
        let reasons = (metadata.facts ?? MediaFacts()).reasons(for: metadata, size: size, taken: format == nil)
        return reasons.isEmpty ? .copy : .convert(reasons)
    }

    /// Spec 13 §4 — "`.mov`, under the original's name: `Baptism.mp4` becomes
    /// `Baptism.mov`, numbered as any import is when the name is taken".
    public static func convertedName(of name: String) -> String {
        split(name).0 + ".mov"
    }

    /// Spec 13 §5, step 1 — an item that is still in the index takes the place
    /// of the converted item made from it, which has gone: Optimize kept the
    /// old file, its converted item was deleted, and the old file was dropped
    /// again. Its cues have it back; nothing is copied, so the outcome is
    /// `known`.
    public static func takePlace(id: String, of gone: String, library: inout MediaIndex, machine: inout MediaLocalIndex, libraryWritable: Bool,
                                 state: (MediaLocation) -> MediaFileState) -> (MediaImportOutcome, [MediaIndexChange]) {
        guard let (entry, tier) = MediaResolver.entry(for: id, library: library, machine: machine),
              let location = MediaResolver.location(of: entry, tier: tier, overrides: machine.overrides).location else { return (.refused(.changed, nil), []) }
        guard isGone(gone, library: library, machine: machine, state: state) else { return (.known(id), []) }
        guard canTakePlace(id, of: gone, library: library, machine: machine, libraryWritable: libraryWritable) else {
            return (.refused(.readOnlyLibrary, nil), [])
        }
        return (.known(id), replaceGone(gone, by: id, from: nil, at: location, library: &library, machine: &machine, libraryWritable: libraryWritable))
    }

    /// Spec 13 §5, step 1 and Spec 8 §3, the rows "Already in the media root"
    /// and "Already in `machine/media/`" — the same original, imported from
    /// where it lies: the item the walk has there, and the converted item that
    /// has gone whose place it takes (`takePlace`). Nil for any other file.
    public static func inPlaceTakes(_ found: MediaFound?, library: MediaIndex, machine: MediaLocalIndex,
                                    state: (MediaLocation) -> MediaFileState) -> (id: String, of: String)? {
        guard case .file(let file)? = found,
              let resolved = MediaResolver.resolve(file.id, library: library, machine: machine), resolved.id != file.id, resolved.entry.optimized != nil,
              isGone(resolved.id, library: library, machine: machine, state: state),
              !isGone(file.id, library: library, machine: machine, state: state) else { return nil }
        return (file.id, resolved.id)
    }

    /// Whether an item's own file is deleted or missing, or neither index holds the item.
    static func isGone(_ id: String, library: MediaIndex, machine: MediaLocalIndex, state: (MediaLocation) -> MediaFileState) -> Bool {
        MediaResolver.ownPresence(of: id, library: library, machine: machine, state: state) != .ok
    }

    /// The map that leads the item that went to the new one: the library's
    /// while both are the library's, so every campus follows it; the machine's
    /// own where either is only here.
    private static func mapTier(from gone: String, to tier: MediaTier, library: MediaIndex, machine: MediaLocalIndex) -> MediaTier {
        tier == .library && MediaResolver.entry(for: gone, library: library, machine: machine)?.tier == .library ? .library : .machine
    }

    /// Whether this machine may write what taking a place changes: the map
    /// that leads the old id on, and a mapping of the library's that leaves the
    /// new one, which would lead it straight back. A `readOnlyMasters` machine
    /// changes nothing of the library's (Spec 8 §2).
    static func canTakePlace(_ new: String, of gone: String, library: MediaIndex, machine: MediaLocalIndex,
                             libraryWritable: Bool) -> Bool {
        libraryWritable || (MediaResolver.entry(for: gone, library: library, machine: machine)?.tier == .machine && library.replaced[new] == nil)
    }

    /// Spec 13 §5, step 1 — "the item it makes takes the old one's place as a
    /// re-export's landing does (Spec 8 §4): the old id is mapped to the new
    /// one, the new one takes its defaults, and the undo steps that name the
    /// old one go", with the original's own id: it leads to the new item, or,
    /// when the new item is the original itself, "the mapping from its own id
    /// goes". An item someone has set up keeps its own defaults, as it does
    /// when it lands or replaces (Spec 8 §4, §6). `canTakePlace` has said this
    /// machine may.
    static func replaceGone(_ gone: String, by new: String, from original: String?, at location: MediaLocation, library: inout MediaIndex,
                            machine: inout MediaLocalIndex, libraryWritable: Bool) -> [MediaIndexChange] {
        guard let old = MediaResolver.entry(for: gone, library: library, machine: machine)?.entry,
              let newTier = MediaResolver.entry(for: new, library: library, machine: machine)?.tier else { return [] }
        let tier = mapTier(from: gone, to: newTier, library: library, machine: machine)
        var changes: [MediaIndexChange] = []
        if let was = machine.replaced.removeValue(forKey: new) { changes.append(.unmapped(id: new, tier: .machine, was: was)) }
        if libraryWritable, let was = library.replaced.removeValue(forKey: new) { changes.append(.unmapped(id: new, tier: .library, was: was)) }
        func map(_ from: String) {
            // The machine's own mapping would win over the library's.
            if tier == .library {
                machine.replaced[from] = nil
                library.replaced[from] = new
            } else {
                machine.replaced[from] = new
            }
        }
        map(gone)
        if let original, original != new { map(original) }
        func inherit(_ entry: inout MediaEntry) {
            guard entry.defaults == MediaDefaults(), old.defaults != MediaDefaults() else { return }
            entry.defaults = old.defaults
            if entry.kind == .video, entry.poster != nil { entry.poster = MediaPosters.posterPath(of: entry) }
        }
        if let i = machine.position(of: new) {
            inherit(&machine.entries[i])
        } else if libraryWritable, let i = library.position(of: new) {
            inherit(&library.entries[i])
        }
        changes.append(.landed(old: gone, new: new, tier: tier, location: location))
        return changes
    }
}
