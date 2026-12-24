// OCore — Spec 13 §7, the step an Optimize by hand ends in, at the runner.

import Foundation

extension CommandRunner {
    /// Spec 13 §7 — "When its file has passed the check, the engine ...
    /// indexes it ... and runs `media replace OLD NEW` with the source that
    /// asked, in one step": one line with its inverse, one step on the undo
    /// stack, "made when the conversion ends, so ⌘Z just after undoes it and
    /// not the edit before, and nothing undone before it can be redone".
    ///
    /// Spec 13 §7 and Spec 5 §7 — "A job accepted before the station was
    /// locked finishes, its replace with it": the operator lock isn't asked
    /// here, since the command that asked for the job passed it. A failure
    /// changes nothing.
    public static func finishOptimize(old: String, made: MediaOptimizing.Made, group: GroupID, source: CommandSource, state: ShowState,
                                      context: ProjectionContext, history: UndoHistory, now: String) -> Result<RunOutcome, MediaOptimizing.Ended> {
        switch MediaOptimizing.finish(old: old, made: made, library: context.library, machine: context.machine, now: now) {
        case .failure(let ended):
            return .failure(ended)
        case .success(let applied):
            var runner = Runner(state: state, context: context, editing: EditContext(state: state, timestamp: now))
            runner.history = history
            let before = (library: context.library, machine: context.machine)
            runner.adopt(applied.library, applied.machine)
            let line = ExecutedCommand(group: group, source: source, command: .media(applied.logged), result: applied.isNoop ? .noop : .ok, effects: [],
                                       inverse: applied.inverse.map(Command.media), changes: applied.changes)
            runner.executed.append(line)
            runner.remember(line, before: before)
            runner.refreshKept()
            return .success(RunOutcome(state: runner.state, executed: runner.executed, library: runner.context.library, machine: runner.context.machine,
                                       kept: runner.context.kept, history: runner.history))
        }
    }
}
