import Foundation
import SwiftUI

extension Notification.Name {
    static let spitiFlushBeforeRestart = Notification.Name("app.pfer.spiti.flushBeforeRestart")
}

struct MacRestartChangeEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let notes: String
    let timestamp: String?

    init(id: String = UUID().uuidString, title: String, notes: String = "", timestamp: String? = nil) {
        self.id = id
        self.title = title
        self.notes = notes
        self.timestamp = timestamp
    }
}

struct MacRestartStatusPayload: Codable, Equatable, Sendable {
    let generation: Int
    let requestedAt: String?
    let stagedBuild: String?
    let changes: [MacRestartChangeEntry]
    let staged: Bool

    init(
        generation: Int,
        requestedAt: String? = nil,
        stagedBuild: String? = nil,
        changes: [MacRestartChangeEntry],
        staged: Bool
    ) {
        self.generation = generation
        self.requestedAt = requestedAt
        self.stagedBuild = stagedBuild
        self.changes = changes
        self.staged = staged
    }
}

enum MacRestartBannerState: Equatable, Sendable {
    case idle
    case countdown(startedAt: Date, deadline: Date)
    case snoozed(until: Date)
    case cancelled
    case restarting
}

@MainActor
final class MacRestartCoordinator: ObservableObject {
    static let shared = MacRestartCoordinator()
    static let darwinNotificationName = "app.pfer.spiti.restart-requested"
    static let defaultPort = 47291

    @Published private(set) var state: MacRestartBannerState = .idle
    @Published private(set) var changes: [MacRestartChangeEntry] = []
    @Published private(set) var pendingWhatsNewMarkdown: String? = nil

    private(set) var lastSeenGeneration: Int = 0
    private var scheduledTask: Task<Void, Never>?
    private var started = false

    let countdownDuration: TimeInterval
    let snoozeDuration: TimeInterval
    private let nowProvider: () -> Date
    private let fetchStatusAction: () async -> MacRestartStatusPayload?
    private let consumeAppliedChangesAction: () async -> String?
    private let requestRestartNowAction: () async -> Bool
    private let performFlushAndExitAction: @MainActor () -> Void
    var isHeadlessBackgroundProvider: @MainActor () -> Bool = { false }

    init(
        countdownDuration: TimeInterval = 60,
        snoozeDuration: TimeInterval = 5 * 60,
        nowProvider: @escaping () -> Date = Date.init,
        fetchStatusAction: (() async -> MacRestartStatusPayload?)? = nil,
        consumeAppliedChangesAction: (() async -> String?)? = nil,
        requestRestartNowAction: (() async -> Bool)? = nil,
        performFlushAndExitAction: (@MainActor () -> Void)? = nil
    ) {
        self.countdownDuration = countdownDuration
        self.snoozeDuration = snoozeDuration
        self.nowProvider = nowProvider
        self.fetchStatusAction = fetchStatusAction ?? { await Self.httpFetchStatus() }
        self.consumeAppliedChangesAction = consumeAppliedChangesAction ?? { await Self.httpConsumeAppliedChanges() }
        self.requestRestartNowAction = requestRestartNowAction ?? {
            let headless = await MainActor.run { MacRestartCoordinator.shared.isHeadlessBackgroundProvider() }
            return await Self.httpPostRestartNow(headless: headless)
        }
        self.performFlushAndExitAction = performFlushAndExitAction ?? {
            let headless = MacRestartCoordinator.shared.isHeadlessBackgroundProvider()
            Self.writeRestartMarker(headless: headless)
            NotificationCenter.default.post(name: .spitiFlushBeforeRestart, object: nil)
            #if targetEnvironment(macCatalyst)
            MacControlHostBridge.shared.stop()
            MacAppCommandServer.shared.stop()
            MacMenuBarBridge.shared.tearDown()
            #endif
            UserDefaults.standard.synchronize()
            exit(0)
        }
    }

