import SwiftUI
import UIKit
import XCTest
@testable import Spiti

final class TemplateTests: XCTestCase {
    // MARK: - NoteDocument & Structural YAML `vars:` Parsing

    func testNoteDocumentParsesTemplateTypeAndBlockVarsWithoutBecomingOpaque() throws {
        let source = """
        ---
        type: template
        note_type: meeting
        status: planning
        vars:
          - topic
          - name: owner
            label: Meeting Owner
            default: "{{user}}"
        ---
        # {{topic}}

        Owner: {{owner}}
        """
        let doc = NoteDocument(source)
        XCTAssertTrue(doc.canEditProperties)
        XCTAssertFalse(doc.hasUnsupportedProperties)
        XCTAssertTrue(doc.isTemplate)
        XCTAssertEqual(doc.documentKind, .template)
        XCTAssertEqual(doc.templateTargetNoteType, "meeting")
        XCTAssertEqual(doc.templateVariables, [
            TemplateVariable(name: "topic"),
            TemplateVariable(name: "owner", label: "Meeting Owner", defaultValue: "{{user}}"),
        ])

        // Regular scalar properties remain editable while preserving multiline `vars:`.
        let updated = try doc.settingProperty(key: "status", value: "active", renaming: "status")
        let reparsed = NoteDocument(updated)
        XCTAssertTrue(reparsed.canEditProperties)
        XCTAssertEqual(reparsed.propertyValue(forKey: "status"), "active")
        XCTAssertEqual(reparsed.templateVariables, doc.templateVariables)
    }

    func testNoteDocumentParsesFlowAndMultilineFlowVarsAndRoundTripsEdits() throws {
        let flowSource = "---\ntype: template\nvars: [topic, project]\n---\n# {{topic}}\n"
        let flowDoc = NoteDocument(flowSource)
        XCTAssertTrue(flowDoc.canEditProperties)
        XCTAssertFalse(flowDoc.hasUnsupportedProperties)
        XCTAssertEqual(flowDoc.templateVariables.map(\.name), ["topic", "project"])

        let multilineFlow = "---\nvars: [\n# Prompt fields\n  topic,\n  project\n]\ntype: template\n---\n# {{topic}}\n"
        let multiDoc = NoteDocument(multilineFlow)
        XCTAssertTrue(multiDoc.canEditProperties)
        XCTAssertEqual(multiDoc.templateVariables.map(\.name), ["topic", "project"])

        let updatedVars = [
            TemplateVariable(name: "sprint", label: "Sprint Name", defaultValue: "W12"),
            TemplateVariable(name: "owner"),
        ]
        let saved = try flowDoc.settingTemplateVariables(updatedVars, replacing: flowDoc.templateVariables)
        let reparsed = NoteDocument(saved)
        XCTAssertTrue(reparsed.canEditProperties)
        XCTAssertEqual(reparsed.templateVariables, updatedVars)

        let cleared = try reparsed.settingTemplateVariables([], replacing: updatedVars)
        let clearedDoc = NoteDocument(cleared)
        XCTAssertTrue(clearedDoc.templateVariables.isEmpty)
        XCTAssertFalse(cleared.contains("vars:"))
        XCTAssertTrue(clearedDoc.isTemplate)
    }

    func testFlowHeaderLetsTheVariablesEditorUpdateItsAuthoredKey() throws {
        let source = "---\n{type: template, Vars: [topic], status: active}\n---\n# Example\n"
        let document = NoteDocument(source)
        XCTAssertFalse(document.canEditProperties)
        XCTAssertTrue(document.canEditStructuredProperties)
        let updated = try document.settingTemplateVariables([TemplateVariable(name: "owner")], replacing: document.templateVariables)
        let reparsed = NoteDocument(updated)
        XCTAssertEqual(reparsed.propertyKey(matching: "vars"), "Vars")
        XCTAssertEqual(reparsed.templateVariables.map(\.name), ["owner"])
        XCTAssertTrue(updated.contains("status: active"))
        XCTAssertThrowsError(try reparsed.settingTemplateVariables([], replacing: document.templateVariables))
    }

