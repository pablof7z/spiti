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
    /// Ordered free-text variables, written as names or mappings with a label and default.
    var templateVariables: [TemplateVariable] { templateSource?.variables ?? [] }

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
    let displayTitle: String
    let suggestedSlug: String
}

struct TemplateOverrides: Equatable, Sendable {
    var title: String? = nil
    var body: String? = nil
    var fallbackName: String? = nil
    var properties: [TemplateDraftProperty] = []
}

/// The authored content and prompt metadata captured together when a template is selected.
typealias TemplateSnapshot = NoteTemplateSource

extension NoteTemplateSource {
    init?(_ document: NoteDocument) {
        guard let template = document.templateSource else { return nil }
        self = template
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
            request: TemplateDraftRequest(
                template: template, inlineBody: overrides?.body,
                titleOverride: titleOverride, actionTitle: overrides?.title,
                fallbackName: overrides?.fallbackName ?? fallbackName, displayName: fallbackName,
                properties: overrides?.properties ?? []
            ),
            bindings: bindings(for: context),
            propertyContext: TemplatePropertyContext(
                input: NoteDocument.propertyInputContext(registry: context.propertyRegistry, roster: context.roster),
                currentMemberReference: context.currentMemberReference
            )
        )
        return RenderedTemplateNote(
            markdown: rendered.markdown, title: rendered.title, displayTitle: rendered.displayTitle, suggestedSlug: rendered.slug
        )
    }

    static func suggestedSlug(fallbackName: String, renderedTitle: String) -> String {
        suggestedNoteSlug(title: renderedTitle, fallbackName: fallbackName)
    }
}
