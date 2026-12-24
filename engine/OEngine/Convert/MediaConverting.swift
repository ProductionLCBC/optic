// OEngine — Spec 13 §6, the seam between the import and the program that converts.

import Foundation

/// Spec 13 §6 — "It starts `oengine convert`, its own program again, at
/// background priority, one process for each file. It writes progress as lines
/// the engine reads." A seam, so the import's rules are tested without a codec
/// or a process (Spec 13 §12).
public protocol MediaConverting: Sendable {
    /// Starts converting `source` into `destination`; nil when it couldn't
    /// start. `told` is called from any thread: progress as it comes, then one
    /// `done` or `failed`, once nothing of it is left running. After
    /// `failed` nothing is at `destination`, or what is there is worth nothing.
    func start(_ source: URL, to destination: URL, told: @escaping @Sendable (ConversionNews) -> Void) -> (any ConversionRun)?
}

/// One conversion under way.
public protocol ConversionRun: AnyObject, Sendable {
    /// Spec 13 §6 — "The helper stops before its next frame; it isn't stopped from outside". Neither waits.
    func pause()
    func resume()
    /// Ends it: `failed` follows once it has gone.
    func end()
}

public enum ConversionNews: Equatable, Sendable {
    /// How much of the picture is done, 0 to 1. Said again while the new file is checked, so its silence means it is stuck.
    case progress(Double)
    case done(ConversionResult)
    /// Why, in words for the engine's log.
    case failed(String)
}
