import SwiftUI
import UIKit

struct SidebarGroupSwitcherView: View {
    enum Style {
        case compactDrawer
        case macHeader
    }

    let groupTitle: String
    let rootIcon: String?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let hasUnreadRoot: Bool
    var style: Style = .compactDrawer
    let accessibilityID: String
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onOpenSettings: () -> Void
    var onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var onWillSwitchGroup: (() -> Void)? = nil

    @State private var isDropdownPresented = false
    @State private var isTriggerHovered = false
    @State private var isSwitching = false
    @State private var switchErrorMessage: String?

    var body: some View {
        HStack(spacing: 0) {
            Button {
                isDropdownPresented.toggle()
            } label: {
                switcherLabel
            }
            .buttonStyle(.plain)
            .disabled(isSwitching)
            .onHover { hovering in
                isTriggerHovered = hovering
            }
            .background(
                WindowDropdownAnchor(
                    isPresented: $isDropdownPresented,
                    content: {
                        SidebarGroupSwitcherDropdownCard(
                            groupTitle: groupTitle,
                            joinedGroups: joinedGroups,
                            activeGroupLocation: activeGroupLocation,
                            isCompactTouch: style == .compactDrawer,
                            isSwitching: isSwitching,
                            onSelectGroup: { entry in
                                isDropdownPresented = false
                                guard entry.location != activeGroupLocation, !isSwitching else { return }
                                Task { await performSwitch(to: entry) }
                            },
                            onOpenGroupInNewWindow: onOpenGroupInNewWindow.map { handler in
                                { entry in
                                    isDropdownPresented = false
                                    handler(entry)
                                }
                            },
                            onOpenSettings: {
                                isDropdownPresented = false
                                onOpenSettings()
                            }
                        )
                    }
                )
            )
            .accessibilityLabel(groupTitle)
            .accessibilityValue(hasUnreadRoot ? "Unread changes" : "")
            .accessibilityHint("Shows your groups to switch workspaces")
            .accessibilityIdentifier(accessibilityID)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, style == .compactDrawer ? 8 : 0)
        .alert("Couldn’t switch groups", isPresented: Binding(
            get: { switchErrorMessage != nil },
            set: { if !$0 { switchErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(switchErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private var switcherLabel: some View {
        let isHighlighted = isDropdownPresented || isTriggerHovered
        switch style {
        case .compactDrawer:
            HStack(spacing: 6) {
                if let rootIcon, !rootIcon.isEmpty, WorkspacePath.attachmentKind(for: rootIcon) != .image {
                    Text(rootIcon)
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                Text(groupTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if hasUnreadRoot {
                    Circle()
                        .fill(Color.spitiAccent)
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHighlighted ? Color(.tertiarySystemFill) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .macHeader:
            let activeEntry = joinedGroups.first(where: { $0.location == activeGroupLocation })
            HStack(spacing: 6) {
                if let rootIcon, !rootIcon.isEmpty, WorkspacePath.attachmentKind(for: rootIcon) != .image {
                    Text(rootIcon)
                        .font(.system(size: 16))
                        .accessibilityHidden(true)
                } else if activeEntry?.isLocalOnly == true {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .accessibilityHidden(true)
                }
                Text(groupTitle)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if hasUnreadRoot {
                    Circle()
                        .fill(Color.spitiAccent)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHighlighted ? Color(.tertiarySystemFill) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    @MainActor
    private func performSwitch(to entry: JoinedGroupEntry) async {
        isSwitching = true
        onWillSwitchGroup?()
        defer { isSwitching = false }
        do {
            try await onSwitchGroup(entry)
        } catch {
            switchErrorMessage = error.localizedDescription
        }
    }
}

private struct SidebarGroupSwitcherDropdownCard: View {
    let groupTitle: String
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let isCompactTouch: Bool
    let isSwitching: Bool
    let onSelectGroup: (JoinedGroupEntry) -> Void
    let onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)?
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var hoveredRowID: String?
    @State private var isManageHovered = false

    private static let cardFillColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.145, alpha: 1)
            : .systemBackground
    })

    private func memberCountLabel(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    var body: some View {
        let width: CGFloat = typeSize.isAccessibilitySize ? 300 : 256

        VStack(alignment: .leading, spacing: 2) {
            if joinedGroups.count > 6 {
                ScrollView {
                    groupRows
                }
                .frame(maxHeight: typeSize.isAccessibilitySize ? 400 : 320)
            } else {
                groupRows
            }

            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

            Button(action: onOpenSettings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.subheadline)
                        .foregroundStyle(isManageHovered ? Color(.label) : Color(.secondaryLabel))
                        .accessibilityHidden(true)
                    Text("Manage Groups…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isManageHovered ? Color(.label) : Color(.secondaryLabel))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, isCompactTouch ? 10 : 8)
                .frame(maxWidth: .infinity, minHeight: isCompactTouch ? 44 : 34, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isManageHovered, cornerRadius: 10))
            .onHover { hovering in
                isManageHovered = hovering
            }
            .accessibilityIdentifier("group-switcher-manage-groups")
        }
        .padding(6)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Self.cardFillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark
                        ? Color.white.opacity(0.10)
                        : Color.black.opacity(0.08),
                    lineWidth: 1
                )
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.38 : 0.12),
            radius: 16,
            x: 0,
            y: 6
        )
    }

    @ViewBuilder
    private var groupRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !joinedGroups.isEmpty {
                ForEach(joinedGroups) { entry in
                    groupRow(for: entry)
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    Text(groupTitle)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "checkmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
    }

    private func groupRow(for entry: JoinedGroupEntry) -> some View {
        let isActive = entry.location == activeGroupLocation
        let isHovered = hoveredRowID == entry.id
        let subtitle: String? = entry.isLocalOnly
            ? "Local folder"
            : (entry.memberCount > 0 ? memberCountLabel(entry.memberCount) : nil)
        let accessibilityValue: String = {
            switch (isActive, subtitle) {
            case (true, let sub?): return "Current workspace, \(sub)"
            case (true, nil): return "Current workspace"
            case (false, let sub?): return sub
            case (false, nil): return ""
            }
        }()

        return HStack(spacing: 4) {
            Button {
                onSelectGroup(entry)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    if entry.isLocalOnly {
                        Image(systemName: "folder")
                            .font(.subheadline)
                            .foregroundStyle(Color(.secondaryLabel))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.tail)

                        if let subtitle {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    if isActive {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.medium))
                            .foregroundStyle(Color(.label))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(GroupSwitcherRowButtonStyle(isHovered: isHovered, cornerRadius: 11))
            .disabled(isSwitching)
            .accessibilityLabel(entry.name)
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityIdentifier("group-switcher-row-\(entry.location.storageIdentifier)")
            .contextMenu {
                if let onOpenGroupInNewWindow {
                    Button {
                        onOpenGroupInNewWindow(entry)
                    } label: {
                        Label("Open in New Window", systemImage: "macwindow.badge.plus")
                    }
                }
            }
        }
        .overlay(alignment: .trailing) {
            if let onOpenGroupInNewWindow, isHovered {
                Button {
                    onOpenGroupInNewWindow(entry)
                } label: {
                    Image(systemName: "macwindow.badge.plus")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color(.tertiarySystemFill))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, isActive ? 36 : 10)
                .help("Open in New Window")
                .accessibilityLabel("Open \(entry.name) in New Window")
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredRowID = entry.id
            } else if hoveredRowID == entry.id {
                hoveredRowID = nil
            }
        }
    }
}

private struct GroupSwitcherRowButtonStyle: ButtonStyle {
    let isHovered: Bool
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = configuration.isPressed || isHovered
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHighlighted ? Color(.secondarySystemFill) : Color.clear)
            )
            .animation(.easeOut(duration: 0.08), value: isHighlighted)
    }
}

// MARK: - Window-level floating dropdown presenter

private struct WindowDropdownAnchor<Content: View>: UIViewRepresentable {
    @Binding var isPresented: Bool
    @ViewBuilder let content: () -> Content

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.isPresented = $isPresented
        context.coordinator.anchorView = uiView
        if isPresented {
            context.coordinator.show(content: content())
        } else {
            context.coordinator.dismiss()
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.dismissImmediate()
    }

    @MainActor
    final class Coordinator: NSObject {
        var isPresented: Binding<Bool>
        weak var anchorView: UIView?

        private var overlayView: DropdownOverlayContainerView?
        private var hostingController: UIHostingController<Content>?

        init(isPresented: Binding<Bool>) {
            self.isPresented = isPresented
        }

        func show(content: Content) {
            guard let anchorView, let window = anchorView.window else { return }

            if let hostingController, let overlayView {
                hostingController.rootView = content
                position(hostingController: hostingController, relativeTo: anchorView, in: window)
                overlayView.frame = window.bounds
                return
            }

            let overlay = DropdownOverlayContainerView(frame: window.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlay.onDismiss = { [weak self] in
                guard let self else { return }
                if self.isPresented.wrappedValue {
                    self.isPresented.wrappedValue = false
                }
            }

            let hosting = UIHostingController(rootView: content)
            hosting.view.backgroundColor = .clear
            hosting.safeAreaRegions = []

            overlay.addSubview(hosting.view)
            overlay.cardView = hosting.view
            window.addSubview(overlay)

            position(hostingController: hosting, relativeTo: anchorView, in: window)

            self.overlayView = overlay
            self.hostingController = hosting

            if UIAccessibility.isReduceMotionEnabled {
                hosting.view.alpha = 1
                hosting.view.transform = .identity
            } else {
                hosting.view.alpha = 0
                hosting.view.transform = CGAffineTransform(translationX: 0, y: -4).scaledBy(x: 0.98, y: 0.98)
                UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    hosting.view.alpha = 1
                    hosting.view.transform = .identity
                }
            }

            overlay.becomeFirstResponder()
            UIAccessibility.post(notification: .layoutChanged, argument: hosting.view)
        }

        func dismiss() {
            guard let overlay = overlayView, let card = hostingController?.view else { return }
            self.overlayView = nil
            self.hostingController = nil

            if UIAccessibility.isReduceMotionEnabled {
                overlay.removeFromSuperview()
            } else {
                UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseIn]) {
                    card.alpha = 0
                    card.transform = CGAffineTransform(translationX: 0, y: -3).scaledBy(x: 0.98, y: 0.98)
                } completion: { _ in
                    overlay.removeFromSuperview()
                }
            }
        }

        func dismissImmediate() {
            overlayView?.removeFromSuperview()
            overlayView = nil
            hostingController = nil
        }

        private func position(
            hostingController: UIHostingController<Content>,
            relativeTo anchorView: UIView,
            in window: UIWindow
        ) {
            let anchorFrame = anchorView.convert(anchorView.bounds, to: window)
            let fitting = hostingController.sizeThatFits(
                in: CGSize(width: window.bounds.width - 16, height: window.bounds.height - 32)
            )
            let margin: CGFloat = 8
            let gap: CGFloat = 6
            let x = max(margin, min(anchorFrame.minX, window.bounds.width - fitting.width - margin))
            let belowY = anchorFrame.maxY + gap
            let maxY = window.bounds.height - fitting.height - margin
            let y = belowY <= maxY ? belowY : max(margin, anchorFrame.minY - fitting.height - gap)
            hostingController.view.frame = CGRect(x: x, y: y, width: fitting.width, height: fitting.height)
        }
    }
}

private final class DropdownOverlayContainerView: UIView, UIGestureRecognizerDelegate {
    weak var cardView: UIView?
    var onDismiss: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(
                input: UIKeyCommand.inputEscape,
                modifierFlags: [],
                action: #selector(handleEscapeKey)
            )
        ]
    }

    @objc private func handleEscapeKey() {
        onDismiss?()
    }

    @objc private func handleBackdropTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if let cardView, cardView.frame.contains(point) {
            return
        }
        onDismiss?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let cardView, cardView.frame.contains(touch.location(in: self)) {
            return false
        }
        return true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let cardView, cardView.frame.contains(point) {
            return super.hitTest(point, with: event)
        }
        return self
    }
}
