// OCore — Spec 8 §2, the media commands (a Spec 2 §3 addition).

import Foundation

/// Spec 8 §6 — one reference `media replace` rewrote: "The logged command
/// lists the references it rewrote, each named as Spec 5 §3 addresses it".
/// `object` is the kind of thing holding the reference (`cue`, `macro`,
/// `keys`), `address` its address as Spec 5 §4's object form carries it
/// (`list` and `cue` for a cue; `macro` for a macro; `device` and `key` for a
/// key binding; `at`, its position, for a scheduler entry, which has no
/// identity of its own, Spec 5 §3), and `path` the dotted path to the ref
/// inside it (`commands.2.content.ref`). Encoded flat: `object`, the address
/// keys and `path`.
public struct MediaReference: Codable, Equatable, Sendable {
    public var object: String
    public var address: [String: JSONValue]
    public var path: String

    public init(object: String, address: [String: JSONValue], path: String) {
        self.object = object
        self.address = address
        self.path = path
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        object = try c.decode(String.self, forKey: Key("object"))
        path = try c.decode(String.self, forKey: Key("path"))
        address = try decoder.unknownKeys(besides: ["object", "path"])
    }

    public func encode(to encoder: Encoder) throws {
        try encoder.encode(unknownKeys: address)
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(object, forKey: Key("object"))
        try c.encode(path, forKey: Key("path"))
    }
}

/// Spec 8 §6 — one mapping in a `replaced` map: `from` → `to` in the index
/// that holds it.
public struct MediaMapping: Codable, Equatable, Hashable, Sendable {
    public var index: MediaTier
    public var from: String
    public var to: String

    public init(index: MediaTier, from: String, to: String) {
        self.index = index
        self.from = from
        self.to = to
    }
}

/// Spec 8 §6 — "the mappings it removed or added".
public struct MediaMappingChanges: Codable, Equatable, Sendable {
    public var removed: [MediaMapping]
    public var added: [MediaMapping]

    public init(removed: [MediaMapping] = [], added: [MediaMapping] = []) {
        self.removed = removed
        self.added = added
    }

    private enum CodingKeys: String, CodingKey { case removed, added }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        removed = try c.decodeIfPresent([MediaMapping].self, forKey: .removed) ?? []
        added = try c.decodeIfPresent([MediaMapping].self, forKey: .added) ?? []
    }
}

/// Spec 8 §6 — what a `media replace` did, which its logged form records and
/// its inverse, `media unreplace`, puts back: "the references it rewrote ...,
/// the mappings it removed or added, and NEW's defaults before the command".
/// `defaults` is null when NEW kept its own (choice M-3).
public struct MediaReplaceRecord: Equatable, Sendable {
    public var refs: [MediaReference]
    public var mapping: MediaMappingChanges
    public var defaults: MediaDefaults?

    public init(refs: [MediaReference] = [], mapping: MediaMappingChanges = MediaMappingChanges(), defaults: MediaDefaults? = nil) {
        self.refs = refs
        self.mapping = mapping
        self.defaults = defaults
    }

    /// The keys of the object form it fills.
    public static let keys = ["refs", "mapping", "defaults"]
}

/// Spec 8 §6 — one file a `media delete` moved: "the command is logged with
/// where each file came from and where the Trash put it". Encoded flat:
/// `folder`, `path` and `trash`.
public struct MediaTrashedFile: Codable, Equatable, Hashable, Sendable {
    public var location: MediaLocation
    /// The absolute path the Trash gave the file.
    public var trash: String

    public init(location: MediaLocation, trash: String) {
        self.location = location
        self.trash = trash
    }

    private enum CodingKeys: String, CodingKey { case folder, path, trash }

    public init(from decoder: Decoder) throws {
        location = try MediaLocation(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trash = try c.decode(String.self, forKey: .trash)
    }

    public func encode(to encoder: Encoder) throws {
        try location.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trash, forKey: .trash)
    }
}

/// Spec 13 §8 — how an import brings its PATH in: `original`, "comes in as it
/// is (§5)", or `set`, "a folder's songs become a set (§9)".
public enum MediaImportAs: String, Codable, CaseIterable, Equatable, Sendable {
    case original, set
}