    static func restartStateDirectory() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let override = env["SPITI_MAC_RESTART_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        if env["SPITI_DEV_ISOLATION"] == "1" {
            return home.appendingPathComponent(".spiti/dev/mac-restart", isDirectory: true)
        }
        return home.appendingPathComponent(".spiti/mac-restart", isDirectory: true)
    }

    static func writeRestartMarker(headless: Bool) {
        let dir = restartStateDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let markerURL = dir.appendingPathComponent("restarting.json")
        #if targetEnvironment(macCatalyst)
        let socketPath = MacAppCommandServer.defaultSocketPath
        let controlSocketPath = MacControlHostBridge.defaultSocketPath
        #else
        let socketPath = ""
        let controlSocketPath = ""
        #endif
        let payload: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            "startedAtMs": Int64(Date().timeIntervalSince1970 * 1000),
            "headless": headless,
            "socketPath": socketPath,
            "controlSocketPath": controlSocketPath
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
            try? data.write(to: markerURL, options: .atomic)
        }
    }

    deinit {
        scheduledTask?.cancel()
    }

    nonisolated static func countdownProgress(startedAt: Date, deadline: Date, at now: Date) -> Double {
        let total = deadline.timeIntervalSince(startedAt)
        guard total > 0 else { return 1 }
        let elapsed = now.timeIntervalSince(startedAt)
        return min(1, max(0, elapsed / total))
    }

    nonisolated static func renderPendingChangesMarkdown(_ changes: [MacRestartChangeEntry]) -> String {
        guard !changes.isEmpty else {
            return "# Pending Updates\n\nNo pending updates.\n"
        }
        var lines: [String] = [
            changes.count == 1 ? "# Pending Update" : "# Pending Updates (\(changes.count))",
            ""
        ]
        for entry in changes {
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("## \(title.isEmpty ? "Update" : title)")
            if let ts = entry.timestamp?.trimmingCharacters(in: .whitespacesAndNewlines), !ts.isEmpty {
                lines.append("*\(ts)*")
            }
            lines.append("")
            let notes = entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty {
                lines.append(notes)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    func startIfNeeded() {
        #if targetEnvironment(macCatalyst)
        guard !started else { return }
        #if DEBUG
        if let previewMode = ProcessInfo.processInfo.environment["SPITI_DEBUG_RESTART_PREVIEW"] {
            started = true
            applyDebugPreview(mode: previewMode)
            return
        }
        #endif
        if ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"] != nil {
            return
        }
        started = true
        registerDarwinObserver()
        Task { [weak self] in
            guard let self else { return }
            await self.refreshStatus()
            await self.loadAppliedChangesIfNeeded()
        }
        #endif
    }

    #if DEBUG && targetEnvironment(macCatalyst)
    private func applyDebugPreview(mode: String) {
        let sampleChanges = [
            MacRestartChangeEntry(
                id: "preview-1",
                title: "Native toolbar restart indicator",
                notes: "- Moved update status into the top-right window chrome toolbar.\n- Added a smooth countdown progress bar and compact icon cues.\n- Pending changes now open in a read-only pane instead of a popup.",
                timestamp: "2026-12-16T22:45:00+02:00"
            ),
            MacRestartChangeEntry(
                id: "preview-2",
                title: "Image drag-and-drop improvements",
                notes: "Fixed relative asset links and positional image insertion in the segmented editor.",
                timestamp: "2026-12-16T22:30:00+02:00"
            ),
        ]
        changes = sampleChanges
        lastSeenGeneration = 1
        let now = nowProvider()
        switch mode.lowercased() {
        case "countdown":
            state = .countdown(
                startedAt: now.addingTimeInterval(-24),
                deadline: now.addingTimeInterval(36)
            )
        case "snoozed":
            state = .snoozed(until: now.addingTimeInterval(snoozeDuration))
        case "cancelled":
            state = .cancelled
        case "restarting":
            state = .restarting
        default:
            state = .idle
            changes = []
        }
    }
    #endif

    func refreshStatus() async {
        guard let payload = await fetchStatusAction() else { return }
        applyStatus(payload)
    }

    func loadAppliedChangesIfNeeded() async {
        guard pendingWhatsNewMarkdown == nil else { return }
        if let markdown = await consumeAppliedChangesAction(),
           !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingWhatsNewMarkdown = markdown
        }
    }

    func takePendingWhatsNew() -> String? {
        guard let markdown = pendingWhatsNewMarkdown else { return nil }
        pendingWhatsNewMarkdown = nil
        return markdown
    }

    func applyStatus(_ payload: MacRestartStatusPayload) {
        guard state != .restarting else { return }
        guard payload.staged, !payload.changes.isEmpty else {
            scheduledTask?.cancel()
            scheduledTask = nil
            changes = []
            state = .idle
            return
        }

        changes = payload.changes
        let isNewGeneration = payload.generation > lastSeenGeneration
        if isNewGeneration || state == .idle {
            lastSeenGeneration = max(lastSeenGeneration, payload.generation)
            startCountdown()
        }
    }

    func startCountdown() {
        guard !changes.isEmpty, state != .restarting else { return }
        scheduledTask?.cancel()
        let startedAt = nowProvider()
        let deadline = startedAt.addingTimeInterval(countdownDuration)
        state = .countdown(startedAt: startedAt, deadline: deadline)
        let delay = max(0, countdownDuration)
        scheduledTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            if case .countdown = self.state {
                self.restartNow()
            }
        }
    }

    func snooze() {
        guard !changes.isEmpty, state != .restarting else { return }
        scheduledTask?.cancel()
        let until = nowProvider().addingTimeInterval(snoozeDuration)
        state = .snoozed(until: until)
        let delay = max(0, snoozeDuration)
        scheduledTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            if case .snoozed = self.state, !self.changes.isEmpty {
                self.startCountdown()
            }
        }
    }

    func cancel() {
        guard !changes.isEmpty, state != .restarting else { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        state = .cancelled
    }

    /// Cancels an active auto-restart countdown so the app does not restart
    /// while the user is reading the Pending Updates pane.
    func pauseCountdownForReview() {
        if case .countdown = state {
            cancel()
        }
    }

    func restartNow() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        state = .restarting
        NotificationCenter.default.post(name: .spitiFlushBeforeRestart, object: nil)
        Task { [weak self] in
            guard let self else { return }
            _ = await self.requestRestartNowAction()
            self.performFlushAndExitAction()
        }
    }

    // MARK: - Darwin Notification & Loopback HTTP

    #if targetEnvironment(macCatalyst)
    private func registerDarwinObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let name = CFNotificationName(Self.darwinNotificationName as CFString)
        CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let coordinator = Unmanaged<MacRestartCoordinator>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    await coordinator.refreshStatus()
                }
            },
            name.rawValue,
            nil,
            .deliverImmediately
        )
    }
    #endif

    private static var baseURL: URL {
        let port = Int(ProcessInfo.processInfo.environment["SPITI_MAC_RESTART_PORT"] ?? "") ?? defaultPort
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static func httpFetchStatus() async -> MacRestartStatusPayload? {
        let url = baseURL.appendingPathComponent("status")
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(MacRestartStatusPayload.self, from: data)
    }

    private struct AppliedChangesResponse: Decodable {
        let markdown: String?
    }

    private static func httpConsumeAppliedChanges() async -> String? {
        var request = URLRequest(url: baseURL.appendingPathComponent("consume-applied-changes"))
        request.httpMethod = "POST"
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode(AppliedChangesResponse.self, from: data) else {
            return nil
        }
        return decoded.markdown
    }

    private static func httpPostRestartNow(headless: Bool = false) async -> Bool {
        var components = URLComponents(url: baseURL.appendingPathComponent("restart-now"), resolvingAgainstBaseURL: false)
        if headless {
            components?.queryItems = [URLQueryItem(name: "headless", value: "1")]
        }
        guard let url = components?.url else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return false
        }
        return http.statusCode == 200
    }
}

