import Foundation
import SpitiPluginKit
import SwiftUI

public enum MacRelauncherBannerState: Equatable, Sendable {
    case idle
    case countdown(startedAt: Date, deadline: Date)
    case snoozed(until: Date)
    case cancelled
    case restarting
}

@MainActor
public final class MacRelauncherCoordinator: ObservableObject {
    public static let darwinNotificationName = "app.pfer.spiti.restart-requested"
    public static let defaultPort = 47291
    public static let defaultChangelogRootPath = "/projects/spiti/changelog"
    public static let defaultSinceLastLaunchPath = "/projects/spiti/changelog/since-last-launch"

    @Published public private(set) var state: MacRelauncherBannerState = .idle
    @Published public private(set) var changelogGroup: String = "personal"
    @Published public private(set) var changelogPaths: [String] = []

    public private(set) var lastSeenGeneration: Int = 0
    private var scheduledTask: Task<Void, Never>?
    private var observerRegistered = false
    private var onStateChanged: (() -> Void)?

    public let countdownDuration: TimeInterval
    public let snoozeDuration: TimeInterval
    private let nowProvider: () -> Date
    private let fetchStatusAction: () async -> MacRelauncherStatusPayload?
    private let consumeAppliedChangesAction: () async -> MacRelauncherAppliedChangesPayload?
    private let requestRestartNowAction: (_ headless: Bool) async -> Bool
    private var lifecycleHost: (any PluginAppLifecycleHost)?

    public init(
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

    func bind(lifecycle: any PluginAppLifecycleHost, onStateChanged: @escaping () -> Void) {
        self.lifecycleHost = lifecycle
        self.onStateChanged = onStateChanged
    }

    public nonisolated static func countdownProgress(startedAt: Date, deadline: Date, at now: Date) -> Double {
        let total = deadline.timeIntervalSince(startedAt)
        guard total > 0 else { return 1 }
        let elapsed = now.timeIntervalSince(startedAt)
        return min(1, max(0, elapsed / total))
    }

    /// Resolves which changelog paths should be opened for a list of applied/pending paths:
    /// - 1 or 2 paths: open each note directly
    /// - > 2 paths: open the "since last launch" (or fallback) View note
    public nonisolated static func targetPathsToOpen(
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

    public func startObservingIfNeeded() {
        #if targetEnvironment(macCatalyst)
        guard !observerRegistered else { return }
        observerRegistered = true
        registerDarwinObserver()
        Task { [weak self] in
            await self?.refreshStatus()
        }
        #endif
    }

    public func refreshStatus() async {
        guard let payload = await fetchStatusAction() else { return }
        applyStatus(payload)
    }

    public func consumeAndOpenAppliedChangesIfNeeded() async {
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

    public func applyStatus(_ payload: MacRelauncherStatusPayload) {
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

    public func startCountdown() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        let startedAt = nowProvider()
        let deadline = startedAt.addingTimeInterval(countdownDuration)
        setState(.countdown(startedAt: startedAt, deadline: deadline))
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

    public func snooze() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        let until = nowProvider().addingTimeInterval(snoozeDuration)
        setState(.snoozed(until: until))
        let delay = max(0, snoozeDuration)
        scheduledTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            if case .snoozed = self.state {
                self.startCountdown()
            }
        }
    }

    public func cancel() {
        guard state != .restarting else { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        setState(.cancelled)
    }

    public func pauseCountdownForReview() {
        if case .countdown = state {
            cancel()
        }
    }

    public func openPendingChangelog() {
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

    public func restartNow() {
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

/// Compiled Mac-only UI plugin managing staged-update restart coordination and post-relaunch
/// changelog navigation.
@MainActor
public final class MacRelauncherUIPlugin: PluginWindowToolbarProviding {
    @MainActor
    public final class ProcessState {
        let coordinator = MacRelauncherCoordinator()
        var activeSinks: [ObjectIdentifier: PluginWindowToolbarSink] = [:]

        public init() {}

        func pushToolbarState() {
            let items: [PluginWindowToolbarItem]
            if coordinator.state == .idle {
                items = []
            } else {
                items = [
                    PluginWindowToolbarItem(
                        id: "mac-relauncher-status",
                        content: AnyView(
                            MacRelauncherToolbarControl(
                                coordinator: coordinator,
                                onOpenPendingChanges: { [weak coordinator] in
                                    coordinator?.openPendingChangelog()
                                }
                            )
                        )
                    )
                ]
            }
            for sink in activeSinks.values {
                sink.replaceItems(items)
            }
        }
    }

    public let pluginID = "mac-relauncher"
    public let displayName = "Mac Relauncher"

    private let processState: ProcessState

    public init(processState: ProcessState? = nil) {
        self.processState = processState ?? ProcessState()
    }

    public func onHostAttached(context: any PluginHostContext) {
        guard context.appLifecycle.isLiveAppSession else { return }
        processState.coordinator.bind(lifecycle: context.appLifecycle) { [weak processState] in
            processState?.pushToolbarState()
        }
        processState.coordinator.startObservingIfNeeded()
    }

    public func onWindowToolbarLifecycleChanged(
        active: Bool,
        context: any PluginHostContext,
        sink: PluginWindowToolbarSink
    ) {
        let key = ObjectIdentifier(context)
        if active {
            processState.activeSinks[key] = sink
            guard context.appLifecycle.isLiveAppSession else {
                sink.replaceItems([])
                return
            }
            processState.coordinator.bind(lifecycle: context.appLifecycle) { [weak processState] in
                processState?.pushToolbarState()
            }
            processState.coordinator.startObservingIfNeeded()
            processState.pushToolbarState()
            Task { [weak coordinator = processState.coordinator] in
                await coordinator?.refreshStatus()
                await coordinator?.consumeAndOpenAppliedChangesIfNeeded()
            }
        } else {
            processState.activeSinks.removeValue(forKey: key)
            sink.replaceItems([])
        }
    }
}
