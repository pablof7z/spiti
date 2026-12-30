import Foundation
import SpitiPluginKit
import SwiftUI

@MainActor
struct WorkspaceCommandCatalog {
    let dispatcher: WorkspaceSceneCommandDispatcher

    private var env: WorkspaceCommandEnvironment { dispatcher.environment }
    private var store: WorkspaceStore { env.store }

    private static func firstPathParameter(in parameters: [CommandParameter]) -> CommandParameter? {
        for parameter in parameters where parameter.kind == .path {
            return parameter
        }
        return nil
    }

    private static func indexByTarget(_ commands: [LauncherCommand]) -> [CommandTarget: LauncherCommand] {
        Dictionary(commands.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func globalCommand(for target: CommandTarget) -> LauncherCommand? {
        Self.indexByTarget(buildGlobalLauncherCommands())[target]
    }

    func makeTemplateCommand(
        _ template: TemplateChoice,
        scope: CanonicalLogicalPath?,
        destination: LauncherBoundTarget?
    ) -> LauncherCommand {
        var args: [String: CommandValue] = [NewNoteCommandArgs.template: .string(template.logicalPath.rawValue)]
        if let scope, !scope.isRoot {
            args[NewNoteCommandArgs.directory] = .string(scope.rawValue)
        }
        let target = CommandTarget.command(id: CommandID.newNote, boundArguments: args)
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: target,
                title: "New from Template: \(template.label)",
                category: scope == nil ? .note : .create,
                systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
                keywords: ["template", "new", "create", template.title, template.displayPath],
                launcherTextParameterID: scope != nil ? NewNoteCommandArgs.title : nil,
                boundTarget: destination,
                footerVerb: "create"
            )
        )
    }

