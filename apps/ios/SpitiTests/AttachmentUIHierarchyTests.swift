import QuickLook
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class AttachmentUIHierarchyTests: XCTestCase {
    private func hostView<V: View>(_ view: V) -> (UIWindow, UIHostingController<V>) {
        let controller = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 320))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        return (window, controller)
    }

    private func allDescendants(of view: UIView) -> [UIView] {
        var result: [UIView] = [view]
        for subview in view.subviews {
            result.append(contentsOf: allDescendants(of: subview))
        }
        return result
    }

    private func allChildViewControllers(of vc: UIViewController) -> [UIViewController] {
        var result: [UIViewController] = [vc]
        for child in vc.children {
            result.append(contentsOf: allChildViewControllers(of: child))
        }
        return result
    }

    func testQuickLookPreviewHostsRealQLPreviewController() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-ql-test-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4\n".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let (window, controller) = hostView(QuickLookPreview(url: tempURL))
        defer { window.isHidden = true }

        let hasQLController = controller.children.contains { $0 is QLPreviewController }
        XCTAssertTrue(hasQLController, "QuickLookPreview must host a real QLPreviewController child")
    }

    func testInlineAudioAttachmentViewUsesNativeSliderAndButton() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-audio-test-\(UUID().uuidString).m4a")
        try Data([0x00, 0x01, 0x02]).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let coordinator = AudioPlaybackCoordinator()
        let (window, controller) = hostView(
            InlineAudioAttachmentView(
                url: tempURL,
                filename: "voice-note.m4a",
                isSelected: false,
                coordinator: coordinator,
                onSelect: {}
            )
        )
        defer { window.isHidden = true }

        let views = allDescendants(of: controller.view)
        XCTAssertTrue(
            views.contains { $0 is UISlider },
            "InlineAudioAttachmentView must render a real UISlider for scrubbing"
        )
        XCTAssertFalse(
            views.contains { $0 is UIVisualEffectView },
            "InlineAudioAttachmentView must not use fake glass UIVisualEffectView chrome"
        )
    }

    func testFileAttachmentChipViewRendersNativeUIButtonWithoutFakeGlassChrome() {
        let (window, controller) = hostView(
            FileAttachmentChipView(
                filename: "contract (final).pdf",
                byteSize: 42_000,
                isSelected: false,
                onOpen: {}
            )
        )
        defer { window.isHidden = true }

        let views = allDescendants(of: controller.view)
        XCTAssertTrue(
            views.contains { $0 is UIButton },
            "FileAttachmentChipView must render a real UIButton in the live hierarchy"
        )
        XCTAssertFalse(
            views.contains { $0 is UIVisualEffectView },
            "FileAttachmentChipView must not use fake glass UIVisualEffectView chrome"
        )
    }

    func testAttachmentDownloadingViewRendersNativeActivityIndicator() {
        let (window, controller) = hostView(
            AttachmentDownloadingView(
                filename: "report.pdf",
                isSelected: false,
                onSelect: {}
            )
        )
        defer { window.isHidden = true }

        let views = allDescendants(of: controller.view)
        XCTAssertTrue(
            views.contains { $0 is UIActivityIndicatorView },
            "AttachmentDownloadingView must render a real UIActivityIndicatorView via ProgressView"
        )
    }

    func testVoiceNoteRecorderSheetHostsNativeNavigationControllerAndBar() {
        let (window, controller) = hostView(
            VoiceNoteRecorderSheet { _, _ in }
        )
        defer { window.isHidden = true }

        let vcs = allChildViewControllers(of: controller)
        XCTAssertTrue(
            vcs.contains { $0 is UINavigationController },
            "VoiceNoteRecorderSheet must host a real UINavigationController via NavigationStack"
        )
        let views = allDescendants(of: controller.view)
        XCTAssertTrue(
            views.contains { $0 is UINavigationBar },
            "VoiceNoteRecorderSheet must render a real UINavigationBar in the live hierarchy"
        )
    }

    #if !targetEnvironment(macCatalyst)
    func testScrollingKeyboardToolbarAttachItemHasNativeUIMenu() {
        let session = SegmentedEditorSession()
        let actions = SegmentedEditorToolbarActions.forSession(
            session,
            canTakePhoto: true,
            onAttach: { _ in }
        )
        let toolbar = ScrollingKeyboardToolbar.makeEditorToolbar(
            state: SegmentedToolbarState(),
            actions: actions
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 44))
        window.addSubview(toolbar)
        window.makeKeyAndVisible()
        toolbar.layoutIfNeeded()
        defer { window.isHidden = true }

        XCTAssertTrue(
            allDescendants(of: toolbar).contains { $0 is UIToolbar },
            "ScrollingKeyboardToolbar must host a real UIToolbar in its view hierarchy"
        )
        let attachItem = toolbar.toolbarItems.first { $0.accessibilityLabel == SegmentedEditorToolbarSpec.attachAccessibilityLabel }
        XCTAssertNotNil(attachItem, "Keyboard toolbar must include an Attach UIBarButtonItem")
        XCTAssertNotNil(attachItem?.menu, "Attach UIBarButtonItem must present a native UIMenu")
        let titles = attachItem?.menu?.children.compactMap { ($0 as? UIAction)?.title } ?? []
        XCTAssertEqual(titles, ["Photo Library", "Take Photo", "Record Voice Note", "Choose File"])
    }
    #endif

    func testCompanionDirectoryPlacementDedupDisambiguationAndRejection() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-attach-unit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try WorkspaceStore(rootDirectory: root)
        store.edit("path1.md", text: "# Path 1\n")

        // 1. Companion-directory placement for leaf note /path1 -> path1/report.pdf
        let pdfA = root.appendingPathComponent("report.pdf")
        try Data("%PDF-1.4 payload A".utf8).write(to: pdfA)
        let first = try XCTUnwrap(
            store.importAttachment(fromFileURL: pdfA, originalFilename: "report.pdf", forNotePath: "path1.md")
        )
        XCTAssertEqual(first.assetPath, "path1/report.pdf")
        XCTAssertEqual(first.markdown, "![report.pdf](path1/report.pdf)")
        XCTAssertNotNil(store.localAssetURL(for: first.assetPath))

        // 2. Identical bytes -> deduplicated to the exact same path
        let second = try XCTUnwrap(
            store.importAttachment(fromFileURL: pdfA, originalFilename: "report.pdf", forNotePath: "path1.md")
        )
        XCTAssertEqual(second.assetPath, "path1/report.pdf")

        // 3. Different bytes -> disambiguated with -2
        let pdfB = root.appendingPathComponent("report-different.pdf")
        try Data("%PDF-1.4 payload B".utf8).write(to: pdfB)
        let third = try XCTUnwrap(
            store.importAttachment(fromFileURL: pdfB, originalFilename: "report.pdf", forNotePath: "path1.md")
        )
        XCTAssertEqual(third.assetPath, "path1/report-2.pdf")

        // 4. Spaces and parentheses -> angle-bracket markdown destination
        let spaced = try XCTUnwrap(
            store.importAttachment(fromFileURL: pdfB, originalFilename: "my doc (v1).pdf", forNotePath: "path1.md")
        )
        XCTAssertEqual(spaced.assetPath, "path1/my doc (v1).pdf")
        XCTAssertEqual(spaced.markdown, "![my doc (v1).pdf](<path1/my doc (v1).pdf>)")
        let parsed = SegmentedDocumentCodec.parse(spaced.markdown)
        guard case .attachment(_, let label, let target) = parsed.blocks.first else {
            XCTFail("Expected .attachment block for angle-bracket destination, got \(parsed.blocks)")
            return
        }
        XCTAssertEqual(label, "my doc (v1).pdf")
        XCTAssertEqual(target, "path1/my doc (v1).pdf")

        // 5. Reject .md files and directories
        let mdFile = root.appendingPathComponent("other.md")
        try Data("# Note".utf8).write(to: mdFile)
        XCTAssertTrue(WorkspaceMedia.isRejectedAttachmentFileURL(mdFile))
        XCTAssertTrue(WorkspaceMedia.isRejectedAttachmentFileURL(root))
        XCTAssertFalse(WorkspaceMedia.isRejectedAttachmentFileURL(pdfA))
    }
}
