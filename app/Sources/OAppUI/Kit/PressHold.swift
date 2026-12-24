// OAppUI — the kit's guard over buttons that have just changed under the pointer.

import AppKit

/// Spec 10 §4 — nothing moves under the pointer. Where it can't be helped, a file's conversion ending, a row of the pool's
/// jobs leaving, the place that changed takes no press for a double-click's time: the second click of a double-click on Go
/// Live isn't one on the Stop that has come back under it, and a click aimed at Cancel as a conversion ends isn't one on
/// what has taken its place (G-283). The keyboard and VoiceOver, which press a button by its name, aren't held up.
///
/// It draws nothing, and lies over everything else in its cell or row; while it holds nothing, no press finds it.
@MainActor
final class PressHold: NSView {
    private var places: [NSRect] = []
    private var until: TimeInterval = -.infinity
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval) {
        self.now = now
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// Holds these places, in its own coordinates, for `seconds` from now.
    func hold(_ places: [NSRect], for seconds: TimeInterval) {
        let places = places.filter { !$0.isEmpty }
        guard !places.isEmpty else { return }
        self.places = now() < until ? self.places + places : places
        until = now() + seconds
    }

    /// Whether a press at a point of its own would be let go by.
    func holds(_ point: NSPoint) -> Bool {
        now() < until && places.contains { $0.contains(point) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        holds(superview.map { convert(point, from: $0) } ?? point) ? self : nil
    }

    /// The press ends here.
    override func mouseDown(with event: NSEvent) {}
}
