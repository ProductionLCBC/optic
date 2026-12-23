// OEngine — Spec 4 §6 and §11, the source of an item that is sound with no picture.

import Foundation
import OCore

extension MediaKind {
    /// Spec 4 §11 — "Audio-only media and audio sets": sound, and no picture to decode or draw.
    var isSoundOnly: Bool { self == .audio || self == .audioSet }
}

/// Spec 4 §6 — an audio-only source "contributes no texture". It holds the
/// instance's place beside the sound, which `AudioFileDecoder` reads as it
/// does a video's (Spec 4 §11), and is ready from the start: there is no first
/// frame to wait for, so the instance's clock, seeks and end action run as any
/// timed media's do. A video reader had stood here, failed on a file with no
/// video track and was never ready, so the item's position never moved and its
/// end action never came.
public final class SoundOnlySource: ContentSource {
    public init() {}

    public var layout: SourceLayout { .linearRGBA16 }
    public var size: PixelSize { PixelSize(width: 0, height: 0) }
    public var isReady: Bool { true }
    public var queueDepth: Int { 0 }
    public func pick(mediaTimeMs: Double, into frame: inout PickedFrame) -> PickResult { .nothing }
    public func release() {}
}
