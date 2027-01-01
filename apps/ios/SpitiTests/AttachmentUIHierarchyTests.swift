import QuickLook
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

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

    func testRemotelyAuthoredInlineImageSyncsAndDecodesOnFreshReceivingStore() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-remote-inline-img-\(UUID().uuidString)", isDirectory: true)
        let senderDir = root.appendingPathComponent("sender", isDirectory: true)
        let receiverDir = root.appendingPathComponent("receiver", isDirectory: true)
        try FileManager.default.createDirectory(at: senderDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: receiverDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let senderStore = try WorkspaceStore(rootDirectory: senderDir)
        let receiverStore = try WorkspaceStore(rootDirectory: receiverDir)

        try senderStore.notes.createGroup(name: "Inline Image E2E", displayName: "Alex", localFixture: true)
        try await senderStore.notes.startSync()
        defer { Task { await senderStore.notes.pause() } }

        // Render a synthetic non-empty 120x80 solid blue PNG on the sender.
        let renderFormat = UIGraphicsImageRendererFormat()
        renderFormat.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: renderFormat)
        let renderedImage = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        }
        let pngData = try XCTUnwrap(renderedImage.pngData())
        let pngURL = root.appendingPathComponent("synthetic-palette-preview.png")
        try pngData.write(to: pngURL)

        let notePath = "projects/demo/components/command-palette.md"
        let imported = try XCTUnwrap(
            senderStore.importAttachment(
                fromFileURL: pngURL,
                originalFilename: "macos-light-default-open-floating-command-palette-overlay-720x520.png",
                forNotePath: notePath
            )
        )
        senderStore.edit(
            notePath,
            text: """
            # Command Palette

            ![macOS Light: Synthetic floating Command Palette preview](\(imported.assetPath.replacingOccurrences(of: "projects/demo/components/", with: "")))
            *Hero preview caption.*
            """
        )

        // Fresh receiving client enrolls, synchronizes, and reloads.
        let invite = try senderStore.notes.issueInvite(name: "Casey")
        try await receiverStore.notes.enroll(token: invite, localFixture: true)
        try await receiverStore.notes.synchronize()
        try receiverStore.reload()

        let relativeTarget = "command-palette/macos-light-default-open-floating-command-palette-overlay-720x520.png"
        let resolvedPath = try XCTUnwrap(
            receiverStore.resolveAssetPath(relativeTarget, relativeTo: notePath),
            "Receiver must resolve relative companion asset path"
        )
        XCTAssertEqual(resolvedPath, imported.assetPath)
        XCTAssertNotNil(
            receiverStore.assetMeta(for: resolvedPath),
            "Receiver must hydrate ASSETS_ROOM metadata on fresh enroll"
        )
        XCTAssertNotNil(
            receiverStore.localAssetURL(for: resolvedPath),
            "Receiver must materialize synced PNG bytes on fresh enroll"
        )
        let decoded = try XCTUnwrap(
            receiverStore.image(for: relativeTarget, relativeTo: notePath),
            "Receiver must decode synced PNG into a UIImage"
        )
        XCTAssertEqual(Int(decoded.size.width * decoded.scale), 120)
        XCTAssertEqual(Int(decoded.size.height * decoded.scale), 80)

        // Verify the synced note markdown parses into an .attachment block + caption prose
        // and the decoded PNG carries the real blue pixels (not a placeholder or empty image).
        let syncedBody = NoteDocument(receiverStore.text(for: notePath)).body
        let parsed = SegmentedDocumentCodec.parse(syncedBody)
        XCTAssertTrue(
            parsed.blocks.contains { block in
                if case .attachment(_, _, let target) = block {
                    return target == relativeTarget
                }
                return false
            },
            "Synced note must parse the relative image embed as an .attachment block"
        )

        let cgImage = try XCTUnwrap(decoded.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let drew = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drew)
        var bluePixelCount = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = rgba[i], g = rgba[i + 1], b = rgba[i + 2]
            if b > 180 && r < 90 && g < 180 {
                bluePixelCount += 1
            }
        }
        XCTAssertGreaterThan(
            bluePixelCount,
            5_000,
            "Decoded synced PNG must contain actual blue pixels"
        )

        await senderStore.notes.pause()
    }
}
