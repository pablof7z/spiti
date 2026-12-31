import Observation
import SpitiExtensionPoints
import SwiftUI
import UIKit
import SpitiCore

/// Window-scoped hover preview controller for Mac Catalyst.
/// Held as `@State` on `WorkspaceSplitView` and injected via `@Environment(\.navigationHoverPreview)`.
/// Only `NavigationHoverPreviewPill` reads `activeTarget` and `prefersTrailingCorner` so hovering
/// or toggling modifier keys never re-renders the workspace tree or editor.
@MainActor
@Observable
final class NavigationHoverPreviewController {
    private(set) var activeTarget: NavigationHoverTarget?
    private(set) var prefersTrailingCorner: Bool = false

    func beginHover(_ target: NavigationHoverTarget) {
        if activeTarget != target {
            activeTarget = target
        }
    }

    func endHover(id: String) {
        if activeTarget?.id == id {
            activeTarget = nil
        }
    }

    func clear() {
        if activeTarget != nil {
            activeTarget = nil
        }
    }

    func updatePointerAvoidance(inBottomLeadingZone: Bool) {
        if prefersTrailingCorner != inBottomLeadingZone {
            prefersTrailingCorner = inBottomLeadingZone
        }
    }
}

extension EnvironmentValues {
    @Entry var navigationHoverPreview: NavigationHoverPreviewController? = nil
}

/// Unified SwiftUI navigation button that pairs hover preview reporting with single-consumption
/// modifier-to-disposition resolution from the same `NavigationHoverTarget`.
struct NavigationTargetButton<Label: View>: View {
    let target: NavigationHoverTarget
    let action: (Disposition) -> Void
    @ViewBuilder let label: () -> Label

    @Environment(\.navigationHoverPreview) private var hoverPreview

    var body: some View {
        Button {
            let disposition = WorkspaceNavigationPolicy.resolveCurrentMacClick(
                capabilities: target.capabilities,
                surface: target.surface,
                excludedModifiers: target.excludedModifiers,
                hoverPreview: hoverPreview
            )
            action(disposition)
        } label: {
            label()
        }
        .navigationHoverTarget(target)
    }
}

private struct NavigationHoverTargetModifier: ViewModifier {
    let target: NavigationHoverTarget?

    @Environment(\.navigationHoverPreview) private var hoverPreview

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .onHover { hovering in
                guard let target else { return }
                if hovering {
                    hoverPreview?.beginHover(target)
                } else {
                    hoverPreview?.endHover(id: target.id)
                }
            }
            .onDisappear {
                if let target {
                    hoverPreview?.endHover(id: target.id)
                }
            }
        #else
        content
        #endif
    }
}

extension View {
    /// Reports hover enter/exit for a SwiftUI navigation target to the window-scoped
    /// `NavigationHoverPreviewController` on Mac Catalyst (zero-overhead pass-through on iOS/iPadOS).
    func navigationHoverTarget(_ target: NavigationHoverTarget?) -> some View {
        modifier(NavigationHoverTargetModifier(target: target))
    }
}

#if targetEnvironment(macCatalyst)
/// Shared `UIHoverGestureRecognizer` bridge for `UICollectionView` navigation hosts
/// (`WorkspaceSidebarOutlineView`, `SegmentedLinkListSection`, and `ReadOnlyLinkList`).
@MainActor
final class CollectionViewHoverBridge: NSObject {
    private weak var collectionView: UICollectionView?
    private let resolveTarget: (IndexPath) -> NavigationHoverTarget?
    private let onHoverTargetChange: (NavigationHoverTarget?, String?) -> Void
    private var activeHoverID: String?
    private(set) var recognizer: UIHoverGestureRecognizer?

    init(
        collectionView: UICollectionView,
        resolveTarget: @escaping (IndexPath) -> NavigationHoverTarget?,
        onHoverTargetChange: @escaping (NavigationHoverTarget?, String?) -> Void
    ) {
        self.collectionView = collectionView
        self.resolveTarget = resolveTarget
        self.onHoverTargetChange = onHoverTargetChange
        super.init()
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        collectionView.addGestureRecognizer(hover)
        self.recognizer = hover
    }

    func detach() {
        clearHover()
        if let recognizer, let collectionView {
            collectionView.removeGestureRecognizer(recognizer)
        }
        recognizer = nil
    }

