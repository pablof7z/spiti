#if !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif
import Foundation
import SpitiDesignSystem
import OSLog
import SpitiCaptureKit
import SpitiCore

private let captureLogger = Logger(subsystem: "app.pfer.spiti", category: "capture")

/// Persists the user's configured default Quick Share destination in host `UserDefaults`.
@MainActor
final class QuickCapturePreferences: ObservableObject {
    static let shared = QuickCapturePreferences()

    private let defaults: UserDefaults
    private let key = "quick-capture-default-destination"

    @Published var defaultDestination: CaptureDestination? {
        didSet {
            persist()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(CaptureDestination.self, from: data) {
            self.defaultDestination = decoded
        } else {
            self.defaultDestination = nil
        }
    }

    private func persist() {
        if let defaultDestination,
           let data = try? JSONEncoder().encode(defaultDestination) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Host-local bounded set of recently drained spool UUIDs for crash-safe idempotency.
/// Stored in `storageDirectory`, never inside synced notes or CRDT frontmatter.
struct CaptureDrainLedger {
    private static let maxEntries = 512
    private let fileURL: URL

    init(storageDirectory: URL) {
        self.fileURL = storageDirectory.appendingPathComponent("capture-drain-ledger.json")
    }

    func contains(_ id: UUID) -> Bool {
        load().contains(id)
    }

    func record(_ id: UUID) throws {
        var entries = load()
        guard !entries.contains(id) else { return }
        entries.append(id)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        let data = try JSONEncoder().encode(entries)
        try data.write(to: fileURL, options: .atomic)
    }

    private func load() -> [UUID] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([UUID].self, from: data) else {
            return []
        }
        return decoded
    }
}

/// Single owner of publishing `CaptureDirectorySnapshot` to the App Group container.
/// Merges loaded sessions' folder lists while preserving last-known paths for unloaded/evicted workspaces.
enum CaptureIndexPublisher {
    @MainActor
    static func publish(
        from pool: WorkspacePool,
        preferences: QuickCapturePreferences = .shared,
        spool: CaptureSpool? = try? CaptureSpool.shared()
    ) {
        guard let spool else { return }
        let previousByID: [CaptureWorkspaceID: [String]] = Dictionary(
            uniqueKeysWithValues: (spool.readSnapshot()?.workspaces ?? []).map { ($0.id, $0.logicalFolderPaths) }
        )

        var summaries: [CaptureWorkspaceSummary] = []
        let sortedGroups = pool.groupRegistry.sortedGroups.filter { !$0.location.isLocalFolder }
        if sortedGroups.isEmpty {
            let loc = pool.lastActiveLocation
            if !loc.isLocalFolder {
                let id = CaptureWorkspaceID(rawValue: loc.storageIdentifier)
                let paths = pool.cachedSession(for: loc)?.store.logicalFolderPaths()
                    ?? previousByID[id]
                    ?? ["/"]
                summaries.append(CaptureWorkspaceSummary(
                    id: id,
                    name: pool.cachedSession(for: loc)?.store.groupName ?? "Personal",
                    logicalFolderPaths: paths
                ))
            }
        } else {
            for entry in sortedGroups {
                let id = CaptureWorkspaceID(rawValue: entry.location.storageIdentifier)
                let paths = pool.cachedSession(for: entry.location)?.store.logicalFolderPaths()
                    ?? previousByID[id]
                    ?? ["/"]
                summaries.append(CaptureWorkspaceSummary(
                    id: id,
                    name: entry.name,
                    logicalFolderPaths: paths
                ))
            }
        }

        let validIDs = Set(summaries.map(\.id))
        let configuredHint: CaptureDestination?
        if let pref = preferences.defaultDestination, validIDs.contains(pref.workspaceID) {
            configuredHint = pref
        } else if let first = summaries.first {
            configuredHint = CaptureDestination(workspaceID: first.id, logicalFolderPath: "/")
        } else {
            configuredHint = nil
        }

        let snapshot = CaptureDirectorySnapshot(
            updatedAt: Date(),
            workspaces: summaries,
            defaultQuickShare: configuredHint
        )
        do {
            try spool.writeSnapshot(snapshot)
        } catch {
            captureLogger.error("Failed to write CaptureDirectorySnapshot: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Drains `spool/new/` envelopes into `WorkspacePool` / `WorkspaceStore` idempotently.
@MainActor
final class CaptureSpoolDrainer {
    private var isDraining = false

    @discardableResult
    func drain(
        into pool: WorkspacePool,
        preferences: QuickCapturePreferences = .shared,
        spool: CaptureSpool? = try? CaptureSpool.shared()
    ) async -> Int {
        guard !isDraining, let spool else { return 0 }
        isDraining = true
        defer { isDraining = false }

        let ledger = CaptureDrainLedger(storageDirectory: pool.storageDirectory)
        let pending: [(envelope: CaptureEnvelope, directoryURL: URL)]
        do {
            pending = try spool.pendingEnvelopes()
        } catch {
            captureLogger.error("Failed to list capture spool: \(error.localizedDescription, privacy: .public)")
            return 0
        }

        var ingestedCount = 0
        for (envelope, dirURL) in pending {
            if ledger.contains(envelope.id) {
                try? spool.removeEnvelope(at: dirURL)
                continue
            }

            let resolved = resolveTarget(envelope.target, in: pool, preferences: preferences)
            do {
                let session = try await pool.openSession(for: resolved.location)
                let attachments: [(fileURL: URL, originalFilename: String)] = envelope.attachments.map { ref in
                    (
                        fileURL: dirURL.appendingPathComponent(ref.relativeFilename),
                        originalFilename: ref.originalFilename
                    )
                }
                let previewFormat = CaptureNoteFormatter.format(envelope: envelope, attachmentMarkdowns: [])
                _ = try session.store.ingestCapturedNote(
                    inLogicalFolder: resolved.logicalFolderPath,
                    title: previewFormat.title,
                    attachments: attachments
                ) { importedMarkdowns in
                    let formatted = CaptureNoteFormatter.format(
                        envelope: envelope,
                        attachmentMarkdowns: importedMarkdowns
                    )
                    guard let sourceURL = formatted.sourceURL else {
                        return formatted.markdownBody
                    }
                    let doc = NoteDocument(formatted.markdownBody)
                    return (try? doc.settingProperty(key: "source", value: sourceURL.absoluteString))
                        ?? formatted.markdownBody
                }

                try ledger.record(envelope.id)
                try spool.removeEnvelope(at: dirURL)
                ingestedCount += 1
            } catch {
                captureLogger.error("Failed to ingest capture \(envelope.id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        return ingestedCount
    }

    private func resolveTarget(
        _ target: CaptureTarget,
        in pool: WorkspacePool,
        preferences: QuickCapturePreferences
    ) -> (location: WorkspaceLocation, logicalFolderPath: String) {
        let destination: CaptureDestination?
        switch target {
        case .explicit(let explicit):
            destination = explicit
        case .quickShareDefault:
            destination = preferences.defaultDestination
        }

        if let destination,
           let matchedLocation = resolveLocation(for: destination.workspaceID, in: pool) {
            return (matchedLocation, destination.logicalFolderPath)
        }
        return (pool.lastActiveLocation, "/")
    }

    private func resolveLocation(
        for workspaceID: CaptureWorkspaceID,
        in pool: WorkspacePool
    ) -> WorkspaceLocation? {
        if let entry = pool.groupRegistry.sortedGroups.first(where: {
            $0.location.storageIdentifier == workspaceID.rawValue
        }) {
            return entry.location
        }
        if pool.lastActiveLocation.storageIdentifier == workspaceID.rawValue {
            return pool.lastActiveLocation
        }
        return nil
    }
}

enum CaptureBackgroundDrain {
    static let taskIdentifier = "app.pfer.spiti.capture-drain"

    #if !targetEnvironment(macCatalyst)
    @MainActor private static var registered = false

    @MainActor
    static func register(pool: WorkspacePool, drainer: CaptureSpoolDrainer) {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let work = Task { @MainActor in
                _ = await drainer.drain(into: pool)
                CaptureIndexPublisher.publish(from: pool)
                processingTask.setTaskCompleted(success: true)
            }
            processingTask.expirationHandler = {
                work.cancel()
            }
        }
    }

    static func scheduleIfPending() {
        guard let spool = try? CaptureSpool.shared(),
              let pending = try? spool.pendingEnvelopes(),
              !pending.isEmpty else {
            return
        }
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
    }
    #endif
}
