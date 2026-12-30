import Foundation
import SpitiPluginKit

extension PadUIPlugin {
    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        return [
            PluginLauncherCommand(
                id: "comment",
                title: "Comment Here",
                subtitle: "Start an anchored comment thread on the current note",
                systemImage: "text.bubble",
                parameters: [
                    CommandParameter(
                        id: "path",
                        placeholder: "note",
                        kind: .path,
                        semanticType: .path,
                        isOptional: true,
                        acceptsFreeformPath: false
                    ),
                ],
                outputFields: [
                    PluginCommandOutputField(id: "path", label: "Note Path", semanticType: .path),
                    PluginCommandOutputField(id: "annotation", label: "Annotation", semanticType: .annotation, mayBeMissing: true),
                ],
                supportsPipelineExecution: true,
                requiresInteractiveUI: true,
                requiresMountedEditor: true,
                perform: { [weak self, weak context] invocation in
                    guard let self, let context,
                          let targetPath = invocation.stringArgument("path") ?? invocation.logicalPath else {
                        throw PadMissingCommandNoteError()
                    }
                    guard let selection = invocation.selection, selection.logicalPath == targetPath else {
                        throw PadMissingCommentSelectionError()
                    }
                    let waiter = SingleShotAction<PadCommentOutcome>()
                    guard self.presentComment(from: selection, context: context, waiter: waiter) else {
                        throw PadMissingCommentSelectionError()
                    }
                    switch await waiter.value() {
                    case .saved(let output): return output
                    case .unavailable: throw PluginNoteTargetUnavailable()
                    case nil: throw PadCommentCancelledError()
                    }
                }
            ),
            PluginLauncherCommand(
                id: "annotations",
                title: "Annotations",
                subtitle: "Show or hide the annotation toolbar for this note",
                systemImage: "highlighter",
                requiresMountedEditor: true,
                perform: { [weak self, weak context] invocation in
                    guard let self, let context, let targetPath = invocation.logicalPath else {
                        throw PadMissingCommandNoteError()
                    }
                    self.toggleAnnotationToolbar(for: targetPath, context: context)
                    return nil
                }
            ),
        ]
    }

}

private struct PadMissingCommandNoteError: LocalizedError {
    let errorDescription: String? = "A note is required for this command."
}

private struct PadCommentCancelledError: LocalizedError {
    let errorDescription: String? = "Comment cancelled."
}

private struct PadMissingCommentSelectionError: LocalizedError {
    let errorDescription: String? = "Select text or place the caret in the intended note, then invoke Comment Here again."
}