    func clearHover() {
        guard let previousID = activeHoverID else { return }
        activeHoverID = nil
        onHoverTargetChange(nil, previousID)
    }

    func updateHover(at indexPath: IndexPath?) {
        guard let collectionView,
              let indexPath,
              collectionView.indexPathsForSelectedItems?.contains(indexPath) == true,
              let target = resolveTarget(indexPath) else {
            clearHover()
            return
        }
        if activeHoverID != target.id {
            let previousID = activeHoverID
            activeHoverID = target.id
            onHoverTargetChange(target, previousID)
        }
    }

    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
        guard let collectionView else {
            clearHover()
            return
        }
        switch gesture.state {
        case .began, .changed:
            let point = gesture.location(in: collectionView)
            updateHover(at: collectionView.indexPathForItem(at: point))
        case .ended, .cancelled, .failed:
            clearHover()
        default:
            break
        }
    }
}

/// Safari-style floating Liquid Glass hover action preview pill for Mac Catalyst.
/// Observes `NavigationHoverPreviewController` and `MacKeyModifiers.state.liveModifiers` directly
/// so only this leaf view re-evaluates on hover or modifier key changes.
struct NavigationHoverPreviewPill: View {
    let controller: NavigationHoverPreviewController

    @ObservedObject private var keymap = KeymapStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var preview: NavigationHoverPreview? {
        guard let target = controller.activeTarget else { return nil }
        return WorkspaceNavigationPolicy.hoverPreview(
            for: target,
            modifiers: MacKeyModifiers.state.liveModifiers,
            modifierMap: keymap.navigationModifiers
        )
    }

    var body: some View {
        let alignment: Alignment = controller.prefersTrailingCorner ? .bottomTrailing : .bottomLeading
        ZStack(alignment: alignment) {
            Color.clear
            if let preview {
                HStack(spacing: 6) {
                    Image(systemName: preview.presentation.systemImage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(preview.presentation.actionTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize()
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(preview.destinationLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: 480, alignment: .leading)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(preview.presentation.actionTitle) \(preview.destinationLabel)")
                .accessibilityAddTraits(.isStaticText)
                .accessibilityIdentifier("mac-hover-action-preview-pill")
                .transition(
                    reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .scale(scale: 0.98, anchor: controller.prefersTrailingCorner ? .bottomTrailing : .bottomLeading))
                )
            }
        }
        .allowsHitTesting(false)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.14), value: preview)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: controller.prefersTrailingCorner)
    }
}

/// Shared SwiftUI context-menu buttons derived from `DispositionKind.presentation(surface:capabilities:)`.
struct OpenDispositionContextMenuButtons: View {
    let dispositions: [DispositionKind]
    var surface: NavigationSurface = .note
    var capabilities: OpenTargetCapabilities = .allPaneTargets()
    let onSelect: (Disposition) -> Void

    var body: some View {
        ForEach(dispositions.indices, id: \.self) { index in
            let kind = dispositions[index]
            let presentation = kind.presentation(surface: surface, capabilities: capabilities)
            Button(presentation.actionTitle, systemImage: presentation.systemImage) {
                onSelect(kind.defaultDisposition)
            }
        }
    }
}

/// Pure bottom-leading corner avoidance check shared by `WorkspaceSplitView` and unit tests.
enum NavigationHoverCornerAvoidance {
    static let avoidanceWidth: CGFloat = 380
    static let avoidanceHeight: CGFloat = 76

    static func isPointerInBottomLeadingZone(point: CGPoint, containerSize: CGSize) -> Bool {
        guard containerSize.width > 0, containerSize.height > 0 else { return false }
        return point.x >= 0
            && point.x < avoidanceWidth
            && point.y > (containerSize.height - avoidanceHeight)
            && point.y <= containerSize.height
    }
}

extension View {
    /// Mounts the floating hover preview pill and bottom-leading corner avoidance once on a Mac window detail container.
    func navigationHoverPreviewHost(
        controller: NavigationHoverPreviewController,
        containerSize: CGSize
    ) -> some View {
        self
            .overlay {
                NavigationHoverPreviewPill(controller: controller)
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    controller.updatePointerAvoidance(
                        inBottomLeadingZone: NavigationHoverCornerAvoidance.isPointerInBottomLeadingZone(
                            point: location,
                            containerSize: containerSize
                        )
                    )
                case .ended:
                    controller.updatePointerAvoidance(inBottomLeadingZone: false)
                }
            }
    }
}
#endif
