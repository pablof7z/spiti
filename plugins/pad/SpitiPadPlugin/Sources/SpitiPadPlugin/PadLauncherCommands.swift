import Foundation
import SpitiPluginKit

extension PadUIPlugin {
    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        let pid = pluginID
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
                    let overlay = PluginEditorOverlay(
                        id: "pad.new", pluginID: pid, logicalPath: targetPath,
                        anchorRange: selection.utf16SourceRange, passagePreview: selection.selectedText
                    )
                    let pending = SingleShotAction<String>()
                    self.pendingCommentCompletions[overlay.invocationID] = { [weak self] threadID in
                        self?.pendingCommentCompletions.removeValue(forKey: overlay.invocationID)
                        if let threadID, !threadID.isEmpty {
                            pending.resolve(threadID)
                        } else {
                            pending.cancel()
                        }
                    }
                    let accepted = context.editor.presentEditorOverlay(overlay, from: selection) { [weak self] in
                        self?.finishCommentInvocation(overlay.invocationID, threadID: nil)
                    }
                    guard accepted else {
                        self.pendingCommentCompletions.removeValue(forKey: overlay.invocationID)
                        throw PadMissingCommentSelectionError()
                    }
                    guard let threadID = await pending.value() else {
                        self.pendingCommentCompletions.removeValue(forKey: overlay.invocationID)
                        throw PadCommentCancelledError()
                    }
                    return .object([
                        "path": .string(targetPath),
                        "annotation": .string(threadID),
                    ])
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

    func finishCommentInvocation(_ invocationID: UUID, threadID: String?) {
        let handler = pendingCommentCompletions.removeValue(forKey: invocationID)
        handler?(threadID)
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
