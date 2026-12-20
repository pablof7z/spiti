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
    var title: String? = nil
    var body: String? = nil
    var fallbackName: String? = nil
    var properties: [TemplateDraftProperty] = []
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
        TemplateBindings(
            anchorTitle: context.anchorDisplayName,
            anchorSlug: context.anchorSlug,
            userName: context.currentUserDisplayName,
            unixSeconds: Int64(context.now.timeIntervalSince1970.rounded(.down)),
            utcOffsetSeconds: Int32(TimeZone.current.secondsFromGMT(for: context.now)),
            variables: context.variables
        )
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
        var properties: [TemplateDraftProperty] = []
        if let template {
            if let type = template.targetType {
                properties.append(TemplateDraftProperty(key: "type", value: type, authoredType: nil))
            }
            if let icon = template.icon {
                properties.append(TemplateDraftProperty(key: "icon", value: icon, authoredType: nil))
            }
            properties += template.defaultProperties.map {
                TemplateDraftProperty(key: $0.key, value: $0.value, authoredType: $0.scalar.propertyType)
            }
        }
        properties += overrides?.properties ?? []
        let members = context.roster.map { roster in
            roster.choices.map {
                TemplateMemberChoice(name: $0.name, label: $0.choiceLabel(in: roster), reference: $0.reference(in: roster))
            }
        } ?? []
        let working = applyTemplateDraftProperties(
            markdown: rendered.markdown, properties: properties, bindings: bindings(for: context),
            context: TemplatePropertyContext(
                registry: context.propertyRegistry.wireMap, members: members,
                currentMemberReference: context.currentMemberReference
            ),
            templateBacked: template != nil
        )

        let slug = suggestedSlug(fallbackName: overrides?.fallbackName ?? fallbackName, renderedTitle: rendered.title)
        return RenderedTemplateNote(markdown: working, title: rendered.title, suggestedSlug: slug)
    }

    static func suggestedSlug(fallbackName: String, renderedTitle: String) -> String {
        WorkspacePath.slugify(templateDraftName(renderedTitle: renderedTitle, fallbackName: fallbackName))
    }
}
