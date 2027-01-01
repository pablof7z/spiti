import SwiftUI
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class DirectoryPathsRuntimeHierarchyTests: XCTestCase {
    private func hostView<V: View>(_ view: V, size: CGSize = CGSize(width: 760, height: 900)) throws -> (UIWindow, UIHostingController<V>) {
        let host = UIHostingController(rootView: view)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return (window, host)
    }

    private func collectSubviews<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
        var result: [T] = []
        if let typed = root as? T {
            result.append(typed)
        }
        for child in root.subviews {
            result.append(contentsOf: collectSubviews(of: type, in: child))
        }
        return result
    }

    func testContentLessDirectoryPageRendersNativeTextAndListWithoutAutoFocus() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        store.edit("projects/spiti/Product/Docs/CLI.md", text: "# CLI\nUser manual and command reference for the spiti CLI")

        let productPath = "projects/spiti/Product.md"
        XCTAssertFalse(store.exists(productPath), "Content-less directory must not create a backing file on disk")

        let descendants = store.index.directoryCards(forDocumentPath: productPath, excludingLinkedInBody: nil)
        XCTAssertEqual(descendants.map(\.path), ["projects/spiti/Product/Docs.md"])

        let synthesized = NoteMarkdown.synthesizedDirectoryBody(
            forDocumentPath: productPath,
            descendants: descendants
        )
        XCTAssertTrue(synthesized.hasPrefix("# Product\n\n"))
        XCTAssertTrue(synthesized.contains("[Docs](Product/Docs.md)"))

        let editor = SegmentedNoteEditor(
            store: store,
            path: productPath,
            bodyText: synthesized,
            allowsEditing: true,
            autoFocus: false,
            focusTitleTrigger: 0,
            focusEditorTrigger: 0,
            liveMarkers: [],
            liveHighlights: [],
            pendingInsertToken: 0,
            pendingInsertText: nil,
            showsProperties: false,
            canShowProperties: false,
            propertiesSource: "",
            workspacePropertyKeys: [],
            roster: nil,
            isContact: false,
            pageIcon: nil,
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
            onDismissKeyboard: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )

        let (window, _) = try hostView(editor)
        defer { window.isHidden = true }

        let textViews = collectSubviews(of: UITextView.self, in: window)
        let collectionViews = collectSubviews(of: UICollectionView.self, in: window)
        let listCells = collectSubviews(of: UICollectionViewListCell.self, in: window)

        XCTAssertFalse(textViews.isEmpty, "Synthesized content-less directory page must mount a native UITextView for heading/prose")
        XCTAssertTrue(textViews.allSatisfy { !$0.isFirstResponder }, "Opening a content-less directory must not autofocus any UITextView")
        XCTAssertFalse(collectionViews.isEmpty, "Synthesized child list must mount a native UICollectionView")
        XCTAssertFalse(listCells.isEmpty, "Synthesized child list must render native UICollectionViewListCell rows")
    }

    func testSidebarTreeShowsContentLessDirectoryInNativeList() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        store.edit("projects/spiti/Product/Docs/CLI.md", text: "# CLI\n")

        let tree = WorkspaceSidebarTree.build(
            from: store.index.entries,
            textForPath: { store.text(for: $0) }
        )
        let productNode = WorkspaceSidebarTree.node(forNotePath: "projects/spiti/Product.md", in: tree)
        XCTAssertNotNil(productNode, "Sidebar tree must expose content-less directory Product at canonical Product.md path")
        XCTAssertEqual(productNode?.title, "Product")
        XCTAssertEqual(productNode?.children?.map(\.notePath), ["projects/spiti/Product/Docs.md"])

        let listView = List(tree, children: \.children) { node in
            Label(node.title, systemImage: node.systemImage)
        }
        let (window, _) = try hostView(listView, size: CGSize(width: 320, height: 600))
        defer { window.isHidden = true }

        let collectionViews = collectSubviews(of: UICollectionView.self, in: window)
        XCTAssertFalse(collectionViews.isEmpty, "Sidebar SwiftUI.List must be backed by a real UICollectionView")
    }

    func testPropertiesMaterializationPreservesDirectoryHierarchy() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        store.edit("projects/spiti/Product/Docs/CLI.md", text: "# CLI\n")

        let productPath = "projects/spiti/Product.md"
        let descendants = store.index.directoryCards(forDocumentPath: productPath, excludingLinkedInBody: nil)
        let synthesized = NoteMarkdown.synthesizedDirectoryBody(
            forDocumentPath: productPath,
            descendants: descendants
        )
        let updated = try store.applyingPropertyMutations([.setIcon("📦")], to: synthesized)
        store.edit(productPath, text: updated)

        XCTAssertTrue(store.exists(productPath), "Materializing metadata must persist canonical Product.md")
        let savedDoc = NoteDocument(store.text(for: productPath))
        XCTAssertEqual(savedDoc.icon, "📦")
        XCTAssertTrue(savedDoc.body.contains("# Product"))
        XCTAssertTrue(savedDoc.body.contains("[Docs](Product/Docs.md)"))

        let editor = SegmentedNoteEditor(
            store: store,
            path: productPath,
            bodyText: savedDoc.body,
            allowsEditing: true,
            autoFocus: false,
            focusTitleTrigger: 0,
            focusEditorTrigger: 0,
            liveMarkers: [],
            liveHighlights: [],
            pendingInsertToken: 0,
            pendingInsertText: nil,
            showsProperties: false,
            canShowProperties: false,
            propertiesSource: savedDoc.propertiesSource,
            workspacePropertyKeys: [],
            roster: nil,
            isContact: false,
            pageIcon: savedDoc.icon,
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
            onDismissKeyboard: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )

        let (window, _) = try hostView(editor)
        defer { window.isHidden = true }

        XCTAssertFalse(collectSubviews(of: UITextView.self, in: window).isEmpty)
        XCTAssertFalse(collectSubviews(of: UICollectionView.self, in: window).isEmpty)
    }

    func testDeletingLastChildRemovesContentLessDirectory() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        store.edit("projects/spiti/Product/Docs/CLI.md", text: "# CLI\n")

        XCTAssertEqual(
            store.index.directoryCards(forDocumentPath: "projects/spiti.md").map(\.path),
            ["projects/spiti/Product.md"]
        )

        try store.softDelete("projects/spiti/Product/Docs/CLI.md")

        XCTAssertTrue(
            store.index.directoryCards(forDocumentPath: "projects/spiti.md").isEmpty,
            "Content-less directory Product must disappear once its last descendant is deleted"
        )
        let tree = WorkspaceSidebarTree.build(from: store.index.entries, textForPath: { store.text(for: $0) })
        XCTAssertNil(WorkspaceSidebarTree.node(forNotePath: "projects/spiti/Product.md", in: tree))
    }

    func testContentLessDirectoryRendersWithoutMutatingDiskOrDuplicatingInFooter() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        store.edit("projects/spiti.md", text: "# Spiti+\n")
        store.edit("projects/spiti/Product/Docs/CLI.md", text: "# CLI\nCommand docs.\n")

        var saveCount = 0
        store.didSave = { saveCount += 1 }
        let productPath = "projects/spiti/Product.md"
        XCTAssertFalse(store.exists(productPath))

        let sync = WorkspaceSyncCoordinator(store: store, sharingEnabled: false)
        let screen = NavigationStack {
            WorkspaceDocumentScreen(
                path: productPath,
                autoFocus: false,
                store: store,
                sync: sync,
                onNavigate: { _ in },
                onNavigateBack: {},
                onJumpToHierarchy: { _ in },
                onOpenTagSearch: { _ in }
            )
        }
        let (window, _) = try hostView(screen)
        defer { window.isHidden = true }

        XCTAssertEqual(saveCount, 0, "Opening a content-less directory must not write a backing .md file")
        XCTAssertFalse(store.exists(productPath))

        let cells = collectSubviews(of: LinkListDisplayCell.self, in: window)
        let rowIDs = cells.compactMap(\.accessibilityIdentifier)
        // Synthesized body links Docs in the single link-list block, so the passive footer does not duplicate it.
        XCTAssertEqual(rowIDs.count, 1)
        XCTAssertFalse(rowIDs.contains("unlinked-child-row-projects/spiti/Product/Docs.md"))
    }
}
