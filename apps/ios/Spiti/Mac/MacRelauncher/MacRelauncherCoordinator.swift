import SpitiDesignSystem
#if targetEnvironment(macCatalyst) || os(macOS)
import Combine
import Foundation
import SpitiExtensionPoints
import SpitiCore

enum MacRelauncherBannerState: Equatable, Sendable {
    case idle
    case countdown(startedAt: Date, deadline: Date)
    case snoozed(until: Date)
    case cancelled
    case restarting
}

@MainActor
final class MacRelauncherCoordinator: ObservableObject {
    static let shared = MacRelauncherCoordinator()
    static let darwinNotificationName = "app.pfer.spiti.restart-requested"
    static let defaultPort = 47291
    static let defaultChangelogRootPath = "/projects/spiti/changelog"
    static let defaultSinceLastLaunchPath = "/projects/spiti/changelog/since-last-launch"

    @Published private(set) var state: MacRelauncherBannerState = .idle
    @Published private(set) var changelogGroup: String = "personal"
    @Published private(set) var changelogPaths: [String] = []

    private(set) var lastSeenGeneration: Int = 0
    private var scheduledTask: Task<Void, Never>?
    private var observerRegistered = false
    private var onStateChanged: (() -> Void)?

    let countdownDuration: TimeInterval
    let snoozeDuration: TimeInterval
    private let nowProvider: () -> Date
    private let fetchStatusAction: () async -> MacRelauncherStatusPayload?
    private let consumeAppliedChangesAction: () async -> MacRelauncherAppliedChangesPayload?
    private let requestRestartNowAction: (_ headless: Bool) async -> Bool
    private var lifecycleHost: (any MacAppLifecycleControlling)?

    init(
        countdownDuration: TimeInterval = 60,
        snoozeDuration: TimeInterval = 5 * 60,
        nowProvider: @escaping () -> Date = Date.init,
        fetchStatusAction: (() async -> MacRelauncherStatusPayload?)? = nil,
        consumeAppliedChangesAction: (() async -> MacRelauncherAppliedChangesPayload?)? = nil,
        requestRestartNowAction: ((_ headless: Bool) async -> Bool)? = nil
    ) {
        self.countdownDuration = countdownDuration
        self.snoozeDuration = snoozeDuration
        self.nowProvider = nowProvider
        self.fetchStatusAction = fetchStatusAction ?? { await MacRelauncherClient.fetchStatus() }
        self.consumeAppliedChangesAction = consumeAppliedChangesAction ?? { await MacRelauncherClient.consumeAppliedChanges() }
        self.requestRestartNowAction = requestRestartNowAction ?? { headless in
            await MacRelauncherClient.postRestartNow(headless: headless)
        }
    }

    deinit {
        scheduledTask?.cancel()
    }

    func bind(lifecycle: any MacAppLifecycleControlling, onStateChanged: (() -> Void)? = nil) {
        self.lifecycleHost = lifecycle
        self.onStateChanged = onStateChanged
    }

    nonisolated static func countdownProgress(startedAt: Date, deadline: Date, at now: Date) -> Double {
        let total = deadline.timeIntervalSince(startedAt)
        guard total > 0 else { return 1 }
        let elapsed = now.timeIntervalSince(startedAt)
        return min(1, max(0, elapsed / total))
    }