/// Spec 13 §8 — "JOB is a job's id as its command's result gave it, `j-` and
/// eight hex digits."
public enum MediaJobID {
    /// The id in lowercase, or nil when the word isn't one.
    public static func normalized(_ word: String) -> String? {
        let lower = word.lowercased()
        guard lower.hasPrefix("j-") else { return nil }
        let hex = lower.dropFirst(2)
        guard hex.count == 8, hex.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else { return nil }
        return lower
    }
}

/// Spec 8 §2 — the media commands, as Spec 2 §3 lists them, and Spec 13 §8's
/// beside them:
///
/// | Text | Object |
/// | --- | --- |
/// | `media import "PATH" [original \| set]` | `media.import` `{path, as}` |
/// | `media rebuild` | `media.rebuild` |
/// | `media replace HASH HASH` | `media.replace` `{old, new}` |
/// | `media delete HASH` | `media.delete` `{id}` |
/// | `media undelete HASH {…}` | `media.undelete` `{id, files}` |
/// | `media unreplace HASH HASH {…}` | `media.unreplace` `{old, new, refs, mapping, defaults}` |
/// | `media optimize HASH` | `media.optimize` `{id}` |
/// | `media original JOB ["FILE"]` | `media.original` `{job, file}` |
/// | `media cancel JOB ["FILE"]` | `media.cancel` `{job, file}` |
///
/// "The two inverses carry their recorded details as a JSON body, as Spec 5's
/// edit forms do". As logged, `media replace` and `media delete` carry what
/// they did the same way (Spec 8 §6), so the text form prints it as one JSON
/// object at the end, as an edit's picks print (Spec 5 §4), and
/// `parse(print(x)) == x` holds for the logged form too.
public enum MediaCommand: Equatable, Sendable {
    case importFile(path: String, as: MediaImportAs? = nil)
    case rebuild
    case replace(old: String, new: String, record: MediaReplaceRecord?)
    case delete(id: String, files: [MediaTrashedFile]?)
    case undelete(id: String, files: [MediaTrashedFile])
    case unreplace(old: String, new: String, record: MediaReplaceRecord)
    /// Spec 13 §7 — "converts an item already in the library, whether or not §2 finds a reason".
    case optimize(id: String)
    /// Spec 13 §8 — "Uses the original in a waiting or converting import (§5)". "FILE is one file of a folder's job, as the
    /// topic names it; without it, every file of the job still waiting or converting."
    case original(job: String, file: String?)
    /// Spec 13 §8 — "Ends a waiting or converting job".
    case cancel(job: String, file: String?)

    /// Spec 2 §3 — every `cmd` of the family.
    public static let commandNames: Set<String> = [
        "media.import", "media.rebuild", "media.replace", "media.delete", "media.undelete", "media.unreplace",
        "media.optimize", "media.original", "media.cancel",
    ]

    /// Spec 2 §4 — `cmd` is `target.verb`.
    public var cmd: String {
        switch self {
        case .importFile: return "media.import"
        case .rebuild: return "media.rebuild"
        case .replace: return "media.replace"
        case .delete: return "media.delete"
        case .undelete: return "media.undelete"
        case .unreplace: return "media.unreplace"
        case .optimize: return "media.optimize"
        case .original: return "media.original"
        case .cancel: return "media.cancel"
        }
    }

    /// Spec 8 §2 — "`media replace`, `media delete` and their inverses are
    /// ordinary edits, undone and redone through Spec 5 §8"; import and
    /// rebuild are logged and not undoable. Spec 13 §8 — nor are its three:
    /// "none; the `media replace` it ends in, edit".
    public var isEdit: Bool {
        switch self {
        case .importFile, .rebuild, .optimize, .original, .cancel: return false
        case .replace, .delete, .undelete, .unreplace: return true
        }
    }

    /// Spec 8 §6 — `media delete` and `media undelete`, which move files to
    /// and from the Trash before they apply. Spec 13 §9 — "Deleting one, `media
    /// delete set:…`, moves no file", so it applies with its group.
    public var movesFiles: Bool {
        switch self {
        case .delete(let id, _), .undelete(let id, _): return !MediaID.isSet(id)
        case .importFile, .rebuild, .replace, .unreplace, .optimize, .original, .cancel: return false
        }
    }
}

extension Command {
    /// Spec 8 §6 — a `media delete` or `media undelete`.
    public var movesFiles: Bool {
        if case .media(let media) = self { return media.movesFiles }
        return false
    }
}

