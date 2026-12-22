import XCTest
@testable import Spiti

final class PathQuickActionsTests: XCTestCase {
    private let groupKey = "22222222-2222-2222-2222-222222222222"

    private func makeNewBugAction() -> PathQuickAction {
        PathQuickAction(
            id: "new-bug",
            name: "New bug",
            icon: "ant",
            scope: .directChildren,
            targetPath: "work-items",
            bodyTemplate: "## Steps to reproduce ({{parent}})\n- Reported by {{user}} on {{date}}\n",
            defaultTitle: nil,
            openMode: .splitRight,
            properties: [
                QuickActionPropertySpec(key: "type", defaultValue: "bug"),
                QuickActionPropertySpec(key: "status", defaultValue: "open"),
            ],
            order: 0
        )
    }

    func testTypedSettingsLookupUsesTheCatalogComparisonKey() throws {
        let catalog = LogicalPathCatalog(storagePaths: ["Straße.md"])
        var node = SettingsNode()
        node.quickActions = [PathQuickAction(id: "brief", name: "Brief", targetPath: "briefs")]
        let actions = PathQuickActionResolver.resolveActions(
            in: catalog.canonicalLogicalPath(forStorage: "Straße.md"),
            surface: .pageHeader,
            groupKey: groupKey,
            local: LocalSettingsDocument(),
            shared: ["/STRASSE": node],
            catalog: catalog
        )
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions.first?.targetDirectory, "Straße/briefs")
    }

    func testChildScopeResolutionMatchesChildProjectRowsPagesAndCommandPalette() {
        var projectsNode = SettingsNode()
        projectsNode.quickActions = [makeNewBugAction()]
        let shared: [String: SettingsNode] = ["/projects": projectsNode]
        let local = LocalSettingsDocument()

        // Does NOT appear on /projects itself.
        XCTAssertTrue(
            PathQuickActionResolver.resolveActions(
                in: CanonicalLogicalPath("/projects"),
                surface: .sidebarRow,
                groupKey: groupKey,
                local: local,
                shared: shared
            ).isEmpty
        )
        XCTAssertTrue(
            PathQuickActionResolver.resolveActions(
                in: CanonicalLogicalPath("/projects"),
                surface: .pageHeader,
                groupKey: groupKey,
                local: local,
                shared: shared
            ).isEmpty
        )

        // Appears on direct child project rows & pages (both folder README and named note).
        for projectScope in ["/projects/spiti", "/projects/fava", "/projects/pod0"] {
            let expectedDir = String(projectScope.dropFirst()) + "/work-items"
            for surface in [QuickActionSurface.sidebarRow, .pageHeader, .commandPalette] {
                let resolved = PathQuickActionResolver.resolveActions(
                    in: CanonicalLogicalPath(projectScope),
                    surface: surface,
                    groupKey: groupKey,
                    local: local,
                    shared: shared
                )
                XCTAssertEqual(resolved.count, 1, "Expected 1 action for \(projectScope) on \(surface)")
                XCTAssertEqual(resolved.first?.action.name, "New bug")
                XCTAssertEqual(resolved.first?.definedAtScopePath, CanonicalLogicalPath("/projects"))
                XCTAssertEqual(resolved.first?.anchorScopePath, CanonicalLogicalPath(projectScope))
                XCTAssertEqual(resolved.first?.targetDirectory, expectedDir)
            }
        }

        // Deeper subpages inside a child project do NOT clutter sidebarRow or pageHeader,
        // but DO remain reachable via Command Palette anchored to the child project.
        let deepPath = "/projects/spiti/ideas/quick-actions"
        XCTAssertTrue(
            PathQuickActionResolver.resolveActions(
                in: CanonicalLogicalPath(deepPath),
                surface: .sidebarRow,
                groupKey: groupKey,
                local: local,
                shared: shared
            ).isEmpty
        )
        XCTAssertTrue(
            PathQuickActionResolver.resolveActions(
                in: CanonicalLogicalPath(deepPath),
                surface: .pageHeader,
                groupKey: groupKey,
                local: local,
                shared: shared
            ).isEmpty
        )
        let paletteActions = PathQuickActionResolver.resolveActions(
            in: CanonicalLogicalPath(deepPath),
            surface: .commandPalette,
            groupKey: groupKey,
            local: local,
            shared: shared
        )
        XCTAssertEqual(paletteActions.count, 1)
        XCTAssertEqual(paletteActions.first?.anchorScopePath, CanonicalLogicalPath("/projects/spiti"))
        XCTAssertEqual(paletteActions.first?.targetDirectory, "projects/spiti/work-items")
    }

    func testThisPathAndDescendantsScopesAndInheritedActions() {
        var rootNode = SettingsNode()
        rootNode.quickActions = [
            PathQuickAction(
                id: "quick-note",
                name: "Quick Inbox Note",
                scope: .descendants,
                targetPath: "/inbox"
            ),
        ]
        var spitiNode = SettingsNode()
        spitiNode.quickActions = [
            PathQuickAction(
                id: "release-note",
                name: "Release Note",
                scope: .thisPath,
                targetPath: "releases"
            ),
        ]
        let shared: [String: SettingsNode] = [
            "/": rootNode,
            "/projects/spiti": spitiNode,
        ]
        let local = LocalSettingsDocument()

        let spitiHeader = PathQuickActionResolver.resolveActions(
            in: CanonicalLogicalPath("/projects/spiti"),
            surface: .pageHeader,
            groupKey: groupKey,
            local: local,
            shared: shared
        )
        XCTAssertEqual(spitiHeader.map(\.action.id), ["release-note", "quick-note"])
        XCTAssertEqual(spitiHeader[0].targetDirectory, "projects/spiti/releases")
        XCTAssertEqual(spitiHeader[1].targetDirectory, "inbox")

        let inherited = PathQuickActionResolver.resolveInheritedActions(
            in: CanonicalLogicalPath("/projects/spiti"),
            groupKey: groupKey,
            local: local,
            shared: shared
        )
        XCTAssertEqual(inherited.map(\.action.id), ["quick-note"])
        XCTAssertEqual(inherited.first?.definedAtScopePath, CanonicalLogicalPath("/"))

        // On a child of /projects/spiti, `release-note` (.thisPath) does NOT appear, while `quick-note` (.descendants) does.
        let childHeader = PathQuickActionResolver.resolveActions(
            in: CanonicalLogicalPath("/projects/spiti/ideas"),
            surface: .pageHeader,
            groupKey: groupKey,
            local: local,
            shared: shared
        )
        XCTAssertEqual(childHeader.map(\.action.id), ["quick-note"])
    }

    func testCRDTSafeObjectMapRoundTripAndArrayFallback() throws {
        var node = SettingsNode(raw: ["members": .array([.string("pablo")])])
        node.appearanceFont = .serif
        node.quickActions = [makeNewBugAction()]

        guard case .object(let map) = node.raw[SettingsNode.quickActionsKey] else {
            return XCTFail("Expected quick_actions to serialize as CRDT-mergeable object map")
        }
        XCTAssertNotNil(map["new-bug"])

        let json = try XCTUnwrap(node.jsonString())
        let decoded = try XCTUnwrap(SettingsNode.fromJSON(json))
        XCTAssertEqual(decoded.appearanceFont, .serif)
        XCTAssertEqual(decoded.raw["members"], .array([.string("pablo")]))
        XCTAssertEqual(decoded.quickActions?.count, 1)
        let action = try XCTUnwrap(decoded.quickActions?.first)
        XCTAssertEqual(action.id, "new-bug")
        XCTAssertEqual(action.name, "New bug")
        XCTAssertEqual(action.icon, "ant")
        XCTAssertEqual(action.scope, .directChildren)
        XCTAssertEqual(action.targetPath, "work-items")
        XCTAssertEqual(action.openMode, .splitRight)
        XCTAssertEqual(action.properties.count, 2)
        XCTAssertEqual(action.properties[1].defaultValue, "open")

        // Array-format compatibility for human-edited `.settings.json`
        let arrayJSON = """
        {
          "quick_actions": [
            {
              "name": "New Decision",
              "scope": "children",
              "target_path": "decisions",
              "properties": [{"key": "type", "value": "decision"}]
            }
          ]
        }
        """
        let decodedArray = try XCTUnwrap(SettingsNode.fromJSON(arrayJSON))
        XCTAssertEqual(decodedArray.quickActions?.count, 1)
        XCTAssertEqual(decodedArray.quickActions?.first?.id, "new-decision")
        XCTAssertEqual(decodedArray.quickActions?.first?.targetPath, "decisions")
    }

    func testSharedDirectoryAndNamedPageStorageWithAutoPruning() {
        let dirTarget = SettingsPathTarget(scopePath: "/projects", isDirectory: true, displayTitle: "Projects")
        let update1 = LayeredSettingsResolver.updatedSharedDirectoryNodeForQuickActions(
            [makeNewBugAction()],
            target: dirTarget,
            shared: [:]
        )
        XCTAssertEqual(update1.directoryPath, "/projects")
        XCTAssertEqual(update1.node?.quickActions?.count, 1)

        // Clearing quick actions on an otherwise-empty node prunes it to nil.
        let sharedWithDir: [String: SettingsNode] = ["/projects": update1.node!]
        let prunedDir = LayeredSettingsResolver.updatedSharedDirectoryNodeForQuickActions(
            [],
            target: dirTarget,
            shared: sharedWithDir
        )
        XCTAssertNil(prunedDir.node)

        // Named page writes under parent directory's `children[stem]`.
        let pageTarget = SettingsPathTarget(scopePath: "/projects/spiti", isDirectory: false, displayTitle: "Spiti")
        let pageUpdate = LayeredSettingsResolver.updatedSharedDirectoryNodeForQuickActions(
            [PathQuickAction(id: "log", name: "Log")],
            target: pageTarget,
            shared: sharedWithDir
        )
        XCTAssertEqual(pageUpdate.directoryPath, "/projects")
        XCTAssertEqual(pageUpdate.node?.child(named: "spiti")?.quickActions?.first?.name, "Log")
        XCTAssertEqual(pageUpdate.node?.quickActions?.first?.name, "New bug")
    }

    func testTargetPathValidationAndResolution() {
        XCTAssertNotNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "", anchor: CanonicalLogicalPath("/")))
        XCTAssertNotNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "work-items", anchor: CanonicalLogicalPath("/")))
        XCTAssertNotNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "work/bugs", anchor: CanonicalLogicalPath("/")))
        XCTAssertNotNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "/inbox", anchor: CanonicalLogicalPath("/")))
        XCTAssertNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "../escape", anchor: CanonicalLogicalPath("/")))
        XCTAssertNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "work/../../escape", anchor: CanonicalLogicalPath("/")))
        XCTAssertNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "bad\\path", anchor: CanonicalLogicalPath("/")))

        XCTAssertEqual(
            PathQuickActionResolver.resolveTargetDirectory(targetPath: "work-items", anchor: CanonicalLogicalPath("/projects/spiti")),
            "projects/spiti/work-items"
        )
        XCTAssertEqual(
            PathQuickActionResolver.resolveTargetDirectory(targetPath: ".", anchor: CanonicalLogicalPath("/projects/spiti")),
            "projects/spiti"
        )
        XCTAssertEqual(
            PathQuickActionResolver.resolveTargetDirectory(targetPath: "/inbox/triage", anchor: CanonicalLogicalPath("/projects/spiti")),
            "inbox/triage"
        )
        XCTAssertNil(
            PathQuickActionResolver.resolveTargetDirectory(targetPath: "../secret", anchor: CanonicalLogicalPath("/projects/spiti"))
        )
    }

    func testRenderNoteSubstitutesPlaceholdersAndPreconfiguresProperties() {
        let action = makeNewBugAction()
        let resolved = ResolvedPathQuickAction(
            action: action,
            definedAtScopePath: CanonicalLogicalPath("/projects"),
            anchorScopePath: CanonicalLogicalPath("/projects/spiti"),
            targetDirectory: "projects/spiti/work-items",
            isPersonal: false
        )
        let context = TemplateRenderContext(
            anchorDisplayName: "Spiti+",
            anchorSlug: "spiti",
            currentUserDisplayName: "Pablo",
            currentMemberReference: "pablo",
            now: Date(timeIntervalSince1970: 1_797_379_200) // 2026-12-16T00:00:00Z
        )

        let rendered = TemplateRenderer.render(
            template: nil,
            overrides: resolved.action.templateOverrides,
            fallbackName: resolved.action.name,
            context: context
        )
        XCTAssertEqual(rendered.suggestedSlug, "bug")
        XCTAssertEqual(rendered.title, "")

        let doc = NoteDocument(rendered.markdown)
        XCTAssertEqual(doc.noteType, "bug")
        XCTAssertEqual(doc.userProperties.first(where: { $0.id == "status" })?.value, "open")
        XCTAssertFalse(doc.isArchived)
        XCTAssertFalse(rendered.markdown.contains("created_at:"))
        XCTAssertFalse(rendered.markdown.contains("Created by:"))
        XCTAssertTrue(doc.body.contains("## Steps to reproduce (Spiti+)"))
        XCTAssertTrue(doc.body.contains("Reported by Pablo on"))
    }

    @MainActor
    func testWorkspaceStoreExecuteQuickActionCreatesNoteWithConfiguredProperties() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-quick-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)

        store.edit("projects/README.md", text: "# Projects\n")
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")

        let target = SettingsPathTarget(scopePath: "/projects", isDirectory: true, displayTitle: "Projects")
        let update = LayeredSettingsResolver.updatedSharedDirectoryNodeForQuickActions(
            [makeNewBugAction()],
            target: target,
            shared: store.sharedPathSettings
        )
        try store.notes.setPathSettings(path: update.directoryPath, settingsJson: update.node?.jsonString())
        try store.reload()

        let spitiActions = store.resolvedQuickActions(forNotePath: "projects/spiti/README.md", surface: .sidebarRow)
        XCTAssertEqual(spitiActions.count, 1)

        let created1 = try commitQuickAction(in: store, spitiActions[0])
        XCTAssertEqual(created1, "projects/spiti/work-items/bug.md")
        XCTAssertTrue(store.exists(created1))

        let createdDoc = NoteDocument(store.text(for: created1))
        XCTAssertEqual(createdDoc.noteType, "bug")
        XCTAssertEqual(createdDoc.userProperties.first(where: { $0.id == "status" })?.value, "open")
        XCTAssertTrue(createdDoc.body.contains("## Steps to reproduce (Spiti+)"))

        // Running a second time allocates a unique path (`bug-2.md`) without clobbering.
        let created2 = try commitQuickAction(in: store, spitiActions[0])
        XCTAssertEqual(created2, "projects/spiti/work-items/bug-2.md")
        XCTAssertTrue(store.exists(created2))
    }

    @MainActor
    func testLayoutControllerSplitAndNewTabPreserveAutoFocusForQuickAction() {
        let controller = WorkspaceLayoutController(
            initialSelection: .note(path: "projects/spiti/README.md")
        )
        let didSplit = controller.splitActivePane(
            axis: .vertical,
            opening: .note(path: "projects/spiti/work-items/bug.md"),
            autoFocus: true
        )
        XCTAssertTrue(didSplit)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activePane.selection, .note(path: "projects/spiti/work-items/bug.md"))
        XCTAssertEqual(controller.activePane.pendingAutoFocusPath, "projects/spiti/work-items/bug.md")

        controller.createTab(opening: .note(path: "projects/spiti/work-items/bug-2.md"), autoFocus: true)
        XCTAssertEqual(controller.tabs.count, 2)
        XCTAssertEqual(controller.activePane.selection, .note(path: "projects/spiti/work-items/bug-2.md"))
        XCTAssertEqual(controller.activePane.pendingAutoFocusPath, "projects/spiti/work-items/bug-2.md")
    }

    @MainActor
    func testSidebarOutlineCellDoesNotShowQuickActionButtonButKeepsCustomAction() {
        var projectsNode = SettingsNode()
        projectsNode.quickActions = [makeNewBugAction()]
        let shared: [String: SettingsNode] = ["/projects": projectsNode]
        let local = LocalSettingsDocument()

        let spitiChild = WorkspaceSidebarNode(
            id: "projects/spiti/README.md",
            title: "Spiti+",
            notePath: "projects/spiti/README.md",
            logicalPath: "/projects/spiti",
            childDirectory: "projects/spiti",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: nil
        )
        let projectsRoot = WorkspaceSidebarNode(
            id: "projects/README.md",
            title: "Projects",
            notePath: "projects/README.md",
            logicalPath: "/projects",
            childDirectory: "projects",
            isDirectory: true,
            iconKind: .folder,
            icon: nil,
            children: [spitiChild]
        )

        let controller = WorkspaceSidebarOutlineController()
        var triggeredAction: ResolvedPathQuickAction?
        controller.quickActionsForPath = { notePath in
            let scope = LayeredSettingsResolver.scopePath(forNotePath: notePath, in: .empty)
            return PathQuickActionResolver.resolveActions(
                in: CanonicalLogicalPath(scope),
                surface: .sidebarRow,
                groupKey: self.groupKey,
                local: local,
                shared: shared
            )
        }
        controller.onRunQuickAction = { resolved in
            triggeredAction = resolved
        }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.update(
            mode: .fullSidebar,
            tree: [projectsRoot],
            pinnedItems: [],
            rootIcon: nil,
            quickActionsRevisionTick: 1,
            selection: .home,
            expandedNodeIDs: ["projects/README.md"]
        )
        controller.view.layoutIfNeeded()

        guard let collectionView = controller.view.subviews.first(where: { $0 is UICollectionView }) as? UICollectionView else {
            return XCTFail("Expected UICollectionView inside WorkspaceSidebarOutlineController")
        }
        collectionView.layoutIfNeeded()

        let cells = collectionView.visibleCells.compactMap { $0 as? WorkspaceSidebarTreeCell }
        XCTAssertFalse(cells.isEmpty)
        for cell in cells {
            XCTAssertTrue(
                cell.accessories.count <= 1,
                "Sidebar cells must not render trailing quick action button accessories"
            )
        }

        let spitiCell = cells.first { cell in
            cell.accessibilityCustomActions?.contains(where: { $0.name == "New bug" }) == true
        }
        XCTAssertNotNil(spitiCell, "Child /projects/spiti row should still expose New bug as a custom action")
        XCTAssertTrue(spitiCell?.accessories.isEmpty ?? false, "Leaf /projects/spiti row must have no trailing button accessories")

        if let action = spitiCell?.accessibilityCustomActions?.first(where: { $0.name == "New bug" }) {
            _ = action.actionHandler?(action)
        }
        XCTAssertEqual(triggeredAction?.action.name, "New bug")
        XCTAssertEqual(triggeredAction?.targetDirectory, "projects/spiti/work-items")
    }

    // MARK: - Adversarial Interrogation Regression Tests

    func testEmptyHeadingInBodyTemplateDoesNotProduceDuplicateHashHeading() {
        let action = PathQuickAction(
            id: "new-bug",
            name: "New bug",
            scope: .directChildren,
            targetPath: "work-items",
            bodyTemplate: "# \n\n## Steps\n- one\n"
        )
        let resolved = ResolvedPathQuickAction(
            action: action,
            definedAtScopePath: CanonicalLogicalPath("/projects"),
            anchorScopePath: CanonicalLogicalPath("/projects/spiti"),
            targetDirectory: "projects/spiti/work-items",
            isPersonal: false
        )
        let context = TemplateRenderContext(
            anchorDisplayName: "Spiti+",
            anchorSlug: "spiti",
            currentUserDisplayName: "Pablo",
            currentMemberReference: "pablo"
        )
        let rendered = TemplateRenderer.render(
            template: nil,
            overrides: resolved.action.templateOverrides,
            fallbackName: resolved.action.name,
            context: context
        )
        let doc = NoteDocument(rendered.markdown)
        let h1Lines = doc.body.split(separator: "\n", omittingEmptySubsequences: false).filter {
            let trimmed = $0.trimmingCharacters(in: .whitespaces)
            return trimmed == "#" || trimmed.hasPrefix("# ")
        }
        XCTAssertEqual(h1Lines.count, 1, "Empty `# ` must be stripped cleanly without duplicating `# `")
    }

    func testDeletingQuickActionAlsoClearsOrphanedParentChildEntry() {
        var childNode = SettingsNode()
        childNode.quickActions = [PathQuickAction(id: "release", name: "Release")]
        var projectsNode = SettingsNode()
        projectsNode.setChild(childNode, named: "spiti")

        var spitiDirNode = SettingsNode()
        spitiDirNode.appearanceFont = .serif

        let shared: [String: SettingsNode] = [
            "/projects": projectsNode,
            "/projects/spiti": spitiDirNode,
        ]
        let target = SettingsPathTarget(scopePath: "/projects/spiti", isDirectory: true, displayTitle: "Spiti+")
        let updates = LayeredSettingsResolver.updatedSharedDirectoryNodesForQuickActions(
            [],
            target: target,
            shared: shared
        )
        XCTAssertEqual(updates.count, 2)
        var nextShared = shared
        for (dirPath, node) in updates {
            if let node { nextShared[dirPath] = node } else { nextShared.removeValue(forKey: dirPath) }
        }
        XCTAssertTrue(
            LayeredSettingsResolver.explicitSharedQuickActions(at: "/projects/spiti", in: nextShared).isEmpty,
            "Clearing quick actions must remove orphaned children[stem] entry too"
        )
        XCTAssertEqual(nextShared["/projects/spiti"]?.appearanceFont, .serif)
    }

    func testTargetPathValidationMatchesRustRules() {
        XCTAssertNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: ".hidden", anchor: CanonicalLogicalPath("/")))
        XCTAssertNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "bugs:p0", anchor: CanonicalLogicalPath("/")))
        XCTAssertNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "v1.", anchor: CanonicalLogicalPath("/")))
        XCTAssertNotNil(PathQuickActionResolver.resolveTargetDirectory(targetPath: "work-items / bugs", anchor: CanonicalLogicalPath("/")))
        XCTAssertEqual(
            PathQuickActionResolver.resolveTargetDirectory(targetPath: "work-items / bugs", anchor: CanonicalLogicalPath("/projects/spiti")),
            "projects/spiti/work-items/bugs"
        )
    }

    func testEmptyDefaultPropertyIsSkippedAndAssignedToResolvesRoster() {
        let pabloID = UUID()
        let roster = HouseholdRoster(
            currentMemberID: pabloID,
            members: [
                HouseholdMember(id: pabloID, name: "Pablo", detail: nil, active: true),
            ]
        )
        let action = PathQuickAction(
            id: "triage",
            name: "Triage Item",
            scope: .thisPath,
            properties: [
                QuickActionPropertySpec(key: "type", defaultValue: nil),
                QuickActionPropertySpec(key: "assigned_to", defaultValue: "{{ USER }}"),
            ]
        )
        let resolved = ResolvedPathQuickAction(
            action: action,
            definedAtScopePath: CanonicalLogicalPath("/projects/spiti"),
            anchorScopePath: CanonicalLogicalPath("/projects/spiti"),
            targetDirectory: "projects/spiti",
            isPersonal: false
        )
        let context = TemplateRenderContext(
            anchorDisplayName: "Spiti+",
            anchorSlug: "spiti",
            currentUserDisplayName: "Pablo",
            currentMemberReference: roster.members[0].reference(in: roster),
            propertyRegistry: PropertyRegistry(typesByNormalizedKey: ["assigned_to": .entityMember])
        )
        let rendered = TemplateRenderer.render(
            template: nil,
            overrides: resolved.action.templateOverrides,
            fallbackName: resolved.action.name,
            context: context
        )
        let doc = NoteDocument(rendered.markdown)
        XCTAssertNil(doc.noteType)
        XCTAssertEqual(doc.propertyValue(forKey: "assigned_to"), roster.members[0].reference(in: roster))
        XCTAssertFalse(QuickActionPropertySpec.isSupportedKey("views"))
        XCTAssertTrue(QuickActionPropertySpec.isSupportedKey("severity"))
        XCTAssertTrue(QuickActionPropertySpec.isSupportedKey("type"))
    }

    @MainActor
    func testParentPlaceholderReadsTitleFromFrontmatterNote() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-quick-actions-fm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("projects/spiti/README.md", text: "---\ncreated_at: 2026-12-16T00:00:00Z\n---\n# Spiti Plus\n")

        let action = PathQuickAction(
            id: "note",
            name: "New Note",
            scope: .directChildren,
            bodyTemplate: "Project: {{parent}}\n"
        )
        let resolved = ResolvedPathQuickAction(
            action: action,
            definedAtScopePath: CanonicalLogicalPath("/projects"),
            anchorScopePath: CanonicalLogicalPath("/projects/spiti"),
            targetDirectory: "projects/spiti",
            isPersonal: false
        )
        let created = try commitQuickAction(in: store, resolved)
        XCTAssertTrue(store.text(for: created).contains("Project: Spiti Plus"))
    }

    @MainActor
    private func commitQuickAction(in store: WorkspaceStore, _ action: ResolvedPathQuickAction) throws -> String {
        let request = try XCTUnwrap(store.resolveQuickActionLaunch(action))
        let draft = try XCTUnwrap(store.prepareDraft(for: request))
        return try store.commitNewNoteDraft(draft, markdown: draft.initialMarkdown)
    }

    @MainActor
    func testPrepareQuickActionDraftDoesNotPersistUntilEditedAndCommitted() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-quick-actions-draft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        let pathsBefore = Set(store.paths)

        let resolved = ResolvedPathQuickAction(
            action: makeNewBugAction(),
            definedAtScopePath: CanonicalLogicalPath("/projects"),
            anchorScopePath: CanonicalLogicalPath("/projects/spiti"),
            targetDirectory: "projects/spiti/work-items",
            isPersonal: false
        )

        // Preparing a quick action draft must not write anything to disk or store.
        let request = try XCTUnwrap(store.resolveQuickActionLaunch(resolved))
        let draft = try XCTUnwrap(store.prepareDraft(for: request))
        XCTAssertEqual(Set(store.paths), pathsBefore)
        XCTAssertEqual(draft.directory, "projects/spiti/work-items")
        XCTAssertEqual(draft.fallbackSlug, "bug")
        XCTAssertEqual(draft.displayTitle, "New bug")
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: draft.initialMarkdown))

        // Opening in a split pane and closing without typing leaves zero files behind.
        let controller = WorkspaceLayoutController(initialSelection: .note(path: "projects/spiti/README.md"))
        let didSplit = controller.splitActivePane(axis: .vertical, opening: .newDraft(draft), autoFocus: true)
        XCTAssertTrue(didSplit)
        XCTAssertEqual(controller.activeTab.paneCount, 2)
        XCTAssertEqual(controller.activePane.displayTitle(using: store), "New bug")
        controller.closePane(id: controller.activePaneID)
        XCTAssertEqual(controller.activeTab.paneCount, 1)
        XCTAssertEqual(Set(store.paths), pathsBefore)

        // Typing a title commits to a slugified path while preserving quick-action frontmatter.
        let editedBody = NoteDocument(draft.initialMarkdown).replacingBody(with: "# Fix empty draft leak\n\nDetails\n")
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: editedBody))
        let created = try store.commitNewNoteDraft(draft, markdown: editedBody)
        XCTAssertEqual(created, "projects/spiti/work-items/fix-empty-draft-leak.md")
        XCTAssertTrue(store.exists(created))
        let savedDoc = NoteDocument(store.text(for: created))
        XCTAssertEqual(savedDoc.noteType, "bug")
        XCTAssertTrue(savedDoc.body.contains("Fix empty draft leak"))
    }

    @MainActor
    func testNewNoteDraftShouldCommitRulesAndPropertyFallbackSlug() throws {
        // Blank draft ignores whitespace and bare "#" heading.
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: "", currentMarkdown: ""))
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: "", currentMarkdown: "   \n\n"))
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: "", currentMarkdown: "# \n"))
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: "", currentMarkdown: "# Real note\n"))

        // Quick Action draft with empty "# \n" vs "" normalization is still untouched.
        let fmInitial = "---\ntype: item\nseverity: \"\"\n---\n# \n"
        let fmEmptyBody = "---\ntype: item\nseverity: \"\"\n---\n"
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: fmInitial, currentMarkdown: fmEmptyBody))

        // Editing a property counts as a substantive edit and falls back to draft.fallbackSlug.
        let fmPropertyEdited = try NoteDocument(fmInitial).settingProperty(key: "severity", value: "high", renaming: "severity")
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: fmInitial, currentMarkdown: fmPropertyEdited))

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-draft-prop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try WorkspaceStore(rootDirectory: root)
        let draft = NewNoteDraft(
            directory: "projects/spiti",
            explicitPath: nil,
            fallbackSlug: "item",
            initialMarkdown: fmInitial,
            displayTitle: "New Item"
        )
        let created = try store.commitNewNoteDraft(draft, markdown: fmPropertyEdited)
        XCTAssertEqual(created, "projects/spiti/item.md")
        XCTAssertEqual(NoteDocument(store.text(for: created)).userProperties.first(where: { $0.id == "severity" })?.value, "high")
    }

    @MainActor
    func testPrepareNewNoteDraftAtExplicitPathDefersCreationUntilEdited() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-quick-open-draft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        let draft = try XCTUnwrap(store.prepareNewNoteDraft(atPath: "projects/Kitchen-Plan.md"))
        XCTAssertEqual(draft.explicitPath, "projects/Kitchen-Plan.md")
        XCTAssertEqual(draft.directory, "projects")
        XCTAssertFalse(store.exists("projects/Kitchen-Plan.md"))
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: draft.initialMarkdown))

        let edited = draft.initialMarkdown + "\nBuy backsplash tiles\n"
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: edited))
        let created = try store.commitNewNoteDraft(draft, markdown: edited)
        XCTAssertEqual(created, "projects/Kitchen-Plan.md")
        XCTAssertTrue(store.exists("projects/Kitchen-Plan.md"))
    }

    func testSavedDocumentPresenceIgnoresRouteTransitionToNewDraftOrUnwrittenNote() {
        typealias Presence = WorkspaceDocumentScreen.SavedDocumentPresence

        // Navigating from root README.md to a new draft (Cmd+N on /) must not look like deletion.
        XCTAssertEqual(
            Presence.transition(
                from: Presence(activePath: "README.md", hasSavedDocument: true),
                to: Presence(activePath: nil, hasSavedDocument: false)
            ),
            .none
        )

        // Navigating from a saved note to a new draft must not look like deletion.
        XCTAssertEqual(
            Presence.transition(
                from: Presence(activePath: "projects/spiti.md", hasSavedDocument: true),
                to: Presence(activePath: nil, hasSavedDocument: false)
            ),
            .none
        )

        // Navigating from a saved note to a different unwritten note must not look like deletion.
        XCTAssertEqual(
            Presence.transition(
                from: Presence(activePath: "projects/spiti.md", hasSavedDocument: true),
                to: Presence(activePath: "projects/unwritten.md", hasSavedDocument: false)
            ),
            .none
        )

        // Deleting the currently viewed saved note in place still triggers .deleted.
        XCTAssertEqual(
            Presence.transition(
                from: Presence(activePath: "projects/spiti.md", hasSavedDocument: true),
                to: Presence(activePath: "projects/spiti.md", hasSavedDocument: false)
            ),
            .deleted(path: "projects/spiti.md")
        )

        // Saving an unwritten draft/sub-note triggers .created.
        XCTAssertEqual(
            Presence.transition(
                from: Presence(activePath: nil, hasSavedDocument: false),
                to: Presence(activePath: "projects/subnote.md", hasSavedDocument: true)
            ),
            .created(path: "projects/subnote.md")
        )
    }

    func testNewNoteDraftDoesNotAutoCommitSingleLineTitleAndRejectsClearedContent() {
        let qaInitial = "---\n\"mosaico\": \"true\"\n---\n"
        let typedTitle = "---\n\"mosaico\": \"true\"\n---\n# How abo\n"
        let clearedTitle = "---\n\"mosaico\": \"true\"\n---\n# \n"
        let typedTitleAndBody = "---\n\"mosaico\": \"true\"\n---\n# How abo\n\nDetails\n"

        // Single-line title (with trailing newline appended by SegmentedDocumentCodec.updatingLeadingTitle)
        // must NOT auto-commit mid-typing, but MUST commit if the user explicitly leaves with it populated.
        XCTAssertFalse(NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: qaInitial, currentMarkdown: typedTitle))
        XCTAssertTrue(NewNoteDraft.shouldCommit(initialMarkdown: qaInitial, currentMarkdown: typedTitle))

        // Writing body text below the title allows live auto-commit.
        XCTAssertTrue(NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: qaInitial, currentMarkdown: typedTitleAndBody))

        // Clearing the title back to empty "# \n" must never commit.
        XCTAssertFalse(NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: qaInitial, currentMarkdown: clearedTitle))
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: qaInitial, currentMarkdown: clearedTitle))

        // Clearing a prefilled title (e.g., Quick Open or Quick Action with initialTitle) must not commit an empty file.
        let prefilled = "---\n\"mosaico\": \"true\"\n---\n# How abo\n"
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: prefilled, currentMarkdown: clearedTitle))
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: "# Kitchen Plan\n", currentMarkdown: "# \n"))
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: "# Kitchen Plan\n", currentMarkdown: ""))

        // Typing then clearing a title above a template body returns to untouched state.
        let templateInitial = "---\ntype: bug\n---\n\n## Steps\n"
        let templateWithClearedTitle = "---\ntype: bug\n---\n# \n\n## Steps\n"
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: templateInitial, currentMarkdown: templateWithClearedTitle))

        // Trailing newline normalization after frontmatter fence does not look like a property edit.
        let noTrailingNewline = "---\nmosaico: \"true\"\n---"
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: noTrailingNewline, currentMarkdown: "---\nmosaico: \"true\"\n---\n# \n"))
    }

    @MainActor
    func testFinalizeSessionDraftRemovesNewlyCreatedNoteEmptiedBeforeClosing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-empty-draft-cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        store.edit("projects/spiti/existing.md", text: "# Existing Note\n")
        let initialPaths = Set(store.paths)

        let qaInitial = "---\n\"mosaico\": \"true\"\n---\n"
        let draft = NewNoteDraft(
            directory: "projects/spiti/work",
            explicitPath: nil,
            fallbackSlug: "item",
            initialMarkdown: qaInitial,
            displayTitle: "Spiti+ new item"
        )

        // 1. Committed draft whose title is then cleared before closing must be deleted cleanly.
        let created = try store.commitNewNoteDraft(draft, markdown: qaInitial + "# How abo\n")
        XCTAssertEqual(created, "projects/spiti/work/how-abo.md")
        XCTAssertTrue(store.exists(created))

        store.edit(created, text: qaInitial + "# \n")
        XCTAssertTrue(store.finalizeSessionDraftIfNeeded(at: created))
        XCTAssertFalse(store.exists(created))
        XCTAssertEqual(Set(store.paths), initialPaths)

        // 2. Committed draft with body text that is all cleared before closing must also be deleted cleanly.
        let createdWithBody = try store.commitNewNoteDraft(draft, markdown: qaInitial + "# How abo\n\nSome text\n")
        XCTAssertTrue(store.exists(createdWithBody))
        store.edit(createdWithBody, text: qaInitial + "# \n")
        XCTAssertTrue(store.finalizeSessionDraftIfNeeded(at: createdWithBody))
        XCTAssertFalse(store.exists(createdWithBody))

        // 3. Committed draft that still has content when leaving stays saved, and later clearing its title
        // in a separate visit must NOT auto-delete it.
        let kept = try store.commitNewNoteDraft(draft, markdown: qaInitial + "# Real Task\n")
        XCTAssertFalse(store.finalizeSessionDraftIfNeeded(at: kept))
        XCTAssertTrue(store.exists(kept))

        store.edit(kept, text: qaInitial + "# \n")
        XCTAssertFalse(store.finalizeSessionDraftIfNeeded(at: kept))
        XCTAssertTrue(store.exists(kept))

        // 4. Pre-existing notes are never auto-deleted when emptied.
        store.edit("projects/spiti/existing.md", text: "# \n")
        XCTAssertFalse(store.finalizeSessionDraftIfNeeded(at: "projects/spiti/existing.md"))
        XCTAssertTrue(store.exists("projects/spiti/existing.md"))

        // 5. Draft with modified properties (even with empty body) is kept.
        let propEdited = try NoteDocument(qaInitial).settingProperty(key: "status", value: "in-progress")
        let keptByProp = try store.commitNewNoteDraft(draft, markdown: propEdited)
        XCTAssertFalse(store.finalizeSessionDraftIfNeeded(at: keptByProp))
        XCTAssertTrue(store.exists(keptByProp))
    }

    @MainActor
    func testSegmentedEditorTitleTypeThenClearLeavesNoFileBehind() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-editor-empty-draft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        let qaInitial = "---\n\"mosaico\": \"true\"\n---\n"
        let draft = NewNoteDraft(
            directory: "projects/spiti/work",
            explicitPath: nil,
            fallbackSlug: "item",
            initialMarkdown: qaInitial,
            displayTitle: "Spiti+ new item"
        )

        var draftSource = draft.initialMarkdown
        let session = SegmentedEditorSession()
        session.persistDebounceNanoseconds = 0
        session.loadFromBody(NoteDocument(draftSource).body)
        session.onEdit = { _, updatedBody in
            draftSource = NoteDocument(draftSource).replacingBody(with: updatedBody)
            return true
        }

        // User types "How abo" in title -> stays uncommitted while editing title.
        session.updateTitle("How abo")
        XCTAssertEqual(NoteDocument(draftSource).body, "# How abo\n")
        XCTAssertFalse(NewNoteDraft.shouldAutoCommitWhileEditing(initialMarkdown: draft.initialMarkdown, currentMarkdown: draftSource))

        // User changes their mind, empties the title, and closes -> nothing should commit.
        session.updateTitle("")
        XCTAssertEqual(NoteDocument(draftSource).body, "# \n")
        XCTAssertFalse(NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: draftSource))
        XCTAssertTrue(store.paths.isEmpty)
    }
}
