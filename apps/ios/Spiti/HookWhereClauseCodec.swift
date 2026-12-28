#if targetEnvironment(macCatalyst)
import Foundation
import SpitiPluginKit

/// Pure JSON codec for the hook rule editor's optional `where` filter expression.
enum HookWhereClauseCodec {
    static func format(_ value: CommandValue?) -> String {
        guard let value else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return text
    }

    static func parse(_ text: String) throws -> CommandValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded: CommandValue
        do {
            decoded = try JSONDecoder().decode(CommandValue.self, from: Data(trimmed.utf8))
        } catch {
            throw MacHooksClientError.invalidDraft("Where condition must be valid JSON.")
        }
        switch decoded {
        case .object, .array:
            return decoded
        default:
            throw MacHooksClientError.invalidDraft("Where condition must be a JSON object or array.")
        }
    }
}
#endif
