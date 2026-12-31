import Foundation

public enum ContactMessagingURL {
    public static func normalizedPhone(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for ch in trimmed {
            if ch.isNumber {
                result.append(ch)
            } else if ch == "+" && result.isEmpty {
                result.append(ch)
            }
        }
        return result
    }

    public static func call(phone: String) -> URL? {
        let normalized = normalizedPhone(phone)
        guard normalized.contains(where: \.isNumber) else { return nil }
        return URL(string: "tel:\(normalized)")
    }

    public static func whatsApp(phone: String) -> URL? {
        let digits = normalizedPhone(phone).filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return URL(string: "https://wa.me/\(digits)")
    }

    public static func viber(phone: String) -> URL? {
        let normalized = normalizedPhone(phone)
        guard normalized.contains(where: \.isNumber) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = normalized.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "viber://chat?number=\(encoded)")
    }

    public static func sms(phone: String) -> URL? {
        let normalized = normalizedPhone(phone)
        guard normalized.contains(where: \.isNumber) else { return nil }
        return URL(string: "sms:\(normalized)")
    }

    public static func email(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("@") else { return nil }
        return URL(string: "mailto:\(trimmed)")
    }

    public static func maps(address raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "https://maps.apple.com/?q=\(encoded)")
    }

    public static func web(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return WorkspacePath.webURL(from: trimmed)
        }
        // Reject explicit non-web schemes (e.g. file:, spiti:, mailto:, tel:, sms:, javascript:)
        if let colon = trimmed.firstIndex(of: ":"),
           trimmed[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) {
            return nil
        }
        if trimmed.contains(".") && !trimmed.contains(" ") {
            return WorkspacePath.webURL(from: "https://\(trimmed)")
        }
        return nil
    }
}
