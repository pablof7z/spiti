import SwiftUI

struct LauncherScopeBar: View {
    let scope: LauncherScope
    let resolvedBreadcrumbs: [LauncherResolvedBreadcrumb]
    let hasDescendants: Bool
    let onSelectIndex: (Int) -> Void
    let onClearScope: () -> Void

    private static let tailAnchorID = "launcher-scope-tail"

    private var isActionsMode: Bool {
        scope.mode == .actions
    }

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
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
                            .id(index)
                        }

                        if isActionsMode {
                            Text("Actions")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color(uiColor: .tertiarySystemFill))
                                )
                                .accessibilityIdentifier("launcher-scope-actions-badge")
                        }

                        Color.clear
                            .frame(width: 1, height: 1)
                            .id(Self.tailAnchorID)
                    }
                    .padding(.vertical, 1)
                }
                .onAppear {
                    proxy.scrollTo(Self.tailAnchorID, anchor: .trailing)
                }
                .onChange(of: scope) { _, _ in
                    proxy.scrollTo(Self.tailAnchorID, anchor: .trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onClearScope) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help("Clear scope")
            .accessibilityLabel("Clear scope")
            .accessibilityIdentifier("launcher-scope-clear")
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
