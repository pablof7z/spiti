import Combine
import Foundation
import XCTest
import SwiftUI
import UIKit
@testable import Spiti

@MainActor
final class InlineViewBlockTests: XCTestCase {
    private func makeTempStore() throws -> (WorkspaceStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-inline-view-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try WorkspaceStore(rootDirectory: dir)
        return (store, dir)
    }

    // MARK: - Parser & Registry

    func testInlineViewParserParsesExtendsAndInlineQuery() throws {
        let extendsJSON = """
        {
          "extends": "views/todos",
          "limit": 8
        }
        """
        let extendsSpec = try XCTUnwrap(InlineViewBlockParser.parse(extendsJSON))
        XCTAssertEqual(extendsSpec.extendsPath, "views/todos")
        XCTAssertEqual(extendsSpec.limit, 8)
        XCTAssertEqual(extendsSpec.effectiveLimit, 8)

        let inlineJSON = """
        {
          "title": "Kitchen Tasks",
          "viewAs": "todos",
          "todoLayout": "list",
          "limit": 5,
          "where": ["path", "under", "projects/kitchen"]
        }
        """
        let inlineSpec = try XCTUnwrap(InlineViewBlockParser.parse(inlineJSON))
        XCTAssertEqual(inlineSpec.title, "Kitchen Tasks")
        XCTAssertEqual(inlineSpec.viewAs, .todos)
        XCTAssertEqual(inlineSpec.todoLayout, .list)
        XCTAssertEqual(inlineSpec.effectiveLimit, 5)
        XCTAssertEqual(inlineSpec.filter?.children.count, 1)

        // Round-trip serialization produces valid canonical spiti-view JSON
        let serialized = InlineViewBlockParser.serialize(inlineSpec)
        let reparsed = try XCTUnwrap(InlineViewBlockParser.parse(serialized))
        XCTAssertEqual(reparsed.title, inlineSpec.title)
        XCTAssertEqual(reparsed.viewAs, inlineSpec.viewAs)
        XCTAssertEqual(reparsed.todoLayout, inlineSpec.todoLayout)
        XCTAssertEqual(reparsed.effectiveLimit, inlineSpec.effectiveLimit)
        XCTAssertEqual(reparsed.filter?.children.count, 1)
        if case .rule(let rule) = reparsed.filter?.children.first {
            XCTAssertEqual(rule.field, .path)
            XCTAssertEqual(rule.op, .startsWith)
            XCTAssertEqual(rule.value, .string("projects/kitchen"))
        } else {
            XCTFail("Expected path rule after round-trip")
        }
    }

    func testNotesRowFieldsRoundTripOrderedSelectionAndEmptySelection() throws {
        for fields in [nil, [], [.status, .updatedAt, .unread, .custom("unread")]] as [[RowPropertyKey]?] {
            let payload = InlineViewBlockSpec(viewAs: .notes, rowProperties: fields)
            let json = InlineViewBlockParser.serialize(payload)
            let decoded = try XCTUnwrap(InlineViewBlockParser.parse(json))
            XCTAssertEqual(decoded.rowProperties, fields)
            guard case .resolved(let view, _, _, _) = decoded.resolve(
                hostPath: "projects/spiti/overview.md",
                lookupView: { _ in nil }
            ) else { return XCTFail("Expected a local Notes View") }
            let saved = ViewDocument.serialize(view)
            XCTAssertEqual(ViewDocument.parse(path: "views/example.md", markdown: saved)?.rowProperties, fields)
        }
    }

