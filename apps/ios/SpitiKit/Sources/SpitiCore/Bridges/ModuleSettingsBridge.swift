import Foundation
import NotesPeer

/// Pure-Foundation bridge for group-synced module settings (`plugins.settings.<moduleID>`).
/// Runs an optimistic CAS retry loop over `LocalNotes.readModuleSettings` and
/// `LocalNotes.setModuleSettingsIfUnchanged` so concurrent sync/edits never lose updates
/// and zero Swift closures cross into Rust mutexes.
public enum ModuleSettingsBridge {
    private static let maxCASAttempts = 8

    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    public static func read<T: Decodable>(_ type: T.Type, moduleID: String, from notes: LocalNotes) -> T? {
        guard let raw = try? notes.readModuleSettings(moduleId: moduleID),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(type, from: Data(raw.utf8))
    }

    public static func mutate<T: Codable>(
        _ type: T.Type,
        moduleID: String,
        defaultValue: () -> T,
        mutate: (inout T) -> Void,
        in notes: LocalNotes
    ) throws {
        for _ in 0..<maxCASAttempts {
            let expectedJSON = try notes.readModuleSettings(moduleId: moduleID)
            var value: T
            if let expectedJSON, !expectedJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                value = try JSONDecoder().decode(type, from: Data(expectedJSON.utf8))
            } else {
                value = defaultValue()
            }
            mutate(&value)
            let encoded = try encoder.encode(value)
            let nextJSON = String(decoding: encoded, as: UTF8.self)
            let committed = try notes.setModuleSettingsIfUnchanged(
                moduleId: moduleID,
                expectedJson: expectedJSON,
                nextJson: nextJSON
            )
            if committed {
                return
            }
        }
        throw ModuleSettingsConflictError(moduleID: moduleID)
    }
}

private struct ModuleSettingsConflictError: LocalizedError {
    let moduleID: String
    var errorDescription: String? {
        "Could not save settings for '\(moduleID)' due to concurrent updates. Please try again."
    }
}