    /// Resolves which changelog paths should be opened for a list of applied/pending paths:
    /// - 1 or 2 paths: open each note directly
    /// - > 2 paths: open the "since last launch" (or fallback) View note
    nonisolated static func targetPathsToOpen(
        changelogPaths: [String],
        multiFallbackPath: String
    ) -> [String] {
        let cleaned = changelogPaths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return [] }
        if cleaned.count <= 2 {
            return cleaned
        }
        return [multiFallbackPath]
    }

    func startObservingIfNeeded() {
        #if targetEnvironment(macCatalyst)
        guard !observerRegistered else { return }
        observerRegistered = true
        registerDarwinObserver()
        Task { [weak self] in
            await self?.refreshStatus()
        }
        #endif
    }

    func refreshStatus() async {
        guard let payload = await fetchStatusAction() else { return }
        applyStatus(payload)
    }

    func consumeAndOpenAppliedChangesIfNeeded() async {
        guard let lifecycleHost, lifecycleHost.isLiveAppSession, !lifecycleHost.isHeadlessBackground else {
            return
        }
        guard let payload = await consumeAppliedChangesAction() else { return }
        let fallback = payload.sinceLastLaunchPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let multiTarget = (fallback?.isEmpty == false) ? fallback! : Self.defaultSinceLastLaunchPath
        let targets = Self.targetPathsToOpen(
            changelogPaths: payload.changelogPaths,
            multiFallbackPath: multiTarget
        )
        for path in targets {
            lifecycleHost.openNote(
                inGroup: payload.group,
                logicalPath: path,
                disposition: .newTab
            )
        }
    }

    func applyStatus(_ payload: MacRelauncherStatusPayload) {
        guard state != .restarting else { return }
        guard payload.staged else {
            scheduledTask?.cancel()
            scheduledTask = nil
            changelogPaths = []
            setState(.idle)
            return
        }

        changelogGroup = payload.group.isEmpty ? "personal" : payload.group
        changelogPaths = payload.changelogPaths
        let isNewGeneration = payload.generation > lastSeenGeneration
        if isNewGeneration || state == .idle {
            lastSeenGeneration = max(lastSeenGeneration, payload.generation)
            startCountdown()
        }
    }

    func startCountdown() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        let startedAt = nowProvider()
        let deadline = startedAt.addingTimeInterval(countdownDuration)
        setState(.countdown(startedAt: startedAt, deadline: deadline))
        let delay = max(0, countdownDuration)
        scheduledTask = Task { [weak self] in
            if delay > 0 {
                // timer-allow: ui-delay staged-update restart countdown
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            if case .countdown = self.state {
                self.restartNow()
            }
        }
    }

    func snooze() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        let until = nowProvider().addingTimeInterval(snoozeDuration)
        setState(.snoozed(until: until))
        let delay = max(0, snoozeDuration)
        scheduledTask = Task { [weak self] in
            if delay > 0 {
                // timer-allow: ui-delay staged-update snooze window
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            if case .snoozed = self.state {
                self.startCountdown()
            }
        }
    }

    func cancel() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        setState(.cancelled)
    }

    func pauseCountdownForReview() {
        if case .countdown = state {
            cancel()
        }
    }

    func openPendingChangelog() {
        pauseCountdownForReview()
        guard let lifecycleHost else { return }
        let targets = Self.targetPathsToOpen(
            changelogPaths: changelogPaths,
            multiFallbackPath: Self.defaultChangelogRootPath
        )
        let resolvedTargets = targets.isEmpty ? [Self.defaultChangelogRootPath] : targets
        for path in resolvedTargets {
            lifecycleHost.openNote(
                inGroup: changelogGroup,
                logicalPath: path,
                disposition: .newTab
            )
        }
    }

    func restartNow() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        setState(.restarting)
        let headless = lifecycleHost?.isHeadlessBackground ?? false
        Task { [weak self] in
            guard let self else { return }
            _ = await self.requestRestartNowAction(headless)
            self.lifecycleHost?.requestGracefulExit()
        }
    }

    private func setState(_ next: MacRelauncherBannerState) {
        let changed = (state != next)
        state = next
        if changed {
            onStateChanged?()
        }
    }

    // MARK: - Darwin Notification

    #if targetEnvironment(macCatalyst)
    private func registerDarwinObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let name = CFNotificationName(Self.darwinNotificationName as CFString)
        CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let coordinator = Unmanaged<MacRelauncherCoordinator>.fromOpaque(observer).takeUnretainedValue()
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
}
#endif
