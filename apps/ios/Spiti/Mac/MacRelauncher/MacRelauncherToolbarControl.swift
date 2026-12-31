import SpitiDesignSystem
#if targetEnvironment(macCatalyst)
import SwiftUI
import SpitiCore

/// Isolated leaf modifier observing `MacRelauncherCoordinator.shared` so staged-update
/// restart controls render in the Mac window top-right toolbar without re-rendering
/// `WorkspaceSplitView` or note editors.
struct MacRelauncherToolbarModifier: ViewModifier {
    @ObservedObject private var coordinator = MacRelauncherCoordinator.shared

    func body(content: Content) -> some View {
        content
            .toolbar {
                if coordinator.state != .idle {
                    ToolbarItem(placement: .topBarTrailing) {
                        MacRelauncherToolbarControl(
                            coordinator: coordinator,
                            onOpenPendingChanges: { [weak coordinator] in
                                coordinator?.openPendingChangelog()
                            }
                        )
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
            }
            .task {
                let lifecycle = SpitiAppLifecycleRegistry.shared.current
                guard lifecycle.isLiveAppSession else { return }
                coordinator.bind(lifecycle: lifecycle)
                coordinator.startObservingIfNeeded()
                await coordinator.refreshStatus()
                await coordinator.consumeAndOpenAppliedChangesIfNeeded()
            }
    }
}

struct MacRelauncherToolbarControl: View {
    @ObservedObject var coordinator: MacRelauncherCoordinator
    let onOpenPendingChanges: () -> Void

    private var changesCount: Int {
        coordinator.changelogPaths.count
    }

    private var changesTooltip: String {
        changesCount > 1 ? "Open \(changesCount) pending changelog notes" : "Open pending changelog note"
    }

    var body: some View {
        switch coordinator.state {
        case .idle:
            EmptyView()

        case .countdown(let startedAt, let deadline):
            HStack(spacing: 4) {
                MacRelauncherRadialSnoozeButton(
                    startedAt: startedAt,
                    deadline: deadline
                ) {
                    coordinator.snooze()
                }

                Button {
                    coordinator.restartNow()
                } label: {
                    Text("Restarting to update")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 2)
                        .padding(.vertical, 2)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Click to restart now")
                .accessibilityLabel("Restarting to update")
                .accessibilityHint("Restarts Spiti+ now to apply pending updates")
                .accessibilityIdentifier("mac-restart-action-button")

                MacRelauncherToolbarIconButton(
                    systemName: "chevron.down",
                    accessibilityLabel: changesTooltip,
                    helpText: changesTooltip,
                    identifier: "mac-restart-changes-button"
                ) {
                    onOpenPendingChanges()
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("mac-restart-toolbar-item")

        case .snoozed:
            HStack(spacing: 4) {
                Button {
                    coordinator.restartNow()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("Restart to update")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Update snoozed — click to restart now")
                .accessibilityLabel("Restart to update")
                .accessibilityValue("Snoozed")
                .accessibilityIdentifier("mac-restart-action-button")

                MacRelauncherToolbarIconButton(
                    systemName: "chevron.down",
                    accessibilityLabel: changesTooltip,
                    helpText: changesTooltip,
                    identifier: "mac-restart-changes-button"
                ) {
                    onOpenPendingChanges()
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("mac-restart-toolbar-item")

        case .cancelled:
            HStack(spacing: 4) {
                Button {
                    coordinator.restartNow()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.trianglehead.2.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("Restart to update")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Restart Spiti+ to apply pending updates")
                .accessibilityLabel("Restart to update")
                .accessibilityIdentifier("mac-restart-action-button")

                MacRelauncherToolbarIconButton(
                    systemName: "chevron.down",
                    accessibilityLabel: changesTooltip,
                    helpText: changesTooltip,
                    identifier: "mac-restart-changes-button"
                ) {
                    onOpenPendingChanges()
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("mac-restart-toolbar-item")

        case .restarting:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Restarting…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("mac-restart-toolbar-item")
        }
    }
}

private struct MacRelauncherRadialSnoozeButton: View {
    let startedAt: Date
    let deadline: Date
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            TimelineView(.periodic(from: startedAt, by: 1.0)) { context in
                let progress = MacRelauncherCoordinator.countdownProgress(
                    startedAt: startedAt,
                    deadline: deadline,
                    at: context.date
                )
                ZStack {
                    Circle()
                        .stroke(Color(.tertiaryLabel).opacity(0.28), lineWidth: 1.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            isHovered ? Color(.label) : Color(.secondaryLabel).opacity(0.85),
                            style: StrokeStyle(lineWidth: 1.6, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)
            }
            .frame(width: 22, height: 22)
            .background(
                Circle()
                    .fill(isHovered ? Color(.tertiarySystemFill) : .clear)
            )
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Snooze 5 minutes")
        .accessibilityLabel("Snooze 5 minutes")
        .accessibilityIdentifier("mac-restart-snooze-button")
    }
}

private struct MacRelauncherToolbarIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    let helpText: String
    let identifier: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(isHovered ? Color(.tertiarySystemFill) : .clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(identifier)
    }
}
#endif
