import CoreFoundation
import Foundation

/// A free-text prompt variable declared in a `type: template` note's frontmatter `vars:`.
struct TemplateVariable: Equatable, Hashable, Identifiable, Sendable {
    var name: String
    var label: String?
    var defaultValue: String?

    var id: String { name.lowercased() }

    init(name: String, label: String? = nil, defaultValue: String? = nil) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        let trimmedDefault = defaultValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaultValue = (trimmedDefault?.isEmpty == false) ? trimmedDefault : nil
    }

    var displayLabel: String {
        if let label, !label.isEmpty {
            return label
        }
        return name
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    static let namePattern = #"[\p{L}\p{M}\p{N}_-]+"#

    static func isValidName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: "\\A" + namePattern + "\\z", options: .regularExpression) != nil
    }

    static func deduplicated(_ variables: [TemplateVariable]) -> [TemplateVariable] {
        var seen: Set<String> = []
        var result: [TemplateVariable] = []
        for variable in variables {
            guard isValidName(variable.name) else { continue }
            let key = variable.id
            if seen.insert(key).inserted {
                result.append(variable)
            }
        }
        return result
    }
}

extension NoteDocument {
    static let templateVarsKey = "vars"

    private static func isTemplateTypeKey(_ id: String) -> Bool {
        id.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ") == "note type"
    }

    /// The optional type to set on an instantiated note.
    var templateTargetNoteType: String? {
        userProperties.first(where: { Self.isTemplateTypeKey($0.id) })?.value
    }

    var templateDefaultProperties: [Property] {
        userProperties.filter { $0.id != "type" && !Self.isTemplateTypeKey($0.id) }
    }

    /// Ordered free-text variables, written as names or mappings with a label and default.
    var templateVariables: [TemplateVariable] {
        guard let items = structuredYAMLValue(forKey: Self.templateVarsKey) as? [Any] else { return [] }
        let parsed: [TemplateVariable] = items.compactMap { item in
            if let name = item as? String { return TemplateVariable(name: name) }
            guard let fields = item as? [String: Any], let name = fields["name"] as? String else { return nil }
            return TemplateVariable(
                name: name,
                label: fields["label"] as? String,
                defaultValue: Self.scalarString(fields["default"])
            )
        }
        return TemplateVariable.deduplicated(parsed)
    }

    func settingTemplateVariables(_ variables: [TemplateVariable]) throws -> String {
        let cleaned = TemplateVariable.deduplicated(variables)
        guard !cleaned.isEmpty else {
            return try settingStructuredYAMLValue(nil, forKey: Self.templateVarsKey)
        }
        let yamlList: [Any] = cleaned.map { variable in
            if variable.label == nil && variable.defaultValue == nil {
                return variable.name
            }
            var entry: [String: Any] = ["name": variable.name]
            if let label = variable.label {
                entry["label"] = label
            }
            if let defaultValue = variable.defaultValue {
                entry["default"] = defaultValue
            }
            return entry
        }
        return try settingStructuredYAMLValue(yamlList, forKey: Self.templateVarsKey)
    }

    private static func scalarString(_ value: Any?) -> String? {
        switch value {
        case let str as String:
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        default:
            return nil
        }
    }
}

/// Lightweight index summary of a `type: template` note in the workspace.
struct TemplateSummary: Equatable, Hashable, Identifiable, Sendable {
    let logicalPath: CanonicalLogicalPath
    let title: String

    var id: CanonicalLogicalPath { logicalPath }
}

/// Context supplied to `TemplateRenderer` for placeholder substitution and property resolution.
struct TemplateRenderContext: Equatable, Sendable {
    let anchorDisplayName: String
    let anchorSlug: String
    let currentUserDisplayName: String
    let currentMemberReference: String?
    let roster: HouseholdRoster?
    let now: Date
    let variables: [String: String]

    init(
        anchorDisplayName: String,
        anchorSlug: String,
        currentUserDisplayName: String,
        currentMemberReference: String?,
        roster: HouseholdRoster? = nil,
        now: Date = Date(),
        variables: [String: String] = [:]
    ) {
        self.anchorDisplayName = anchorDisplayName
        self.anchorSlug = anchorSlug
        self.currentUserDisplayName = currentUserDisplayName
        self.currentMemberReference = currentMemberReference
        self.roster = roster
        self.now = now
        self.variables = variables
    }
}

struct RenderedTemplateNote: Equatable, Sendable {
    let markdown: String
    let title: String
    let suggestedSlug: String
}

