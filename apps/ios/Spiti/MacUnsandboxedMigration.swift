#if targetEnvironment(macCatalyst)
import Foundation
import OSLog

/// One-time recoverable storage and preferences migration when Spiti+ on Mac Catalyst
/// transitions from the App Sandbox container (`~/Library/Containers/app.pfer.spiti/Data/...`)
/// and optional standalone daemon group directories (`~/.spiti/groups/<uuid>/`) into the
/// unsandboxed Mac application support directory (`~/Library/Application Support/Spiti`).
///
/// Design invariants:
/// - Copy-only: never deletes or mutates source files so the prior layout stays recoverable.
/// - Interrupt-safe & idempotent: tracks progress in `migration-state.json` via atomic writes;
///   retrying after an interruption converges to the exact same destination state without
///   duplicating groups or overwriting existing destination entries.
/// - Stale bookmark detection: validates copied folder bookmarks; unresolvable sandbox-scoped
///   bookmarks are cleared and recorded for user re-selection rather than causing launch errors.
struct MacUnsandboxedMigrationReport: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Equatable, Sendable {
        case notNeeded
        case inProgress
        case completed
    }

    var phase: Phase
    var migratedContainerGroups: [UUID]
    var migratedDaemonGroups: [UUID]
    var migratedPreferenceKeys: [String]
    var destinationConflicts: [UUID]
    var staleBookmarkKeys: [String]
    var completedAt: Date?

    static let empty = MacUnsandboxedMigrationReport(
        phase: .notNeeded,
        migratedContainerGroups: [],
        migratedDaemonGroups: [],
        migratedPreferenceKeys: [],
        destinationConflicts: [],
        staleBookmarkKeys: [],
        completedAt: nil
    )
}