    func testBlockVariablesWithCommentsAndAlternateFencePreserveOtherRows() throws {
        let source = "---\r\ntype: template\r\nvars:\r\n# Prompt fields\r\n  - topic\r\n# Keep with status\r\nstatus: planning\r\n...\r\n# {{topic}}\r\n"
        let document = NoteDocument(source)
        XCTAssertTrue(document.isTemplate)
        XCTAssertEqual(document.templateVariables.map(\.name), ["topic"])
        XCTAssertEqual(document.replacingBody(with: document.body), source)

        let updated = try document.settingTemplateVariables([TemplateVariable(name: "project")], replacing: document.templateVariables)
        XCTAssertEqual(NoteDocument(updated).templateVariables.map(\.name), ["project"])
        XCTAssertTrue(updated.contains("# Keep with status\r\nstatus: planning\r\n...\r\n"))
        XCTAssertFalse(updated.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    func testLeadingHeadingInPromptTextRemainsInBody() {
        let result = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument("---\ntype: template\n---\n{{body}}\n")),
            overrides: nil,
            fallbackName: "Example",
            context: TemplateRenderContext(
                anchorDisplayName: "Home", anchorSlug: "", currentUserDisplayName: "Alex",
                variables: ["body": "# Heading"]
            )
        )
        XCTAssertEqual(result.title, "")
        XCTAssertEqual(result.markdown, "# \n\n# Heading\n")
    }

    func testValidReadOnlyFrontmatterStillClassifiesTemplates() {
        for yaml in ["{type: template, vars: [topic]}", "  type: template", "type: template\n? foo\n: bar"] {
            let source = "---\n\(yaml)\n---\n# Example\n"
            let document = NoteDocument(source)
            XCTAssertEqual(document.documentKind, .template, yaml)
            XCTAssertFalse(document.canEditProperties, yaml)
            XCTAssertEqual(document.replacingBody(with: document.body), source)
        }
        let invalid = NoteDocument("---\nTYPE: note\ntype: template\n---\n# Ordinary note\n")
        XCTAssertEqual(invalid.documentKind, .note)
        XCTAssertFalse(invalid.canEditProperties)
    }

    func testUnicodeVariableRoundTripsAndRendersAsFreeText() throws {
        let template = NoteDocument("---\ntype: template\n---\n# {{café}}\n")
        let variables = [TemplateVariable(name: "café"), TemplateVariable(name: "Ⓐ")]
        let updated = try template.settingTemplateVariables(variables, replacing: [])
        XCTAssertEqual(NoteDocument(updated).templateVariables, variables)
        let context = TemplateRenderContext(
            anchorDisplayName: "Home", anchorSlug: "", currentUserDisplayName: "Alex",
            variables: ["café": "Planning", "Ⓐ": "Alex"]
        )
        XCTAssertEqual(TemplateRenderer.substitutePlaceholders("{{cafe\u{301}}} with {{ⓐ}}", context: context), "Planning with Alex")
    }

    func testOrdinaryNoteVarsRemainEditable() throws {
        let source = "---\nvars: project\n---\n# Ordinary Note\n"
        let document = NoteDocument(source)
        XCTAssertEqual(document.userProperties.map(\.key), ["vars"])
        XCTAssertTrue(document.templateVariables.isEmpty)
        let updated = try document.settingProperty(key: "vars", value: "next", renaming: "vars")
        XCTAssertEqual(NoteDocument(updated).propertyValue(forKey: "vars"), "next")
    }

    func testFlowVariableDefaultCanContainApostrophe() {
        let template = NoteDocument("""
        ---
        vars: [{name: topic, default: don't forget}]
        type: template
        ---
        # Example
        """)
        XCTAssertTrue(template.isTemplate)
        XCTAssertEqual(template.templateVariables.first?.defaultValue, "don't forget")
    }

