import SpitiBrowserPlugin
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SpitiExtensionPoints
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class NavigationHoverPreviewTests: XCTestCase {
    private func makeTempStore() throws -> (URL, WorkspaceStore) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-hover-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try WorkspaceStore(rootDirectory: dir)
        store.edit("projects/spiti/architecture.md", text: "# Architecture\n\nBody.")
        store.edit("home.md", text: "# Home\n")
        return (dir, store)
    }

    // MARK: - OpenDispositionPresentation

    func testOpenDispositionPresentationCoversAllDirectionsAndWebFlip() {
        let noteCapabilities = OpenTargetCapabilities.allPaneTargets()
        XCTAssertEqual(Disposition.currentPane.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open")
        XCTAssertNil(Disposition.currentPane.presentation(surface: .note, capabilities: noteCapabilities).feedforwardSuffix)

        XCTAssertEqual(Disposition.splitRight.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in Split Right")
        XCTAssertEqual(Disposition.splitLeft.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in Split Left")
        XCTAssertEqual(Disposition.splitDown.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in Split Below")
        XCTAssertEqual(Disposition.splitUp.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in Split Above")
        XCTAssertEqual(Disposition.newTab.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in New Tab")
        XCTAssertEqual(Disposition.backgroundTab.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in Background Tab")
        XCTAssertEqual(Disposition.newWindow.presentation(surface: .note, capabilities: noteCapabilities).actionTitle, "Open in New Window")
        XCTAssertEqual(Disposition.externalApp.presentation(surface: .note, capabilities: .webLink(surface: .note)).actionTitle, "Open in Browser")

        let noteWebCapabilities = OpenTargetCapabilities.webLink(surface: .note)
        let inApp = Disposition.currentPane.presentation(surface: .note, capabilities: noteWebCapabilities)
        XCTAssertEqual(inApp.actionTitle, "Open in App")
        XCTAssertEqual(inApp.feedforwardSuffix, "in App")
        XCTAssertEqual(inApp.systemImage, "macwindow")

        let webPaneCapabilities = OpenTargetCapabilities.webLink(surface: .webPane)
        let webCurrent = Disposition.currentPane.presentation(surface: .webPane, capabilities: webPaneCapabilities)
        XCTAssertEqual(webCurrent.actionTitle, "Open")
        XCTAssertNil(webCurrent.feedforwardSuffix)
    }

    // MARK: - Link Classification & Canonical Factories

    func testClassifyWorkspaceLinkAndTargetFactoriesUseLogicalPathCatalog() throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let noteClassified = WorkspaceNavigator.classifyWorkspaceLink(
            "/projects/spiti/architecture",
            from: "home.md",
            store: store
        )
        XCTAssertEqual(noteClassified, .note(storagePath: "projects/spiti/architecture.md"))

        let noteTarget = NavigationHoverTarget.workspaceLink(
            id: "link-1",
            rawTarget: "/projects/spiti/architecture",
            from: "home.md",
            store: store,
            surface: .note
        )
        XCTAssertEqual(noteTarget.destinationLabel, "/projects/spiti/architecture")
        XCTAssertFalse(noteTarget.destinationLabel.hasSuffix(".md"))

        let homeTarget = NavigationHoverTarget.note(
            id: "home-1",
            storagePath: "home.md",
            catalog: store.pathCatalog,
            surface: .sidebar,
            visibility: .modifiersOnly
        )
        XCTAssertEqual(homeTarget.destinationLabel, store.pathCatalog.logicalPath(forStorage: "home.md"))

        let webTarget = NavigationHoverTarget.workspaceLink(
            id: "web-1",
            rawTarget: "https://example.com/docs",
            from: "home.md",
            store: store,
            surface: .note
        )
        XCTAssertEqual(webTarget.destinationLabel, "https://example.com/docs")
    }

    // MARK: - Pure Hover Preview Policy (US1 & US2)

    func testHoverPreviewAlwaysVisibilityForInternalAndExternalLinks() throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let noteLink = NavigationHoverTarget.workspaceLink(
            id: "prose-note",
            rawTarget: "/projects/spiti/architecture",
            from: "home.md",
            store: store,
            surface: .note,
            visibility: .always
        )

        let plain = WorkspaceNavigationPolicy.hoverPreview(for: noteLink, modifiers: [], modifierMap: .defaults)
        XCTAssertEqual(plain?.presentation.actionTitle, "Open")
        XCTAssertEqual(plain?.destinationLabel, "/projects/spiti/architecture")
        XCTAssertEqual(plain?.disposition, .currentPane)

        let shift = WorkspaceNavigationPolicy.hoverPreview(for: noteLink, modifiers: [.shift], modifierMap: .defaults)
        XCTAssertEqual(shift?.presentation.actionTitle, "Open in Split Right")
        XCTAssertEqual(shift?.presentation.systemImage, "rectangle.split.2x1")
        XCTAssertEqual(shift?.disposition, .splitRight)

        let cmd = WorkspaceNavigationPolicy.hoverPreview(for: noteLink, modifiers: [.command], modifierMap: .defaults)
        XCTAssertEqual(cmd?.presentation.actionTitle, "Open in Background Tab")
        XCTAssertEqual(cmd?.disposition, .backgroundTab)

        let shiftCmd = WorkspaceNavigationPolicy.hoverPreview(for: noteLink, modifiers: [.command, .shift], modifierMap: .defaults)
        XCTAssertEqual(shiftCmd?.presentation.actionTitle, "Open in New Tab")
        XCTAssertEqual(shiftCmd?.disposition, .newTab)

        let optCmd = WorkspaceNavigationPolicy.hoverPreview(for: noteLink, modifiers: [.command, .option], modifierMap: .defaults)
        XCTAssertEqual(optCmd?.presentation.actionTitle, "Open in New Window")
        XCTAssertEqual(optCmd?.disposition, .newWindow)

        let webURL = try XCTUnwrap(URL(string: "https://example.com/docs"))
        let noteWebLink = NavigationHoverTarget.webURL(id: "note-web", url: webURL, surface: .note, visibility: .always)
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: noteWebLink, modifiers: [], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in Browser"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: noteWebLink, modifiers: [.option], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in App"
        )

        let webPaneLink = NavigationHoverTarget.webURL(id: "pane-web", url: webURL, surface: .webPane, visibility: .always)
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: webPaneLink, modifiers: [], modifierMap: .defaults)?.presentation.actionTitle,
            "Open"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: webPaneLink, modifiers: [.option], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in Browser"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: webPaneLink, modifiers: [.shift], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in Split Right"
        )
    }

    func testHoverPreviewModifiersOnlyExcludedModifiersAndCustomKanbanDefault() throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sidebarNote = NavigationHoverTarget.sidebarSelection(
            id: "sidebar-note",
            selection: .note(path: "projects/spiti/architecture.md"),
            catalog: store.pathCatalog,
            surface: .sidebar,
            visibility: .modifiersOnly,
            excludedModifiers: [[.shift], [.command]]
        )
        XCTAssertNil(WorkspaceNavigationPolicy.hoverPreview(for: sidebarNote, modifiers: [], modifierMap: .defaults))
        XCTAssertNil(WorkspaceNavigationPolicy.hoverPreview(for: sidebarNote, modifiers: [.shift], modifierMap: .defaults))
        XCTAssertNil(WorkspaceNavigationPolicy.hoverPreview(for: sidebarNote, modifiers: [.command], modifierMap: .defaults))
        XCTAssertNil(WorkspaceNavigationPolicy.hoverPreview(for: sidebarNote, modifiers: [.control], modifierMap: .defaults))
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: sidebarNote, modifiers: [.command, .shift], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in New Tab"
        )
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: sidebarNote, modifiers: [.command, .option], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in New Window"
        )

        let kanbanCard = NavigationHoverTarget.note(
            id: "kanban-1",
            storagePath: "projects/spiti/architecture.md",
            catalog: store.pathCatalog,
            surface: .kanban,
            defaultDisposition: .splitRight,
            visibility: .modifiersOnly
        )
        XCTAssertNil(WorkspaceNavigationPolicy.hoverPreview(for: kanbanCard, modifiers: [], modifierMap: .defaults))
        // Holding Shift resolves to .split(.right) which equals defaultDisposition -> stays quiet.
        XCTAssertNil(WorkspaceNavigationPolicy.hoverPreview(for: kanbanCard, modifiers: [.shift], modifierMap: .defaults))
        // Holding Cmd overrides default -> reveals Background Tab.
        XCTAssertEqual(
            WorkspaceNavigationPolicy.hoverPreview(for: kanbanCard, modifiers: [.command], modifierMap: .defaults)?.presentation.actionTitle,
            "Open in Background Tab"
        )
    }

    // MARK: - Controller State & Corner Avoidance (US3)

    func testControllerTokenSafeExitClearAndCornerAvoidance() throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = NavigationHoverPreviewController()
        let targetA = NavigationHoverTarget.note(
            id: "row-a",
            storagePath: "projects/spiti/architecture.md",
            catalog: store.pathCatalog,
            surface: .note,
            visibility: .always
        )
        let targetB = NavigationHoverTarget.note(
            id: "row-b",
            storagePath: "home.md",
            catalog: store.pathCatalog,
            surface: .note,
            visibility: .always
        )

        controller.beginHover(targetA)
        XCTAssertEqual(controller.activeTarget, targetA)

        controller.beginHover(targetB)
        XCTAssertEqual(controller.activeTarget, targetB)

        // Late exit for A must not clobber B.
        controller.endHover(id: targetA.id)
        XCTAssertEqual(controller.activeTarget, targetB)

        controller.endHover(id: targetB.id)
        XCTAssertNil(controller.activeTarget)

        controller.beginHover(targetA)
        controller.clear()
        XCTAssertNil(controller.activeTarget)

        controller.updatePointerAvoidance(inBottomLeadingZone: true)
        XCTAssertTrue(controller.prefersTrailingCorner)
        controller.updatePointerAvoidance(inBottomLeadingZone: false)
        XCTAssertFalse(controller.prefersTrailingCorner)
    }

    // MARK: - Runtime Native UIKit / SwiftUI / WebKit Hierarchy Tests (US3)

    private func allAccessibilityElements(in root: Any) -> [NSObject] {
        var result: [NSObject] = []
        if let obj = root as? NSObject {
            result.append(obj)
        }
        if let view = root as? UIView {
            if let elements = view.accessibilityElements {
                for element in elements {
                    result.append(contentsOf: allAccessibilityElements(in: element))
                }
            }
            for subview in view.subviews {
                result.append(contentsOf: allAccessibilityElements(in: subview))
            }
        } else if let container = root as? NSObject,
                  let elements = container.accessibilityElements {
            for element in elements {
                result.append(contentsOf: allAccessibilityElements(in: element))
            }
        }
        return result
    }

    func testNavigationTargetButtonMountsInUIHostingController() throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = NavigationHoverTarget.note(
            id: "btn-1",
            storagePath: "projects/spiti/architecture.md",
            catalog: store.pathCatalog,
            surface: .note,
            visibility: .always
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        let host = UIHostingController(
            rootView: NavigationTargetButton(target: target) { _ in } label: {
                Text("Architecture")
            }
            .buttonStyle(.bordered)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        let intrinsic = host.sizeThatFits(in: CGSize(width: 320, height: 120))
        XCTAssertGreaterThan(intrinsic.width, 40)
        XCTAssertGreaterThan(intrinsic.height, 16)
        let elements = allAccessibilityElements(in: host.view)
        XCTAssertTrue(
            elements.contains(where: { $0.accessibilityLabel == "Architecture" && $0.accessibilityTraits.contains(.button) }),
            "Expected NavigationTargetButton to expose a live native button accessibility element for Architecture"
        )
    }

    #if targetEnvironment(macCatalyst)
    func testHoverPreviewPillMountsNonHitTestingAndCornerAvoidanceMath() throws {
        let (dir, store) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertTrue(NavigationHoverCornerAvoidance.isPointerInBottomLeadingZone(
            point: CGPoint(x: 100, y: 760),
            containerSize: CGSize(width: 1000, height: 800)
        ))
        XCTAssertFalse(NavigationHoverCornerAvoidance.isPointerInBottomLeadingZone(
            point: CGPoint(x: 500, y: 760),
            containerSize: CGSize(width: 1000, height: 800)
        ))
        XCTAssertFalse(NavigationHoverCornerAvoidance.isPointerInBottomLeadingZone(
            point: CGPoint(x: 100, y: 200),
            containerSize: CGSize(width: 1000, height: 800)
        ))

        let controller = NavigationHoverPreviewController()
        controller.beginHover(
            .note(
                id: "pill-test",
                storagePath: "projects/spiti/architecture.md",
                catalog: store.pathCatalog,
                surface: .note,
                visibility: .always
            )
        )

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let host = UIHostingController(rootView: NavigationHoverPreviewPill(controller: controller))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let activeElements = allAccessibilityElements(in: host.view)
        let pillElement = activeElements.first {
            ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier == "mac-hover-action-preview-pill"
                || $0.accessibilityLabel == "Open /projects/spiti/architecture"
        }
        XCTAssertNotNil(pillElement, "Expected NavigationHoverPreviewPill to mount live element for active target")
        XCTAssertFalse(host.view.layer.sublayers?.isEmpty ?? true, "Expected live CALayer hierarchy for Liquid Glass capsule")

        controller.clear()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        let clearedElements = allAccessibilityElements(in: host.view)
        let remainingPill = clearedElements.first {
            ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier == "mac-hover-action-preview-pill"
                || $0.accessibilityLabel == "Open /projects/spiti/architecture"
        }
        XCTAssertNil(remainingPill, "Expected clearing hover target to remove the floating pill element")

        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), collectionViewLayout: UICollectionViewFlowLayout())
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewCell, String> { _, _, _ in }
        let dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collection) { cv, indexPath, item in
            cv.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(["row-0", "row-1"], toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)
        collection.layoutIfNeeded()
        collection.selectItem(at: IndexPath(item: 0, section: 0), animated: false, scrollPosition: [])

        var hoveredIDs: [String?] = []
        let bridge = CollectionViewHoverBridge(
            collectionView: collection,
            resolveTarget: { indexPath in
                NavigationHoverTarget.note(
                    id: "row-\(indexPath.item)",
                    storagePath: "projects/spiti/architecture.md",
                    catalog: store.pathCatalog,
                    surface: .sidebar,
                    visibility: .modifiersOnly
                )
            },
            onHoverTargetChange: { target, _ in
                hoveredIDs.append(target?.id)
            }
        )
        let hoverRecognizer = try XCTUnwrap(bridge.recognizer)
        XCTAssertTrue(collection.gestureRecognizers?.contains(where: { $0 === hoverRecognizer }) == true)

        bridge.updateHover(at: IndexPath(item: 1, section: 0))
        XCTAssertTrue(hoveredIDs.isEmpty, "Unselected row must not emit a hover preview target")

        bridge.updateHover(at: IndexPath(item: 0, section: 0))
        XCTAssertEqual(hoveredIDs, ["row-0"], "Selected row must emit its hover preview target")

        bridge.updateHover(at: IndexPath(item: 1, section: 0))
        XCTAssertEqual(hoveredIDs, ["row-0", nil], "Moving hover to an unselected row must clear the active preview")

        bridge.detach()
        XCTAssertNil(bridge.recognizer)
        XCTAssertFalse(collection.gestureRecognizers?.contains(where: { $0 === hoverRecognizer }) == true)

        let webSession = WebPaneSession(
            paneID: UUID(),
            initialURL: URL(string: "https://example.com")!
        )
        XCTAssertTrue(
            webSession.webView.configuration.userContentController.userScripts.contains(where: {
                $0.source.contains("spitiLinkHover")
            })
        )
    }
    #endif
}