#if targetEnvironment(macCatalyst)
struct MacRestartToolbarModifier: ViewModifier {
    @ObservedObject private var coordinator = MacRestartCoordinator.shared
    @Environment(\.openWindow) private var openWindow

    private func openPendingUpdatesWindow() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String == "pending-updates" {
                UIApplication.shared.requestSceneSessionActivation(
                    windowScene.session,
                    userActivity: nil,
                    options: nil,
                    errorHandler: nil
                )
                return
            }
        }
        openWindow(id: "pending-updates")
    }

    func body(content: Content) -> some View {
        content.toolbar {
            if coordinator.state != .idle {
                ToolbarItem(placement: .topBarTrailing) {
                    MacRestartToolbarControl(
                        coordinator: coordinator,
                        onOpenPendingChanges: openPendingUpdatesWindow
                    )
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }
}

struct MacRestartToolbarControl: View {
    @ObservedObject var coordinator: MacRestartCoordinator
    let onOpenPendingChanges: () -> Void

    private var changesCount: Int {
        coordinator.changes.count
    }

    private var changesTooltip: String {
        changesCount > 1 ? "View \(changesCount) pending changes in new window" : "View pending changes in new window"
    }

    var body: some View {
        switch coordinator.state {
        case .idle:
            EmptyView()

        case .countdown(let startedAt, let deadline):
            HStack(spacing: 4) {
                MacRestartRadialSnoozeButton(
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

                MacRestartToolbarIconButton(
                    systemName: "chevron.down",
                    accessibilityLabel: changesTooltip,
                    helpText: changesTooltip,
                    identifier: "mac-restart-changes-button"
                ) {
                    coordinator.pauseCountdownForReview()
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

                MacRestartToolbarIconButton(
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

                MacRestartToolbarIconButton(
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

private struct MacRestartRadialSnoozeButton: View {
    let startedAt: Date
    let deadline: Date
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(minimumInterval: reduceMotion ? 1.0 : 1.0 / 30.0)) { context in
                let progress = MacRestartCoordinator.countdownProgress(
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

private struct MacRestartToolbarIconButton: View {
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

struct MacPendingUpdatesPaneView: View {
    @ObservedObject var coordinator: MacRestartCoordinator
    let appearance: AppearanceSettings

    init(coordinator: MacRestartCoordinator = .shared, store: WorkspaceStore) {
        self.coordinator = coordinator
        self.appearance = store.appAppearanceSettings
    }

    init(coordinator: MacRestartCoordinator = .shared, appearance: AppearanceSettings = .default) {
        self.coordinator = coordinator
        self.appearance = appearance
    }

    var body: some View {
        let markdown = MacRestartCoordinator.renderPendingChangesMarkdown(coordinator.changes)
        ScrollView {
            SegmentedProseTextView(
                readOnlyMarkdown: markdown,
                accentUIColor: UIColor(Color.spitiAccent),
                appearance: appearance
            )
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color(.systemBackground))
        .navigationTitle("Pending Updates")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("mac-pending-updates-view")
    }
}

struct MacWhatsNewTabView: View {
    let markdown: String
    let store: WorkspaceStore

    var body: some View {
        ScrollView {
            SegmentedProseTextView(
                readOnlyMarkdown: markdown,
                accentUIColor: UIColor(Color.spitiAccent),
                appearance: store.appAppearanceSettings
            )
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color(.systemBackground))
        .navigationTitle("What’s New")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("mac-whats-new-view")
    }
}
#endif