    func testQuickActionSuppliesBodyWhenTemplateOnlyHasATitle() {
        let result = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument("---\ntype: template\n---\n# Planning\n")),
            overrides: TemplateOverrides(body: "List next steps."),
            fallbackName: "Plan",
            context: TemplateRenderContext(anchorDisplayName: "Home", anchorSlug: "", currentUserDisplayName: "Alex")
        )
        XCTAssertEqual(result.title, "Planning")
        XCTAssertEqual(result.markdown, "# Planning\n\nList next steps.\n")
    }

    func testOutputTypeWithYAMLPunctuationRemainsAString() throws {
        let updated = try NoteDocument("# Example\n").settingType("topic: planning")
        let document = NoteDocument(updated)
        XCTAssertTrue(document.canEditProperties)
        XCTAssertEqual(document.noteType, "topic: planning")
    }

    func testTemplateUsesSharedAuthoredTitleGrammar() {
        XCTAssertEqual(SegmentedDocumentCodec.parse("#\tPrevious ###\nDetails\n").title, "Previous")
        XCTAssertFalse(SegmentedDocumentCodec.parse("    # Example\n").hasLeadingTitle)
        XCTAssertNil(NoteSummary.leadingTitle(in: "    # Example\n"))
        XCTAssertEqual(NoteSummary.explicitTitle(from: "# # Literal\n"), "# Literal")
        XCTAssertEqual(
            SegmentedDocumentCodec.updatingLeadingTitle(in: "#\tPrevious ###\r\nDetails\r\n", to: "Edited"),
            "# Edited\r\nDetails\r\n"
        )
        let result = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument("---\ntype: template\n---\n#\t{{topic}} ###\nDetails\n")),
            overrides: nil,
            fallbackName: "Example",
            context: TemplateRenderContext(
                anchorDisplayName: "Home", anchorSlug: "", currentUserDisplayName: "Alex",
                variables: ["topic": "Planning"]
            )
        )
        XCTAssertEqual(result.title, "Planning")
        XCTAssertEqual(result.markdown, "# Planning\n\nDetails\n")
    }

    func testCRLFTemplatePreservesBodyWhenTheTitleIsOverridden() {
        let result = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument("---\r\ntype: template\r\n---\r\n# Planning\r\n\r\nKeep this text.\r\n")),
            overrides: nil,
            fallbackName: "Plan",
            context: TemplateRenderContext(anchorDisplayName: "Home", anchorSlug: "", currentUserDisplayName: "Alex"),
            titleOverride: "Next Week"
        )
        XCTAssertEqual(result.title, "Next Week")
        XCTAssertEqual(result.markdown, "# Next Week\r\n\r\nKeep this text.\r\n")
    }

    func testOnlyNoteTypeUnderscoreIsReservedForTheOutputType() {
        let templateMarkdown = "---\ntype: template\nnote-type: tracking\nnote_type: meeting\n---\n# Planning\n"
        let result = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument(templateMarkdown)),
            overrides: nil,
            fallbackName: "Plan",
            context: TemplateRenderContext(anchorDisplayName: "Home", anchorSlug: "", currentUserDisplayName: "Alex")
        )
        let doc = NoteDocument(result.markdown)
        XCTAssertEqual(doc.noteType, "meeting")
        XCTAssertEqual(doc.propertyValue(forKey: "note-type"), "tracking")
        XCTAssertNil(doc.propertyValue(forKey: "note_type"))
    }

    // MARK: - Unified TemplateRenderer

    func testTemplateRendererSubstitutesSinglePassStripsTemplateMetadataAndMapsNoteType() {
        let templateMarkdown = """
        ---
        type: template
        note_type: bug
        status: open
        code: "true"
        confirmed: true
        estimate: 1e3
        empty: ""
        icon: |-
          {{badge}}
        description: >-
          Owner: {{details}}
        vars:
          - title
          - details
        ---
        # {{title}} ({{parent}})

        Reported by {{user}} on {{date}}.
        Details: {{details}}
        """
        let context = TemplateRenderContext(
            anchorDisplayName: "Spiti+",
            anchorSlug: "spiti",
            currentUserDisplayName: "Pablo",
            now: Date(timeIntervalSince1970: 1_797_379_200), // 2026-12-16
            variables: [
                "title": "Crash on {{details}}",
                "details": "Clicking cancel",
                "badge": "🐛",
            ]
        )

        let rendered = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument(templateMarkdown)),
            overrides: nil,
            fallbackName: "Bug Template",
            context: context
        )
        let doc = NoteDocument(rendered.markdown)
        XCTAssertEqual(doc.noteType, "bug")
        XCTAssertFalse(doc.isTemplate)
        XCTAssertTrue(doc.templateVariables.isEmpty)
        XCTAssertNil(doc.propertyKey(matching: "vars"))
        XCTAssertNil(doc.templateTargetNoteType)
        XCTAssertEqual(doc.propertyValue(forKey: "status"), "open")
        let authored = Dictionary(uniqueKeysWithValues: doc.authoredUserProperties.map { ($0.id, $0.type) })
        XCTAssertEqual(authored["code"], .string)
        XCTAssertEqual(authored["confirmed"], .boolean)
        XCTAssertEqual(authored["estimate"], .number)
        XCTAssertEqual(doc.propertyValue(forKey: "empty"), "")
        XCTAssertEqual(doc.propertyValue(forKey: "description"), "Owner: Clicking cancel")
        XCTAssertEqual(doc.icon, "🐛")
        // Single-pass guarantee: `{{details}}` inside the value of `title` is NOT double-substituted.
        XCTAssertEqual(rendered.title, "Crash on {{details}} (Spiti+)")
        XCTAssertTrue(doc.body.contains("Reported by Pablo on 2026-12-16."))
        XCTAssertTrue(doc.body.contains("Details: Clicking cancel"))
    }

    func testQuickActionTemplatePathCodableAndPropertyOverridePrecedence() throws {
        let action = PathQuickAction(
            id: "log-bug",
            name: "Log Bug",
            scope: .directChildren,
            targetPath: "bugs",
            templatePath: CanonicalLogicalPath("Templates/Bug/"),
            openMode: .splitRight,
            properties: [
                QuickActionPropertySpec(key: "status", defaultValue: "triage"),
                QuickActionPropertySpec(key: "severity", defaultValue: "high"),
            ]
        )
        XCTAssertEqual(action.templatePath?.rawValue, "/templates/bug")

        let encoded = try JSONEncoder().encode(action)
        let decoded = try JSONDecoder().decode(PathQuickAction.self, from: encoded)
        XCTAssertEqual(decoded.templatePath, CanonicalLogicalPath("/templates/bug"))
        XCTAssertTrue(QuickActionPropertySpec.isSupportedKey("vars"))
        XCTAssertFalse(QuickActionPropertySpec.isSupportedKey("vars", source: .template))
        XCTAssertTrue(QuickActionPropertySpec.isSupportedKey("icon"))

        let templateMarkdown = """
        ---
        type: template
        note_type: bug
        status: open
        vars:
          - summary
        ---
        # {{summary}}

        Steps to reproduce
        """
        let context = TemplateRenderContext(
            anchorDisplayName: "Spiti+",
            anchorSlug: "spiti",
            currentUserDisplayName: "Pablo",
            variables: ["summary": "Fix crash"]
        )
        let rendered = TemplateRenderer.render(
            template: TemplateSnapshot(NoteDocument(templateMarkdown)),
            overrides: decoded.templateOverrides,
            fallbackName: decoded.name,
            context: context
        )
        let doc = NoteDocument(rendered.markdown)
        XCTAssertEqual(doc.noteType, "bug")
        XCTAssertEqual(doc.propertyValue(forKey: "status"), "triage", "Quick Action overrides template default")
        XCTAssertEqual(doc.propertyValue(forKey: "severity"), "high")
        XCTAssertEqual(rendered.title, "Fix crash")
    }

    // MARK: - Default Exclusion from Views, Todos, Calendar, and Property Suggestions

    @MainActor
    func testTemplateNotesAreExcludedByDefaultAndQueryableWhenExplicit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-templates-eval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit(
            "templates/meeting.md",
            text: """
            ---
            type: template
            status: template-only-status
            due: 2026-12-20
            vars:
              - topic
            ---
            # Meeting Template

            - [ ] Placeholder checklist item #templateonly
            """
        )
        store.edit(
            "notes/real.md",
            text: """
            ---
            status: active
            ---
            # Real Note

            - [ ] Real task #realtag
            """
        )

        // Excluded from Todos, Calendar, Tags, and Property Key/Value suggestions.
        XCTAssertEqual(store.index.todos.sourceGroups.map(\.pagePath), ["notes/real.md"])
        XCTAssertTrue(store.index.calendar.items.isEmpty)
        XCTAssertEqual(store.index.allTags.map(\.tag), ["realtag"])
        XCTAssertFalse(store.index.propertyValueSummaries(forKey: "status").map(\.value).contains("template-only-status"))

        // Listed in allTemplates and gets `doc.on.doc` sidebar icon.
        XCTAssertEqual(store.allTemplates.map(\.logicalPath), [CanonicalLogicalPath("/templates/meeting")])
        let tree = WorkspaceSidebarTree.build(
            from: store.index.entries,
            pathCatalog: store.pathCatalog,
            textForPath: { store.text(for: $0) }
        )
        let templateNode = WorkspaceSidebarTree.node(forNotePath: "templates/meeting.md", in: tree)
        XCTAssertEqual(templateNode?.iconKind, .contentSymbol("doc.on.doc"))
        XCTAssertEqual(templateNode?.systemImage, "doc.on.doc")

        let evalContext = ViewEvaluator.Context(
            index: store.index,
            textForPath: { store.text(for: $0) },
            currentMemberID: nil
        )

        // Default Notes View excludes templates.
        let defaultView = WorkspaceView(id: "all", title: "All Notes", filter: FilterGroup(id: "where"))
        let defaultResult = ViewEvaluator.evaluate(view: defaultView, context: evalContext)
        XCTAssertEqual(defaultResult.entries.map(\.path), ["notes/real.md"])

        // `type = note` excludes templates.
        let notesOnlyView = WorkspaceView(
            id: "notes",
            title: "Plain Notes",
            filter: FilterGroup(id: "where", children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("note"))),
            ])
        )
        let notesOnlyResult = ViewEvaluator.evaluate(view: notesOnlyView, context: evalContext)
        XCTAssertEqual(notesOnlyResult.entries.map(\.path), ["notes/real.md"])

        // Explicit `type = template` returns the template note.
        let templatesView = WorkspaceView(
            id: "templates",
            title: "Templates",
            filter: FilterGroup(id: "where", children: [
                .rule(FilterRule(field: .type, op: .equals, value: .string("template"))),
                .rule(FilterRule(field: .tags, op: .contains, value: .string("#templateonly"))),
            ])
        )
        let templatesResult = ViewEvaluator.evaluate(view: templatesView, context: evalContext)
        XCTAssertEqual(templatesResult.entries.map(\.path), ["templates/meeting.md"])
    }

    @MainActor
    func testStoreResolveTemplateLaunchAndAtomicCancelLeavesWorkspaceClean() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-templates-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit(
            "templates/brief.md",
            text: """
            ---
            type: template
            vars:
              - name: project
                label: Project
                default: "{{parent}}"
            ---
            # Brief: {{project}}
            """
        )
        store.edit("projects/spiti/README.md", text: "# Spiti+\n")
        let standalone = try XCTUnwrap(store.resolveTemplateLaunch(
            templateLogicalPath: CanonicalLogicalPath("/templates/brief"),
            targetDirectory: "Projects/New"
        ))
        let standaloneDraft = try XCTUnwrap(store.prepareDraft(for: standalone, variableValues: ["project": "Example"]))
        XCTAssertEqual(standaloneDraft.directory, "Projects/New")
        let pathsBefore = Set(store.paths)

        let resolvedAction = ResolvedPathQuickAction(
            action: PathQuickAction(
                id: "new-brief",
                name: "New Brief",
                scope: .directChildren,
                targetPath: "briefs",
                templatePath: CanonicalLogicalPath("/templates/brief")
            ),
            definedAtScopePath: CanonicalLogicalPath("/projects"),
            anchorScopePath: CanonicalLogicalPath("/projects/spiti"),
            targetDirectory: "projects/spiti/briefs",
            isPersonal: false
        )

        let request = try XCTUnwrap(store.resolveQuickActionLaunch(resolvedAction))
        XCTAssertEqual(request.variables.map(\.name), ["project"])
        XCTAssertEqual(store.defaultVariableValues(for: request), ["project": "Spiti+"])
        let otherRoot = root.appendingPathComponent("another-workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true)
        let otherStore = try WorkspaceStore(rootDirectory: otherRoot)
        XCTAssertTrue(otherStore.defaultVariableValues(for: request).isEmpty)
        XCTAssertNil(otherStore.prepareDraft(for: request, variableValues: ["project": "Templates"]))

        // Aborting before prepareDraft/commit writes zero notes.
        XCTAssertEqual(Set(store.paths), pathsBefore)

        // Submitting prepares and commits the rendered note in the Quick Action's target directory.
        XCTAssertNil(store.prepareDraft(for: request))
        let draft = try XCTUnwrap(store.prepareDraft(for: request, variableValues: ["project": "Templates"]))
        XCTAssertEqual(draft.directory, "projects/spiti/briefs")
        XCTAssertEqual(draft.displayTitle, "Brief: Templates")
        let createdPath = try store.commitNewNoteDraft(draft, markdown: draft.initialMarkdown)
        XCTAssertEqual(createdPath, "projects/spiti/briefs/brief-templates.md")
        XCTAssertFalse(NoteDocument(store.text(for: createdPath)).isTemplate)
        store.edit("templates/README.md", text: "---\narchived: |-\n  true\n---\n# Templates\n")
        XCTAssertTrue(NoteDocument(store.text(for: "templates/README.md")).isArchived)
        XCTAssertNil(store.referencedTemplate(at: CanonicalLogicalPath("/templates/brief")))
        XCTAssertNil(store.resolveQuickActionLaunch(resolvedAction))
        store.edit("templates/README.md", text: "# Templates\n")
        XCTAssertNotNil(store.referencedTemplate(at: CanonicalLogicalPath("/templates/brief")))
        XCTAssertNotNil(store.resolveQuickActionLaunch(resolvedAction))
        store.edit("templates/brief.md", text: "# Changed into an ordinary note\n")
        XCTAssertNil(store.resolveQuickActionLaunch(resolvedAction))
        XCTAssertNil(store.resolveTemplateLaunch(
            templateLogicalPath: CanonicalLogicalPath("/templates/brief"),
            targetDirectory: "projects/spiti/briefs"
        ))
    }

    // MARK: - Positive Runtime UIKit Hierarchy Tests

    private func mountInWindow<V: View>(_ rootView: V) -> (UIWindow, UIViewController) {
        let host = UIHostingController(rootView: rootView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 760))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        return (window, host)
    }

    private func collectViews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectViews(of: type, in: subview))
        }
        return result
    }

    @MainActor
    func testTemplateVariablesPromptSheetUsesNativeNavigationBarFormAndTextFields() {
        let variables = [
            TemplateVariable(name: "topic", label: "Topic"),
            TemplateVariable(name: "owner", label: "Owner", defaultValue: "Pablo"),
        ]
        let (window, host) = mountInWindow(
            TemplateVariablesPromptSheet(
                title: "Meeting Notes",
                variables: variables,
                initialValues: ["topic": "", "owner": "Pablo"],
                onCancel: {},
                onSubmit: { _ in }
            )
        )
        defer { window.isHidden = true }

        XCTAssertFalse(collectViews(of: UINavigationBar.self, in: host.view).isEmpty)
        XCTAssertFalse(collectViews(of: UICollectionView.self, in: host.view).isEmpty)
        XCTAssertGreaterThanOrEqual(collectViews(of: UITextField.self, in: host.view).count, 2)
    }

    @MainActor
    func testTemplateVariablesEditorSheetUsesNativeListAndCells() {
        let (window, host) = mountInWindow(
            TemplateVariablesEditorSheet(
                variables: [TemplateVariable(name: "topic", label: "Topic", defaultValue: "Weekly")],
                isReadOnly: false,
                onSave: { updated, _ in updated }
            )
        )
        defer { window.isHidden = true }

        XCTAssertFalse(collectViews(of: UINavigationBar.self, in: host.view).isEmpty)
        XCTAssertFalse(collectViews(of: UICollectionView.self, in: host.view).isEmpty)
        XCTAssertFalse(collectViews(of: UICollectionViewListCell.self, in: host.view).isEmpty)
    }

    @MainActor
    func testTemplateVariableDetailFormUsesNativeNavigationBarFormAndTextFields() {
        let (window, host) = mountInWindow(
            NavigationStack {
                TemplateVariableDetailForm(
                    existing: TemplateVariable(name: "topic", label: "Topic", defaultValue: "Sync"),
                    existingNames: [],
                    isReadOnly: false,
                    onSave: { _ in },
                    onDelete: {}
                )
            }
        )
        defer { window.isHidden = true }

        XCTAssertFalse(collectViews(of: UINavigationBar.self, in: host.view).isEmpty)
        XCTAssertFalse(collectViews(of: UICollectionView.self, in: host.view).isEmpty)
        XCTAssertGreaterThanOrEqual(collectViews(of: UITextField.self, in: host.view).count, 3)
    }

    @MainActor
    func testPathQuickActionEditorViewMountsNativeFormAndTemplateMenuPicker() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-qa-picker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("templates/bug.md", text: "---\ntype: template\n---\n# Bug\n")

        let (window, host) = mountInWindow(
            NavigationStack {
                PathQuickActionEditorView(
                    store: store,
                    scopePath: "/projects",
                    existing: nil,
                    existingIDs: [],
                    onSave: { _ in },
                    onDelete: {}
                )
            }
        )
        defer { window.isHidden = true }

        XCTAssertFalse(collectViews(of: UICollectionView.self, in: host.view).isEmpty)
        let menuButtons = collectViews(of: UIButton.self, in: host.view).filter {
            $0.showsMenuAsPrimaryAction || $0.menu != nil
        }
        XCTAssertFalse(menuButtons.isEmpty, "Expected native menu-backed UIButton for Picker(.menu)")
    }

    @MainActor
    func testViewFilterEditorTypeCriterionMountsNativeListAndTemplatesSwitch() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-filter-type-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        var filter = FilterGroup(id: "where")
        let binding = Binding<FilterGroup>(get: { filter }, set: { filter = $0 })

        let (window, host) = mountInWindow(
            NavigationStack {
                FilterCriterionEditorView(
                    store: store,
                    filter: binding,
                    existingRuleID: nil,
                    field: .type,
                    initialRule: nil
                )
            }
        )
        defer { window.isHidden = true }

        XCTAssertFalse(collectViews(of: UICollectionView.self, in: host.view).isEmpty)
        // Notes, Todos, Calendar, Contacts, Templates -> 5 switches (plus Exclude toggle when active).
        XCTAssertGreaterThanOrEqual(collectViews(of: UISwitch.self, in: host.view).count, 5)
    }
}