/// Store-resolved template or Quick Action launch payload.
/// All `pathCatalog` lookups and template file reads happen inside `WorkspaceStore` before this value
/// crosses into `WorkspaceViews`.
struct TemplateLaunchRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let displayName: String
    let templateMarkdown: String?
    let variables: [TemplateVariable]
    let targetDirectory: String
    let anchorScopePath: CanonicalLogicalPath
    let titleOverride: String?
    let quickAction: PathQuickAction?
    let openMode: QuickActionOpenMode
    let sourcePaneID: UUID?

    init(
        id: UUID = UUID(),
        displayName: String,
        templateMarkdown: String?,
        variables: [TemplateVariable],
        targetDirectory: String,
        anchorScopePath: CanonicalLogicalPath,
        titleOverride: String? = nil,
        quickAction: PathQuickAction? = nil,
        openMode: QuickActionOpenMode = .currentPane,
        sourcePaneID: UUID? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.templateMarkdown = templateMarkdown
        self.variables = variables
        self.targetDirectory = targetDirectory
        self.anchorScopePath = anchorScopePath
        self.titleOverride = titleOverride
        self.quickAction = quickAction
        self.openMode = openMode
        self.sourcePaneID = sourcePaneID
    }
}

/// Single rendering engine shared by standalone `type: template` notes and Path Quick Actions.
enum TemplateRenderer {
    private static let placeholderRegex = try! NSRegularExpression(
        pattern: #"\{\{[ \t]*("# + TemplateVariable.namePattern + #")[ \t]*\}\}"#
    )

    /// Single-pass substitution of `{{var}}` and built-in `{{date}}`, `{{datetime}}`, `{{parent}}`,
    /// `{{parent_slug}}`, `{{user}}` placeholders so user values are never double-substituted.
    static func substitutePlaceholders(_ raw: String, context: TemplateRenderContext) -> String {
        guard raw.contains("{{") else { return raw }
        let builtIns: [String: String] = [
            "date": NoteDocument.formatISODate(context.now),
            "datetime": ISO8601DateFormatter().string(from: context.now),
            "parent": context.anchorDisplayName,
            "parent_slug": context.anchorSlug,
            "user": context.currentUserDisplayName,
        ]
        var customLower: [String: String] = [:]
        customLower.reserveCapacity(context.variables.count)
        for (key, value) in context.variables {
            customLower[key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = value
        }

        let ns = raw as NSString
        let matches = placeholderRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }

        var result = ""
        result.reserveCapacity(raw.count)
        var cursor = 0
        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            if let custom = customLower[name] {
                result += custom
            } else if let builtIn = builtIns[name] {
                result += builtIn
            } else {
                result += ns.substring(with: fullRange)
            }
            cursor = NSMaxRange(fullRange)
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    static func render(
        templateMarkdown: String?,
        quickAction: PathQuickAction?,
        fallbackName: String,
        context: TemplateRenderContext,
        titleOverride: String? = nil
    ) -> RenderedTemplateNote {
        let templateDoc = templateMarkdown.map { NoteDocument($0) }

        // 1. Determine raw body: prefer template body when present, otherwise Quick Action inline body.
        let rawBody: String = {
            if let templateDoc, templateDoc.canEditProperties {
                let substituted = substitutePlaceholders(templateDoc.body, context: context)
                if !substituted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return substituted
                }
            }
            if let inlineBody = quickAction?.bodyTemplate {
                return substitutePlaceholders(inlineBody, context: context)
            }
            return ""
        }()

        // 2. Determine title and split any existing leading H1 from body.
        let (bodyH1, bodyWithoutLeadingH1) = splitLeadingHeading(from: rawBody)
        let trimmedOverride = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitActionTitle = quickAction?.defaultTitle
            .map { substitutePlaceholders($0, context: context).trimmingCharacters(in: .whitespacesAndNewlines) }
        let finalTitle: String = {
            if let trimmedOverride, !trimmedOverride.isEmpty { return trimmedOverride }
            if let explicitActionTitle, !explicitActionTitle.isEmpty { return explicitActionTitle }
            if let bodyH1, !bodyH1.isEmpty { return bodyH1 }
            return ""
        }()

        let assembledBody: String = {
            let headingLine = finalTitle.isEmpty ? "# \n" : "# \(finalTitle)\n"
            let trimmedRest = bodyWithoutLeadingH1.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedRest.isEmpty {
                return headingLine
            }
            let leadingTrimmedRest = bodyWithoutLeadingH1.drop(while: { $0 == "\n" || $0 == "\r" })
            return headingLine + "\n" + String(leadingTrimmedRest) + (bodyWithoutLeadingH1.hasSuffix("\n") ? "" : "\n")
        }()

        var working = assembledBody

        // 3. Copy default properties from the template note (stripping `type: template`, `vars`, and `note_type`).
        if let templateDoc, templateDoc.canEditProperties {
            if let targetType = templateDoc.templateTargetNoteType {
                let substituted = substitutePlaceholders(targetType, context: context)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !substituted.isEmpty {
                    working = (try? NoteDocument(working).settingType(substituted)) ?? working
                }
            }
            if let iconVal = templateDoc.rawIconProperty, !iconVal.isEmpty {
                working = (try? NoteDocument(working).settingRawIconProperty(substitutePlaceholders(iconVal, context: context))) ?? working
            }
            for prop in templateDoc.templateDefaultProperties {
                let substituted = substitutePlaceholders(prop.value, context: context)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !substituted.isEmpty else { continue }
                working = applyConfiguredProperty(
                    key: prop.key,
                    value: substituted,
                    roster: nil,
                    to: working
                )
            }
        }

        // 4. Overlay Quick Action configured properties (overriding template defaults on matching keys).
        if let quickAction {
            for spec in quickAction.properties {
                let trimmedKey = spec.key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard QuickActionPropertySpec.isSupportedKey(trimmedKey),
                      let rawDefault = spec.defaultValue
                else {
                    continue
                }
                let resolvedValue = substitutePlaceholders(rawDefault, context: context)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !resolvedValue.isEmpty else { continue }
                working = applyConfiguredProperty(
                    key: trimmedKey,
                    value: resolvedValue,
                    roster: context.roster,
                    to: working
                )
            }
        }

        let slug = suggestedSlug(fallbackName: fallbackName, renderedTitle: finalTitle)
        return RenderedTemplateNote(markdown: working, title: finalTitle, suggestedSlug: slug)
    }

