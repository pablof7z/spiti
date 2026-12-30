import Combine
import SpitiPluginKit
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

@MainActor
final class AnchoredPluginBlocksTests: XCTestCase {

    private final class MockAnchoredPlugin: SpitiUIPlugin, PluginAnchoredBlockProviding {
        let pluginID: String
        var displayName: String { pluginID.capitalized }
        var blocksByPath: [String: [PluginAnchoredBlock]] = [:]
        var attachedHost: PluginAnchoredBlockHost?
        var renderedInputs: [PluginAnchoredBlockInput] = []
        var buttonTapCount: Int = 0

        init(pluginID: String) {
            self.pluginID = pluginID
        }

        func onAnchoredBlockHostAttached(_ host: PluginAnchoredBlockHost, context: any PluginHostContext) {
            attachedHost = host
        }

        func anchoredBlocks(for logicalPath: String, context: any PluginHostContext) -> [PluginAnchoredBlock] {
            blocksByPath[logicalPath] ?? []
        }

        func makeAnchoredBlockView(
            input: PluginAnchoredBlockInput,
            actions: PluginBlockFocusActions,
            context: any PluginHostContext
        ) -> AnyView? {
            renderedInputs.append(input)
            return AnyView(
                Button("Answer \(input.blockID)") { [weak self] in
                    self?.buttonTapCount += 1
                    actions.claimFocus()
                }
                .accessibilityIdentifier("anchored-block-action-\(input.blockID)")
            )
        }
    }

    // MARK: - US1: CommonMark-Exact Prose Slicing, Reference Links, & Mounted Hierarchy

    func testProseParagraphSplitterHandlesParagraphsCodeFencesBlockquoteFencesTrailingNewlineAndRoundTrip() {
        let prose = """
        First paragraph line one.
        First paragraph line two.

        ```swift
        func demo() {

            return 1
        }
        ```

        > ```python
        > def quoted():
        >
        >     return 2
        > ```

        Final paragraph.
        """

        // Anchor inside paragraph 1 (including trailing newline) -> splits after paragraph 1.
        let p1End = ("First paragraph line one.\nFirst paragraph line two." as NSString).length
        let b1 = ProseParagraphSplitter.enclosingBoundaryUTF16(in: prose, at: p1End - 1, isPointAnchor: false)
        XCTAssertEqual(b1, p1End)

        // Anchor inside the blank line inside the swift code fence -> MUST NOT split mid-fence.
        let insideSwiftFence = (prose as NSString).range(of: "return 1").location
        let swiftFenceEnd = NSMaxRange((prose as NSString).range(of: "```\n\n>")) - 3
        let bSwift = ProseParagraphSplitter.enclosingBoundaryUTF16(in: prose, at: insideSwiftFence, isPointAnchor: false)
        XCTAssertEqual(bSwift, swiftFenceEnd)

        // Anchor inside the blockquote-nested python code fence -> MUST NOT split mid-blockquote.
        let insideQuotedFence = (prose as NSString).range(of: "return 2").location
        let quotedEnd = NSMaxRange((prose as NSString).range(of: "> ```", options: .backwards))
        let bQuoted = ProseParagraphSplitter.enclosingBoundaryUTF16(in: prose, at: insideQuotedFence, isPointAnchor: false)
        XCTAssertEqual(bQuoted, quotedEnd)

        // Bit-exact reconstruction invariant across all 3 split boundaries.
        let layout = ProseParagraphSplitter.split(text: prose, atBoundaries: [b1, bSwift, bQuoted])
        XCTAssertEqual(layout.slices.count, 4)
        let reconstructed = layout.slices.enumerated().map { idx, span in
            layout.sliceText(at: idx, in: prose) + span.separatorAfter
        }.joined()
        XCTAssertEqual(reconstructed, prose)
    }

    func testCrossSliceCommonMarkReferenceLinkResolvesAndEmitsScopedRestyleSignal() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        let initialBody = "Read [the spec][s] now.\n\n[s]: https://example.com/v1"
        session.loadFromBody(initialBody)

        let blockID = session.parsed.blocks[0].id
        let hostBlock = HostAnchoredBlock(
            id: PluginScopedID(pluginID: "pad", id: "q1"),
            block: PluginAnchoredBlock(id: "q1", utf16SourceRange: 0..<10, sortOrder: 0, contentVersion: "v1")
        )
        session.syncAnchoredBlocks([hostBlock], bodySourceOffsetUTF16: 0)

