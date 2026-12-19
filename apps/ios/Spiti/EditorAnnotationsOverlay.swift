import SpitiPluginKit
import SwiftUI

/// Pane-local focus state for document-anchored plugin annotations and ephemeral overlays.
enum EditorAnnotationFocus: Equatable {
    case none
    case decoration(PluginScopedID)
    case overlay(PluginEditorOverlay)

    var anchorKey: EditorAnchorKey? {
        switch self {
        case .none:
            return nil
        case .decoration(let key):
            return .decoration(key)
        case .overlay(let overlay):
            return .overlay(overlay.scopedID)
        }
    }

    var focusedDecorationKey: PluginScopedID? {
        if case .decoration(let key) = self { return key }
        return nil
    }

    var activeOverlay: PluginEditorOverlay? {
        if case .overlay(let overlay) = self { return overlay }
        return nil
    }
}

/// Leaf `Equatable` wrapper for plugin-supplied annotation cards and overlays so geometry
/// updates (`anchorRects`, `cardHeights`, vertical offsets) never recreate the underlying
/// `AnyView` or wipe active reply drafts.
struct EditorAnnotationCardSlotView: View, Equatable {
    let key: EditorAnchorKey
    let logicalPath: String
    let isFocused: Bool
    let decorationsRevision: Int
    let overlay: PluginEditorOverlay?
    let pluginHost: SpitiPluginHost
    let onDismiss: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
            && lhs.logicalPath == rhs.logicalPath
            && lhs.isFocused == rhs.isFocused
            && lhs.decorationsRevision == rhs.decorationsRevision
            && lhs.overlay == rhs.overlay
            && lhs.pluginHost === rhs.pluginHost
    }

    var body: some View {
        switch key {
        case .decoration(let scopedID):
            if let card = pluginHost.editorAnnotationCard(
                for: scopedID,
                logicalPath: logicalPath,
                isFocused: isFocused,
                onDismiss: onDismiss
            ) {
                card
            }
        case .overlay:
            if let overlay,
               let overlayView = pluginHost.editorOverlayView(
                   for: overlay,
                   onDismiss: onDismiss
               ) {
                overlayView
            }
        }
    }
}

/// Wide-viewport trailing margin rail laid out beside the 760pt prose column inside the
/// editor's `ScrollView` so cards track text scrolling with zero lag.
struct EditorMarginRailView: View {
    let logicalPath: String
    let railWidth: CGFloat
    let decorations: [PluginEditorDecoration]
    let activeOverlay: PluginEditorOverlay?
    let annotationFocus: EditorAnnotationFocus
    let anchorRects: [EditorAnchorKey: CGRect]
    let decorationsRevision: Int
    let pluginHost: SpitiPluginHost
    let onFocusDecoration: (PluginScopedID) -> Void
    let onDismissAnnotation: @MainActor () -> Void

    @State private var cardHeights: [EditorAnchorKey: CGFloat] = [:]

    private static let estimatedCardHeight: CGFloat = 96

    private var marginItems: [MarginAnchorItem] {
        var items: [MarginAnchorItem] = []
        items.reserveCapacity(decorations.count + (activeOverlay == nil ? 0 : 1))
        var seen: Set<EditorAnchorKey> = []

        for deco in decorations {
            let key = EditorAnchorKey.decoration(PluginScopedID(pluginID: deco.pluginID, id: deco.id))
            guard seen.insert(key).inserted else { continue }
            guard let measured = anchorRects[key] else { continue }
            let height = cardHeights[key] ?? Self.estimatedCardHeight
            items.append(MarginAnchorItem(key: key, anchorY: max(0, measured.minY), cardHeight: height))
        }

        if let overlay = activeOverlay {
            let key = EditorAnchorKey.overlay(overlay.scopedID)
            if seen.insert(key).inserted {
                let rect = EditorMarginLayout.resolvedAnchorRect(
                    for: key,
                    measuredRects: anchorRects,
                    contentWidth: EditorMarginLayout.defaultContentMaxWidth
                )
                let height = cardHeights[key] ?? Self.estimatedCardHeight
                items.append(MarginAnchorItem(key: key, anchorY: max(0, rect.minY), cardHeight: height))
            }
        }

        return items
    }