    func testRelativeNotesViewsUseTheCurrentLogicalDirectoryAndRejectInvalidScopes() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.edit("projects/spiti/work.md", text: "# Work")
        store.edit("projects/spiti/work/next.md", text: "# Next")
        store.edit("projects/spiti/workshop.md", text: "# Workshop")
        store.edit("projects/other/work.md", text: "# Other work")
        let code = #"{ "viewAs": "notes", "where": ["path", "under", "./work"] }"#
        let spec = try XCTUnwrap(InlineViewBlockParser.parse(code))
        func bound(_ host: String) throws -> WorkspaceView {
            guard case .resolved(let view, _, _, _) = spec.resolve(in: store, hostPath: host) else {
                throw XCTSkip("Fixture definition did not resolve")
            }
            return try ViewEvaluator.prepare(view, directory: store.pathCatalog.containingDirectory(forStorage: host))
        }
        let first = store.evaluateView(try bound("projects/spiti/overview.md"))
        XCTAssertEqual(Set(first.entries.map(\.path)), ["projects/spiti/work.md", "projects/spiti/work/next.md"])
        let moved = store.evaluateView(try bound("projects/other/overview.md"))
        XCTAssertEqual(moved.entries.map(\.path), ["projects/other/work.md"])
        XCTAssertThrowsError(try bound(""))
        XCTAssertTrue(InlineViewBlockParser.serialize(spec).contains("./work"))
    }

    func testCapturedInsertionUsesInvokingCaretAndIsSingleUse() throws {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.path = "projects/spiti/overview.md"
        let original = "First paragraph.\n\nSecond paragraph."
        session.loadFromBody(original, preserveBlockIDs: false)
        let undo = session.undoManager
        var persisted = original
        session.onEdit = { expected, next in
            guard expected == persisted else { return false }
            persisted = next
            return true
        }
        guard case .prose(let id, _) = session.parsed.blocks.first else {
            return XCTFail("Expected initial prose")
        }
        session.focusProseBlock(id)
        session.updateProseSelection(blockID: id, selection: NSRange(location: 16, length: 0))
        let insert = try XCTUnwrap(session.captureBlockInsertion())
        session.updateProseSelection(blockID: id, selection: NSRange(location: 0, length: 0))
        let markdown = SegmentedDocumentCodec.formatFencedBlock(
            language: ViewDocument.fenceLanguage, rawCode: #"{ "viewAs": "notes" }"#
        )
        XCTAssertTrue(insert(markdown, "Insert Inline View"))
        XCTAssertFalse(insert(markdown, "Insert Inline View"))
        let body = SegmentedDocumentCodec.serialize(session.parsed)
        XCTAssertLessThan(try XCTUnwrap(body.range(of: "First paragraph.")?.lowerBound),
                          try XCTUnwrap(body.range(of: "```spiti-view")?.lowerBound))
        XCTAssertLessThan(try XCTUnwrap(body.range(of: "```spiti-view")?.lowerBound),
                          try XCTUnwrap(body.range(of: "Second paragraph.")?.lowerBound))
        let stale = try XCTUnwrap(session.captureBlockInsertion())
        session.path = "projects/other/overview.md"
        XCTAssertFalse(stale(markdown, "Insert Inline View"))
        session.path = "projects/spiti/overview.md"
        undo.undo()
        XCTAssertEqual(persisted, original)
        XCTAssertFalse(SegmentedDocumentCodec.serialize(session.parsed).contains("spiti-view"))

        let rejected = try XCTUnwrap(session.captureBlockInsertion())
        session.onEdit = { _, _ in false }
        let beforeRejectedInsertion = session.parsed
        XCTAssertFalse(rejected(markdown, "Insert Inline View"))
        XCTAssertEqual(session.parsed, beforeRejectedInsertion)
    }

    func testResolvedNotesListRealizesNativeMetadataStack() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.edit("work.md", text: "---\nstatus: in-progress\npriority: High\n---\n# Work")
        store.setReviewModifiedAt(Date(), for: "work.md")
        let entry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "work.md" }))
        let view = WorkspaceView(title: "Work", rowProperties: [.status, .updatedAt, .custom("priority")])
        let host = UIHostingController(rootView: NotesResultList(entries: [entry], store: store, view: view) { _ in })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 520, height: 640))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for _ in 0..<6 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.view.layoutIfNeeded()
        }
        let collection = try XCTUnwrap(find(SelfSizingLinkListCollectionView.self, in: host.view))
        let cell = try XCTUnwrap(collection.visibleCells.first as? LinkListDisplayCell)
        XCTAssertTrue(cell.accessibilityValue?.contains("Status, in-progress") == true)
        XCTAssertTrue(cell.accessibilityValue?.contains("priority, High") == true)
        XCTAssertNotNil(find(LinkListStatusPillView.self, in: cell))
        let stack = try XCTUnwrap(find(UIStackView.self, in: cell, identifier: "notes-row-properties"))
        XCTAssertEqual(stack.axis, .vertical)
        XCTAssertEqual(stack.arrangedSubviews.count, 3)
        XCTAssertEqual((stack.arrangedSubviews[2] as? UILabel)?.text, "High")

        var unreadRow = LinkListDisplayRow.forEntry(
            entry, title: entry.title, iconImage: nil, isExternal: false,
            listHasAnyIcon: false, accessibilityIdentifier: "unread-test-row"
        )
        unreadRow.notesMetadata = store.notesRowMetadata(for: entry, selection: [.unread], isUnread: true)
        let unreadList = ReadOnlyLinkList(
            rows: [.init(path: entry.path, display: unreadRow)], appearance: .default,
            hasAnyIcon: false, isAccessibilitySize: false, onOpen: { _ in }, contextActions: { _ in [] }
        )
        let unreadHost = UIHostingController(rootView: unreadList)
        window.rootViewController = unreadHost
        pump(unreadHost)
        let unreadCollection = try XCTUnwrap(find(UICollectionView.self, in: unreadHost.view))
        let unreadCell = try XCTUnwrap(unreadCollection.visibleCells.first as? LinkListDisplayCell)
        let unreadBadge = try XCTUnwrap(find(WorkspaceUnreadBadgeView.self, in: unreadCell, identifier: "notes-row-unread-badge"))
        XCTAssertFalse(unreadBadge.isHidden)
        XCTAssertTrue(unreadCell.accessibilityValue?.contains("Unread") == true)
    }

    func testReadAndUnreadLinkListCellsAlignWithoutHorizontalShift() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        store.edit("read.md", text: "# Read Note")
        store.edit("unread.md", text: "# Unread Note")
        let readEntry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "read.md" }))
        let unreadEntry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "unread.md" }))

        var readRow = LinkListDisplayRow.forEntry(
            readEntry, title: readEntry.title, iconImage: nil, isExternal: false,
            listHasAnyIcon: false, accessibilityIdentifier: "align-read-row"
        )
        readRow.notesMetadata = store.notesRowMetadata(for: readEntry, selection: [.unread], isUnread: false)

        var unreadRow = LinkListDisplayRow.forEntry(
            unreadEntry, title: unreadEntry.title, iconImage: nil, isExternal: false,
            listHasAnyIcon: false, accessibilityIdentifier: "align-unread-row"
        )
        unreadRow.notesMetadata = store.notesRowMetadata(for: unreadEntry, selection: [.unread], isUnread: true)

        let list = ReadOnlyLinkList(
            rows: [
                .init(path: readEntry.path, display: readRow),
                .init(path: unreadEntry.path, display: unreadRow)
            ],
            appearance: .default,
            hasAnyIcon: false,
            isAccessibilitySize: false,
            onOpen: { _ in },
            contextActions: { _ in [] }
        )
        let host = UIHostingController(rootView: list)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 520, height: 640))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        pump(host)

        let collection = try XCTUnwrap(find(SelfSizingLinkListCollectionView.self, in: host.view))
        let cells = collection.visibleCells.compactMap { $0 as? LinkListDisplayCell }
        let readCell = try XCTUnwrap(cells.first(where: { $0.accessibilityIdentifier == "align-read-row" }))
        let unreadCell = try XCTUnwrap(cells.first(where: { $0.accessibilityIdentifier == "align-unread-row" }))

        XCTAssertEqual(readCell.contentView.frame.minX, unreadCell.contentView.frame.minX, accuracy: 0.5)

        let readDot = try XCTUnwrap(find(WorkspaceUnreadBadgeView.self, in: readCell, identifier: "notes-row-unread-badge"))
        let unreadDot = try XCTUnwrap(find(WorkspaceUnreadBadgeView.self, in: unreadCell, identifier: "notes-row-unread-badge"))
        XCTAssertTrue(readDot.isHidden)
        XCTAssertFalse(unreadDot.isHidden)
        XCTAssertLessThanOrEqual(unreadDot.frame.maxX, 20)
    }

    func testWorkspaceDateDisplayFormatsRecentRelativelyAndOlderAbbreviated() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)

        XCTAssertEqual(WorkspaceDateDisplay.formatted(now.addingTimeInterval(-30), now: now), "Just now")

        let twoHoursAgo = WorkspaceDateDisplay.formatted(now.addingTimeInterval(-2 * 60 * 60), now: now)
        XCTAssertTrue(
            twoHoursAgo.contains("hr.") || twoHoursAgo.contains("min.") || twoHoursAgo.contains("day") || twoHoursAgo.contains("ago"),
            "Expected relative timestamp for 2 hours ago, got \(twoHoursAgo)"
        )

        let twoDaysAgo = WorkspaceDateDisplay.formatted(now.addingTimeInterval(-2 * 24 * 60 * 60), now: now)
        XCTAssertTrue(
            twoDaysAgo.contains("day") || twoDaysAgo.contains("ago"),
            "Expected relative timestamp for 2 days ago, got \(twoDaysAgo)"
        )

        let tenDaysAgoDate = now.addingTimeInterval(-10 * 24 * 60 * 60)
        let tenDaysAgo = WorkspaceDateDisplay.formatted(tenDaysAgoDate, now: now)
        XCTAssertFalse(tenDaysAgo.contains("ago"), "Expected absolute date for >= 7 days old, got \(tenDaysAgo)")
        XCTAssertEqual(tenDaysAgo, tenDaysAgoDate.formatted(date: .abbreviated, time: .omitted))
    }

    func testNotesResultListRendersRelativeAndAbsoluteUpdatedDates() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let recentDate = now.addingTimeInterval(-3 * 60 * 60)
        let oldDate = now.addingTimeInterval(-14 * 24 * 60 * 60)

        store.edit("recent.md", text: "# Recent")
        store.edit("old.md", text: "# Old")
        store.setReviewModifiedAt(recentDate, for: "recent.md")
        store.setReviewModifiedAt(oldDate, for: "old.md")

        let recentText = PathMetadataValue.date(recentDate).displayText(now: now)
        let oldText = PathMetadataValue.date(oldDate).displayText(now: now)
        XCTAssertTrue(
            recentText.contains("hr.") || recentText.contains("ago"),
            "Expected relative text for recent PathMetadataValue.date, got \(recentText)"
        )
        XCTAssertEqual(oldText, oldDate.formatted(date: .abbreviated, time: .omitted))
        XCTAssertFalse(oldText.contains("ago"))

        let recentEntry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "recent.md" }))
        let oldEntry = try XCTUnwrap(store.index.entries.first(where: { $0.path == "old.md" }))
        let view = WorkspaceView(title: "Dates", rowProperties: [.updatedAt])
        let host = UIHostingController(rootView: NotesResultList(
            entries: [recentEntry, oldEntry], store: store, view: view
        ) { _ in })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 520, height: 640))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        pump(host)

        let collection = try XCTUnwrap(find(SelfSizingLinkListCollectionView.self, in: host.view))
        let cells = collection.visibleCells.compactMap { $0 as? LinkListDisplayCell }
        let recentCell = try XCTUnwrap(cells.first(where: { $0.accessibilityIdentifier == "view-note-recent.md" }))
        let oldCell = try XCTUnwrap(cells.first(where: { $0.accessibilityIdentifier == "view-note-old.md" }))

        let recentStack = try XCTUnwrap(find(UIStackView.self, in: recentCell, identifier: "notes-row-properties"))
        let oldStack = try XCTUnwrap(find(UIStackView.self, in: oldCell, identifier: "notes-row-properties"))
        let recentLabel = try XCTUnwrap((recentStack.arrangedSubviews.first as? UILabel)?.text)
        let oldLabel = try XCTUnwrap((oldStack.arrangedSubviews.first as? UILabel)?.text)

        XCTAssertTrue(
            recentLabel.contains("hr.") || recentLabel.contains("min.") || recentLabel.contains("ago"),
            "Expected relative label in NotesResultList for recent updatedAt, got \(recentLabel)"
        )
        XCTAssertEqual(oldLabel, oldDate.formatted(date: .abbreviated, time: .omitted))
        XCTAssertFalse(oldLabel.contains("ago"))
    }

    func testDocumentCommandPresentsNativeInlineViewForm() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        store.edit("projects/overview.md", text: "# Overview\n\nBody text.")
        let requests = PassthroughSubject<DocumentBlockRequest, Never>()
        let host = UIHostingController(rootView: NavigationStack {
            WorkspaceDocumentScreen(
                path: "projects/overview.md", isRoot: false, autoFocus: false, store: store, sync: sync,
                onNavigate: { _ in }, onNavigateBack: {}, onJumpToHierarchy: { _ in }, onOpenTagSearch: { _ in }
            )
            .environment(\.documentBlockRequests, requests)
        })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 650, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        pump(host)

        let request = DocumentBlockRequest(.inlineView)
        requests.send(request)
        XCTAssertTrue(request.accepted)
        pump(host)
        let sheet = try XCTUnwrap(host.presentedViewController)
        XCTAssertNotNil(sheet.presentationController)
        XCTAssertNotNil(find(UINavigationBar.self, in: sheet.view))
        XCTAssertNotNil(find(UIScrollView.self, in: sheet.view))
        XCTAssertNotNil(find(UITextField.self, in: sheet.view))
        let layout = try XCTUnwrap(find(UISegmentedControl.self, in: sheet.view))
        XCTAssertEqual(layout.titleForSegment(at: 0), NotesViewLayout.list.label)
        XCTAssertEqual(layout.titleForSegment(at: 1), NotesViewLayout.cards.label)
        XCTAssertNotNil(find(UISwitch.self, in: sheet.view))
    }

    func testMountedFullViewRebindsWhenItsHostMoves() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let hostPath = "projects/overview.md"
        store.edit(hostPath, text: """
        # Overview

        ```spiti-view
        {"title":"Work","viewAs":"notes","where":["path","under","./work"]}
        ```
        """)
        store.edit("projects/work/decision.md", text: "# Old scope")
        store.edit("other/work/review.md", text: "# New scope")
        let editor = SegmentedEditorSession()
        editor.loadFromBody(NoteDocument(store.text(for: hostPath)).body)
        let block = try XCTUnwrap(editor.parsed.blocks.first { block in
            if case .inlineView = block { return true }
            return false
        })
        let projection = InlineViewProjection(id: block.id, hostPath: hostPath, editor: editor)
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 650, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        pump(host)
        let sheet = UIHostingController(rootView: InlineViewProjectionContent(
            projection: projection, store: store, sync: sync,
            onClose: { host.dismiss(animated: false) }, onOpenPage: { _ in }, onOpenSubNote: nil
        ))
        sheet.modalPresentationStyle = .pageSheet
        host.present(sheet, animated: false)
        pump(host)
        XCTAssertNotNil(sheet.presentationController)
        XCTAssertNotNil(find(UINavigationBar.self, in: sheet.view))
        let list = try XCTUnwrap(find(SelfSizingLinkListCollectionView.self, in: sheet.view))
        XCTAssertTrue(list.visibleCells.contains { $0.accessibilityIdentifier == "view-note-projects/work/decision.md" })
        let node = try XCTUnwrap(store.sidebarTree
            .flatMap { [$0] + ($0.children ?? []) }
            .first { $0.notePath == hostPath })
        let move = try XCTUnwrap(store.moveNode(node, toDirectory: "other"))
        let newPath = try XCTUnwrap(move.pathMapping[hostPath])
        editor.loadFromBody(NoteDocument(store.text(for: newPath)).body, preserveBlockIDs: true)
        projection.hostPath = newPath
        pump(host)
        XCTAssertTrue(host.presentedViewController === sheet)
        XCTAssertTrue(list.visibleCells.contains { $0.accessibilityIdentifier == "view-note-other/work/review.md" })
        XCTAssertFalse(list.visibleCells.contains { $0.accessibilityIdentifier == "view-note-projects/work/decision.md" })
    }

    func testRelativePathFilterEditorMountsNativeTextField() throws {
        let (store, root) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let host = UIHostingController(rootView: FilterCriterionEditorView(
            store: store, filter: .constant(.init(id: "where", match: .all, children: [])),
            existingRuleID: nil, field: .path, initialRule: nil
        )
        .environment(\.permitsRelativeViewPaths, true))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 650, height: 900))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        pump(host)
        let textField = try XCTUnwrap(firstView(UITextField.self, in: host.view) { field in
            field.placeholder?.contains("Relative path") == true
                || field.attributedPlaceholder?.string.contains("Relative path") == true
        })
        XCTAssertNotNil(textField.window)
    }

    private func pump(_ controller: UIViewController) {
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            controller.view.layoutIfNeeded()
            controller.presentedViewController?.view.layoutIfNeeded()
        }
    }

    private func find<T: UIView>(_ type: T.Type, in root: UIView, identifier: String? = nil) -> T? {
        firstView(type, in: root) { identifier == nil || $0.accessibilityIdentifier == identifier }
    }

    private func firstView<T: UIView>(_ type: T.Type, in root: UIView, where matches: (T) -> Bool) -> T? {
        if let match = root as? T, matches(match) { return match }
        for child in root.subviews {
            if let match = firstView(type, in: child, where: matches) { return match }
        }
        return nil
    }

    func testInlineViewParserRejectsInvalidAndEmptyJSON() {
        XCTAssertNil(InlineViewBlockParser.parse(""))
        XCTAssertNil(InlineViewBlockParser.parse("{}"))
        XCTAssertNil(InlineViewBlockParser.parse("not json at all"))
        XCTAssertNil(InlineViewBlockParser.parse("[1, 2, 3]"))
        XCTAssertNil(InlineViewBlockParser.parse("{ \"limit\": 10 }"))
    }

    func testMarkdownBlockRendererRegistryResolvesSpitiView() {
        let code = #"{"extends": "views/todos.md", "limit": 6}"#
        let resolved = MarkdownBlockRendererRegistry.resolve(language: "SPITI-VIEW", code: code)
        guard case .inlineView(let spec) = resolved else {
            return XCTFail("Expected .inlineView from MarkdownBlockRendererRegistry")
        }
        XCTAssertEqual(spec.extendsPath, "views/todos.md")
        XCTAssertEqual(spec.effectiveLimit, 6)
    }

    // MARK: - SegmentedDocumentCodec Round-Trip & ID Reconciliation

    func testSegmentedDocumentCodecRoundTripsInlineViewAndPreservesUntouchedMarkdown() {
        let body = """
        # Weekly Hub

        Top intro paragraph.

        ```spiti-view
        {
          "extends": "views/todos",
          "limit": 4
        }
        ```

        Bottom notes stay intact.
        """
        let parsed = SegmentedDocumentCodec.parse(body)
        XCTAssertEqual(parsed.title, "Weekly Hub")
        XCTAssertEqual(parsed.blocks.count, 3)
        guard case .prose = parsed.blocks[0],
              case .inlineView(_, let rawCode, let fence) = parsed.blocks[1],
              case .prose = parsed.blocks[2] else {
            return XCTFail("Expected prose + inlineView + prose blocks, got \(parsed.blocks)")
        }
        XCTAssertEqual(fence, "```")
        XCTAssertTrue(rawCode.contains("\"extends\": \"views/todos\""))

        // Untouched inlineView block preserves exact original bytes when another block changes.
        var edited = parsed
        edited.title = "Weekly Hub v2"
        let updated = SegmentedDocumentCodec.applyingChanges(from: parsed, to: edited, in: body)
        XCTAssertEqual(updated, body.replacingOccurrences(of: "# Weekly Hub", with: "# Weekly Hub v2"))
    }

    func testInvalidSpitiViewFenceStaysAsProseCodeBlock() {
        let body = """
        # Draft

        ```spiti-view
        { broken json
        ```
        """
        let parsed = SegmentedDocumentCodec.parse(body)
        XCTAssertEqual(parsed.blocks.count, 1)
        if case .prose(_, let text) = parsed.blocks[0] {
            XCTAssertTrue(text.contains("```spiti-view"))
        } else {
            XCTFail("Expected malformed spiti-view fence to stay editable as prose")
        }
    }

    func testSegmentedDocumentCodecReconcilesInlineViewIDs() {
        let initial = SegmentedDocumentCodec.parse("""
        # Hub

        ```spiti-view
        {"extends": "views/todos", "limit": 5}
        ```
        """)
        let updated = SegmentedDocumentCodec.parse("""
        # Hub

        Added intro.

        ```spiti-view
        {"extends": "views/todos", "limit": 5}
        ```
        """, preservingIDsFrom: initial.blocks)
        XCTAssertEqual(updated.blocks.count, 2)
        XCTAssertEqual(updated.blocks[1].id, initial.blocks[0].id)
    }

    // MARK: - Resolution (Extends, Overrides, Error States)

    func testInlineViewResolutionExtendsMergesFiltersAndRejectsChainedAndMissing() {
        let baseTodos = WorkspaceView.defaultHouseholdViews[0]
        let chainedView = WorkspaceView(
            id: "views/sub-todos.md",
            title: "Sub Todos",
            extendsPath: "views/todos.md",
            viewAs: .todos
        )
        let catalog = LogicalPathCatalog(storagePaths: ["views/todos.md", "views/sub-todos.md"])
        let lookup: (String) -> WorkspaceView? = { path in
            let resolved = WorkspacePath.normalize(path) ?? catalog.resolveStoragePath(forLogical: path) ?? path
            switch resolved.lowercased() {
            case "views/todos.md": return baseTodos
            case "views/sub-todos.md": return chainedView
            default: return nil
            }
        }

        // Pure extends without overrides -> hasInlineOverrides == false
        let pureSpec = InlineViewBlockSpec(extendsPath: "views/todos", limit: 6)
        guard case .resolved(let pureView, let basePath, let limit, let hasOverrides) = pureSpec.resolve(
            hostPath: "README.md",
            lookupView: lookup
        ) else {
            return XCTFail("Expected resolved view")
        }
        XCTAssertEqual(basePath, "views/todos.md")
        XCTAssertEqual(limit, 6)
        XCTAssertFalse(hasOverrides)
        XCTAssertEqual(pureView.viewAs, .todos)
        XCTAssertEqual(pureView.title, "Todos")

        // Extends with extra filter and layout override -> conjoins filters & marks hasInlineOverrides
        let overrideSpec = InlineViewBlockSpec(
            title: "Kitchen Todos",
            extendsPath: "views/todos",
            filter: FilterGroup(children: [.rule(FilterRule(field: .path, op: .startsWith, value: .string("projects/kitchen")))]),
            todoLayout: .list,
            limit: 4
        )
        guard case .resolved(let mergedView, let mergedBase, let mergedLimit, let mergedHasOverrides) = overrideSpec.resolve(
            hostPath: "projects/kitchen/README.md",
            lookupView: lookup
        ) else {
            return XCTFail("Expected resolved merged view")
        }
        XCTAssertEqual(mergedBase, "views/todos.md")
        XCTAssertEqual(mergedLimit, 4)
        XCTAssertTrue(mergedHasOverrides)
        XCTAssertEqual(mergedView.title, "Kitchen Todos")
        XCTAssertEqual(mergedView.todoLayout, .list)
        XCTAssertEqual(mergedView.filter.children.count, baseTodos.filter.children.count + 1)

        // Missing base view
        let missingSpec = InlineViewBlockSpec(extendsPath: "views/does-not-exist")
        XCTAssertEqual(
            missingSpec.resolve(hostPath: "README.md", lookupView: lookup),
            .unresolvedBase(missingPath: "views/does-not-exist")
        )

        // Chained extension rejected
        let chainedSpec = InlineViewBlockSpec(extendsPath: "views/sub-todos")
        XCTAssertEqual(
            chainedSpec.resolve(hostPath: "README.md", lookupView: lookup),
            .chainedExtensionNotAllowed(basePath: "views/sub-todos.md")
        )
    }

    // MARK: - Bounded Slicing & Live Store Toggling

    func testInlineTodoViewSliceBoundsNestedAndListLayoutsAndKeepsSessionCompleted() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        store.edit("projects/kitchen.md", text: """
        # Kitchen

        - [ ] Measure cabinets
        - [ ] Pick paint color
        - [ ] Order brass handles
        """)
        store.edit("projects/errands.md", text: """
        # Errands

        - [ ] Pick up dry cleaning
        - [ ] Drop off library books
        """)

        let fullOutline = store.index.todoOutline(sort: .todoPageName, scope: .home)

        // Nested bounded to 3 items out of 5
        let nestedSlice = InlineTodoViewSlice.slice(
            outline: fullOutline,
            todoLayout: .nested,
            limit: 3,
            isExpanded: false
        )
        XCTAssertEqual(nestedSlice.totalCount, 5)
        XCTAssertEqual(nestedSlice.shownCount, 3)
        XCTAssertEqual(nestedSlice.remainingCount, 2)
        XCTAssertEqual(nestedSlice.sections.count, 2)
        XCTAssertEqual(nestedSlice.sections[0].rows.count, 2)
        XCTAssertEqual(nestedSlice.sections[1].rows.count, 1)

        // Expanded shows all 5
        let expandedSlice = InlineTodoViewSlice.slice(
            outline: fullOutline,
            todoLayout: .nested,
            limit: 3,
            isExpanded: true
        )
        XCTAssertEqual(expandedSlice.shownCount, 5)
        XCTAssertEqual(expandedSlice.remainingCount, 0)

        // List layout bounds by section count (1 of 2 pages)
        let listSlice = InlineTodoViewSlice.slice(
            outline: fullOutline,
            todoLayout: .list,
            limit: 1,
            isExpanded: false
        )
        XCTAssertEqual(listSlice.totalCount, 2)
        XCTAssertEqual(listSlice.shownCount, 1)
        XCTAssertEqual(listSlice.remainingCount, 1)

        // Toggling a todo updates source note and keeps item visible via sessionCompletedIDs
        let firstItem = try XCTUnwrap(fullOutline.sections.first?.rows.first?.item)
        let source = store.text(for: firstItem.pagePath)
        let edit = try XCTUnwrap(store.editTodoBranch(firstItem, action: .toggle, expectedSource: source))
        XCTAssertFalse(store.didFailSave(edit.path))
        XCTAssertTrue(store.text(for: firstItem.pagePath).contains("- [x] \(firstItem.displayText)"))

        let postToggleOutline = store.index.todoOutline(
            sort: .todoPageName,
            scope: .home,
            sessionCompletedIDs: [firstItem.id]
        )
        let postSlice = InlineTodoViewSlice.slice(
            outline: postToggleOutline,
            todoLayout: .nested,
            limit: 3,
            isExpanded: false
        )
        XCTAssertEqual(postSlice.totalCount, 4)
        let recentIDs = postSlice.sections.flatMap(\.recentlyCompletedRows).map(\.item.id)
        XCTAssertTrue(recentIDs.contains(firstItem.id))

        // Even when the View excludes done items (status != done), unioning sessionCompletedIDs
        // into allowedItemIDs keeps the just-completed item visible in the inline section.
        let defaultTodosView = WorkspaceView.defaultHouseholdViews[0]
        let evalAfterToggle = store.evaluateView(defaultTodosView)
        var allowedWithSession = Set(evalAfterToggle.todoGroups.flatMap(\.items).map(\.id))
        XCTAssertFalse(allowedWithSession.contains(firstItem.id))
        allowedWithSession.formUnion([firstItem.id])
        let filteredPostToggle = store.index.todoOutline(
            sort: .todoPageName,
            scope: .home,
            sessionCompletedIDs: [firstItem.id],
            allowedItemIDs: allowedWithSession
        )
        let filteredRecentIDs = filteredPostToggle.sections.flatMap(\.recentlyCompletedRows).map(\.item.id)
        XCTAssertTrue(filteredRecentIDs.contains(firstItem.id))
    }

    // MARK: - SegmentedEditorSession Inline View Mutations

    func testSegmentedEditorSessionUpdatesAndDeletesInlineViewBlock() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let initialBody = """
        # Hub

        Intro text.

        ```spiti-view
        {"extends": "views/todos", "limit": 5}
        ```

        Footer text.
        """
        var persisted = initialBody
        let session = SegmentedEditorSession()
        session.store = store
        session.path = "README.md"
        session.allowsEditing = true
        session.onEdit = { _, updated in
            persisted = updated
            return true
        }
        session.loadFromBody(initialBody)

        guard case .inlineView(let blockID, _, _) = session.parsed.blocks[1] else {
            return XCTFail("Expected inlineView block at index 1")
        }

        let updatedJSON = InlineViewBlockParser.serialize(
            InlineViewBlockSpec(extendsPath: "views/todos", todoLayout: .list, limit: 8)
        )
        session.updateInlineViewBlock(blockID: blockID, rawCode: updatedJSON)
        XCTAssertTrue(persisted.contains("\"todoLayout\" : \"list\""))
        XCTAssertTrue(persisted.contains("\"limit\" : 8"))

        session.deleteInlineViewBlock(blockID: blockID)
        XCTAssertFalse(persisted.contains("```spiti-view"))
        XCTAssertTrue(persisted.contains("Intro text."))
        XCTAssertTrue(persisted.contains("Footer text."))
    }

    // MARK: - Adversarial Regression Tests

    func testViewsDefinitionRevisionTickBumpsOnViewBodyEditOnly() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        store.seedDefaultViewNotesIfNeeded()
        store.edit("notes/prose.md", text: "# Prose\n\nInitial text.\n")
        let tickAfterSetup = store.viewsDefinitionRevisionTick

        // Plain prose edit must NOT bump viewsDefinitionRevisionTick.
        store.edit("notes/prose.md", text: "# Prose\n\nTyping more words.\n")
        XCTAssertEqual(store.viewsDefinitionRevisionTick, tickAfterSetup)

        // Editing a type: view note's JSON body (without changing title or frontmatter) MUST bump it.
        var todosView = try XCTUnwrap(store.view(at: "views/todos.md"))
        todosView.todoLayout = .list
        try store.saveViewNote(todosView, at: "views/todos.md")
        XCTAssertGreaterThan(store.viewsDefinitionRevisionTick, tickAfterSetup)
    }

    func testDirectoryScopeWrapsAnyGroupAndMatchesInListRule() {
        // OR group wrapped in outer .all when enabling folder scope
        let orFilter = FilterGroup(
            id: "where",
            match: .any,
            children: [
                .rule(FilterRule(field: .tags, op: .equals, value: .string("urgent"))),
                .rule(FilterRule(field: .tags, op: .equals, value: .string("home")))
            ]
        )
        let scoped = InlineViewFilterHelpers.settingDirectoryScope(
            in: orFilter,
            enabled: true,
            directory: "projects/kitchen"
        )
        XCTAssertEqual(scoped.match, FilterMatchMode.all)
        XCTAssertEqual(scoped.children.count, 2)
        XCTAssertTrue(InlineViewFilterHelpers.isScopedToDirectory(scoped, directory: "projects/kitchen"))

        // FilterBuilderPopover writes Path rules as .inList(["/projects/kitchen"])
        let inListFilter = FilterGroup(
            id: "where",
            match: .all,
            children: [
                .rule(FilterRule(field: .path, op: .inList, value: .stringList(["/projects/kitchen"])))
            ]
        )
        XCTAssertTrue(InlineViewFilterHelpers.isScopedToDirectory(inListFilter, directory: "projects/kitchen"))
        let unscoped = InlineViewFilterHelpers.settingDirectoryScope(
            in: inListFilter,
            enabled: false,
            directory: "projects/kitchen"
        )
        XCTAssertTrue(unscoped.children.isEmpty)
    }

    func testStandaloneViewForSavingClearsExtendsPath() {
        let baseTodos = WorkspaceView.defaultHouseholdViews[0]
        let spec = InlineViewBlockSpec(
            extendsPath: "views/todos",
            filter: FilterGroup(children: [.rule(FilterRule(field: .path, op: .startsWith, value: .string("projects")))])
        )
        let catalog = LogicalPathCatalog(storagePaths: ["views/todos.md"])
        guard case .resolved(let resolved, _, _, _) = spec.resolve(
            hostPath: "README.md",
            lookupView: { path in
                let resolved = WorkspacePath.normalize(path) ?? catalog.resolveStoragePath(forLogical: path) ?? path
                return resolved.lowercased() == "views/todos.md" ? baseTodos : nil
            }
        ) else {
            return XCTFail("Expected resolved view")
        }
        XCTAssertNotNil(resolved.extendsPath)
        let standalone = InlineViewFilterHelpers.standaloneViewForSaving(resolved, title: "Project Todos")
        XCTAssertNil(standalone.extendsPath)
        XCTAssertEqual(standalone.title, "Project Todos")
        XCTAssertEqual(standalone.filter.children.count, baseTodos.filter.children.count + 1)
    }
}
