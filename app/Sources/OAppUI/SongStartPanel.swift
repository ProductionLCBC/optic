// OAppUI — Spec 12 §7, Timecode Start…: where a song starts in timecode, for a playlist's item or a list in the Library.

import AppKit
import OApp
import OCore

/// The form: one field, the line under it, then Clear at the left and Cancel and Set at the right. Its words and what it
/// sends are the model's (`SongStartForm`).
@MainActor
struct SongStartPanel {
    static let width: CGFloat = 300
    let panel: PromptView
    let field: TypedField
    let clear: FlatButton

    static func make(_ start: SongStartForm, model: ShowModel) -> SongStartPanel {
        var form = start
        let panel = PromptView(heading: Strings.text(.startHeading), width: width)
        panel.save.title = Strings.text(.transportClearFormSet)
        let field = TypedField(kind: .edit)
        field.stringValue = form.typed
        field.placeholderString = TimecodeWording.placeholder(form.otherwise)
        Kit.dressField(field, digits: .tabular)
        panel.addRow("", field)
        field.setAccessibilityLabel(Strings.text(.startHeading))
        let clear = FlatButton(Strings.text(.transportClear), style: .bare)
        clear.isEnabled = form.own != nil
        panel.lead = clear
        let show = { [weak panel, weak field] in
            panel?.save.isEnabled = !form.isWrong
            field?.layer?.borderColor = (form.isWrong ? Palette.live : Palette.hairlineStrong).cgColor
            panel?.say(TimecodeWording.line(form), isWrong: form.isWrong)
        }
        field.onType = { [weak field] in
            form.typed = field?.stringValue ?? ""
            show()
        }
        field.onReturn = { [weak panel] in panel?.commit() }
        field.onEscape = { [weak panel] in panel?.onClose?() }
        panel.onSave = { [weak model, weak field] in
            guard let model else { return nil }
            form.typed = field?.stringValue ?? ""
            if form.isWrong { return .invalid(Strings.text(.startWrong)) }
            return model.set(form.set(comingIn: model.timecodeRateComingIn), for: form.place).map(PromptView.PromptProblem.cannot)
        }
        clear.onPress = { [weak model, weak panel] in
            guard let model, let panel else { return }
            panel.close(after: model.set(form.clear(), for: form.place).map(PromptView.PromptProblem.cannot))
        }
        show()
        panel.finish()
        return SongStartPanel(panel: panel, field: field, clear: clear)
    }
}

/// A field that says each time its words change, for a form that checks them as they are typed.
@MainActor
final class TypedField: ShowField, NSTextFieldDelegate {
    var onType: (() -> Void)?
    var onReturn: (() -> Void)?

    override init(kind: FieldKind) {
        super.init(kind: kind)
        delegate = self
        target = self
        action = #selector(returned)
    }

    func controlTextDidChange(_ notification: Notification) { onType?() }

    @objc private func returned() { onReturn?() }
}