    var body: some View {
        let items = marginItems
        let focusedKey = annotationFocus.anchorKey
        let positions = EditorMarginLayout.resolveCardPositions(
            items: items,
            focusedKey: focusedKey
        )
        let totalHeight = items.reduce(CGFloat(0)) { currentMax, item in
            let top = positions[item.key] ?? item.anchorY
            return max(currentMax, top + item.cardHeight + 16)
        }

        ZStack(alignment: .topLeading) {
            if !items.isEmpty {
                Canvas { context, size in
                    for item in items {
                        let cardY = positions[item.key] ?? item.anchorY
                        let isFocused = (focusedKey == item.key)
                        let isDisplaced = abs(cardY - item.anchorY) > 6
                        guard isFocused || isDisplaced else { continue }

                        let start = CGPoint(x: 4, y: item.anchorY + 10)
                        let end = CGPoint(x: size.width, y: cardY + 18)
                        var path = Path()
                        path.move(to: start)
                        if abs(start.y - end.y) <= 1 {
                            path.addLine(to: end)
                        } else {
                            let midX = (start.x + end.x) / 2
                            path.addCurve(
                                to: end,
                                control1: CGPoint(x: midX, y: start.y),
                                control2: CGPoint(x: midX, y: end.y)
                            )
                        }
                        let strokeColor: Color = isFocused
                            ? Color.orange.opacity(0.65)
                            : Color(uiColor: .separator).opacity(0.65)
                        context.stroke(path, with: .color(strokeColor), lineWidth: isFocused ? 1.5 : 1)

                        let dotRect = CGRect(x: start.x - 2.5, y: start.y - 2.5, width: 5, height: 5)
                        context.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
                    }
                }
                .frame(width: EditorMarginLayout.defaultRailSpacing, height: max(1, totalHeight))
                .offset(x: -EditorMarginLayout.defaultRailSpacing)
                .allowsHitTesting(false)
            }

            ForEach(items, id: \.key) { item in
                let isFocused = (focusedKey == item.key)
                let cardY = positions[item.key] ?? item.anchorY
                let itemOverlay: PluginEditorOverlay? = {
                    if case .overlay = item.key { return activeOverlay }
                    return nil
                }()

                EditorAnnotationCardSlotView(
                    key: item.key,
                    logicalPath: logicalPath,
                    isFocused: isFocused,
                    decorationsRevision: decorationsRevision,
                    overlay: itemOverlay,
                    pluginHost: pluginHost,
                    onDismiss: onDismissAnnotation
                )
                .equatable()
                .frame(width: railWidth, alignment: .topLeading)
                .overlay {
                    if !isFocused, case .decoration(let scopedID) = item.key {
                        Color.clear
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .onTapGesture {
                                onFocusDecoration(scopedID)
                            }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    (proxy.size.height * 2).rounded() / 2
                } action: { newHeight in
                    guard newHeight > 0 else { return }
                    let existing = cardHeights[item.key] ?? 0
                    if abs(existing - newHeight) > 0.5 {
                        cardHeights[item.key] = newHeight
                    }
                }
                .offset(y: cardY)
                .zIndex(isFocused ? 10 : 1)
            }
        }
        .frame(width: railWidth, alignment: .topLeading)
        .frame(minHeight: totalHeight, alignment: .topLeading)
        .padding(.trailing, 12)
        .onChange(of: items.map(\.key)) { _, activeKeys in
            let valid = Set(activeKeys)
            if cardHeights.keys.contains(where: { !valid.contains($0) }) {
                cardHeights = cardHeights.filter { valid.contains($0.key) }
            }
        }
    }
}

/// Narrow-pane and compact-iPhone anchored popover host. Places a transparent anchor proxy
/// at `EditorMarginLayout.resolvedAnchorRect` in `"segmented-editor-content"` and presents
/// a native SwiftUI `.popover` (which adapts to a sheet automatically on compact iPhone).
struct EditorAnchoredPopoverHostView: View {
    let logicalPath: String
    let contentWidth: CGFloat
    let annotationFocus: EditorAnnotationFocus
    let anchorRects: [EditorAnchorKey: CGRect]
    let decorationsRevision: Int
    let pluginHost: SpitiPluginHost
    let onDismissAnnotation: @MainActor () -> Void

    private struct PopoverItem: Identifiable, Equatable {
        let key: EditorAnchorKey
        let overlay: PluginEditorOverlay?
        var id: EditorAnchorKey { key }
    }

    @State private var readyKey: EditorAnchorKey?
    @State private var deferTask: Task<Void, Never>?

    private var presentedItem: PopoverItem? {
        guard let key = annotationFocus.anchorKey, readyKey == key else { return nil }
        return PopoverItem(key: key, overlay: annotationFocus.activeOverlay)
    }

    private var resolvedRect: CGRect {
        guard let key = annotationFocus.anchorKey else { return .zero }
        return EditorMarginLayout.resolvedAnchorRect(
            for: key,
            measuredRects: anchorRects,
            contentWidth: contentWidth
        )
    }

    private func syncPresentationReadiness(for targetKey: EditorAnchorKey?) {
        deferTask?.cancel()
        deferTask = nil

        guard let targetKey else {
            readyKey = nil
            return
        }

        if anchorRects[targetKey] != nil {
            readyKey = targetKey
            return
        }

        // Briefly defer popover attachment while an offscreen LazyVStack block scrolls into view
        // and reports its measured glyph rect, then fall back to resolvedAnchorRect if needed.
        readyKey = nil
        deferTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            if annotationFocus.anchorKey == targetKey {
                readyKey = targetKey
            }
        }
    }

    var body: some View {
        let rect = resolvedRect
        let popoverBinding = Binding<PopoverItem?>(
            get: { presentedItem },
            set: { next in
                if next == nil && annotationFocus != .none {
                    readyKey = nil
                    onDismissAnnotation()
                }
            }
        )

        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: max(1, rect.width), height: max(1, rect.height))
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
                .popover(item: popoverBinding, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { item in
                    EditorAnnotationCardSlotView(
                        key: item.key,
                        logicalPath: logicalPath,
                        isFocused: true,
                        decorationsRevision: decorationsRevision,
                        overlay: item.overlay,
                        pluginHost: pluginHost,
                        onDismiss: onDismissAnnotation
                    )
                    .equatable()
                    .padding(12)
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 360)
                    .presentationDetents([.medium, .large])
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .onAppear {
            syncPresentationReadiness(for: annotationFocus.anchorKey)
        }
        .onChange(of: annotationFocus.anchorKey) { _, nextKey in
            syncPresentationReadiness(for: nextKey)
        }
        .onChange(of: anchorRects) { _, rects in
            if let targetKey = annotationFocus.anchorKey,
               readyKey != targetKey,
               rects[targetKey] != nil {
                deferTask?.cancel()
                deferTask = nil
                readyKey = targetKey
            }
        }
        .onDisappear {
            deferTask?.cancel()
            deferTask = nil
        }
    }
}