        let layout = session.displayLayout
        XCTAssertEqual(layout.items.count, 3)
        let slice0 = ProseSliceID(blockID: blockID, sliceIndex: 0)
        let slice1 = ProseSliceID(blockID: blockID, sliceIndex: 1)

        // Slice 0 styles with whole-prose sliceContext so `[the spec][s]` resolves to https://example.com/v1.
        let styled0 = MarkdownProseStyler.style(
            markdown: session.proseSliceText(for: slice0),
            accentColor: .systemBlue,
            sliceContext: session.proseSliceContext(for: slice0)
        )
        XCTAssertTrue(styled0.links.contains(where: { $0.target == "https://example.com/v1" }))

        // Editing the reference definition in slice 1 emits scoped `proseReferenceContextDidChange`
        // for `(blockID, {"s"})` without bumping `projectionRevision`, and re-styling slice 0 resolves the new URL.
        var notified: [(blockID: UUID, changedKeys: Set<Data>)] = []
        let sub = session.projectionController.proseReferenceContextDidChange.sink { notified.append(($0, $1)) }
        defer { sub.cancel() }
        let projRevBefore = session.projectionRevision
        session.updateProseSlice(for: slice1, text: "[s]: https://example.com/v2")
        XCTAssertEqual(session.projectionRevision, projRevBefore)
        XCTAssertEqual(notified.count, 1)
        XCTAssertEqual(notified.first?.blockID, blockID)
        XCTAssertEqual(notified.first?.changedKeys, [Data("s".utf8)])

