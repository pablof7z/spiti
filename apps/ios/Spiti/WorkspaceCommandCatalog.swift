import Foundation
import SpitiPluginKit
import SwiftUI

@MainActor
struct WorkspaceCommandCatalog {
    let dispatcher: WorkspaceSceneCommandDispatcher

    private var env: WorkspaceCommandEnvironment { dispatcher.environment }
    private var store: WorkspaceStore { env.store }

    private static func firstPathParameter(in parameters: [PluginCommandParameter]) -> PluginCommandParameter? {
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
                acceptsTypedTitle: scope != nil,
                boundTarget: destination,
                footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)
            )
        ) { typedTitle, disposition in
            Task { @MainActor in
                var args: [String: CommandValue] = [:]
                if let typedTitle, !typedTitle.isEmpty { args[NewNoteCommandArgs.title] = .string(typedTitle) }
                _ = await dispatcher.routeWorkspaceCommand(target, input: .interactive(arguments: args, disposition: disposition))
            }
        }
    }

    func makePinnedCommand(_ resolved: ResolvedPinnedCommand, contextNotePath: String?) -> LauncherCommand {
        let title = store.commandCatalog.displayTitle(for: resolved.pin)
        let icon = store.commandCatalog.displayIcon(for: resolved.pin)
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: resolved.target,
                title: title,
                subtitle: nil,
                category: .pinned,
                systemImage: icon,
                keywords: ["pinned", title],
                footerVerb: "run",
                dispositionSupport: store.commandCatalog.dispositionSupport(
                    for: resolved.target,
                    defaultOverride: resolved.pin.disposition?.openDisposition
                )
            )
        ) { _, disposition in
            dispatcher.executePinnedCommand(resolved, contextNotePath: contextNotePath, explicitDisposition: disposition)
        }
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

        func commandTarget(for id: String) -> CommandTarget {
            isActiveNote ? .globalCommand(id) : .boundCommand(id: id, scope: canonicalScope)
        }

        func add(
            _ id: String,
            target explicitTarget: CommandTarget? = nil,
            title: String,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            acceptsTypedTitle: Bool = false,
            isDestructive: Bool = false,
            footerVerb: String = "run",
            dispositionSupport: DispositionSupport = .none,
            perform: @escaping @MainActor (String?, OpenDisposition?) -> Void
        ) {
            commands.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: explicitTarget ?? commandTarget(for: id),
                    title: title,
                    subtitle: nil,
                    category: category,
                    systemImage: systemImage,
                    keywords: keywords,
                    acceptsTypedTitle: acceptsTypedTitle,
                    isDestructive: isDestructive,
                    boundTarget: target,
                    footerVerb: footerVerb,
                    dispositionSupport: dispositionSupport
                ),
                perform: perform
            ))
        }

        func addCopy(
            _ id: String,
            title: String,
            systemImage: String,
            keywords: [String],
            toast: String,
            value: @escaping @MainActor () -> String
        ) {
            add(id, title: title, category: .clipboard, systemImage: systemImage, keywords: keywords, footerVerb: "copy") { _, _ in
                UIPasteboard.general.string = value()
                env.showToast(toast)
            }
        }

        // 1. Path Pinned Commands resolved for this scope
        for resolved in store.resolvedPinnedCommands(in: canonicalScope) {
            commands.append(makePinnedCommand(resolved, contextNotePath: activeNotePath))
        }

        // 2. Scoped creation actions (when drilled into a path scope)
        if includeScopedCreation {
            let scopedNewNote = CommandTarget.command(
                id: CommandID.newNote,
                boundArguments: [NewNoteCommandArgs.directory: .string(canonicalScope.rawValue)]
            )
            add(CommandID.newNote, target: scopedNewNote, title: "New Note", category: .create, systemImage: "square.and.pencil",
                keywords: ["new", "create", "note", "page"], footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)) { typedTitle, disposition in
                Task { @MainActor in
                    let arguments = typedTitle.map { [NewNoteCommandArgs.title: CommandValue.string($0)] } ?? [:]
                    _ = await dispatcher.routeWorkspaceCommand(scopedNewNote, input: .interactive(arguments: arguments, disposition: disposition))
                }
            }
            let scopedNewView = CommandTarget.command(
                id: CommandID.newView,
                boundArguments: [NewNoteCommandArgs.directory: .string(canonicalScope.rawValue)]
            )
            add(CommandID.newView, target: scopedNewView, title: "New View", category: .create, systemImage: "rectangle.grid.1x2",
                keywords: ["new", "create", "view", "kanban", "table", "list", "calendar"],
                acceptsTypedTitle: true, footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)) { typedTitle, disposition in
                Task { @MainActor in
                    let arguments = typedTitle.map { [NewNoteCommandArgs.title: CommandValue.string($0)] } ?? [:]
                    _ = await dispatcher.routeWorkspaceCommand(scopedNewView, input: .interactive(arguments: arguments, disposition: disposition))
                }
            }
            let scopedNewContact = CommandTarget.command(
                id: CommandID.newContact,
                boundArguments: [NewNoteCommandArgs.directory: .string(canonicalScope.rawValue)]
            )
            add(CommandID.newContact, target: scopedNewContact, title: "New Contact", category: .create, systemImage: "person.crop.circle.badge.plus",
                keywords: ["new", "create", "contact", "person", "people"],
                acceptsTypedTitle: true, footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)) { typedTitle, disposition in
                Task { @MainActor in
                    let arguments = typedTitle.map { [NewNoteCommandArgs.title: CommandValue.string($0)] } ?? [:]
                    _ = await dispatcher.routeWorkspaceCommand(scopedNewContact, input: .interactive(arguments: arguments, disposition: disposition))
                }
            }
            let scopedNewTemplate = CommandTarget.command(
                id: CommandID.newTemplate,
                boundArguments: [NewNoteCommandArgs.directory: .string(canonicalScope.rawValue)]
            )
            add(CommandID.newTemplate, target: scopedNewTemplate, title: "New Template", category: .create,
                systemImage: NoteDocument.DocumentKind.template.defaultSystemIcon,
                keywords: ["new", "create", "template"],
                acceptsTypedTitle: true, footerVerb: "create",
                dispositionSupport: .allPaneTargets(default: .currentPane)) { typedTitle, disposition in
                Task { @MainActor in
                    let arguments = typedTitle.map { [NewNoteCommandArgs.title: CommandValue.string($0)] } ?? [:]
                    _ = await dispatcher.routeWorkspaceCommand(scopedNewTemplate, input: .interactive(arguments: arguments, disposition: disposition))
                }
            }
            commands += TemplateChoice.options(from: store.allTemplates).map { template in
                makeTemplateCommand(template, scope: canonicalScope, destination: target)
            }
            for hostCmd in store.pluginHost.launcherCommands() where hostCmd.command.acceptsScopedCreationPath {
                let pluginCmd = hostCmd.command
                let pathParam = Self.firstPathParameter(in: pluginCmd.parameters)
                add(hostCmd.canonicalCommandID, title: pluginCmd.title,
                    category: .create, systemImage: pluginCmd.systemImage,
                    keywords: ["plugin", "mount", pluginCmd.title],
                    acceptsTypedTitle: true, footerVerb: "mount",
                    dispositionSupport: pluginCmd.dispositionSupport?.dispositionSupport ?? .none) { typedTitle, disposition in
                    var args: [String: CommandValue] = [:]
                    if let pathParam,
                       let raw = typedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                        let scope = canonicalScope.isRoot ? nil : canonicalScope
                        if let resolved = CanonicalLogicalPath.resolvedPromptPath(scopePath: scope, input: raw)?.rawValue {
                            args[pathParam.id] = .string(resolved)
                        }
                    }
                    let logicalPath = store.pathCatalog.displayLogicalPath(for: canonicalScope)
                    let cmdTarget = CommandTarget.command(id: hostCmd.canonicalCommandID)
                    let invocation = CommandInvocationInput.interactive(
                        logicalPath: logicalPath,
                        arguments: args,
                        disposition: disposition
                    )
                    Task { @MainActor in
                        _ = await dispatcher.routeWorkspaceCommand(cmdTarget, input: invocation)
                    }
                }
            }
        }

        // 3. Note-only commands (only when an owning note/README exists at this path)
        if let notePath = activeNotePath ?? target.ownerNotePath {
            let noteURI = CommandPalettePathFormatter.uri(
                for: notePath,
                in: store.pathCatalog,
                groupName: store.groupName
            )
            let fullPath = CommandPalettePathFormatter.fullFilePath(
                for: notePath,
                mirrorFolderURL: store.markdownFolderURL
            )
            let currentLayoutID = env.layoutController.activeLayoutID
            let pinned = store.isPinned(path: notePath, in: currentLayoutID)

            if isActiveNote {
                add(CommandID.saveNote, target: .command(id: CommandID.saveNote), title: "Save Note",
                    category: .note, systemImage: "square.and.arrow.down",
                    keywords: ["save", "note", "flush", "sync", "hook"],
                    footerVerb: "save") { _, _ in
                    env.saveActiveNote()
                }
            }

            add("toggle-pin-note", title: pinned ? "Unpin Note" : "Pin Note", category: .note,
                systemImage: pinned ? "pin.slash" : "pin",
                keywords: ["pin", "unpin", "favorite", "sidebar"],
                footerVerb: pinned ? "unpin" : "pin") { _, _ in
                do {
                    try store.setPinned(!pinned, path: notePath, in: currentLayoutID)
                    env.showToast(pinned ? "Note unpinned" : "Note pinned")
                } catch {
                    env.presentAlert(error.localizedDescription)
                }
            }

            add("page-settings", title: "Page Settings", category: .note, systemImage: "slider.horizontal.3",
                keywords: ["page", "settings", "properties", "quick actions", "icon", "appearance", "views", "versions", "history"],
                footerVerb: "open") { _, _ in
                env.presentPageSettings(notePath)
            }

            addCopy("copy-uri", title: "Copy URI", systemImage: "link",
                    keywords: ["copy", "uri", "url", "link", "spiti", "path", "relative", "deep link"],
                    toast: "Copied URI") { noteURI }
            addCopy("copy-full-path", title: "Copy Absolute Path", systemImage: "doc.on.clipboard",
                    keywords: ["copy", "absolute", "full", "path", "mirror", "disk", "file"],
                    toast: "Copied absolute path") { fullPath }
            addCopy("copy-markdown", title: "Copy Markdown Content", systemImage: "doc.plaintext",
                    keywords: ["copy", "markdown", "md", "content", "source", "text"],
                    toast: "Copied Markdown content") { store.text(for: notePath) }

            if store.canArchive(path: notePath) {
                let isArchived = store.isDirectlyArchived(path: notePath)
                add("archive-note", title: isArchived ? "Unarchive Note" : "Archive Note", category: .note,
                    systemImage: isArchived ? "tray.and.arrow.up" : "archivebox",
                    keywords: isArchived ? ["unarchive", "restore", "archive"] : ["archive", "hide", "done"],
                    footerVerb: isArchived ? "unarchive" : "archive") { _, _ in
                    do {
                        try store.setArchived(!isArchived, path: notePath)
                        env.showToast(isArchived ? "Note unarchived" : "Note archived")
                    } catch {
                        env.presentAlert(error.localizedDescription)
                    }
                }
            }

            add("delete-note", title: "Delete Note", category: .note, systemImage: "trash",
                keywords: ["delete", "remove", "trash"], isDestructive: true, footerVerb: "delete") { _, _ in
                env.confirmDeleteNote(notePath)
            }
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
            boundTarget: LauncherBoundTarget? = nil,
            footerVerb: String = "run",
            dispositionSupport: DispositionSupport = .none,
            perform: @escaping @MainActor (OpenDisposition?) -> Void
        ) {
            commands.append(LauncherCommand(
                descriptor: LauncherCommandDescriptor(
                    target: target ?? .globalCommand(id),
                    title: title,
                    subtitle: subtitle,
                    category: category,
                    systemImage: systemImage,
                    keywords: keywords,
                    boundTarget: boundTarget,
                    footerVerb: footerVerb,
                    dispositionSupport: dispositionSupport
                )
            ) { _, disposition in perform(disposition) })
        }

        func addDispatched(
            _ id: String,
            title: String,
            subtitle: String? = nil,
            category: LauncherCommandCategory,
            systemImage: String,
            keywords: [String],
            boundTarget: LauncherBoundTarget? = nil,
            footerVerb: String = "run",
            dispositionSupport: DispositionSupport = .none
        ) {
            guard CommandRegistry.builtInsByID[id]?.availability?.unavailableReason(
                hasWindow: true,
                capabilities: env.commandMenuCapabilities()
            ) == nil else { return }
            add(
                id,
                title: title,
                subtitle: subtitle,
                category: category,
                systemImage: systemImage,
                keywords: keywords,
                boundTarget: boundTarget,
                footerVerb: footerVerb,
                dispositionSupport: dispositionSupport
            ) { disposition in
                Task { @MainActor in
                    _ = await dispatcher.routeWorkspaceCommand(.command(id: id), input: .interactive(disposition: disposition))
                }
            }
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
            add(CommandID.insertInlineView, target: .command(id: CommandID.insertInlineView),
                title: "Insert Inline View…", category: .note, systemImage: "list.bullet.rectangle",
                keywords: ["insert", "view", "filter", "embed"], footerVerb: "insert") { _ in
                _ = env.sendDocumentBlockRequest(.inlineView)
            }
            add(CommandID.insertKanbanColumn, target: .command(id: CommandID.insertKanbanColumn),
                title: "Insert Kanban Column", category: .note, systemImage: "rectangle.split.3x1",
                keywords: ["insert", "kanban", "column", "embed"], footerVerb: "insert") { _ in
                _ = env.sendDocumentBlockRequest(.kanbanColumn)
            }
        }

        let activeDir = env.activeNewNoteDirectory()
        let activeCreateTarget = activeDir.isEmpty
            ? nil
            : LauncherRanker.resolveTarget(
                forScope: store.pathCatalog.scope(forStorageDirectory: activeDir),
                entries: store.index.entries,
                pathCatalog: store.pathCatalog
            )

        for builtIn in CommandRegistry.builtIns {
            guard let definition = builtIn.executable else { continue }
            let command = builtIn.executableDescriptor()
            let destination = definition.showsCreationLocation ? activeCreateTarget : nil
            let subtitle = definition.showsCreationLocation && destination == nil
                ? "Create in workspace root" : command.subtitle
            addDispatched(
                command.id, title: command.title, subtitle: subtitle, category: definition.launcherCategory,
                systemImage: command.systemImage, keywords: definition.launcherKeywords,
                boundTarget: destination, footerVerb: definition.launcherFooterVerb,
                dispositionSupport: command.dispositionSupport ?? .none
            )
        }

        commands += TemplateChoice.options(from: store.allTemplates).map { makeTemplateCommand($0, scope: nil, destination: activeCreateTarget) }

        addDispatched(CommandID.searchWorkspace, title: "Search", subtitle: "Find across all notes",
            category: .navigation, systemImage: "magnifyingglass",
            keywords: ["search", "find", "grep", "query", "workspace"], footerVerb: "open")
        addDispatched(CommandID.goHome, title: "Go to Home", category: .navigation, systemImage: "house",
            keywords: ["home", "root", "start"], footerVerb: "open",
            dispositionSupport: store.commandCatalog.dispositionSupport(forCommandID: CommandID.goHome) ?? .none)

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
                add("switch-group-\(entry.id)", title: "Switch Group: \(entry.name)",
                    subtitle: "Switch active workspace", category: .groups, systemImage: "person.2",
                    keywords: ["group", "switch", "workspace", "household", entry.name], footerVerb: "switch",
                    dispositionSupport: env.openGroupInNewWindow != nil ? .windowOnly : .none) { disposition in
                    if disposition == .newWindow, let openGroupInNewWindow = env.openGroupInNewWindow {
                        openGroupInNewWindow(entry)
                        return
                    }
                    Task {
                        #if targetEnvironment(macCatalyst)
                        env.layoutController.flushAllPanes()
                        env.layoutController.persistImmediately()
                        #endif
                        env.evictWebViews()
                        do {
                            try await env.switchGroup(entry)
                        } catch {
                            env.presentAlert(error.localizedDescription)
                        }
                    }
                }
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

        for preset in KeymapStore.shared.presets {
            commands.append(makeLauncherPresetCommand(preset))
        }

        for hostCmd in store.pluginHost.launcherCommands() {
            let cmd = hostCmd.command
            if cmd.requiresMountedEditor && !env.commandMenuCapabilities().canEditPersistedNote {
                continue
            }
            add(
                hostCmd.canonicalCommandID,
                title: cmd.title,
                subtitle: cmd.subtitle,
                category: cmd.acceptsScopedCreationPath ? .create : .navigation,
                systemImage: cmd.systemImage,
                keywords: ["plugin", cmd.title],
                footerVerb: cmd.parameters.isEmpty ? (cmd.dispositionSupport != nil ? "open" : "run") : "compose",
                dispositionSupport: cmd.dispositionSupport?.dispositionSupport ?? .none,
                perform: { disposition in
                    Task { @MainActor in
                        _ = await dispatcher.routeWorkspaceCommand(.command(id: hostCmd.canonicalCommandID), input: .interactive(disposition: disposition))
                    }
                }
            )
        }

        commands += CompositeCommandRegistry.shared.all.map(makePipelineCommand)
        return commands
    }

    func makeLauncherPresetCommand(_ preset: LauncherPreset) -> LauncherCommand {
        LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: .launcherPreset(id: preset.id),
                title: preset.title,
                subtitle: preset.spec.summarySubtitle,
                category: .navigation,
                systemImage: preset.spec.tab.systemImage,
                keywords: ["preset", "launcher", "meta", preset.spec.tab.title, preset.spec.query],
                footerVerb: "open"
            )
        ) { _, _ in
            Task { @MainActor in
                _ = await dispatcher.routeWorkspaceCommand(.launcherPreset(id: preset.id), input: .interactive())
            }
        }
    }

    func makePipelineCommand(_ pipeline: CommandPipeline) -> LauncherCommand {
        let target = CommandTarget.pipeline(id: pipeline.id)
        let support = store.commandCatalog.dispositionSupport(for: target)
        let subtitle: String
        let systemImage: String
        if pipeline.steps.count == 1, let step = pipeline.steps.first {
            let base = store.commandCatalog.formattedTitle(
                canonicalCommandID: step.commandID,
                boundArguments: step.literalArguments
            )
            let resolvedBase = base.isEmpty
                ? (CommandRegistry.builtInsByID[step.commandID]?.title ?? step.commandID)
                : base
            if let disp = step.disposition, support != .none {
                subtitle = "\(resolvedBase) · \(disp.shortLabel(support: support))"
            } else {
                subtitle = resolvedBase
            }
            systemImage = store.commandCatalog.command(id: step.commandID)?.systemImage ?? "command"
        } else {
            subtitle = "Saved command (\(pipeline.steps.count) steps)"
            systemImage = "arrow.triangle.branch"
        }
        return LauncherCommand(
            descriptor: LauncherCommandDescriptor(
                target: target,
                title: pipeline.title,
                subtitle: subtitle,
                category: .navigation,
                systemImage: systemImage,
                keywords: ["saved", "pipeline", "command", pipeline.title, subtitle],
                footerVerb: "run",
                dispositionSupport: support
            )
        ) { _, disposition in
            Task { @MainActor in
                _ = await dispatcher.routeWorkspaceCommand(
                    target,
                    input: .interactive(disposition: disposition)
                )
            }
        }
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
                    acceptsTypedTitle: definition?.launcherTextParameterID != nil,
                    footerVerb: definition?.launcherFooterVerb ?? "run",
                    dispositionSupport: descriptor.dispositionSupport ?? .none
                )
            ) { typedTitle, disposition in
                Task { @MainActor in
                    var arguments: [String: CommandValue] = [:]
                    if let typedTitle, let key = definition?.launcherTextParameterID {
                        arguments[key] = .string(typedTitle)
                    }
                    _ = await dispatcher.routeWorkspaceCommand(
                        target,
                        input: .interactive(arguments: arguments, disposition: disposition)
                    )
                }
            }
        case .scopedCommand(_, let scopePath):
            let scoped = buildPathTargetCommands(
                scope: scopePath,
                activeNotePath: nil,
                includeScopedCreation: true
            )
            return Self.indexByTarget(scoped)[target]
        case .launcherPreset(let id):
            guard let preset = KeymapStore.shared.preset(id: id) else { return nil }
            return makeLauncherPresetCommand(preset)
        case .pipeline(let id):
            return CompositeCommandRegistry.shared.pipeline(id: id).map(makePipelineCommand)
        case .command:
            return globalCommand(for: target)
        case .path:
            return nil
        }
    }

    func resolveCatalogInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        switch target {
        case .parameterizedCommand:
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

        case .path(let canonicalPath):
            switch store.resolveTarget(forLogicalPath: canonicalPath.rawValue) {
            case .note(let storagePath, let isArchived) where !isArchived:
                let entry = store.linkMetadataEntry(forPath: storagePath)
                let displayTitle = (entry?.title.isEmpty == false ? entry?.title : nil)
                    ?? WorkspacePath.fileStem(for: storagePath, in: store.pathCatalog)
                return ResolvedCommandTargetInfo(
                    title: displayTitle,
                    subtitle: canonicalPath.rawValue,
                    systemImage: "doc.text",
                    isStale: false
                )
            case .root:
                return ResolvedCommandTargetInfo(
                    title: "Home",
                    subtitle: canonicalPath.rawValue,
                    systemImage: "house",
                    isStale: false
                )
            case .virtualPlugin:
                return ResolvedCommandTargetInfo(
                    title: KeymapStore.shared.title(for: target),
                    subtitle: canonicalPath.rawValue,
                    systemImage: "puzzlepiece",
                    isStale: false
                )
            case .folder(let dir, _):
                return ResolvedCommandTargetInfo(
                    title: WorkspacePath.displayName(forDirectory: dir),
                    subtitle: canonicalPath.rawValue,
                    systemImage: "folder",
                    isStale: false
                )
            case .note, .missing, .storageCollision, .invalidPath:
                return ResolvedCommandTargetInfo(
                    title: KeymapStore.shared.title(for: target),
                    subtitle: canonicalPath.rawValue,
                    systemImage: "doc.text",
                    isStale: true
                )
            }

        case .scopedCommand(_, let scopePath):
            if let cmd = resolveLauncherCommand(for: target) {
                return ResolvedCommandTargetInfo(
                    title: cmd.descriptor.title,
                    subtitle: store.pathCatalog.displayLogicalPath(for: scopePath),
                    systemImage: cmd.descriptor.systemImage,
                    isStale: false
                )
            }
            return ResolvedCommandTargetInfo(
                title: KeymapStore.shared.title(for: target),
                subtitle: store.pathCatalog.displayLogicalPath(for: scopePath),
                systemImage: "command",
                isStale: true
            )

        case .launcherPreset(let id):
            if let preset = KeymapStore.shared.preset(id: id) {
                return ResolvedCommandTargetInfo(title: preset.title, subtitle: preset.spec.summarySubtitle, systemImage: preset.spec.tab.systemImage, isStale: false)
            }
            return ResolvedCommandTargetInfo(title: KeymapStore.shared.title(for: target), subtitle: "Deleted preset", systemImage: "bookmark.circle", isStale: true)
        case .pipeline(let id):
            if let pipeline = CompositeCommandRegistry.shared.pipeline(id: id) {
                let sub = pipeline.steps.count == 1 ? "Saved command" : "\(pipeline.steps.count) steps"
                return ResolvedCommandTargetInfo(title: pipeline.title, subtitle: sub, systemImage: "command", isStale: false)
            }
            return ResolvedCommandTargetInfo(title: KeymapStore.shared.title(for: target), subtitle: "Deleted saved command", systemImage: "command", isStale: true)
        }
    }
}
