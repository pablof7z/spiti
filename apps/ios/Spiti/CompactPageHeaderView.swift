import SwiftUI
import UIKit
import SpitiCore

private struct WorkspaceOpenCompactSidebarKey: EnvironmentKey {
    static let defaultValue: ((String?) -> Void)? = nil
}

extension EnvironmentValues {
    var workspaceOpenCompactSidebar: ((String?) -> Void)? {
        get { self[WorkspaceOpenCompactSidebarKey.self] }
        set { self[WorkspaceOpenCompactSidebarKey.self] = newValue }
    }
}

/// Adds a tappable page title (with the current page's icon when configured) in the compact
/// iPhone navigation bar (`ToolbarItem(placement: .principal)`). Tapping it opens the existing
/// workspace sidebar drawer focused on the current item in the tree.
struct CompactPageHeaderModifier: ViewModifier {
    let title: String
    let icon: String?
    let iconImage: UIImage?
    let focusPath: String?
    let isActivePane: Bool
    let store: WorkspaceStore
    var onWillOpen: (() -> Void)? = nil
    let onNavigate: ((WorkspaceDestination) -> Void)?

    #if !targetEnvironment(macCatalyst)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.workspaceOpenCompactSidebar) private var openCompactSidebar

    private var showsCompactHeader: Bool {
        horizontalSizeClass == .compact && isActivePane
    }

    private var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    private var displayGlyphIcon: String? {
        guard iconImage == nil,
              let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines),
              !icon.isEmpty,
              WorkspacePath.attachmentKind(for: icon) != .image else {
            return nil
        }
        return icon
    }

    private var iconAccessibilityValue: String {
        if iconImage != nil { return "icon-image" }
        if let glyph = displayGlyphIcon { return glyph }
        return ""
    }
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        content
            .toolbar {
                if showsCompactHeader {
                    ToolbarItem(placement: .principal) {
                        Button {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil,
                                from: nil,
                                for: nil
                            )
                            onWillOpen?()
                            openCompactSidebar?(focusPath)
                        } label: {
                            HStack(spacing: 6) {
                                if let iconImage {
                                    Image(uiImage: iconImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 18, height: 18)
                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .accessibilityHidden(true)
                                } else if let glyph = displayGlyphIcon {
                                    Text(glyph)
                                        .font(.subheadline)
                                        .accessibilityHidden(true)
                                }

                                Text(displayTitle)
                                    .font(.headline)
                                    .foregroundStyle(Color(.label))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(displayTitle)
                        .accessibilityValue(iconAccessibilityValue)
                        .accessibilityHint("Opens sidebar")
                        .accessibilityIdentifier("compact-page-header-button")
                    }
                }
            }
        #endif
    }
}

extension View {
    func compactPageHeader(
        title: String,
        icon: String? = nil,
        iconImage: UIImage? = nil,
        focusPath: String?,
        isActivePane: Bool = true,
        store: WorkspaceStore,
        onWillOpen: (() -> Void)? = nil,
        onNavigate: ((WorkspaceDestination) -> Void)?
    ) -> some View {
        modifier(
            CompactPageHeaderModifier(
                title: title,
                icon: icon,
                iconImage: iconImage,
                focusPath: focusPath,
                isActivePane: isActivePane,
                store: store,
                onWillOpen: onWillOpen,
                onNavigate: onNavigate
            )
        )
    }
}