        let styled0After = MarkdownProseStyler.style(
            markdown: session.proseSliceText(for: slice0),
            accentColor: .systemBlue,
            sliceContext: session.proseSliceContext(for: slice0)
        )
        XCTAssertTrue(styled0After.links.contains(where: { $0.target == "https://example.com/v2" }))
    }

    func testMountedSegmentedNoteEditorSplitsProseIntoRealUITextViewsAndKeepsMarkdownUntouched() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-anchored-mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let plugin = MockAnchoredPlugin(pluginID: "pad")
        let store = try WorkspaceStore(rootDirectory: dir, uiPlugins: [plugin])
        let originalMarkdown = "---\nstatus: planning\n---\n# Title\n\nParagraph one with [ref link][r].\n\nParagraph two.\n\n[r]: https://example.com/doc\n"
        try store.notes.saveNote(path: "doc.md", markdown: originalMarkdown)
        try store.reload()

        let doc = NoteDocument(store.text(for: "doc.md"))
        let anchorLoc = (originalMarkdown as NSString).range(of: "Paragraph one").location
        plugin.blocksByPath["/doc"] = [
            PluginAnchoredBlock(
                id: "q-inline",
                utf16SourceRange: anchorLoc..<(anchorLoc + 13),
                sortOrder: 0,
                contentVersion: "1",
                acceptsFocus: true
            )
        ]

        let editor = SegmentedNoteEditor(
            store: store,
            path: "doc.md",
            bodyText: doc.body,
            bodySourceOffsetUTF16: doc.bodyOffset,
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

        let hostVC = UIHostingController(rootView: editor.frame(width: 420, height: 700))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 420, height: 700))
        window.rootViewController = hostVC
        window.makeKeyAndVisible()
        hostVC.view.setNeedsLayout()
        hostVC.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        func collectTextViews(in view: UIView) -> [UITextView] {
            var out: [UITextView] = []
            if let tv = view as? UITextView { out.append(tv) }
            for sub in view.subviews { out.append(contentsOf: collectTextViews(in: sub)) }
            return out
        }

        let textViews = collectTextViews(in: hostVC.view)
        XCTAssertGreaterThanOrEqual(textViews.count, 2, "Expected split prose slices to mount distinct UITextView instances")
        XCTAssertEqual(plugin.renderedInputs.last?.blockID, "q-inline")
        XCTAssertEqual(store.text(for: "doc.md"), originalMarkdown, "Virtual block must never mutate Markdown")
    }

    // MARK: - US2: Unified Navigation, Focus, Non-Destructive Editing & Typing Hot Path

    func testNavigationFocusNonDestructiveDeleteCrossSliceBackspaceAndUndoRedo() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        var savedBody = "Paragraph one.\n\nParagraph two."
        session.onEdit = { _, updated in
            savedBody = updated
            return true
        }
        session.loadFromBody(savedBody)

        let proseBlockID = session.parsed.blocks[0].id
        let qInteractive = HostAnchoredBlock(
            id: PluginScopedID(pluginID: "pad", id: "q1"),
            block: PluginAnchoredBlock(id: "q1", utf16SourceRange: 0..<9, sortOrder: 0, contentVersion: "1", acceptsFocus: true)
        )
        session.syncAnchoredBlocks([qInteractive], bodySourceOffsetUTF16: 0)

        let slice0 = ProseSliceID(blockID: proseBlockID, sliceIndex: 0)
        let slice1 = ProseSliceID(blockID: proseBlockID, sliceIndex: 1)

        // Arrow down from slice 0 enters virtual block with focus request (.start).
        session.setSelection(.prose(slice0))
        XCTAssertTrue(session.moveFocusAcrossDisplayItems(fromProseSlice: slice0, delta: 1))
        XCTAssertEqual(session.selection, .pluginBlockFocus(.virtual(qInteractive.id)))
        XCTAssertEqual(session.pluginBlockFocusRequest(for: .virtual(qInteractive.id))?.edge, .start)
        XCTAssertTrue(session.selectionRequiresCommandResponder)

        // Claim focus disarms fallback responder; Escape steps back to non-deletable .virtualPluginBlock.
        session.claimPluginBlockFocus(target: .virtual(qInteractive.id))
        XCTAssertFalse(session.selectionRequiresCommandResponder)
        session.handleResponderEscape()
        XCTAssertEqual(session.selection, .virtualPluginBlock(qInteractive.id))

        // Backspace & Forward Delete on .virtualPluginBlock are non-destructive no-ops.
        XCTAssertTrue(session.handleResponderDeleteBackward())
        XCTAssertTrue(session.handleResponderDeleteForward())
        XCTAssertEqual(savedBody, "Paragraph one.\n\nParagraph two.")

        // Arrow down from virtual block enters slice 1.
        XCTAssertTrue(session.navigate(direction: .down))
        XCTAssertEqual(session.selection, .prose(slice1))

        // Typing in slice 0 updates in-place with zero projectionRevision bump.
        session.setSelection(.prose(slice0))
        let projRevBeforeTyping = session.projectionRevision
        session.updateProseSlice(for: slice0, text: "Paragraph one edited.")
        XCTAssertEqual(session.projectionRevision, projRevBeforeTyping)
        XCTAssertEqual(savedBody, "Paragraph one edited.\n\nParagraph two.")

        // Cross-slice Backspace at start of slice 1 merges slices with Undo support.
        XCTAssertTrue(session.handleProseSliceBackspaceAtStart(sliceID: slice1))
        XCTAssertEqual(savedBody, "Paragraph one edited.Paragraph two.")
        session.undo()
        XCTAssertEqual(savedBody, "Paragraph one edited.\n\nParagraph two.")
    }

    // MARK: - US3: Plugin-Bound Host Handle, Scoped Cache & Silent Eviction on Local Saves

    func testPluginBoundHostPreventsCrossPluginSpoofingAndSeparatesSilentEvictionFromWakeups() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spiti-anchored-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let pluginA = MockAnchoredPlugin(pluginID: "alpha")
        let pluginB = MockAnchoredPlugin(pluginID: "beta")
        let store = try WorkspaceStore(rootDirectory: dir, uiPlugins: [pluginA, pluginB])
        let host = store.pluginHost

        let hostA = try XCTUnwrap(pluginA.attachedHost)
        let hostB = try XCTUnwrap(pluginB.attachedHost)

        var anchoredWakeups: [String?] = []
        var decoWakeups: [String?] = []
        let subA = host.anchoredBlocksCache.invalidatedSubject.sink { anchoredWakeups.append($0) }
        let subD = host.editorDecorationsCache.invalidatedSubject.sink { decoWakeups.append($0) }
        defer { subA.cancel(); subD.cancel() }

        // Local typing save (invalidateEditorPresentations: false) evicts cache silently with ZERO wakeups.
        host.recordNoteContentChanges(logicalPaths: ["/notes/a"])
        XCTAssertTrue(anchoredWakeups.isEmpty)
        XCTAssertTrue(decoWakeups.isEmpty)

        // Explicit plugin invalidation wakes ONLY anchoredBlocksCache for "/notes/a" (not decorations).
        hostA.invalidate(logicalPath: "/notes/a")
        XCTAssertEqual(anchoredWakeups, ["/notes/a"])
        XCTAssertTrue(decoWakeups.isEmpty)

        // Host-bound focus always scopes to the calling plugin's pluginID.
        var receivedCommands: [PluginScopedID] = []
        let paneID = UUID()
        host.registerEditorPane(
            id: paneID,
            binding: SpitiPluginHost.EditorPaneBinding(
                sceneID: "scene-1",
                logicalPath: "/notes/a",
                isActivePane: true,
                selectionProvider: { nil },
                toolbarModeProvider: { nil },
                handleCommand: { cmd in
                    if case .focusAnchoredBlock(let scopedID) = cmd {
                        receivedCommands.append(scopedID)
                        return true
                    }
                    return false
                }
            )
        )
        let origin = PluginEditorOrigin(registrationID: paneID)
        XCTAssertTrue(hostA.focus(blockID: "q1", in: origin, logicalPath: "/notes/a"))
        XCTAssertTrue(hostB.focus(blockID: "q1", in: origin, logicalPath: "/notes/a"))
        XCTAssertEqual(receivedCommands, [
            PluginScopedID(pluginID: "alpha", id: "q1"),
            PluginScopedID(pluginID: "beta", id: "q1"),
        ])
        host.unregisterEditorPane(id: paneID)
        XCTAssertFalse(hostA.focus(blockID: "q1", in: origin, logicalPath: "/notes/a"))
        XCTAssertEqual(receivedCommands.count, 2)
    }

    // MARK: - Regressions (Cauce Architecture Audit)

    func testEnterBlockEndOnSplitProseLandsOnFinalSliceAndContentOnlyPatchPreservesLayout() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.loadFromBody("Paragraph one.\n\nParagraph two.\n\n- [ ] Task")

        let proseBlockID = session.parsed.blocks[0].id
        let v1 = HostAnchoredBlock(
            id: PluginScopedID(pluginID: "pad", id: "q1"),
            block: PluginAnchoredBlock(id: "q1", utf16SourceRange: 0..<9, sortOrder: 0, contentVersion: "v1", acceptsFocus: true)
        )
        session.syncAnchoredBlocks([v1], bodySourceOffsetUTF16: 0)

        // Entering the split prose block from below (.end) must land on slice 1 (the final slice), not slice 0.
        session.enterBlock(at: 0, edge: .end)
        XCTAssertEqual(session.selection, .prose(ProseSliceID(blockID: proseBlockID, sliceIndex: 1)))

        // Updating only `contentVersion` patches per-block live storage with ZERO `projectionRevision`
        // bump and ZERO `cachedLayout.items` copy while keeping slice spans intact.
        let sliceLayoutsBefore = session.displayLayout.proseSliceLayouts
        let projRevBefore = session.projectionRevision
        let v2 = HostAnchoredBlock(
            id: PluginScopedID(pluginID: "pad", id: "q1"),
            block: PluginAnchoredBlock(id: "q1", utf16SourceRange: 0..<9, sortOrder: 0, contentVersion: "v2", acceptsFocus: true)
        )
        session.syncAnchoredBlocks([v2], bodySourceOffsetUTF16: 0)
        XCTAssertEqual(session.projectionRevision, projRevBefore)
        XCTAssertEqual(session.displayLayout.proseSliceLayouts, sliceLayoutsBefore)
        let liveUpdated = session.projectionController.liveAnchoredBlock(for: v2.id)
        XCTAssertEqual(liveUpdated?.block.contentVersion, "v2")
        XCTAssertEqual(liveUpdated?.block.acceptsFocus, true)
    }

    func testReferenceContextSignalFiresAfterParsedDocumentCommitWithSameLengthURLEdit() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.loadFromBody("Read [the spec][s] now.\n\n[s]: https://example.com/v1")

        let blockID = session.parsed.blocks[0].id
        let hostBlock = HostAnchoredBlock(
            id: PluginScopedID(pluginID: "pad", id: "q1"),
            block: PluginAnchoredBlock(id: "q1", utf16SourceRange: 0..<10, sortOrder: 0, contentVersion: "v1")
        )
        session.syncAnchoredBlocks([hostBlock], bodySourceOffsetUTF16: 0)

        let slice0 = ProseSliceID(blockID: blockID, sliceIndex: 0)
        let slice1 = ProseSliceID(blockID: blockID, sliceIndex: 1)

        // Synchronous subscriber must observe the ALREADY-UPDATED prose text on signal delivery.
        var resolvedTargetInsideSignal: String?
        let sub = session.projectionController.proseReferenceContextDidChange.sink { changedID, changedKeys in
            guard changedID == blockID, changedKeys.contains(Data("s".utf8)) else { return }
            let styled = MarkdownProseStyler.style(
                markdown: session.proseSliceText(for: slice0),
                accentColor: .systemBlue,
                sliceContext: session.proseSliceContext(for: slice0)
            )
            resolvedTargetInsideSignal = styled.links.first?.target
        }
        defer { sub.cancel() }

        session.updateProseSlice(for: slice1, text: "[s]: https://example.com/v2")
        XCTAssertEqual(resolvedTargetInsideSignal, "https://example.com/v2")

        // Live candidate edit in slice 0 (before session commit) MUST still resolve cross-slice reference link `[s]`.
        let candidateSlice0 = "Read [the spec][s] right now!"
        let styledCandidate = MarkdownProseStyler.style(
            markdown: candidateSlice0,
            accentColor: .systemBlue,
            sliceContext: session.proseSliceContext(for: slice0)
        )
        XCTAssertEqual(styledCandidate.links.first?.target, "https://example.com/v2")

        // Reference-definition-looking lines inside a fenced code block MUST NOT leak as real CommonMark definitions.
        let fencedExample = "```md\n[guide]: https://example.com/fake\n```"
        XCTAssertTrue(MarkdownProseBlockBoundaries.referenceDefinitions(in: fencedExample).isEmpty)

        // Blockquote-nested reference definitions with a two-line title AND another definition
        // immediately before a quoted paragraph MUST match cmark-gfm's exact refmap and win over
        // duplicate definitions in later slices.
        let precSession = SegmentedEditorSession()
        precSession.allowsEditing = true
        precSession.persistDebounceNanoseconds = 0
        precSession.loadFromBody("> [a]: /a\n> \"first\n> second\"\n> [b]: https://example.com/first\n> Quoted text.\n\nRead [guide][b].\n\n[b]: https://example.com/second")
        let precBlockID = precSession.parsed.blocks[0].id
        precSession.syncAnchoredBlocks([
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-prec"),
                block: PluginAnchoredBlock(id: "q-prec", utf16SourceRange: 0..<10, sortOrder: 0, contentVersion: "1")
            )
        ], bodySourceOffsetUTF16: 0)
        let precSlice1 = ProseSliceID(blockID: precBlockID, sliceIndex: 1)
        let styledPrec = MarkdownProseStyler.style(
            markdown: precSession.proseSliceText(for: precSlice1),
            accentColor: .systemBlue,
            sliceContext: precSession.proseSliceContext(for: precSlice1)
        )
        XCTAssertEqual(styledPrec.links.first?.target, "https://example.com/first")

        // Escaped-bracket labels (`[a\]b]`) and HTML entities in URLs (`?q=&amp;copy;`) MUST round-trip
        // identically across split slices without key mangling or double entity decoding.
        let edgeSession = SegmentedEditorSession()
        edgeSession.allowsEditing = true
        edgeSession.persistDebounceNanoseconds = 0
        edgeSession.loadFromBody("[a\\]b]: https://example.com/?q=&amp;copy;\n\nParagraph one.\n\nRead [guide][a\\]b].")
        let edgeBlockID = edgeSession.parsed.blocks[0].id
        edgeSession.syncAnchoredBlocks([
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-edge"),
                block: PluginAnchoredBlock(id: "q-edge", utf16SourceRange: 0..<50, sortOrder: 0, contentVersion: "1")
            )
        ], bodySourceOffsetUTF16: 0)
        let edgeSlice1 = ProseSliceID(blockID: edgeBlockID, sliceIndex: 1)
        let styledEdge = MarkdownProseStyler.style(
            markdown: edgeSession.proseSliceText(for: edgeSlice1),
            accentColor: .systemBlue,
            sliceContext: edgeSession.proseSliceContext(for: edgeSlice1)
        )
        XCTAssertEqual(styledEdge.links.first?.target, "https://example.com/?q=&copy;")

        // Duplicate definition in slice 0 wins over duplicate definition in slice 1.
        let dupCtx = MarkdownProseSliceContext(
            sliceIndex: 1,
            resolvedReferences: [
                Data("d".utf8): ResolvedProseReference(
                    sliceIndex: 0,
                    definition: CommonMarkReferenceDefinition(label: "d", url: "https://example.com/first", title: "")
                )
            ]
        )
        let styledDup = MarkdownProseStyler.style(
            markdown: "Read [dup][d].\n\n[d]: https://example.com/second",
            accentColor: .systemBlue,
            sliceContext: dupCtx
        )
        XCTAssertEqual(styledDup.links.first?.target, "https://example.com/first")
    }

    func testByteExactReferenceKeysDistinguishNFCFromNFDAndPreserveLiteralAngleBrackets() {
        let nfc = "caf\u{00E9}" // UTF-8: 63 61 66 c3 a9
        let nfd = "cafe\u{0301}" // UTF-8: 63 61 66 65 cc 81
        XCTAssertNotEqual(Data(nfc.utf8), Data(nfd.utf8))

        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.loadFromBody(
            "[\(nfc)]: https://example.com/nfc\n[\(nfd)]: https://example.com/nfd\n[ang]: <https://example.com/?a=&lt;1&gt;>\n\nIntro paragraph.\n\nVisit [one][\(nfc)], [two][\(nfd)], and [three][ang]."
        )
        guard case .prose(let blockID, let proseText) = session.parsed.blocks[0] else {
            return XCTFail("Expected prose block")
        }
        let introLoc = (proseText as NSString).range(of: "Intro paragraph.").location
        session.syncAnchoredBlocks([
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-utf8"),
                block: PluginAnchoredBlock(id: "q-utf8", utf16SourceRange: introLoc..<(introLoc + 5), sortOrder: 0, contentVersion: "1")
            )
        ], bodySourceOffsetUTF16: 0)

        XCTAssertEqual(session.displayLayout.proseSliceLayouts[blockID]?.slices.count, 2)
        let slice1 = ProseSliceID(blockID: blockID, sliceIndex: 1)
        let ctx = session.proseSliceContext(for: slice1)
        XCTAssertEqual(ctx?.resolvedReferences.count, 3)
        XCTAssertEqual(ctx?.resolvedReferences[Data(nfc.utf8)]?.definition.url, "https://example.com/nfc")
        XCTAssertEqual(ctx?.resolvedReferences[Data(nfd.utf8)]?.definition.url, "https://example.com/nfd")
        XCTAssertEqual(ctx?.resolvedReferences[Data("ang".utf8)]?.definition.url, "https://example.com/?a=<1>")
        XCTAssertEqual(
            ctx?.resolvedReferences[Data("ang".utf8)]?.definition.formattedForCmark(),
            "[ang]: <https://example.com/?a=&lt;1&gt;>"
        )

        let styled = MarkdownProseStyler.style(
            markdown: session.proseSliceText(for: slice1),
            accentColor: .systemBlue,
            sliceContext: ctx
        )
        let targets = styled.links.map(\.target)
        XCTAssertEqual(targets, [
            "https://example.com/nfc",
            "https://example.com/nfd",
            "https://example.com/?a=<1>",
        ])
    }

    func testReferenceContextDiffEmitsOnlyEffectiveChangedKeysAndFiltersUnrelatedSiblingSlices() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.loadFromBody(
            "[a]: https://example.com/a1\n[b]: https://example.com/b1\n\nDefs header.\n\nRead [alpha][a].\n\nRead [beta][b].\n\nPlain prose.\n\n[a]: https://example.com/a-shadow"
        )
        guard case .prose(let blockID, let proseText) = session.parsed.blocks[0] else {
            return XCTFail("Expected prose block")
        }
        let bodyNS = proseText as NSString
        let headerLoc = bodyNS.range(of: "Defs header.").location
        let alphaLoc = bodyNS.range(of: "Read [alpha]").location
        let betaLoc = bodyNS.range(of: "Read [beta]").location
        let plainLoc = bodyNS.range(of: "Plain prose.").location
        session.syncAnchoredBlocks([
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-0"),
                block: PluginAnchoredBlock(id: "q-0", utf16SourceRange: headerLoc..<(headerLoc + 4), sortOrder: 0, contentVersion: "1")
            ),
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-1"),
                block: PluginAnchoredBlock(id: "q-1", utf16SourceRange: alphaLoc..<(alphaLoc + 4), sortOrder: 0, contentVersion: "1")
            ),
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-2"),
                block: PluginAnchoredBlock(id: "q-2", utf16SourceRange: betaLoc..<(betaLoc + 4), sortOrder: 0, contentVersion: "1")
            ),
            HostAnchoredBlock(
                id: PluginScopedID(pluginID: "pad", id: "q-3"),
                block: PluginAnchoredBlock(id: "q-3", utf16SourceRange: plainLoc..<(plainLoc + 4), sortOrder: 0, contentVersion: "1")
            ),
        ], bodySourceOffsetUTF16: 0)

        XCTAssertEqual(session.displayLayout.proseSliceLayouts[blockID]?.slices.count, 5)
        let slice0 = ProseSliceID(blockID: blockID, sliceIndex: 0)
        let sliceAlpha = ProseSliceID(blockID: blockID, sliceIndex: 1)
        let sliceBeta = ProseSliceID(blockID: blockID, sliceIndex: 2)
        let slicePlain = ProseSliceID(blockID: blockID, sliceIndex: 3)
        let sliceShadow = ProseSliceID(blockID: blockID, sliceIndex: 4)

        // Materialize cache via context lookup.
        _ = session.proseSliceContext(for: sliceAlpha)

        var emissions: [(blockID: UUID, changedKeys: Set<Data>)] = []
        let sub = session.projectionController.proseReferenceContextDidChange.sink { emissions.append(($0, $1)) }
        defer { sub.cancel() }

        // Editing a shadowed duplicate definition in slice 4 does NOT change effective `resolvedReferences`.
        session.updateProseSlice(for: sliceShadow, text: "[a]: https://example.com/a-shadow-2")
        XCTAssertTrue(emissions.isEmpty, "Shadowed definition edit must not emit a restyle signal")

        // Editing `[a]` in slice 0 emits ONLY `{"a"}`, matching sliceAlpha and skipping sliceBeta/slicePlain.
        session.updateProseSlice(
            for: slice0,
            text: "[a]: https://example.com/a2\n[b]: https://example.com/b1\n\nDefs header."
        )
        XCTAssertEqual(emissions.count, 1)
        XCTAssertEqual(emissions[0].blockID, blockID)
        XCTAssertEqual(emissions[0].changedKeys, [Data("a".utf8)])

        let changedKeys = emissions[0].changedKeys
        XCTAssertTrue(MarkdownProseBlockBoundaries.sliceReferencesAnyKey(
            in: session.proseSliceText(for: sliceAlpha),
            keys: changedKeys
        ))
        XCTAssertFalse(MarkdownProseBlockBoundaries.sliceReferencesAnyKey(
            in: session.proseSliceText(for: sliceBeta),
            keys: changedKeys
        ))
        XCTAssertFalse(MarkdownProseBlockBoundaries.sliceReferencesAnyKey(
            in: session.proseSliceText(for: slicePlain),
            keys: changedKeys
        ))
    }

    func testEnterBlockSelectsSecondImageInsideImageGallery() {
        let session = SegmentedEditorSession()
        session.allowsEditing = true
        session.persistDebounceNanoseconds = 0
        session.loadFromBody("![One](one.png)\n\n![Two](two.png)\n\n- [ ] ")

        XCTAssertEqual(session.parsed.blocks.count, 3)
        let secondImageID = session.parsed.blocks[1].id
        // Two consecutive images collapse into a single `.imageGallery` display item.
        if case .imageGallery(_, let entries) = session.displayLayout.items.first {
            XCTAssertEqual(entries.count, 2)
        } else {
            XCTFail("Expected imageGallery as first display item")
        }

        // Entering Markdown block index 1 from `.end` (as when deleting the checklist below) must select image 2.
        session.enterBlock(at: 1, edge: .end)
        XCTAssertEqual(session.selection, .atomicBlock(blockID: secondImageID))
    }
}
