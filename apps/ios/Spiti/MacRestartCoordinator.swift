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
    case countdown(deadline: Date)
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

    init(
        countdownDuration: TimeInterval = 15,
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
        self.requestRestartNowAction = requestRestartNowAction ?? { await Self.httpPostRestartNow() }
        self.performFlushAndExitAction = performFlushAndExitAction ?? {
            NotificationCenter.default.post(name: .spitiFlushBeforeRestart, object: nil)
            UserDefaults.standard.synchronize()
            exit(0)
        }
    }

    deinit {
        scheduledTask?.cancel()
    }

    func startIfNeeded() {
        #if targetEnvironment(macCatalyst)
        guard !started else { return }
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
        let deadline = nowProvider().addingTimeInterval(countdownDuration)
        state = .countdown(deadline: deadline)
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

    private static func httpPostRestartNow() async -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("restart-now"))
        request.httpMethod = "POST"
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return false
        }
        return http.statusCode == 200
    }
}

#if targetEnvironment(macCatalyst)
struct MacRestartBannerView: View {
    @ObservedObject var coordinator: MacRestartCoordinator
    @State private var showingChanges = false

    init(coordinator: MacRestartCoordinator = .shared) {
        self.coordinator = coordinator
    }

    var body: some View {
        if coordinator.state != .idle {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)

                    switch coordinator.state {
                    case .idle:
                        EmptyView()

                    case .countdown(let deadline):
                        Image(systemName: "arrow.trianglehead.2.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = max(0, Int(ceil(deadline.timeIntervalSince(context.date))))
                            Text("Restarting in \(remaining)s")
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                        }

                        Button("Restart Now") {
                            coordinator.restartNow()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.spitiAccent)
                        .controlSize(.small)

                        Button("Snooze 5m") {
                            coordinator.snooze()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Cancel") {
                            coordinator.cancel()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        changesButton

                    case .snoozed:
                        Image(systemName: "clock")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        Text("Update snoozed")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button("Restart") {
                            coordinator.restartNow()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        changesButton

                    case .cancelled:
                        Button("Restart") {
                            coordinator.restartNow()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        changesButton

                    case .restarting:
                        ProgressView()
                            .controlSize(.small)
                        Text("Restarting…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemBackground))

                Divider()
            }
            .accessibilityIdentifier("mac-restart-banner")
        }
    }

    private var changesButton: some View {
        let count = coordinator.changes.count
        return Button(count > 1 ? "Changes (\(count))" : "Changes") {
            showingChanges.toggle()
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .popover(isPresented: $showingChanges, arrowEdge: .top) {
            MacRestartChangesPopover(
                changes: coordinator.changes,
                onRestartNow: {
                    showingChanges = false
                    coordinator.restartNow()
                }
            )
        }
        .accessibilityIdentifier("mac-restart-changes-button")
    }
}

private struct MacRestartChangesPopover: View {
    let changes: [MacRestartChangeEntry]
    let onRestartNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(changes.count == 1 ? "Pending Update" : "Pending Updates (\(changes.count))")
                    .font(.headline)
                Spacer()
                Button("Restart Now", action: onRestartNow)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .controlSize(.small)
            }
            .padding(12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(changes) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            if !entry.notes.isEmpty {
                                Text(entry.notes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 340, height: min(360, max(160, CGFloat(changes.count) * 86 + 70)))
    }
}

struct MacWhatsNewTabView: View {
    let markdown: String
    let store: WorkspaceStore

    var body: some View {
        ScrollView {
            MarkdownReadView(
                markdown: markdown,
                accentColor: .spitiAccent,
                appearance: store.appAppearanceSettings,
                roster: nil,
                workspaceRevisionTick: 0,
                liveMarkers: [],
                liveHighlights: [],
                resolveLinkedEntry: { _ in nil },
                onOpenLink: { _ in },
                onOpenTag: { _ in }
            )
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color(.systemBackground))
        .accessibilityIdentifier("mac-whats-new-view")
    }
}
#endif
