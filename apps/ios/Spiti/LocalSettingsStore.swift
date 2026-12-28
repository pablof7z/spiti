import Foundation

struct LocalSettingsStore {
    let storageDirectory: URL
    let fileURL: URL

    init(storageDirectory: URL) {
        self.storageDirectory = storageDirectory
        self.fileURL = storageDirectory.appendingPathComponent("local-settings.json")
    }

    func load() -> LocalSettingsDocument {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(LocalSettingsDocument.self, from: data)
        else {
            return LocalSettingsDocument()
        }
        return decoded
    }

    func save(_ document: LocalSettingsDocument) throws {
        try FileManager.default.createDirectory(
            at: storageDirectory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}
