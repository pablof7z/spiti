import Foundation
import NotesPeer

/// A free-text prompt variable declared in a `type: template` note's frontmatter `vars:`.
public typealias TemplateVariable = TemplateVariableDefinition

public extension TemplateVariableDefinition {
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

public extension NoteDocument {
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
public struct TemplateSummary: Equatable, Sendable {
    public let logicalPath: CanonicalLogicalPath
    public let displayPath: String
    public let title: String

    public init(
        logicalPath: CanonicalLogicalPath,
        displayPath: String,
        title: String
    ) {
        self.logicalPath = logicalPath
        self.displayPath = displayPath
        self.title = title
    }
}

/// Context supplied to `TemplateRenderer` for placeholder substitution and property resolution.
public struct TemplateRenderContext: Equatable, Sendable {
    public let anchorDisplayName: String
    public let anchorSlug: String
    public let currentUserDisplayName: String
    public let currentMemberReference: String?
    public let propertyRegistry: PropertyRegistry
    public let roster: HouseholdRoster?
    public let now: Date
    public let variables: [String: String]

    public init(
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

public struct RenderedTemplateNote: Equatable, Sendable {
    public let markdown: String
    public let title: String
    public let suggestedSlug: String

    public init(
        markdown: String,
        title: String,
        suggestedSlug: String
    ) {
        self.markdown = markdown
        self.title = title
        self.suggestedSlug = suggestedSlug
    }
}

/// The authored content and prompt metadata captured together when a template is selected.
public typealias TemplateSnapshot = NoteTemplateSource

public extension NoteTemplateSource {
    init?(_ document: NoteDocument) {
        guard let template = document.templateSource else { return nil }
        self = template
    }
}

/// Single rendering engine for `type: template` notes.
public enum TemplateRenderer {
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

    public static func substitutePlaceholders(
        _ raw: String,
        context: TemplateRenderContext,
        wholeValueMemberReference: String? = nil
    ) -> String {
        guard raw.contains("{{") else { return raw }
        return substituteTemplateText(source: raw, bindings: bindings(for: context), userReference: wholeValueMemberReference)
    }

    public static func render(
        template: TemplateSnapshot?,
        fallbackName: String,
        context: TemplateRenderContext,
        titleOverride: String? = nil
    ) -> RenderedTemplateNote {
        let rendered = renderTemplateDraft(
            request: TemplateDraftRequest(
                template: template,
                titleOverride: titleOverride,
                fallbackName: fallbackName
            ),
            bindings: bindings(for: context),
            propertyContext: TemplatePropertyContext(
                input: NoteDocument.propertyInputContext(registry: context.propertyRegistry, roster: context.roster),
                currentMemberReference: context.currentMemberReference
            )
        )
        return RenderedTemplateNote(
            markdown: rendered.markdown, title: rendered.title, suggestedSlug: rendered.slug
        )
    }
}