    static func suggestedSlug(fallbackName: String, renderedTitle: String) -> String {
        let trimmedTitle = renderedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            let slug = WorkspacePath.slugify(trimmedTitle)
            if !slug.isEmpty { return slug }
        }
        var trimmedName = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmedName.lowercased()
        for prefix in ["new ", "add ", "create "] where lower.hasPrefix(prefix) {
            let stripped = String(trimmedName.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                trimmedName = stripped
                break
            }
        }
        let slug = WorkspacePath.slugify(trimmedName)
        return slug.isEmpty ? "note" : slug
    }

    private static func applyConfiguredProperty(
        key: String,
        value: String,
        roster: HouseholdRoster?,
        to markdown: String
    ) -> String {
        guard !value.isEmpty else { return markdown }
        let normKey = NoteDocument.normalizedKey(key)
        if normKey == "type" {
            return (try? NoteDocument(markdown).settingType(value)) ?? markdown
        }
        if normKey == "icon" {
            return (try? NoteDocument(markdown).settingRawIconProperty(value)) ?? markdown
        }
        guard !PropertySchema.isSystemKey(key) else { return markdown }
        let resolvedValue = resolveMemberReference(value, roster: roster)
        let doc = NoteDocument(markdown)
        let existing = doc.propertyKey(matching: key)
        return (try? doc.settingProperty(key: existing ?? key, value: resolvedValue, renaming: existing)) ?? markdown
    }

    private static func resolveMemberReference(_ raw: String, roster: HouseholdRoster?) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let roster, !trimmed.isEmpty else { return trimmed }
        if let member = roster.member(for: trimmed) {
            return member.reference(in: roster)
        }
        if let match = roster.choices.first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
                || $0.choiceLabel(in: roster).caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            return match.reference(in: roster)
        }
        return trimmed
    }

    private static func splitLeadingHeading(from body: String) -> (heading: String?, rest: String) {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var firstNonEmptyIndex: Int?
        for (idx, line) in lines.enumerated() {
            if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                firstNonEmptyIndex = idx
                break
            }
        }
        guard let idx = firstNonEmptyIndex else {
            return (nil, "")
        }
        let firstLine = lines[idx].trimmingCharacters(in: .whitespaces)
        if firstLine == "#" {
            let restLines = Array(lines.dropFirst(idx + 1))
            return ("", restLines.joined(separator: "\n"))
        }
        if firstLine.hasPrefix("# ") {
            let heading = String(firstLine.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let restLines = Array(lines.dropFirst(idx + 1))
            return (heading, restLines.joined(separator: "\n"))
        }
        return (nil, body)
    }
}