enum MacUnsandboxedMigration {
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "MacUnsandboxedMigration")
    static let stateFileName = "unsandboxed-migration-state.json"
    static let staleBookmarksDefaultsKey = "spiti.migration.staleBookmarkKeys"

    struct Paths: Sendable {
        let containerAppSupport: URL
        let containerPreferencesPlist: URL
        let daemonGroupsDir: URL
        let destinationAppSupport: URL

        static func liveDefault(
            homeDirectory: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
            bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "app.pfer.spiti"
        ) -> Paths {
            let containerData = homeDirectory
                .appendingPathComponent("Library/Containers", isDirectory: true)
                .appendingPathComponent(bundleIdentifier, isDirectory: true)
                .appendingPathComponent("Data", isDirectory: true)
            let containerSupport = containerData
                .appendingPathComponent("Library/Application Support/Spiti", isDirectory: true)
            let containerPrefs = containerData
                .appendingPathComponent("Library/Preferences", isDirectory: true)
                .appendingPathComponent("\(bundleIdentifier).plist", isDirectory: false)
            let daemonGroups = homeDirectory
                .appendingPathComponent(".spiti/groups", isDirectory: true)
            let destination = URL.applicationSupportDirectory
                .appendingPathComponent("Spiti", isDirectory: true)
            return Paths(
                containerAppSupport: containerSupport,
                containerPreferencesPlist: containerPrefs,
                daemonGroupsDir: daemonGroups,
                destinationAppSupport: destination
            )
        }
    }

    @discardableResult
    static func migrateDefaultIfNeeded(
        preferences: UserDefaults = .standard
    ) -> MacUnsandboxedMigrationReport {
        let paths = Paths.liveDefault()
        // If we are still running inside the sandbox container, source == destination; no-op.
        if paths.containerAppSupport.standardizedFileURL == paths.destinationAppSupport.standardizedFileURL {
            return .empty
        }
        return migrateIfNeeded(paths: paths, preferences: preferences)
    }

    @discardableResult
    static func migrateIfNeeded(
        paths: Paths,
        preferences: UserDefaults,
        bookmarkValidator: ((Data) -> Bool)? = nil,
        fileManager: FileManager = .default
    ) -> MacUnsandboxedMigrationReport {
        let stateURL = paths.destinationAppSupport.appendingPathComponent(stateFileName)
        if let existing = loadState(at: stateURL), existing.phase == .completed {
            return existing
        }

        let hasContainerSupport = fileManager.fileExists(atPath: paths.containerAppSupport.path)
        let hasContainerPrefs = fileManager.fileExists(atPath: paths.containerPreferencesPlist.path)
        let hasDaemonGroups = fileManager.fileExists(atPath: paths.daemonGroupsDir.path)

        guard hasContainerSupport || hasContainerPrefs || hasDaemonGroups else {
            return .empty
        }

        do {
            try fileManager.createDirectory(at: paths.destinationAppSupport, withIntermediateDirectories: true)
        } catch {
            logger.error("Failed creating destination directory: \(error.localizedDescription, privacy: .public)")
            return .empty
        }

        var report = loadState(at: stateURL) ?? MacUnsandboxedMigrationReport(
            phase: .inProgress,
            migratedContainerGroups: [],
            migratedDaemonGroups: [],
            migratedPreferenceKeys: [],
            destinationConflicts: [],
            staleBookmarkKeys: [],
            completedAt: nil
        )
        report.phase = .inProgress
        saveState(report, to: stateURL)

        let destStore = GroupRegistryStore(storageDirectory: paths.destinationAppSupport)
        var destRegistry = (try? destStore.load()) ?? GroupRegistry()

        // 1. Migrate Catalyst sandbox container storage (copy-only, preserving source).
        if hasContainerSupport {
            migrateContainerStorage(
                from: paths.containerAppSupport,
                to: paths.destinationAppSupport,
                destRegistry: &destRegistry,
                report: &report,
                fileManager: fileManager
            )
            saveState(report, to: stateURL)
        }

        // 2. Merge any standalone daemon groups from ~/.spiti/groups/<uuid>/ that are not
        //    already represented in the destination registry.
        if hasDaemonGroups {
            migrateDaemonGroups(
                from: paths.daemonGroupsDir,
                to: paths.destinationAppSupport,
                destRegistry: &destRegistry,
                report: &report,
                fileManager: fileManager
            )
            saveState(report, to: stateURL)
        }

        // Persist merged registry atomically if we have entries.
        if !destRegistry.groups.isEmpty {
            try? destStore.save(destRegistry)
        }

        // 3. Migrate preferences plist & validate security-scoped bookmarks.
        if hasContainerPrefs {
            migratePreferences(
                from: paths.containerPreferencesPlist,
                into: preferences,
                bookmarkValidator: bookmarkValidator ?? defaultBookmarkValidator,
                report: &report
            )
        }

        if !report.staleBookmarkKeys.isEmpty {
            preferences.set(report.staleBookmarkKeys.sorted(), forKey: staleBookmarksDefaultsKey)
        }

        report.phase = .completed
        report.completedAt = Date()
        saveState(report, to: stateURL)
        return report
    }

    private static func migrateContainerStorage(
        from sourceRoot: URL,
        to destRoot: URL,
        destRegistry: inout GroupRegistry,
        report: inout MacUnsandboxedMigrationReport,
        fileManager: FileManager
    ) {
        // Copy non-workspace top-level files (e.g., selected location, device key, root sqlite)
        // only when absent at destination so existing destination state is never clobbered.
        let destHasRootSQLite = fileManager.fileExists(
            atPath: destRoot.appendingPathComponent("workspace.sqlite").path
        )
        let sqliteSidecars: Set<String> = ["workspace.sqlite", "workspace.sqlite-wal", "workspace.sqlite-shm"]
        if let topEntries = try? fileManager.contentsOfDirectory(
            at: sourceRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for item in topEntries {
                let name = item.lastPathComponent
                if name == "groups.json" || name == "workspaces" || name == stateFileName {
                    continue
                }
                if destHasRootSQLite && sqliteSidecars.contains(name) {
                    continue
                }
                let destItem = destRoot.appendingPathComponent(name)
                if !fileManager.fileExists(atPath: destItem.path) {
                    try? copyItemAtomically(from: item, to: destItem, fileManager: fileManager)
                }
            }
        }

        let sourceStore = GroupRegistryStore(storageDirectory: sourceRoot)
        let sourceRegistry = (try? sourceStore.load()) ?? GroupRegistry()
        var supersededAnyStaleDestination = false

        for entry in sourceRegistry.groups {
            guard let groupID = entry.groupID else { continue }
            let srcDir = entry.location.directory(in: sourceRoot)
            if let existing = destRegistry.entry(forGroupID: groupID) {
                let existingDir = existing.location.directory(in: destRoot)
                let srcFreshness = workspaceFreshnessDate(
                    directory: srcDir,
                    fallback: entry.lastActiveAt,
                    fileManager: fileManager
                )
                let dstFreshness = workspaceFreshnessDate(
                    directory: existingDir,
                    fallback: existing.lastActiveAt,
                    fileManager: fileManager
                )
                // If the destination already holds an equal-or-newer copy of this group,
                // keep the destination and record the conflict.
                if dstFreshness >= srcFreshness {
                    if !report.migratedContainerGroups.contains(groupID) &&
                       !report.destinationConflicts.contains(groupID) {
                        report.destinationConflicts.append(groupID)
                    }
                    continue
                }
                // Otherwise the sandboxed container holds a strictly newer workspace (e.g.
                // destination had a stale pre-sandbox dev copy): back up the stale destination
                // directory before promoting the live container copy.
                if existingDir.standardizedFileURL != destRoot.standardizedFileURL,
                   fileManager.fileExists(atPath: existingDir.path) {
                    let backupRoot = destRoot.appendingPathComponent("pre-migration-backup/workspaces", isDirectory: true)
                    let backupDir = backupRoot.appendingPathComponent(existingDir.lastPathComponent, isDirectory: true)
                    if !fileManager.fileExists(atPath: backupDir.path) {
                        try? fileManager.createDirectory(at: backupRoot, withIntermediateDirectories: true)
                        try? fileManager.moveItem(at: existingDir, to: backupDir)
                    }
                }
                supersededAnyStaleDestination = true
            }

            let dstDir = entry.location.directory(in: destRoot)
            if srcDir.standardizedFileURL != sourceRoot.standardizedFileURL,
               fileManager.fileExists(atPath: srcDir.path) {
                if !fileManager.fileExists(atPath: dstDir.path) {
                    try? fileManager.createDirectory(
                        at: dstDir.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? copyItemAtomically(from: srcDir, to: dstDir, fileManager: fileManager)
                }
            }

            destRegistry.upsert(
                location: entry.location,
                groupID: groupID,
                name: entry.name,
                memberCount: entry.memberCount,
                activatedAt: entry.lastActiveAt
            )
            if !report.migratedContainerGroups.contains(groupID) {
                report.migratedContainerGroups.append(groupID)
            }
        }

        // If the live container superseded a stale pre-sandbox destination, also promote
        // the container's `active-workspace` pointer so launch opens the live workspace.
        if supersededAnyStaleDestination {
            let srcActive = sourceRoot.appendingPathComponent("active-workspace")
            let dstActive = destRoot.appendingPathComponent("active-workspace")
            if let data = try? Data(contentsOf: srcActive) {
                try? data.write(to: dstActive, options: .atomic)
            }
        }
    }

    private static func workspaceFreshnessDate(
        directory: URL,
        fallback: Date,
        fileManager: FileManager
    ) -> Date {
        var latest = fallback
        for name in ["workspace.sqlite", "workspace.sqlite-wal", "workspace.sqlite-shm"] {
            let fileURL = directory.appendingPathComponent(name)
            if let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
               let mtime = attrs[.modificationDate] as? Date,
               mtime > latest {
                latest = mtime
            }
        }
        return latest
    }

    private static func migrateDaemonGroups(
        from daemonGroupsDir: URL,
        to destRoot: URL,
        destRegistry: inout GroupRegistry,
        report: inout MacUnsandboxedMigrationReport,
        fileManager: FileManager
    ) {
        guard let children = try? fileManager.contentsOfDirectory(
            at: daemonGroupsDir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for child in children {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            guard let groupID = UUID(uuidString: child.lastPathComponent) else { continue }

            let sqliteURL = child.appendingPathComponent("workspace.sqlite")
            guard fileManager.fileExists(atPath: sqliteURL.path) else { continue }

            if destRegistry.entry(forGroupID: groupID) != nil {
                if !report.migratedDaemonGroups.contains(groupID) &&
                   !report.migratedContainerGroups.contains(groupID) &&
                   !report.destinationConflicts.contains(groupID) {
                    report.destinationConflicts.append(groupID)
                }
                continue
            }

            let location = WorkspaceLocation.workspace(groupID)
            let dstDir = location.directory(in: destRoot)
            if !fileManager.fileExists(atPath: dstDir.path) {
                let parent = dstDir.deletingLastPathComponent()
                let staging = parent.appendingPathComponent(".\(dstDir.lastPathComponent).mig-\(UUID().uuidString)", isDirectory: true)
                defer { try? fileManager.removeItem(at: staging) }
                do {
                    try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                    for fileName in ["workspace.sqlite", "workspace.sqlite-wal", "workspace.sqlite-shm"] {
                        let srcFile = child.appendingPathComponent(fileName)
                        if fileManager.fileExists(atPath: srcFile.path) {
                            try fileManager.copyItem(at: srcFile, to: staging.appendingPathComponent(fileName))
                        }
                    }
                    let srcMarkdown = child.appendingPathComponent("markdown", isDirectory: true)
                    if fileManager.fileExists(atPath: srcMarkdown.path) {
                        try fileManager.copyItem(at: srcMarkdown, to: staging.appendingPathComponent("notes", isDirectory: true))
                    }
                    try fileManager.moveItem(at: staging, to: dstDir)
                } catch {
                    continue
                }
            }

            destRegistry.upsert(
                location: location,
                groupID: groupID,
                name: groupID.uuidString,
                memberCount: 1,
                activatedAt: Date()
            )
            if !report.migratedDaemonGroups.contains(groupID) {
                report.migratedDaemonGroups.append(groupID)
            }
        }
    }

    private static func migratePreferences(
        from plistURL: URL,
        into preferences: UserDefaults,
        bookmarkValidator: (Data) -> Bool,
        report: inout MacUnsandboxedMigrationReport
    ) {
        guard let dict = NSDictionary(contentsOf: plistURL) as? [String: Any] else {
            return
        }

        for (key, value) in dict {
            // Skip Apple system keys that belong to the container environment.
            if key.hasPrefix("NS") || key.hasPrefix("Apple") || key.hasPrefix("com.apple.") || key.hasPrefix("WebKit") {
                continue
            }
            if preferences.object(forKey: key) != nil {
                continue
            }

            if key.localizedCaseInsensitiveContains("bookmark"), let data = value as? Data {
                if bookmarkValidator(data) {
                    preferences.set(data, forKey: key)
                    if !report.migratedPreferenceKeys.contains(key) {
                        report.migratedPreferenceKeys.append(key)
                    }
                } else {
                    // Do not copy an unresolvable sandbox-scoped bookmark; record it so
                    // the UI can prompt the user to re-select the folder cleanly.
                    if !report.staleBookmarkKeys.contains(key) {
                        report.staleBookmarkKeys.append(key)
                    }
                }
                continue
            }

            preferences.set(value, forKey: key)
            if !report.migratedPreferenceKeys.contains(key) {
                report.migratedPreferenceKeys.append(key)
            }
        }
    }

    private static func defaultBookmarkValidator(_ data: Data) -> Bool {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private static func copyItemAtomically(
        from source: URL,
        to destination: URL,
        fileManager: FileManager
    ) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".\(destination.lastPathComponent).mig-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.copyItem(at: source, to: staging)
        if !fileManager.fileExists(atPath: destination.path) {
            try fileManager.moveItem(at: staging, to: destination)
        }
    }

    private static func loadState(at url: URL) -> MacUnsandboxedMigrationReport? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MacUnsandboxedMigrationReport.self, from: data)
    }

    private static func saveState(_ report: MacUnsandboxedMigrationReport, to url: URL) {
        guard let data = try? JSONEncoder().encode(report) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
#endif