    func makePinnedCommand(_ resolved: ResolvedPinnedCommand, contextNotePath: String?) -> LauncherCommand {
        let title = store.commandCatalog.displayTitle(for: resolved)
        let icon = store.commandCatalog.displayIcon(for: resolved)
        let subtitle = resolved.label != nil ? resolved.placementSummary : nil
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: resolved.target,
                title: title,
                subtitle: subtitle,
                category: .pinned,
                systemImage: icon,
                keywords: ["pinned", title],
                footerVerb: "run"
            )
        )
    }

    /// Single source of truth for all path-targeted commands and pins (used both
    /// for active-note context at root and for drilled-in path scopes via Tab).
    func buildPathTargetCommands(
        scope canonicalScope: CanonicalLogicalPath,
        activeNotePath: String?,
        includeScopedCreation: Bool
    ) -> [LauncherCommand] {
        var commands: [LauncherCommand] = []
        guard let target = LauncherRanker.resolveTarget(
            forScope: canonicalScope,
            entries: store.index.entries,
            pathCatalog: store.pathCatalog
        ) else { return [] }
        let isActiveNote = activeNotePath != nil

        func pathTarget(for id: String) -> CommandTarget {
            if isActiveNote {
                return .command(id: id)
            }
            return .command(id: id, boundArguments: [PathActionCommandArgs.path: .string(canonicalScope.authoredPath)])
        }

        func add(
            _ id: String,
            target explicitTarget: CommandTarget? = nil,
            title: String,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            launcherTextParameterID: String? = nil,
            isDestructive: Bool = false,
            footerVerb: String = "run"
        ) {
            commands.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: explicitTarget ?? pathTarget(for: id),
                    title: title,
                    subtitle: nil,
                    category: category,
                    systemImage: systemImage,
                    keywords: keywords,
                    launcherTextParameterID: launcherTextParameterID,
                    isDestructive: isDestructive,
                    boundTarget: target,
                    footerVerb: footerVerb
                )
            ))
        }

        // 0. Open appears first in Path Actions so Right Arrow on Open edits its Target.
        if !isActiveNote {
            add(
                CommandID.openURI,
                target: .openURI(canonicalScope.authoredPath),
                title: "Open",
                category: .navigation,
                systemImage: "arrow.up.forward.app",
                keywords: ["open", "show", "view", "tab", "split", "window", target.title],
                footerVerb: "open"
            )
        }

        // 1. Pinned commands for this path
        let resolvedPins = store.resolvedPinnedCommands(in: canonicalScope)
        for resolved in resolvedPins {
            commands.append(makePinnedCommand(resolved, contextNotePath: activeNotePath))
        }

        // 2. Scoped creation commands when drilled into a path
        if includeScopedCreation {
            let dirArgs: [String: CommandValue] = canonicalScope.isRoot
                ? [:]
                : [NewNoteCommandArgs.directory: .string(canonicalScope.authoredPath)]
            add(
                CommandID.newNote,
                target: .command(id: CommandID.newNote, boundArguments: dirArgs),
                title: "New Note",
                category: .create,
                systemImage: "square.and.pencil",
                keywords: ["new", "create", "note", "draft"],
                launcherTextParameterID: NewNoteCommandArgs.title,
                footerVerb: "create"
            )
            add(
                CommandID.newView,
                target: .command(id: CommandID.newView, boundArguments: dirArgs),
                title: "New View",
                category: .create,
                systemImage: "rectangle.grid.1x2",
                keywords: ["new", "create", "view", "kanban", "calendar", "todos", "contacts"],
                launcherTextParameterID: NewNoteCommandArgs.title,
                footerVerb: "create"
            )
            add(
                CommandID.newContact,
                target: .command(id: CommandID.newContact, boundArguments: dirArgs),
                title: "New Contact",
                category: .create,
                systemImage: "person.crop.circle.badge.plus",
                keywords: ["new", "create", "contact", "person"],
                launcherTextParameterID: NewNoteCommandArgs.title,
                footerVerb: "create"
            )
            add(
                CommandID.newTemplate,
                target: .command(id: CommandID.newTemplate, boundArguments: dirArgs),
                title: "New Template",
                category: .create,
                systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
                keywords: ["new", "create", "template"],
                launcherTextParameterID: NewNoteCommandArgs.title,
                footerVerb: "create"
            )

            for template in TemplateChoice.options(from: store.allTemplates) {
                commands.append(makeTemplateCommand(template, scope: canonicalScope, destination: target))
            }

            // Plugin commands declaring a freeform path parameter (replaces acceptsScopedCreationPath)
            for hostCmd in store.pluginHost.launcherCommands() {
                guard let pathParam = Self.firstPathParameter(in: hostCmd.command.parameters),
                      pathParam.acceptsFreeformPath == true else { continue }
                let scopedTarget = CommandTarget.command(
                    id: hostCmd.canonicalCommandID,
                    boundArguments: [pathParam.id: .string(canonicalScope.authoredPath)]
                )
                add(
                    hostCmd.canonicalCommandID,
                    target: scopedTarget,
                    title: hostCmd.command.title,
                    category: .create,
                    systemImage: hostCmd.command.systemImage,
                    keywords: ["plugin", hostCmd.command.title],
                    launcherTextParameterID: hostCmd.command.parameters.launcherTextParameterID,
                    footerVerb: "create"
                )
            }
        }

        // 3. Note actions when scope resolves to an existing note
        let resolvedNotePath: String? = activeNotePath ?? target.ownerNotePath
        if let notePath = resolvedNotePath, store.exists(notePath) {
            let currentLayoutID = env.layoutController.activeLayoutID
            let pinned = store.isPinned(path: notePath, in: currentLayoutID)

            if isActiveNote {
                add(
                    CommandID.saveNote,
                    target: .command(id: CommandID.saveNote),
                    title: "Save Note",
                    category: .note,
                    systemImage: "square.and.arrow.down",
                    keywords: ["save", "note", "flush", "sync", "hook"],
                    footerVerb: "save"
                )
            }

            add(
                CommandID.togglePinNote,
                title: pinned ? "Unpin Note" : "Pin Note",
                category: .note,
                systemImage: pinned ? "pin.slash" : "pin",
                keywords: ["pin", "unpin", "favorite", "sidebar"],
                footerVerb: pinned ? "unpin" : "pin"
            )
            add(
                CommandID.pageSettings,
                title: "Page Settings",
                category: .note,
                systemImage: "slider.horizontal.3",
                keywords: ["page", "settings", "properties", "quick actions", "icon", "appearance", "views", "versions", "history"],
                footerVerb: "open"
            )
            add(
                CommandID.copyURI,
                title: "Copy URI",
                category: .note,
                systemImage: "link",
                keywords: ["copy", "uri", "url", "link", "spiti", "path", "relative", "deep link"],
                footerVerb: "copy"
            )
            add(
                CommandID.copyFullPath,
                title: "Copy Absolute Path",
                category: .note,
                systemImage: "doc.on.clipboard",
                keywords: ["copy", "absolute", "full", "path", "mirror", "disk", "file"],
                footerVerb: "copy"
            )
            add(
                CommandID.copyMarkdown,
                title: "Copy Markdown Content",
                category: .note,
                systemImage: "doc.plaintext",
                keywords: ["copy", "markdown", "md", "content", "source", "text"],
                footerVerb: "copy"
            )

            if store.canArchive(path: notePath) {
                let isArchived = store.isDirectlyArchived(path: notePath)
                add(
                    CommandID.archiveNote,
                    title: isArchived ? "Unarchive Note" : "Archive Note",
                    category: .note,
                    systemImage: isArchived ? "tray.and.arrow.up" : "archivebox",
                    keywords: isArchived ? ["unarchive", "restore", "archive"] : ["archive", "hide", "done"],
                    footerVerb: isArchived ? "unarchive" : "archive"
                )
            }

            add(
                CommandID.deleteNote,
                title: "Delete Note",
                category: .note,
                systemImage: "trash",
                keywords: ["delete", "remove", "trash"],
                isDestructive: true,
                footerVerb: "delete"
            )
        }

        return commands
    }

    func buildGlobalLauncherCommands() -> [LauncherCommand] {
        var commands: [LauncherCommand] = []

        func add(
            _ id: String,
            target: CommandTarget? = nil,
            title: String,
            subtitle: String? = nil,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            isDestructive: Bool = false,
            boundTarget: LauncherBoundTarget? = nil,
            footerVerb: String = "run"
        ) {
            commands.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: target ?? .globalCommand(id),
                    title: title,
                    subtitle: subtitle,
                    category: category,
                    systemImage: systemImage,
                    keywords: keywords,
                    isDestructive: isDestructive,
                    boundTarget: boundTarget,
                    footerVerb: footerVerb
                )
            ))
        }

        func addDispatched(
            _ id: String,
            target: CommandTarget? = nil,
            title: String,
            subtitle: String? = nil,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            isDestructive: Bool = false,
            boundTarget: LauncherBoundTarget? = nil,
            footerVerb: String = "run"
        ) {
            guard CommandRegistry.builtInsByID[id]?.availability?.unavailableReason(
                hasWindow: true,
                capabilities: env.commandMenuCapabilities()
            ) == nil else { return }
            add(
                id,
                target: target,
                title: title,
                subtitle: subtitle,
                category: category,
                systemImage: systemImage,
                keywords: keywords,
                isDestructive: isDestructive,
                boundTarget: boundTarget,
                footerVerb: footerVerb
            )
        }

        // Contextual active-note commands & pinned commands
        if let activePath = env.activeNotePathForCommands() {
            let activeDir = store.pathCatalog.companionDirectory(forStorage: activePath)
            commands.append(contentsOf: buildPathTargetCommands(
                scope: store.pathCatalog.scope(forStorageDirectory: activeDir),
                activeNotePath: activePath,
                includeScopedCreation: false
            ))
        } else {
            for resolved in store.resolvedPinnedCommands(forNotePath: nil) {
                commands.append(makePinnedCommand(resolved, contextNotePath: nil))
            }
        }

        if env.canInsertDocumentBlockInScene() {
            addDispatched(CommandID.insertInlineView, title: "Insert Inline View",
                subtitle: "Embed a live View in the current note", category: .editor,
                systemImage: "square.grid.2x2", keywords: ["insert", "view", "embed", "inline", "table", "list"], footerVerb: "insert")
            addDispatched(CommandID.insertKanbanColumn, title: "Insert Kanban Column",
                subtitle: "Embed a Kanban board column in the current note", category: .editor,
                systemImage: "rectangle.split.3x1", keywords: ["insert", "kanban", "column", "board", "embed"], footerVerb: "insert")
        }

        let activeDir = env.activeNewNoteDirectory()
        let activeCreateTarget = activeDir.isEmpty
            ? nil
            : LauncherRanker.resolveTarget(
                forScope: store.pathCatalog.scope(forStorageDirectory: activeDir),
                entries: store.index.entries,
                pathCatalog: store.pathCatalog
            )

        let pathActionIDs: Set<String> = [
            CommandID.togglePinNote, CommandID.pageSettings, CommandID.copyURI,
            CommandID.copyFullPath, CommandID.copyMarkdown, CommandID.archiveNote, CommandID.deleteNote,
        ]
        for builtIn in CommandRegistry.builtIns {
            guard let definition = builtIn.executable, !pathActionIDs.contains(builtIn.id) else { continue }
            let command = builtIn.executableDescriptor()
            let destination = definition.showsCreationLocation ? activeCreateTarget : nil
            let subtitle = definition.showsCreationLocation && destination == nil
                ? "Create in workspace root" : command.subtitle
            addDispatched(
                command.id, title: command.title, subtitle: subtitle, category: definition.launcherCategory,
                systemImage: command.systemImage, keywords: definition.launcherKeywords,
                isDestructive: definition.isDestructive,
                boundTarget: destination, footerVerb: definition.launcherFooterVerb
            )
        }

        commands += TemplateChoice.options(from: store.allTemplates).map { makeTemplateCommand($0, scope: nil, destination: activeCreateTarget) }

        addDispatched(CommandID.searchWorkspace, title: "Search", subtitle: "Find across all notes",
            category: .navigation, systemImage: "magnifyingglass",
            keywords: ["search", "find", "grep", "query", "workspace"], footerVerb: "open")
        addDispatched(CommandID.goHome, title: "Go to Home", category: .navigation, systemImage: "house",
            keywords: ["home", "root", "start"], footerVerb: "open")

        addDispatched(CommandID.layoutNew, title: "Layout: New Layout…",
            subtitle: "Create a live workspace layout",
            category: .navigation, systemImage: "square.grid.2x2.fill",
            keywords: ["layout", "workspace", "space", "new", "create"], footerVerb: "create")
        addDispatched(CommandID.layoutEditCurrent, title: "Layout: Edit Current Layout…",
            subtitle: "Rename, change icon, or edit workspace roots",
            category: .navigation, systemImage: "slider.horizontal.3",
            keywords: ["layout", "workspace", "roots", "edit"], footerVerb: "open")
        if !env.layoutController.activeLayoutID.isDefault {
            addDispatched(CommandID.layoutDeleteCurrent, title: "Layout: Delete Current Layout…",
                subtitle: "Remove \(store.layout(id: env.layoutController.activeLayoutID).name)",
                category: .navigation, systemImage: "trash",
                keywords: ["layout", "workspace", "delete", "remove"], footerVerb: "run")
        }

        addDispatched(CommandID.back, title: "Go Back", category: .navigation, systemImage: "chevron.left",
            keywords: ["back", "previous", "history"])
        addDispatched(CommandID.forward, title: "Go Forward", category: .navigation, systemImage: "chevron.right",
            keywords: ["forward", "next", "history"])
        addDispatched(CommandID.toggleHiddenPaths,
            title: store.showHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths",
            subtitle: store.showHiddenPaths ? "Hide paths marked as hidden" : "Temporarily show paths marked as hidden",
            category: .views, systemImage: store.showHiddenPaths ? "eye.slash" : "eye",
            keywords: ["hidden", "paths", "views", "dotfiles", "show", "hide", "sidebar"])
        addDispatched(CommandID.settings, title: "Open Settings", category: .settings, systemImage: "gearshape",
            keywords: ["settings", "preferences", "sync", "account", "editor"], footerVerb: "open")
        addDispatched(CommandID.resetAllHotkeys, title: "Reset All Hotkeys",
            subtitle: "Restore all keyboard shortcuts to defaults",
            category: .settings, systemImage: "arrow.counterclockwise",
            keywords: ["reset", "hotkeys", "shortcuts", "keymap", "defaults"], footerVerb: "reset")

        if env.openAddDevice != nil {
            addDispatched(CommandID.addDevice, title: "Add a Device",
                subtitle: "Create a pairing link for another device",
                category: .settings, systemImage: "qrcode",
                keywords: ["device", "pair", "pairing", "link", "offer", "qr", "android", "iphone", "ipad", "mac", "sync"],
                footerVerb: "open")
        }

        if env.showsSidebar {
            for entry in env.joinedGroups where entry.location != env.activeGroupLocation {
                let target: CommandTarget = .switchGroupTarget(
                    address: entry.isLocalOnly ? .defaultLocal : SpitiWorkspaceAddress.forWorkspaceName(entry.name)
                )
                add(
                    CommandID.switchGroup,
                    target: target,
                    title: "Switch Group: \(entry.name)",
                    subtitle: "Switch active workspace",
                    category: .groups,
                    systemImage: "person.2",
                    keywords: ["group", "switch", "workspace", "household", entry.name],
                    footerVerb: "switch"
                )
            }
        }

        #if targetEnvironment(macCatalyst)
        addDispatched(CommandID.toggleSidebar, title: "Toggle Sidebar", category: .window, systemImage: "sidebar.left",
            keywords: ["sidebar", "hide", "show", "navigation"])
        addDispatched(CommandID.toggleProperties, title: "Toggle Properties", category: .window, systemImage: "sidebar.right",
            keywords: ["properties", "inspector", "metadata", "frontmatter", "sidebar", "hide", "show"])
        addDispatched(CommandID.newTab, title: "New Tab", category: .window, systemImage: "plus.square.on.square",
            keywords: ["tab", "open", "new"])
        addDispatched(CommandID.reopenClosedTab, title: "Reopen Closed Tab", category: .window, systemImage: "arrow.uturn.backward.square",
            keywords: ["reopen", "undo", "closed", "tab", "restore", "pane"])
        addDispatched(CommandID.splitVertically, title: "Split Right", subtitle: "Split vertically",
            category: .window, systemImage: "rectangle.split.2x1", keywords: ["split", "right", "vertical", "pane"])
        addDispatched(CommandID.splitHorizontally, title: "Split Down", subtitle: "Split horizontally",
            category: .window, systemImage: "rectangle.split.1x2", keywords: ["split", "down", "horizontal", "pane"])
        if env.macClosePaneOrTabAction != nil {
            addDispatched(CommandID.close, title: "Close Pane or Tab", category: .window, systemImage: "xmark.square",
                keywords: ["close", "pane", "tab"])
        }
        addDispatched(CommandID.nextTab, title: "Next Tab", category: .window, systemImage: "arrow.right.square",
            keywords: ["tab", "next", "switch"])
        addDispatched(CommandID.previousTab, title: "Previous Tab", category: .window, systemImage: "arrow.left.square",
            keywords: ["tab", "previous", "switch"])
        addDispatched(CommandID.openFolder, title: "Open Folder…",
            subtitle: "Open a local directory as a workspace", category: .window,
            systemImage: "folder.badge.plus", keywords: ["folder", "directory", "open", "local", "workspace"])
        addDispatched(CommandID.newWindow, title: "New Window", category: .window, systemImage: "macwindow.badge.plus",
            keywords: ["window", "new", "open"])
        addDispatched(
            CommandID.editorToggleToolbar,
            title: "Editor: Toggle Toolbar",
            subtitle: EditorPreferencesStore.shared.toolbarPlacement.isVisible ? "Hide editor toolbar" : "Show editor toolbar",
            category: .editor,
            systemImage: "menubar.rectangle",
            keywords: ["editor", "toolbar", "formatting", "bar", "hide", "show", "toggle", "chrome"]
        )
        #endif

        if env.activeEditorTarget.canEdit {
            if env.activeEditorTarget.canFormatProse {
                addDispatched(CommandID.editorToggleBold, title: "Editor: Toggle Bold", category: .editor,
                    systemImage: SegmentedEditorToolbarSpec.boldSymbol,
                    keywords: ["editor", "bold", "strong", "format", "style", "text"])
            }
            addDispatched(CommandID.editorToggleBullet, title: "Editor: Toggle Bullet List", category: .editor,
                systemImage: SegmentedEditorToolbarSpec.bulletSymbol,
                keywords: ["editor", "bullet", "list", "unordered", "point", "format"])
            addDispatched(CommandID.editorToggleChecklist, title: "Editor: Toggle Checklist", category: .editor,
                systemImage: "checklist", keywords: ["editor", "checklist", "todo", "task", "checkbox", "list"])
            addDispatched(CommandID.editorHeading1, title: "Editor: Heading 1", category: .editor,
                systemImage: "textformat.size.larger", keywords: ["editor", "heading", "h1", "title", "header", "style"])
            addDispatched(CommandID.editorHeading2, title: "Editor: Heading 2", category: .editor,
                systemImage: "textformat.size", keywords: ["editor", "heading", "h2", "subtitle", "header", "style"])
            addDispatched(CommandID.editorHeading3, title: "Editor: Heading 3", category: .editor,
                systemImage: "textformat.size.smaller", keywords: ["editor", "heading", "h3", "header", "style"])
            addDispatched(CommandID.editorBody, title: "Editor: Body", category: .editor,
                systemImage: "text.alignleft", keywords: ["editor", "body", "paragraph", "plain", "normal", "style"])
            addDispatched(CommandID.editorCreatePage, title: "Editor: Create Page from Selection", category: .editor,
                systemImage: SegmentedEditorToolbarSpec.createPageSymbol,
                keywords: ["editor", "create", "page", "promote", "selection", "link", "subnote"])
            addDispatched(CommandID.editorAttachPhoto, title: "Editor: Attach Photo", category: .editor,
                systemImage: "photo.on.rectangle", keywords: ["editor", "attach", "photo", "image", "picture", "library", "insert"])
            if env.activeEditorTarget.canTakePhoto {
                addDispatched(CommandID.editorTakePhoto, title: "Editor: Take Photo", category: .editor,
                    systemImage: "camera", keywords: ["editor", "attach", "camera", "photo", "capture", "insert"])
            }
            addDispatched(CommandID.editorRecordVoiceNote, title: "Editor: Record Voice Note", category: .editor,
                systemImage: "mic", keywords: ["editor", "record", "voice", "audio", "note", "mic", "microphone", "attach"])
            addDispatched(CommandID.editorChooseFile, title: "Editor: Choose File", category: .editor,
                systemImage: "doc", keywords: ["editor", "attach", "file", "document", "pdf", "insert"])
        }

        for hostCmd in store.pluginHost.launcherCommands() {
            let cmd = hostCmd.command
            if cmd.requiresMountedEditor && !env.commandMenuCapabilities().canEditPersistedNote {
                continue
            }
            let allowsFreeformPath = Self.firstPathParameter(in: cmd.parameters)?.acceptsFreeformPath == true
            let missingInputs = store.commandCatalog.missingRequiredInputs(for: .command(id: hostCmd.canonicalCommandID))
            let hasDisposition = OpenTargetCapabilities(from: cmd.parameters) != nil
            add(
                hostCmd.canonicalCommandID,
                title: cmd.title,
                subtitle: cmd.subtitle,
                category: allowsFreeformPath ? .create : .navigation,
                systemImage: cmd.systemImage,
                keywords: ["plugin", cmd.title],
                footerVerb: missingInputs.isEmpty ? (hasDisposition ? "open" : "run") : "compose"
            )
        }

        commands += CompositeCommandRegistry.shared.all.map(makePipelineCommand)
        commands += store.commandCatalog.savedCommands().map { command in
            LauncherCommand(descriptor: LauncherCommandDescriptor(
                target: .command(id: command.id),
                title: command.title,
                category: .navigation,
                systemImage: store.commandCatalog.pinIcon(commandID: command.id),
                emojiIcon: command.icon.flatMap { NoteDocument.isEmoji($0) ? $0 : nil },
                keywords: ["saved", "command", command.title],
                footerVerb: "run"
            ))
        }
        return commands
    }

    func makePipelineCommand(_ pipeline: CommandPipeline) -> LauncherCommand {
        let target = CommandTarget.pipeline(id: pipeline.id)
        let subtitle: String
        let defaultSystemImage: String
        if pipeline.steps.count == 1, let step = pipeline.steps.first {
            let base = store.commandCatalog.formattedTitle(
                canonicalCommandID: step.commandID,
                boundArguments: step.literalArguments
            )
            subtitle = base.isEmpty
                ? (CommandRegistry.builtInsByID[step.commandID]?.title ?? step.commandID)
                : base
            defaultSystemImage = store.commandCatalog.command(id: step.commandID)?.systemImage ?? "command"
        } else {
            subtitle = "Saved command (\(pipeline.steps.count) steps)"
            defaultSystemImage = "arrow.triangle.branch"
        }
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: target,
                title: pipeline.title,
                subtitle: subtitle,
                category: .navigation,
                systemImage: pipeline.systemIcon ?? defaultSystemImage,
                emojiIcon: pipeline.emojiIcon,
                keywords: ["saved", "pipeline", "command", pipeline.title, subtitle],
                footerVerb: "run"
            )
        )
    }

    func resolveLauncherCommand(for target: CommandTarget) -> LauncherCommand? {
        switch target {
        case .parameterizedCommand(let id, let boundArguments):
            guard let descriptor = store.commandCatalog.command(id: id) else { return nil }
            let title = store.commandCatalog.formattedTitle(canonicalCommandID: id, boundArguments: boundArguments)
            let definition = BuiltInExecutableCommands.definition(for: id)
            return LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: target,
                    title: title,
                    subtitle: descriptor.subtitle,
                    category: definition?.launcherCategory ?? .navigation,
                    systemImage: descriptor.systemImage,
                    keywords: [title] + boundArguments.values.map(\.displayText),
                    launcherTextParameterID: descriptor.launcherTextParameterID,
                    footerVerb: definition?.launcherFooterVerb ?? "run"
                )
            )
        case .pipeline(let id):
            return CompositeCommandRegistry.shared.pipeline(id: id).map(makePipelineCommand)
        case .command:
            return globalCommand(for: target)
        }
    }

    func resolveCatalogInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        switch target {
        case .parameterizedCommand(let id, let boundArgs):
            if id == CommandID.openURI, let uri = boundArgs["uri"]?.nonEmptyTrimmedString {
                switch store.resolveTarget(forLogicalPath: uri) {
                case .note(let storagePath, let isArchived) where !isArchived:
                    let entry = store.linkMetadataEntry(forPath: storagePath)
                    let displayTitle = (entry?.title.isEmpty == false ? entry?.title : nil)
                        ?? WorkspacePath.fileStem(for: storagePath, in: store.pathCatalog)
                    return ResolvedCommandTargetInfo(
                        title: displayTitle,
                        subtitle: uri,
                        systemImage: "doc.text",
                        isStale: false
                    )
                case .root:
                    return ResolvedCommandTargetInfo(title: "Home", subtitle: uri, systemImage: "house", isStale: false)
                case .folder(let dir, _):
                    return ResolvedCommandTargetInfo(
                        title: WorkspacePath.displayName(forDirectory: dir),
                        subtitle: uri,
                        systemImage: "folder",
                        isStale: false
                    )
                default:
                    break
                }
            }
            if let command = resolveLauncherCommand(for: target) {
                return ResolvedCommandTargetInfo(
                    title: command.descriptor.title,
                    subtitle: command.descriptor.subtitle,
                    systemImage: command.descriptor.systemImage,
                    isStale: false
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: "Command unavailable",
                systemImage: "command",
                isStale: true
            )
        case .command(let id):
            if let def = CommandRegistry.definition(for: target) {
                return ResolvedCommandTargetInfo(title: def.title, subtitle: def.subtitle, systemImage: "command", isStale: false)
            }
            if let cmd = globalCommand(for: target) {
                return ResolvedCommandTargetInfo(
                    title: cmd.descriptor.title,
                    subtitle: cmd.descriptor.subtitle,
                    systemImage: cmd.descriptor.systemImage,
                    isStale: false
                )
            }
            if CommandID.isPluginCommand(id) {
                return ResolvedCommandTargetInfo(
                    title: KeymapStore.shared.title(for: target),
                    subtitle: "Plugin command unavailable",
                    systemImage: "puzzlepiece",
                    isStale: true
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: "Command unavailable",
                systemImage: "command",
                isStale: true
            )
        case .pipeline(let id):
            if let pipeline = CompositeCommandRegistry.shared.pipeline(id: id) {
                let sub = pipeline.steps.count == 1 ? "Saved command" : "\(pipeline.steps.count) steps"
                return ResolvedCommandTargetInfo(
                    title: pipeline.title,
                    subtitle: sub,
                    systemImage: pipeline.systemIcon ?? "command",
                    isStale: false
                )
            }
            return ResolvedCommandTargetInfo(title: KeymapStore.shared.title(for: target), subtitle: "Deleted saved command", systemImage: "command", isStale: true)
        }
    }
}
