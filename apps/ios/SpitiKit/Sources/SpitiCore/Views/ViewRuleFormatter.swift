import Foundation

/// Formats filter rules and groups into natural English phrases for pills and live previews.
public enum ViewRuleFormatter {
    public static func englishPhrase(for rule: FilterRule, roster: HouseholdRoster?) -> String {
        let isNegated = rule.op.isNegated

        switch rule.field {
        case .tags:
            if rule.op == .isEmpty { return "Untagged" }
            if rule.op == .exists { return "Any tag" }
            let tags = rule.value.listValue.map { "#\($0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))" }
            guard !tags.isEmpty else { return isNegated ? "Not tagged" : "Any tag" }
            let joined = joinWithOr(tags)
            return isNegated ? "Not tagged \(joined)" : "Tagged \(joined)"

        case .mentions:
            if rule.op == .isEmpty { return "No mentions" }
            if rule.op == .exists { return "Any mention" }
            let people = rule.value.listValue.map { displayAssigneeName($0, roster: roster) }
            guard !people.isEmpty else { return isNegated ? "No mentions" : "Any mention" }
            let joined = joinWithOr(people)
            return isNegated ? "Doesn't mention \(joined)" : "Mentions \(joined)"

        case .type:
            let labels = rule.value.listValue.map { displayTypeName($0) }
            guard !labels.isEmpty else { return "All types" }
            let joined = joinWithOr(labels)
            return isNegated ? "Not \(joined)" : joined.prefix(1).uppercased() + joined.dropFirst()

        case .status:
            let statuses = rule.value.listValue.map { displayStatusName($0) }
            if isNegated && rule.value.listValue.map({ $0.lowercased() }) == ["done"] {
                return "Open"
            }
            guard !statuses.isEmpty else { return "Any status" }
            let joined = joinWithOr(statuses)
            return isNegated ? "Not \(joined)" : joined.prefix(1).uppercased() + joined.dropFirst()

        case .path:
            let paths = rule.value.listValue
            guard !paths.isEmpty else { return "Anywhere" }
            let joined = joinWithOr(paths)
            let prefix = isNegated ? "Not in \(joined)" : "In \(joined)"
            if case .boundedPaths(let filter) = rule.value {
                return "\(prefix) · \(filter.depthLabel)"
            }
            return prefix

        case .text:
            let query = rule.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return isNegated ? "Doesn't contain text" : "Contains text" }
            return isNegated ? "Doesn't contain \"\(query)\"" : "Contains \"\(query)\""

        case .presence:
            return rule.op == .isEmpty ? "No active presence" : "Has active presence"

        case .createdAt, .updatedAt, .lastPresence:
            let fieldName: String = switch rule.field {
            case .createdAt: "Created"
            case .updatedAt: "Updated"
            case .lastPresence: "Last presence"
            default: rule.field.label
            }
            if rule.op == .exists { return "Has \(fieldName.lowercased()) date" }
            if rule.op == .isEmpty { return "No \(fieldName.lowercased()) date" }
            if case .date(let d) = rule.value {
                switch d {
                case .preset(let preset):
                    return datePresetPhrase(field: rule.field, fieldName: fieldName, preset: preset, isNegated: isNegated)
                case .window(let window):
                    return dateWindowPhrase(fieldName: fieldName, window: window, isNegated: isNegated)
                case .relativeDays, .relative:
                    let when = d.displayLabel.lowercased()
                    return "\(fieldName) \(rule.op.dateLabel) \(when)"
                case .absolute(let iso):
                    return "\(fieldName) \(rule.op.dateLabel) \(iso)"
                }
            }
            return "\(fieldName) \(rule.op.dateLabel) \(rule.value.stringValue)"

        case .property(let key):
            if rule.op == .exists { return "\(key) is set" }
            if rule.op == .isEmpty { return "\(key) is empty" }
            if case .date(let d) = rule.value {
                switch d {
                case .preset(let preset):
                    return datePresetPhrase(field: rule.field, fieldName: key, preset: preset, isNegated: isNegated)
                case .window(let window):
                    return dateWindowPhrase(fieldName: key, window: window, isNegated: isNegated)
                case .relativeDays, .relative:
                    return "\(key) \(rule.op.dateLabel) \(d.displayLabel.lowercased())"
                case .absolute(let iso):
                    return "\(key) \(rule.op.dateLabel) \(iso)"
                }
            }
            let values = rule.value.listValue
                .map { raw -> String in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.lowercased() == ViewAssigneeToken.currentUser {
                        return "current user"
                    }
                    return trimmed
                }
                .filter { !$0.isEmpty }
            if !values.isEmpty {
                let joined = joinWithOr(values)
                if isNegated { return "\(key) is not \(joined)" }
                if rule.op == .equals || rule.op == .inList { return "\(key) is \(joined)" }
            }
            return "\(key) \(rule.op.label) \(rule.value.stringValue)"
        }
    }

    public static func englishSummary(for group: FilterGroup, query: String = "", roster: HouseholdRoster?) -> String {
        var parts: [String] = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            parts.append("\"\(trimmed)\"")
        }
        let connector = group.match == .all ? " and " : " or "
        let groupPhrases = group.children.compactMap { node -> String? in
            switch node {
            case .rule(let r):
                return englishPhrase(for: r, roster: roster)
            case .group(let sub):
                let inner = englishSummary(for: sub, roster: roster)
                return inner.isEmpty ? nil : "(\(inner))"
            }
        }
        if !groupPhrases.isEmpty {
            parts.append(groupPhrases.joined(separator: connector))
        }
        return parts.joined(separator: " and ")
    }

    private static func datePresetPhrase(
        field: FilterField,
        fieldName: String,
        preset: DateFilterPreset,
        isNegated: Bool
    ) -> String {
        switch preset {
        case .overdue:
            return isNegated ? "Not overdue" : "Overdue"
        case .today:
            return isNegated ? "Not \(fieldName.lowercased()) today" : "\(fieldName) today"
        case .next7Days, .past7Days:
            if let window = preset.dateWindow {
                return dateWindowPhrase(fieldName: fieldName, window: window, isNegated: isNegated)
            }
            return preset.label
        case .hasDate:
            return isNegated ? "No date" : "Has a date"
        }
    }

    private static func dateWindowPhrase(fieldName: String, window: RelativeDateWindow, isNegated: Bool) -> String {
        let prefix = isNegated ? "Not \(fieldName.lowercased())" : fieldName
        return "\(prefix) in the \(window.label.lowercased())"
    }

    private static func joinWithOr(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) or \(items[1])"
        default:
            let head = items.dropLast().joined(separator: ", ")
            return "\(head), or \(items.last!)"
        }
    }

    private static func displayAssigneeName(_ token: String, roster: HouseholdRoster?) -> String {
        let lower = token.lowercased()
        if lower == ViewAssigneeToken.currentUser || lower == "me" { return "current user" }
        if let uuid = UUID(uuidString: token),
           let member = roster?.members.first(where: { $0.id == uuid }) {
            return member.name
        }
        return token
    }

    private static func displayTypeName(_ token: String) -> String {
        FilterTypeChoice.parse(token)?.phraseLabel ?? token
    }

    private static func displayStatusName(_ token: String) -> String {
        FilterStatusChoice.parse(token)?.phraseLabel ?? token.lowercased()
    }
}
