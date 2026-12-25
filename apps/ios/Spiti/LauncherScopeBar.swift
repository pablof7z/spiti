import SwiftUI

/// Lightweight Row 1 path-scope breadcrumb slot rendered inside `LauncherContextHeaderBar`.
struct LauncherScopeBar: View {
    let scope: LauncherScope
    let resolvedBreadcrumbs: [LauncherResolvedBreadcrumb]
    let hasDescendants: Bool
    let onSelectIndex: (Int) -> Void

    private var isActionsMode: Bool {
        scope.mode == .actions
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(resolvedBreadcrumbs.indices, id: \.self) { index in
                let isLast = index == resolvedBreadcrumbs.count - 1
                if index > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                Button {
                    if isActionsMode && isLast && !hasDescendants {
                        return
                    }
                    onSelectIndex(index)
                } label: {
                    HStack(spacing: 3) {
                        if let icon = resolvedBreadcrumbs[index].icon {
                            LauncherIconView(icon: icon, size: 12)
                        }
                        Text(resolvedBreadcrumbs[index].title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isLast ? .primary : .secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("launcher-scope-crumb-\(index)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            isActionsMode
                ? "Actions for \(scope.breadcrumbs.map(\.title).joined(separator: ", "))"
                : "Scoped to \(scope.breadcrumbs.map(\.title).joined(separator: ", "))"
        )
        .accessibilityIdentifier("launcher-scope-breadcrumbs")
    }
}
