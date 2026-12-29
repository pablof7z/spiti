import Foundation
import SwiftUI
#if canImport(Darwin)
import Darwin
#endif

struct DaemonHookError: Decodable, Equatable, Identifiable {
    let hook: String
    let path: String
    let exitCode: Int?
    let error: String
    let timestampMs: Int64

    var id: String { hook }

    enum CodingKeys: String, CodingKey {
        case hook
        case path
        case exitCode = "exit_code"
        case error
        case timestampMs = "timestamp_ms"
    }

    var detailLine: String {
        let exitPart = exitCode.map { " (exit \($0))" } ?? ""
        if path.isEmpty {
            return "\(hook)\(exitPart): \(error)"
        }
        return "\(path)\(exitPart): \(error)"
    }
}

enum DaemonHookErrorReader {
    static let overridePathEnvKey = "SPITI_HOOK_ERRORS_PATH"

    static func defaultFileURL() -> URL? {
        if let override = ProcessInfo.processInfo.environment[overridePathEnvKey],
           !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        guard let home = realUserHomeDirectoryURL() else {
            return nil
        }
        return home
            .appendingPathComponent(".spiti", isDirectory: true)
            .appendingPathComponent("daemon", isDirectory: true)
            .appendingPathComponent("hook-errors.json", isDirectory: false)
    }

    static func realUserHomeDirectoryURL() -> URL? {
        #if canImport(Darwin)
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let path = String(cString: dir)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        #endif
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    static func load(from url: URL) -> [DaemonHookError] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            return []
        }
        guard let map = try? JSONDecoder().decode([String: DaemonHookError].self, from: data) else {
            return []
        }
        return map.values.sorted { lhs, rhs in
            if lhs.timestampMs != rhs.timestampMs {
                return lhs.timestampMs > rhs.timestampMs
            }
            return lhs.hook < rhs.hook
        }
    }
}

@MainActor
final class MacHookErrorMonitor: ObservableObject {
    @Published private(set) var visibleErrors: [DaemonHookError] = []

    private let fileURL: URL?
    private var dismissedTimestamps: [String: Int64] = [:]
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedFileDescriptor: Int32 = -1

    init(fileURL: URL? = DaemonHookErrorReader.defaultFileURL()) {
        self.fileURL = fileURL
    }

    deinit {
        directoryWatcher?.cancel()
        directoryWatcher = nil
    }

    func start() {
        refresh()
        guard directoryWatcher == nil, let fileURL else { return }
        startDirectoryWatcher(for: fileURL)
    }

    func stop() {
        directoryWatcher?.cancel()
        directoryWatcher = nil
        watchedFileDescriptor = -1
    }

    private func startDirectoryWatcher(for fileURL: URL) {
        #if canImport(Darwin)
        let directoryURL = fileURL.deletingLastPathComponent()
        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFileDescriptor = fd

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        directoryWatcher = source
        source.resume()
        #endif
    }

    func refresh() {
        guard let fileURL else {
            visibleErrors = []
            return
        }
        let active = DaemonHookErrorReader.load(from: fileURL)
        let activeHooks = Set(active.map(\.hook))
        dismissedTimestamps = dismissedTimestamps.filter { activeHooks.contains($0.key) }

        let nextVisible = active.filter { entry in
            guard let dismissedAt = dismissedTimestamps[entry.hook] else {
                return true
            }
            return entry.timestampMs > dismissedAt
        }
        if visibleErrors != nextVisible {
            visibleErrors = nextVisible
        }
    }

    func dismissAll() {
        for entry in visibleErrors {
            dismissedTimestamps[entry.hook] = entry.timestampMs
        }
        visibleErrors = []
    }
}

struct MacHookFailureBanner: View {
    let errors: [DaemonHookError]
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var heading: String {
        if errors.count == 1, let only = errors.first {
            return "Hook “\(only.hook)” failed"
        }
        return "\(errors.count) hooks failed"
    }

    var body: some View {
        let message = VStack(alignment: .leading, spacing: 4) {
            Label(heading, systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(errors) { entry in
                Text(errors.count == 1 ? entry.detailLine : "\(entry.hook) — \(entry.detailLine)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        let dismissButton = Button("Dismiss", action: onDismiss)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("hook-failure-banner-dismiss")

        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    dismissButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    message
                    Spacer(minLength: 8)
                    dismissButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hook-failure-banner")
    }
}