extension MediaCommand {
    /// The media ids the command names, in the order it names them.
    public var ids: [String] {
        switch self {
        case .importFile, .rebuild, .original, .cancel: return []
        case .optimize(let id): return [id]
        case .replace(let old, let new, _), .unreplace(let old, let new, _): return [old, new]
        case .delete(let id, _), .undelete(let id, _): return [id]
        }
    }

    // MARK: - The object form (Spec 2 §4)

    /// Spec 2 §4 — the command from its object form's parameters; a
    /// `DecodingError` when they don't fit.
    public init(cmd: String, fields: [String: JSONValue]) throws {
        func string(_ key: String) throws -> String {
            guard case .string(let s)? = fields[key] else { throw MediaCommand.bad(cmd, "\(key) must be a string") }
            return s
        }
        func job() throws -> String {
            guard let id = MediaJobID.normalized(try string("job")) else { throw MediaCommand.bad(cmd, "job is j- and eight hex digits") }
            return id
        }
        func file() throws -> String? { try decoded(String.self, "file") }
        func decoded<T: Decodable>(_ type: T.Type, _ key: String) throws -> T? {
            guard let value = fields[key], value != .null else { return nil }
            return try JSONCoding.decode(type, from: value)
        }
        func record() throws -> MediaReplaceRecord? {
            guard MediaReplaceRecord.keys.contains(where: { fields[$0] != nil }) else { return nil }
            return MediaReplaceRecord(refs: try decoded([MediaReference].self, "refs") ?? [],
                                      mapping: try decoded(MediaMappingChanges.self, "mapping") ?? MediaMappingChanges(),
                                      defaults: try decoded(MediaDefaults.self, "defaults"))
        }
        switch cmd {
        case "media.import": self = .importFile(path: try string("path"), as: try decoded(MediaImportAs.self, "as"))
        case "media.rebuild": self = .rebuild
        case "media.replace": self = .replace(old: try string("old"), new: try string("new"), record: try record())
        case "media.delete": self = .delete(id: try string("id"), files: try decoded([MediaTrashedFile].self, "files"))
        case "media.undelete":
            guard let files = try decoded([MediaTrashedFile].self, "files") else { throw MediaCommand.bad(cmd, "files is missing") }
            self = .undelete(id: try string("id"), files: files)
        case "media.unreplace":
            self = .unreplace(old: try string("old"), new: try string("new"), record: try record() ?? MediaReplaceRecord())
        case "media.optimize": self = .optimize(id: try string("id"))
        case "media.original": self = .original(job: try job(), file: try file())
        case "media.cancel": self = .cancel(job: try job(), file: try file())
        default:
            throw MediaCommand.bad(cmd, "not a media command")
        }
    }

    static func bad(_ cmd: String, _ message: String) -> DecodingError {
        DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "\(cmd): \(message)"))
    }

    /// Spec 2 §4 — the object form's parameters, everything but `cmd`.
    public var fields: [String: JSONValue] {
        func encoded<T: Encodable>(_ value: T) -> JSONValue { (try? JSONCoding.encode(value)) ?? .null }
        func record(_ r: MediaReplaceRecord, into fields: inout [String: JSONValue]) {
            fields["refs"] = encoded(r.refs)
            fields["mapping"] = encoded(r.mapping)
            fields["defaults"] = r.defaults.map(encoded) ?? .null
        }
        var out: [String: JSONValue] = [:]
        switch self {
        case .importFile(let path, let how):
            out["path"] = .string(path)
            if let how { out["as"] = .string(how.rawValue) }
        case .optimize(let id): out["id"] = .string(id)
        case .original(let job, let file), .cancel(let job, let file):
            out["job"] = .string(job)
            if let file { out["file"] = .string(file) }
        case .rebuild: break
        case .replace(let old, let new, let r):
            out["old"] = .string(old)
            out["new"] = .string(new)
            if let r { record(r, into: &out) }
        case .unreplace(let old, let new, let r):
            out["old"] = .string(old)
            out["new"] = .string(new)
            record(r, into: &out)
        case .delete(let id, let files):
            out["id"] = .string(id)
            if let files { out["files"] = encoded(files) }
        case .undelete(let id, let files):
            out["id"] = .string(id)
            out["files"] = encoded(files)
        }
        return out
    }
}
