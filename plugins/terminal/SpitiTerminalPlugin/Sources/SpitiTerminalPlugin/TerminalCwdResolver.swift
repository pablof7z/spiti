import Foundation
import SpitiPluginKit

/// Persisted payload inside `PluginPaneDescriptor.payloadJSON` for a terminal pane.
public struct TerminalPanePayload: Codable, Equatable, Sendable {
    public let sessionName: String
    public let workingDirectory: String

    public init(sessionName: String, workingDirectory: String) {
        self.sessionName = sessionName
        self.workingDirectory = workingDirectory
    }

    public static func makeSessionName() -> String {
        "spiti-\(UUID().uuidString.prefix(8).lowercased())"
    }

    public func encodedJSON() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    public static func decode(from json: String) -> TerminalPanePayload? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TerminalPanePayload.self, from: data)
    }
}

/// Resolves the starting working directory for a new terminal pane from the active note
/// and its ancestor hierarchy before falling back to the user's configured default directory.
public enum TerminalCwdResolver {
    private static let propertyKeys = ["cwd", "repo", "local_path", "local-path", "workspace"]

    public static func ancestorLogicalPaths(from logicalPath: String) -> [String] {
        let trimmed = logicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        let components = normalized.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return [] }
        var result: [String] = []
        for count in stride(from: components.count, through: 1, by: -1) {
            result.append("/" + components.prefix(count).joined(separator: "/"))
        }
        return result
    }

    public static func expandTilde(_ rawPath: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return homeDirectory
        }
        if trimmed.hasPrefix("~/") {
            return homeDirectory + String(trimmed.dropFirst())
        }
        return trimmed
    }

    public static func extractLocalRepositoryPath(from body: String) -> String? {
        let pattern = #"(?i)local\s+repository\s*:\s*`([^`]+)`"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: body) else {
            return nil
        }
        let candidate = String(body[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? nil : candidate
    }

    @MainActor
    public static func resolve(
        selectedLogicalPath: String?,
        context: any PluginHostContext,
        fallbackDirectory: String,
        homeDirectory: String = NSHomeDirectory(),
        directoryExists: (String) -> Bool = Self.defaultDirectoryExists
    ) -> String {
        resolve(
            selectedLogicalPath: selectedLogicalPath,
            propertiesProvider: { context.workspace.noteSummary(for: $0)?.properties ?? [:] },
            bodyProvider: { context.workspace.noteBody(for: $0) },
            fallbackDirectory: fallbackDirectory,
            homeDirectory: homeDirectory,
            directoryExists: directoryExists
        )
    }

    public static func resolve(
        selectedLogicalPath: String?,
        propertiesProvider: (String) -> [String: String],
        bodyProvider: (String) -> String?,
        fallbackDirectory: String,
        homeDirectory: String = NSHomeDirectory(),
        directoryExists: (String) -> Bool = Self.defaultDirectoryExists
    ) -> String {
        if let selectedLogicalPath {
            for candidateLogicalPath in ancestorLogicalPaths(from: selectedLogicalPath) {
                let props = propertiesProvider(candidateLogicalPath)
                let lowerProps = Dictionary(
                    props.map { ($0.key.lowercased(), $0.value) },
                    uniquingKeysWith: { _, latest in latest }
                )
                for key in propertyKeys {
                    if let rawValue = lowerProps[key] {
                        let expanded = expandTilde(rawValue, homeDirectory: homeDirectory)
                        if !expanded.isEmpty, directoryExists(expanded) {
                            return expanded
                        }
                    }
                }
                if let body = bodyProvider(candidateLogicalPath),
                   let extracted = extractLocalRepositoryPath(from: body) {
                    let expanded = expandTilde(extracted, homeDirectory: homeDirectory)
                    if !expanded.isEmpty, directoryExists(expanded) {
                        return expanded
                    }
                }
            }
        }

        let expandedFallback = expandTilde(fallbackDirectory, homeDirectory: homeDirectory)
        if !expandedFallback.isEmpty, directoryExists(expandedFallback) {
            return expandedFallback
        }
        return homeDirectory
    }

    public static func defaultDirectoryExists(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
