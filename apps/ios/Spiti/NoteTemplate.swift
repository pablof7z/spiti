import Foundation
import NotesPeer

/// A free-text prompt variable declared in a `type: template` note's frontmatter `vars:`.
typealias TemplateVariable = TemplateVariableDefinition

extension TemplateVariableDefinition {
    var id: String { Self.identifier(for: name) ?? name }

    init(name: String, label: String? = nil) {
        self.init(name: name, label: label, defaultValue: nil)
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

    static func identifier(for name: String) -> String? {
        templateVariableIdentifier(name: name)
    }

    static func isValidName(_ raw: String) -> Bool {
        identifier(for: raw) != nil
    }
}

extension NoteDocument {
    private static let templateTargetTypeKey = normalizedKey("note_type")

    /// The optional type to set on an instantiated note.
    var templateTargetNoteType: String? {
        authoredUserProperties.first(where: { $0.id == Self.templateTargetTypeKey })?.value
    }

    var templateDefaultProperties: [AuthoredProperty] {
        authoredUserProperties.filter { $0.id != "type" && $0.id != Self.templateTargetTypeKey }
    }

    /// Ordered free-text variables, written as names or mappings with a label and default.
    var templateVariables: [TemplateVariable] {
        guard isTemplate else { return [] }
        return readAuthoredTemplateVariables()
    }

    func settingTemplateVariables(
        _ variables: [TemplateVariable],
        replacing previous: [TemplateVariable]
    ) throws -> String {
        guard isTemplate else { throw EditError.unavailable }
        guard templateVariables == previous else { throw EditError.templateVariablesChanged }
        return try writeAuthoredTemplateVariables(variables)
    }
}

/// Lightweight index summary of a `type: template` note in the workspace.
struct TemplateSummary: Equatable, Sendable {
    let logicalPath: CanonicalLogicalPath
    let displayPath: String
    let title: String
}

/// Context supplied to `TemplateRenderer` for placeholder substitution and property resolution.
struct TemplateRenderContext: Equatable, Sendable {
    let anchorDisplayName: String
    let anchorSlug: String
    let currentUserDisplayName: String
    let currentMemberReference: String?
    let propertyRegistry: PropertyRegistry
    let roster: HouseholdRoster?
    let now: Date
    let variables: [String: String]

    init(
        anchorDisplayName: String,
        anchorSlug: String,
        currentUserDisplayName: String,
        currentMemberReference: String? = nil,
        propertyRegistry: PropertyRegistry = .empty,
        roster: HouseholdRoster? = nil,
        now: Date = Date(),
        variables: [String: String] = [:]
    ) {
        self.anchorDisplayName = anchorDisplayName
        self.anchorSlug = anchorSlug
        self.currentUserDisplayName = currentUserDisplayName
        self.currentMemberReference = currentMemberReference
        self.propertyRegistry = propertyRegistry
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

struct TemplateOverrides: Equatable, Sendable {
    struct Property: Equatable, Sendable {
        let kind: NoteDocument.DraftProperty
        let value: String
    }

    var title: String? = nil
    var body: String? = nil
    var fallbackName: String? = nil
    var properties: [Property] = []
}

/// The authored content and prompt metadata captured together when a template is selected.
struct TemplateSnapshot: Equatable, Sendable {
    let body: String
    let variables: [TemplateVariable]
    let targetType: String?
    let icon: String?
    let defaultProperties: [NoteDocument.AuthoredProperty]

    init?(_ document: NoteDocument) {
        guard document.isTemplate else { return nil }
        body = document.body
        variables = document.templateVariables
        targetType = document.templateTargetNoteType
        icon = document.rawIconProperty
        defaultProperties = document.templateDefaultProperties
    }
}

/// Single rendering engine shared by standalone `type: template` notes and Path Quick Actions.
enum TemplateRenderer {
    private static func bindings(for context: TemplateRenderContext) -> TemplateBindings {
        TemplateBindings(builtIns: [
            "date": NoteDocument.formatISODate(context.now),
            "datetime": ISO8601DateFormatter().string(from: context.now),
            "parent": context.anchorDisplayName,
            "parent_slug": context.anchorSlug,
            "user": context.currentUserDisplayName,
        ], variables: context.variables)
    }

    static func substitutePlaceholders(
        _ raw: String,
        context: TemplateRenderContext,
        wholeValueMemberReference: String? = nil
    ) -> String {
        guard raw.contains("{{") else { return raw }
        return substituteTemplateText(source: raw, bindings: bindings(for: context), userReference: wholeValueMemberReference)
    }

    static func render(
        template: TemplateSnapshot?,
        overrides: TemplateOverrides?,
        fallbackName: String,
        context: TemplateRenderContext,
        titleOverride: String? = nil
    ) -> RenderedTemplateNote {
        let rendered = renderTemplateDraft(
            templateBody: template?.body, inlineBody: overrides?.body,
            titleOverride: titleOverride, actionTitle: overrides?.title, bindings: bindings(for: context)
        )
        var working = rendered.markdown

        if let template {
            if let targetType = template.targetType {
                working = applyConfiguredProperty(.documentType, raw: targetType, context: context, to: working)
            }
            if let icon = template.icon {
                working = applyConfiguredProperty(.icon, raw: icon, context: context, to: working)
            }
            for property in template.defaultProperties {
                working = applyConfiguredProperty(
                    .user(property.key), raw: property.value, authoredType: property.type, context: context, to: working
                )
            }
        }

        for property in overrides?.properties ?? [] {
            working = applyConfiguredProperty(property.kind, raw: property.value, context: context, to: working)
        }

        let slug = suggestedSlug(fallbackName: overrides?.fallbackName ?? fallbackName, renderedTitle: rendered.title)
        return RenderedTemplateNote(markdown: working, title: rendered.title, suggestedSlug: slug)
    }

    static func suggestedSlug(fallbackName: String, renderedTitle: String) -> String {
        let trimmedTitle = renderedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            let slug = WorkspacePath.slugify(trimmedTitle)
            if !slug.isEmpty { return slug }
        }
        let slug = WorkspacePath.slugify(fallbackName)
        return slug.isEmpty ? "note" : slug
    }

    private static func applyConfiguredProperty(
        _ property: NoteDocument.DraftProperty,
        raw: String,
        authoredType: PropertyType? = nil,
        context: TemplateRenderContext,
        to markdown: String
    ) -> String {
        let doc = NoteDocument(markdown)
        let source = authoredType == nil ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : raw
        let rendered = substitutePlaceholders(source, context: context)
        let value = authoredType == nil ? rendered.trimmingCharacters(in: .whitespacesAndNewlines) : rendered
        return (try? doc.settingDraftProperty(
            property, value: value, authoredType: authoredType, registry: context.propertyRegistry, roster: context.roster
        ) {
            guard let reference = context.currentMemberReference else { return value }
            return substitutePlaceholders(source, context: context, wholeValueMemberReference: reference)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }) ?? markdown
    }
}
