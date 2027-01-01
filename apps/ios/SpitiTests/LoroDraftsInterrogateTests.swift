import NotesPeer
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class LoroDraftsInterrogateTests: XCTestCase {
    func testRepro_1a_PublishDraftRenameLeavesStorePathsAndIndexMissingPublishedNote() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repro-1a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("home.md", text: "# Home\n")

        let draft = NewNoteDraft.blank(inDirectory: "")
        let draftPath = try store.createDraft(draft, initialMarkdown: "# My\n")
        XCTAssertEqual(draftPath, "my.md")

        let snap = try XCTUnwrap(store.editorSnapshot(for: draftPath, displaying: "# My\n"))
        store.applyEditorEdit(draftPath, from: snap, markdown: "# My AI psychosis\n\nWe all take\n")

        let publishedPath = try store.publishDraft(at: draftPath, preferredSlug: "my-ai-psychosis")
        XCTAssertEqual(publishedPath, "my-ai-psychosis.md")

        XCTAssertTrue(
            store.paths.contains("my-ai-psychosis.md"),
            "Expected store.paths to contain published renamed note 'my-ai-psychosis.md', got \(store.paths)"
        )
        XCTAssertFalse(
            store.paths.contains("my.md"),
            "Expected store.paths to drop renamed draft path 'my.md', got \(store.paths)"
        )
        XCTAssertNotNil(
            store.index.entry(forPath: "my-ai-psychosis.md"),
            "Expected store.index to contain published renamed note 'my-ai-psychosis.md'"
        )
    }

    func testRepro_1b_PublishDraftInPlaceLeavesSidebarTreeAndLinkMetadataStale() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repro-1b-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("home.md", text: "# Home\n")

        let draft = NewNoteDraft.blank(inDirectory: "")
        let draftPath = try store.createDraft(draft, initialMarkdown: "# Full Title\n")
        XCTAssertEqual(draftPath, "full-title.md")

        let snap = try XCTUnwrap(store.editorSnapshot(for: draftPath, displaying: "# Full Title\n"))
        store.applyEditorEdit(draftPath, from: snap, markdown: "# Full Title\n\nBody paragraph\n")

        XCTAssertEqual(store.linkMetadata.entry(forPath: draftPath)?.isDiscoveryAdmitted, false)
        XCTAssertFalse(store.sidebarTree.contains(where: { $0.notePath == draftPath }))

        let publishedPath = try store.publishDraft(at: draftPath, preferredSlug: "full-title")
        XCTAssertEqual(publishedPath, "full-title.md")
        XCTAssertFalse(store.isDraft(path: publishedPath))

        XCTAssertEqual(
            store.linkMetadata.entry(forPath: publishedPath)?.isDiscoveryAdmitted,
            true,
            "Expected linkMetadata to admit published note 'full-title.md', got isDraft=\(String(describing: store.linkMetadata.entry(forPath: publishedPath)?.isDraft))"
        )
        XCTAssertTrue(
            store.sidebarTree.contains(where: { $0.notePath == publishedPath }),
            "Expected sidebarTree to include published note 'full-title.md', got \(store.sidebarTree.map(\.notePath))"
        )
    }

    func testRepro_2_FirstTitlePausePrematurelyPublishesDraftAndLocksPartialSlug() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repro-2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("home.md", text: "# Home\n")
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let controller = WorkspaceLayoutController(initialSelection: .newDraft(.blank(inDirectory: "")))

        struct PaneHarness: View {
            @ObservedObject var controller: WorkspaceLayoutController
            let store: WorkspaceStore
            let sync: WorkspaceSyncCoordinator
            @State private var searchQuery = ""
            @State private var searchTags: Set<String> = []
            @State private var pendingFocus = false

            var body: some View {
                let pane = controller.activePane
                NavigationStack {
                    WorkspaceSelectionContentView(
                        surface: .macSplitLeaf,
                        selection: pane.selection,
                        store: store,
                        sync: sync,
                        searchQuery: $searchQuery,
                        searchSelectedTags: $searchTags,
                        pendingSearchFocus: $pendingFocus,
                        layoutScope: .fullVault,
                        layoutName: "Default",
                        autoFocusPath: pane.pendingAutoFocusPath,
                        isActivePane: true,
                        onNavigate: { _ in },
                        onNavigateBack: {},
                        onJumpToHierarchy: { _ in },
                        onOpenTagSearch: { _ in },
                        onDraftCommitted: { createdPath in
                            controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = createdPath }
                            controller.navigatePane(id: pane.id, to: .note(path: createdPath))
                        },
                        onOpenPluginSettings: {},
                        onSelectSearchPath: { _ in },
                        onViewCreated: { _ in },
                        onRegisterFlush: { token, handler in
                            controller.registerFlushHandler(for: pane.id, token: token, handler: handler)
                        },
                        onUnregisterFlush: { token in
                            controller.unregisterFlushHandler(for: pane.id, token: token)
                        },
                        shouldKeepPresenceOpen: { path in
                            controller.activeSelection.activeNotePath?.caseInsensitiveCompare(path) == .orderedSame
                        }
                    )
                }
            }
        }

        func findTitleTextView(in root: UIView) -> UITextView? {
            if let tv = root as? UITextView, tv.accessibilityIdentifier == "segmented-note-title" {
                return tv
            }
            for subview in root.subviews {
                if let found = findTitleTextView(in: subview) { return found }
            }
            return nil
        }

        func findFirstTextView(in root: UIView) -> UITextView? {
            if let tv = root as? UITextView { return tv }
            for subview in root.subviews {
                if let found = findFirstTextView(in: subview) { return found }
            }
            return nil
        }

        func findOpeningProseTextView(in root: UIView) -> UITextView? {
            findTitleTextView(in: root) ?? findFirstTextView(in: root)
        }

        func pump(_ host: UIViewController, seconds: TimeInterval = 0.05, iterations: Int = 5) {
            for _ in 0..<iterations {
                RunLoop.main.run(until: Date().addingTimeInterval(seconds))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let host = UIHostingController(rootView: PaneHarness(controller: controller, store: store, sync: sync))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        defer { window.isHidden = true }
        pump(host)

        let titleTV = try XCTUnwrap(findOpeningProseTextView(in: host.view))

        titleTV.text = "# My"
        titleTV.delegate?.textViewDidChange?(titleTV)
        pump(host, seconds: 0.1, iterations: 5)

        let stillDraftAfterFirstTitleWord = store.isDraft(path: "my.md")
        let projectedToDiskDuringTitleTyping = FileManager.default.fileExists(
            atPath: tmp.appendingPathComponent("my.md").path
        )

        if let tv2 = findOpeningProseTextView(in: host.view) {
            tv2.text = "# My AI psychosis"
            tv2.delegate?.textViewDidChange?(tv2)
        }
        pump(host, seconds: 0.1, iterations: 5)
        controller.navigateActivePane(to: .note(path: "home.md"))
        pump(host)

        XCTAssertTrue(
            stillDraftAfterFirstTitleWord,
            "Expected 'my.md' to stay an unpublished Loro draft while typing title line, but it was immediately published (projectedToDisk=\(projectedToDiskDuringTitleTyping))"
        )
        XCTAssertFalse(
            projectedToDiskDuringTitleTyping,
            "Expected unpublished title-only draft 'my.md' not to be projected to disk while still typing title"
        )
        XCTAssertTrue(
            store.exists("my-ai-psychosis.md"),
            "Expected published note slug to match finished title 'my-ai-psychosis.md', got store.paths=\(store.paths)"
        )
    }

    func testRepro_3_ClearingPrefilledDraftTitleWedgesEditorWithConflictAlert() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repro-3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("home.md", text: "# Home\n")
        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let draft = try XCTUnwrap(store.prepareNewNoteDraft(atPath: "projects/roadmap.md"))
        XCTAssertEqual(draft.initialMarkdown, "# roadmap\n")

        func findTitleTextView(in root: UIView) -> UITextView? {
            if let tv = root as? UITextView, tv.accessibilityIdentifier == "segmented-note-title" {
                return tv
            }
            for subview in root.subviews {
                if let found = findTitleTextView(in: subview) { return found }
            }
            return nil
        }

        func findFirstTextView(in root: UIView) -> UITextView? {
            if let tv = root as? UITextView { return tv }
            for subview in root.subviews {
                if let found = findFirstTextView(in: subview) { return found }
            }
            return nil
        }

        func findOpeningProseTextView(in root: UIView) -> UITextView? {
            findTitleTextView(in: root) ?? findFirstTextView(in: root)
        }

        func pump(_ host: UIViewController, seconds: TimeInterval = 0.1, iterations: Int = 5) {
            for _ in 0..<iterations {
                RunLoop.main.run(until: Date().addingTimeInterval(seconds))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: nil,
                draft: draft,
                autoFocus: true,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }
        let host = UIHostingController(rootView: screen)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        defer { window.isHidden = true }
        pump(host, seconds: 0.05, iterations: 4)

        let titleTV = try XCTUnwrap(findOpeningProseTextView(in: host.view))
        XCTAssertEqual(titleTV.text.trimmingCharacters(in: .whitespacesAndNewlines), "roadmap")

        titleTV.text = ""
        titleTV.delegate?.textViewDidChange?(titleTV)
        pump(host)

        titleTV.text = "Launch Plan"
        titleTV.delegate?.textViewDidChange?(titleTV)
        pump(host)

        XCTAssertTrue(
            store.exists("projects/roadmap.md"),
            "Expected replacement title 'Launch Plan' to create 'projects/roadmap.md', but editor wedged with conflict alert; store.paths=\(store.paths)"
        )
        XCTAssertEqual(
            store.text(for: "projects/roadmap.md").trimmingCharacters(in: .whitespacesAndNewlines),
            "# Launch Plan"
        )
    }

    func testRepro_4_NavigatingFromUntouchedNilDraftToExistingNoteSkipsDismissAndBlockReset() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repro-4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        let sharedBody = "# Overview\n\n- [decisions](decisions.md)\n"
        store.edit("projects/beta.md", text: sharedBody)
        store.edit("projects/beta/decisions.md", text: "---\nshort-description: Beta decisions\n---\n\n# Decisions\n")

        var dismissCount = 0
        func makeEditor(path: String?, body: String) -> SegmentedNoteEditor {
            SegmentedNoteEditor(
                store: store,
                path: path,
                bodyText: body,
                allowsEditing: true,
                autoFocus: false,
                focusTitleTrigger: 0,
                focusEditorTrigger: 0,
                liveMarkers: [],
                liveHighlights: [],
                pendingInsertToken: 0,
                pendingInsertText: nil,
                flushHandle: nil,
                showsProperties: false,
                canShowProperties: false,
                propertiesSource: "",
                workspacePropertyKeys: [],
                autoHiddenPropertyKeys: [],
                appearance: store.resolvedAppearance(forScopePath: "/").effective,
                roster: nil,
                isContact: false,
                pageIcon: nil,
                pageIconImage: nil,
                showsDocumentTitle: true,
                onTapIcon: {},
                onShowProperties: {},
                onHideProperties: {},
                onPropertyChange: { _ in },
                imageProvider: { _ in nil },
                onEdit: { _, _, _ in true },
                onOpenLinkedTarget: { _, _ in },
                onOpenCreatedPage: { _ in },
                onOpenPendingSubNote: { _ in },
                onOpenTag: { _ in },
                onOpenLightbox: { _ in },
                onTapAttachmentFile: { _ in },
                onAttach: { _ in },
                onDismissKeyboard: { dismissCount += 1 },
                onFocusChange: { _ in },
                onSelectionChange: { _ in }
            )
        }

        func findCollectionView(in root: UIView) -> SelfSizingLinkListCollectionView? {
            if let cv = root as? SelfSizingLinkListCollectionView { return cv }
            for subview in root.subviews {
                if let found = findCollectionView(in: subview) { return found }
            }
            return nil
        }

        func pump(_ host: UIViewController) {
            for _ in 0..<5 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
            }
        }

        let host = UIHostingController(rootView: makeEditor(path: nil, body: sharedBody))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 600))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        defer { window.isHidden = true }
        pump(host)

        let cvDraft = try XCTUnwrap(findCollectionView(in: host.view))
        let idDraft = try XCTUnwrap(cvDraft.cellForItem(at: IndexPath(item: 0, section: 0))?.accessibilityIdentifier)
        dismissCount = 0

        host.rootView = makeEditor(path: "projects/beta.md", body: sharedBody)
        pump(host)

        let cvAfter = try XCTUnwrap(findCollectionView(in: host.view))
        let idAfter = try XCTUnwrap(cvAfter.cellForItem(at: IndexPath(item: 0, section: 0))?.accessibilityIdentifier)
        XCTAssertGreaterThanOrEqual(
            dismissCount,
            1,
            "Expected navigating from untouched nil-path draft to existing note to dismiss editing, got dismissCount=\(dismissCount)"
        )
        XCTAssertNotEqual(
            idDraft,
            idAfter,
            "Expected navigating from untouched nil-path draft to existing note to reset link-list item UUIDs"
        )
    }

    func testRepro_5_UnpublishedDraftsLeakIntoRemainingDiscoverySurfaces() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("repro-5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = try WorkspaceStore(rootDirectory: tmp)
        store.edit("home.md", text: "# Home\n")

        let draftPath = try store.createDraft(
            .blank(inDirectory: "secret-folder"),
            initialMarkdown: "---\nsecret_prop: leaked\n---\n# Secret Draft\n"
        )
        let tmplDraft = try store.prepareNewTemplateDraft(inDirectory: "templates")
        let tmplPath = try store.createDraft(
            tmplDraft,
            initialMarkdown: "---\ntype: template\n---\n# Secret Template Draft\n"
        )
        XCTAssertTrue(store.isDraft(path: draftPath))
        XCTAssertTrue(store.isDraft(path: tmplPath))

        let linkCandidates = store.matchingLinkCandidates(query: "Secret", excludingPath: "home.md").map(\.path)
        let templates = store.allTemplates.map(\.title)
        let linkMetaPropKeys = store.linkMetadataAllPropertyKeys
        let allLogical = store.allLogicalPaths
        let logicalFolders = store.logicalFolderPaths()
        let deepLinkExisting = store.resolveSelection(forDeepLinkPath: draftPath, existingOnly: true)

        XCTAssertTrue(linkCandidates.isEmpty, "Unpublished drafts leaked into matchingLinkCandidates: \(linkCandidates)")
        XCTAssertTrue(templates.isEmpty, "Unpublished template draft leaked into allTemplates: \(templates)")
        XCTAssertFalse(linkMetaPropKeys.contains("secret_prop"), "Unpublished draft property key leaked into linkMetadataAllPropertyKeys: \(linkMetaPropKeys)")
        XCTAssertFalse(
            allLogical.contains(where: { $0.localizedCaseInsensitiveContains("secret") || $0.localizedCaseInsensitiveContains("template") }),
            "Unpublished drafts leaked into allLogicalPaths: \(allLogical)"
        )
        XCTAssertFalse(
            logicalFolders.contains(where: { $0.localizedCaseInsensitiveContains("secret") || $0.localizedCaseInsensitiveContains("template") }),
            "Unpublished draft directories leaked into logicalFolderPaths(): \(logicalFolders)"
        )
        XCTAssertNil(deepLinkExisting, "Unpublished draft resolved in existingOnly deep link: \(String(describing: deepLinkExisting))")
    }
}
