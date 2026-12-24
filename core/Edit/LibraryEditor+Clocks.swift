// OCore — Spec 5 §3 and Spec 12 §6: `edit clocks PATH VALUE`, this Mac's
// timecode input, its offset and the first slot's hour. Machine-level, so they
// pass on a `readOnlyMasters` machine (Spec 5 §7).

import Foundation

extension Editor {
    /// Spec 5 §3 — "`clocks` for this Mac's timecode input, offset and first
    /// hour (Spec 12 §4)"; Spec 12 §6 — "`edit clocks timecode.input {…}`,
    /// `edit clocks timecode.offsetMs 50` and `edit clocks timecode.firstHour
    /// 2`. `null` clears each but the last two."
    mutating func editClocks(_ action: EditAction) throws -> (EditCommand, EditCommand?) {
        let logged = EditCommand(.clocks, action)
        guard case .set(let path, let value) = action else {
            throw reject(.badValue, "\(action.verb) does not apply to clocks.json; set one of its timecode parts")
        }
        if path == "timecode.input", let field = EditFields.clocks.field(at: EditPath(components: ["timecode", "input"])), field.problem(with: value) != nil {
            throw reject(.badValue, "a timecode input is {\"channel\": N, \"device\": UID, \"kind\": \"ltc\"}, its channel counted from 1, {\"device\": ID, \"kind\": \"mtc\"} or null")
        }
        let old = machine.clocks
        // The settings are left out of the file while none is set (Spec 12 §4), so an edit always finds them to set one in.
        let tree = encode(old).setting("timecode", to: encode(old.timecode))
        let part = try editPart(action, table: EditFields.clocks, tree: tree, of: "clocks.json", owner: nil)
        guard let inverse = part.inverse else { return (logged, nil) }
        let updated: Clocks = try read(part.tree, "clocks.json")
        guard updated != old else { return (logged, nil) }
        if let input = updated.timecode.input, input != old.timecode.input, input.isKnown, input.device.isEmpty {
            // Spec 5 §6 — "The input's device needn't be there: it may come back"; but it is named.
            throw reject(.badValue, "a timecode input names its device")
        }
        machine.clocks = updated
        changes.append(LibraryChange(object: "clocks", address: [:], paths: [part.path]))
        return (logged, EditCommand(.clocks, inverse))
    }
}
