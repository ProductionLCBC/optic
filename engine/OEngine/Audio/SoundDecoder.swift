// OEngine — Spec 4 §11 and Spec 13 §9, what fills an instance's rings.

import Foundation

/// Spec 4 §11 — the sound of one instance, decoded on a thread of its own into
/// one ring for each device it reaches: a file's (`AudioFileDecoder`), or an
/// audio set's, whose songs it mixes as one long sound (`AudioSetDecoder`,
/// Spec 13 §9). The control side holds it beside the instance's attachment.
public protocol SoundDecoder: AnyObject, Sendable {
    /// One ring per device, in the order the audio system asked for them.
    var rings: [AudioRing] { get }
    /// Spec 4 §12 — nothing of it can be read.
    var isFailed: Bool { get }
    func start()
    func stop()
}

extension SoundDecoder {
    /// The first ring: the clock device's.
    public var ring: AudioRing { rings[0] }
}

extension AudioFileDecoder: SoundDecoder {}
