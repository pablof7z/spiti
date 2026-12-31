import Foundation
import NotesPeer

/// Parses and serializes `spiti-view` JSON payloads for both file-backed `type: view` notes
/// and inline `` ```spiti-view `` blocks, and resolves 1-level `extends` inheritance.
public enum ViewDocument {
    public static let fenceLanguage = "spiti-view"

    /// Canonical `spiti-view` JSON schema shared by standalone view notes and inline view blocks.
    public struct BlockPayload: Codable, Equatable, Sendable {
        public static let defaultLimit = 10
        public static let minLimit = 1
        public static let maxLimit = 100

        public var title: String?
        public var icon: String?
        public var extendsPath: String?
        public var filter: FilterGroup?

        public var sort: SortSpec?
        public var viewAs: ViewPresentation?
        public var notesLayout: NotesViewLayout?
        public var todoLayout: TodoViewLayout?
        public var calendarLayout: CalendarViewLayout?
        public var kanbanConfig: KanbanBoardConfig?
        public var showMatchingCount: Bool?
        public var showUnreadIndicator: Bool?
        public var rowProperties: [RowPropertyKey]?
        public var limit: Int?

        public init(
            title: String? = nil,
            icon: String? = nil,
            extendsPath: String? = nil,
            filter: FilterGroup? = nil,

            sort: SortSpec? = nil,
            viewAs: ViewPresentation? = nil,
            notesLayout: NotesViewLayout? = nil,
            todoLayout: TodoViewLayout? = nil,
            calendarLayout: CalendarViewLayout? = nil,
            kanbanConfig: KanbanBoardConfig? = nil,
            showMatchingCount: Bool? = nil,
            showUnreadIndicator: Bool? = nil,
            rowProperties: [RowPropertyKey]? = nil,
            limit: Int? = nil
        ) {
            self.title = Self.trimmedNonEmpty(title)
            self.icon = Self.trimmedNonEmpty(icon)
            self.extendsPath = Self.trimmedNonEmpty(extendsPath)
            self.filter = filter

            self.sort = sort
            self.viewAs = viewAs
            self.notesLayout = notesLayout
            self.todoLayout = todoLayout
            self.calendarLayout = calendarLayout
            self.kanbanConfig = kanbanConfig
            self.showMatchingCount = showMatchingCount
            self.showUnreadIndicator = showUnreadIndicator
            self.rowProperties = RowPropertyKey.unique(rowProperties)
            self.limit = limit
        }

        public init(from view: WorkspaceView) {
            self.init(
                extendsPath: view.extendsPath,
                filter: view.filter,

                sort: view.sort,
                viewAs: view.viewAs,
                notesLayout: view.notesLayout,
                todoLayout: view.todoLayout,
                calendarLayout: view.calendarLayout,
                kanbanConfig: view.kanbanConfig,
                showMatchingCount: view.showMatchingCount,
                showUnreadIndicator: view.showUnreadIndicator,
                rowProperties: view.rowProperties
            )
        }

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case title, icon
            case extendsPath = "extends"
            case filter = "where"
            case retiredArchiveMode = "archived"
            case sort, viewAs, notesLayout, todoLayout, calendarLayout, kanbanConfig
            case showMatchingCount, showUnreadIndicator, rowProperties
            case limit
        }

        public func resolvedSort(inheriting base: SortSpec) -> SortSpec {
            let ordered = sort ?? base
            return SortSpec(clauses: ordered.clauses, limit: limit ?? ordered.limit)
        }

        private static func trimmedNonEmpty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        public init(from decoder: Decoder) throws {
            let allowsRetiredArchiveOption = decoder.userInfo[.allowRetiredViewOptions] as? Bool == true
            let keys = CodingKeys.allCases.filter { allowsRetiredArchiveOption || $0 != .retiredArchiveMode }
            try decoder.rejectUnknownViewFields(keys.map(\.stringValue))
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let retiredMode = try c.decodeIfPresent(String.self, forKey: .retiredArchiveMode),
               !["include", "exclude"].contains(retiredMode.lowercased()) {
                throw ViewQueryError.invalid("This View uses an unsupported archived mode. Open archived notes by exact path.")
            }
            title = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .title))
            icon = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .icon))
            extendsPath = Self.trimmedNonEmpty(try c.decodeIfPresent(String.self, forKey: .extendsPath))
            if let node = try c.decodeIfPresent(FilterNode.self, forKey: .filter) {
                switch node {
                case .group(let group):
                    filter = group
                case .rule(let rule):
                    filter = FilterGroup(id: "where", children: [.rule(rule)])
                }
            } else {
                filter = nil
            }

            sort = try c.decodeIfPresent(SortSpec.self, forKey: .sort)
            viewAs = try c.decodeIfPresent(ViewPresentation.self, forKey: .viewAs)
            notesLayout = try c.decodeIfPresent(NotesViewLayout.self, forKey: .notesLayout)
            todoLayout = try c.decodeIfPresent(TodoViewLayout.self, forKey: .todoLayout)
            calendarLayout = try c.decodeIfPresent(CalendarViewLayout.self, forKey: .calendarLayout)
            kanbanConfig = try c.decodeIfPresent(KanbanBoardConfig.self, forKey: .kanbanConfig)
            showMatchingCount = try c.decodeIfPresent(Bool.self, forKey: .showMatchingCount)
            showUnreadIndicator = try c.decodeIfPresent(Bool.self, forKey: .showUnreadIndicator)
            rowProperties = try RowPropertyKey.unique(c.decodeIfPresent([RowPropertyKey].self, forKey: .rowProperties))
            limit = try SortSpec.validatedLimit(c.decodeIfPresent(Int.self, forKey: .limit))
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if let title = Self.trimmedNonEmpty(title) {
                try c.encode(title, forKey: .title)
            }
            if let icon = Self.trimmedNonEmpty(icon) {
                try c.encode(icon, forKey: .icon)
            }
            if let extendsPath = Self.trimmedNonEmpty(extendsPath) {
                try c.encode(extendsPath, forKey: .extendsPath)
            }
            if let filter, !filter.children.isEmpty {
                try c.encode(filter, forKey: .filter)
            }

            try c.encodeIfPresent(sort, forKey: .sort)
            try c.encodeIfPresent(viewAs, forKey: .viewAs)
            try c.encodeIfPresent(notesLayout, forKey: .notesLayout)
            try c.encodeIfPresent(todoLayout, forKey: .todoLayout)
            try c.encodeIfPresent(calendarLayout, forKey: .calendarLayout)
            try c.encodeIfPresent(kanbanConfig, forKey: .kanbanConfig)
            try c.encodeIfPresent(showMatchingCount, forKey: .showMatchingCount)
            try c.encodeIfPresent(showUnreadIndicator, forKey: .showUnreadIndicator)
            try c.encodeIfPresent(rowProperties, forKey: .rowProperties)
            if let limit {
                try c.encode(Self.clampedLimit(limit), forKey: .limit)
            }
        }

        public static func clampedLimit(_ raw: Int) -> Int {
            min(max(raw, minLimit), maxLimit)
        }

        public var effectiveLimit: Int {
            Self.clampedLimit(limit ?? Self.defaultLimit)
        }

        public var hasMeaningfulConfiguration: Bool {
            extendsPath != nil
                || viewAs != nil
                || (filter != nil && !(filter?.children.isEmpty ?? true))
                || todoLayout != nil
                || notesLayout != nil
                || rowProperties != nil
                || calendarLayout != nil
                || kanbanConfig != nil
                || sort != nil
                || title != nil
        }
    }

    public enum BaseLookupResult {
        case none
        case found(WorkspaceView)
        case unresolvedBase(missingPath: String)
        case chainedExtensionNotAllowed(basePath: String)
    }

    public static func resolveBase(
        extendsPath: String?,
        hostPath: String? = nil,
        lookupView: (String) -> WorkspaceView?,
        resolveRelativePath: ((String, String) -> String?)? = nil
    ) -> BaseLookupResult {
        guard let rawExtends = extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawExtends.isEmpty else {
            return .none
        }
        let normalizedExtends = WorkspacePath.normalize(rawExtends) ?? rawExtends
        let base: WorkspaceView?
        if let direct = lookupView(rawExtends) ?? (normalizedExtends != rawExtends ? lookupView(normalizedExtends) : nil) {
            base = direct
        } else if let hostPath,
                  let rel = resolveRelativePath?(rawExtends, hostPath),
                  let relativeBase = lookupView(rel) {
            base = relativeBase
        } else {
            base = nil
        }
        guard let base else {
            return .unresolvedBase(missingPath: normalizedExtends)
        }
        if let chained = base.extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines), !chained.isEmpty {
            return .chainedExtensionNotAllowed(basePath: base.id)
        }
        return .found(base)
    }

    public static func merge(
        base: WorkspaceView,
        override payload: BlockPayload,
        id: String,
        fallbackTitle: String? = nil,
        fallbackIcon: String? = nil,
        inheritBaseIcon: Bool = true,
        showUnreadIndicator: Bool? = nil
    ) -> WorkspaceView {
        WorkspaceView(
            id: id,
            title: (payload.title?.isEmpty == false ? payload.title! : (fallbackTitle ?? base.title)),
            icon: payload.icon ?? fallbackIcon ?? (inheritBaseIcon ? base.icon : nil),
            extendsPath: base.id,
            filter: conjoin(base.filter, payload.filter ?? FilterGroup(id: "where")),

            sort: payload.resolvedSort(inheriting: base.sort),
            viewAs: payload.viewAs ?? base.viewAs,
            notesLayout: payload.notesLayout ?? base.notesLayout,
            todoLayout: payload.todoLayout ?? base.todoLayout,
            calendarLayout: payload.calendarLayout ?? base.calendarLayout,
            kanbanConfig: payload.kanbanConfig ?? base.kanbanConfig,
            showMatchingCount: payload.showMatchingCount ?? base.showMatchingCount,
            showUnreadIndicator: showUnreadIndicator ?? payload.showUnreadIndicator ?? base.showUnreadIndicator,
            rowProperties: payload.rowProperties ?? base.rowProperties
        )
    }

    public static func extractViewBlockJSON(from body: String) -> String? {
        readFencedMarkdownBody(markdown: body, language: fenceLanguage)
    }

    public static func parse(path: String, markdown: String) -> WorkspaceView? {
        try? ViewEngineBridge.parseViewDocument(path: path, markdown: markdown, strict: false)
    }

    public static func executionSourceView(path: String, markdown: String) throws -> WorkspaceView {
        try ViewEngineBridge.parseViewDocument(path: path, markdown: markdown, strict: true)
    }

    public static func bindRelativePaths(_ filter: FilterGroup, directory: CanonicalLogicalPath?) throws -> FilterGroup {
        func bind(_ group: FilterGroup) throws -> FilterGroup {
            var bound = group
            bound.children = try group.children.map { node in
                switch node {
                case .group(let nested):
                    return try .group(bind(nested))
                case .rule(var rule):
                    guard rule.field == .path else { return node }
                    switch rule.value {
                    case .string(let value):
                        rule.value = try .string(WorkspacePath.bindFilterPath(value, directory: directory))
                    case .stringList(let values):
                        rule.value = try .stringList(values.map {
                            try WorkspacePath.bindFilterPath($0, directory: directory)
                        })
                    case .boundedPaths(let bounded):
                        let paths = try bounded.paths.map {
                            try WorkspacePath.bindFilterPath($0, directory: directory)
                        }
                        rule.value = .boundedPaths(BoundedPathFilter(paths: paths, maxDepth: bounded.maxDepth))
                    case .date, .none:
                        break
                    }
                    return .rule(rule)
                }
            }
            return bound
        }
        return try bind(filter)
    }

    public static func decodeExecutionPayload(_ data: Data) throws -> BlockPayload {
        let decoder = JSONDecoder()
        decoder.userInfo[.requireCanonicalViewQuery] = true
        decoder.userInfo[.allowRetiredViewOptions] = true
        return try decoder.decode(BlockPayload.self, from: data)
    }

    public static func serialize(_ view: WorkspaceView, existingMarkdown: String? = nil) -> String {
        (try? ViewEngineBridge.serializeViewDocument(view, existingMarkdown: existingMarkdown)) ?? ""
    }

    public static func conjoin(_ base: FilterGroup, _ overlay: FilterGroup) -> FilterGroup {
        let baseEmpty = base.children.isEmpty
        let overlayEmpty = overlay.children.isEmpty
        if baseEmpty && overlayEmpty { return FilterGroup(id: "resolved-where", match: .all, children: []) }
        if baseEmpty { return overlay }
        if overlayEmpty { return base }

        var children: [FilterNode] = []
        if base.match == .all {
            children.append(contentsOf: base.children)
        } else {
            children.append(.group(base))
        }
        if overlay.match == .all {
            children.append(contentsOf: overlay.children)
        } else {
            children.append(.group(overlay))
        }
        return FilterGroup(id: "resolved-where", match: .all, children: children)
    }
}

// MARK: - Inline View Block Spec & Parser

/// Declarative specification for an embedded `` ```spiti-view `` fenced block inside a note.
/// Shares the single canonical `ViewDocument.BlockPayload` schema and `extends` inheritance logic.
public typealias InlineViewBlockSpec = ViewDocument.BlockPayload

public enum InlineViewResolution: Equatable {
    case resolved(view: WorkspaceView, baseViewPath: String?, hasInlineOverrides: Bool)
    case unresolvedBase(missingPath: String)
    case chainedExtensionNotAllowed(basePath: String)
}

public extension InlineViewBlockSpec {
    func resolve(
        hostPath: String,
        lookupView: (String) -> WorkspaceView?,
        resolveRelativePath: ((String, String) -> String?)? = nil
    ) -> InlineViewResolution {
        let resolvedID = "\(hostPath)#inline-view"
        switch ViewDocument.resolveBase(
            extendsPath: extendsPath,
            hostPath: hostPath,
            lookupView: lookupView,
            resolveRelativePath: resolveRelativePath
        ) {
        case .unresolvedBase(let missingPath):
            return .unresolvedBase(missingPath: missingPath)
        case .chainedExtensionNotAllowed(let basePath):
            return .chainedExtensionNotAllowed(basePath: basePath)
        case .found(let base):
            let resolvedLimit = self.limit.map(InlineViewBlockSpec.clampedLimit)
                ?? self.sort?.limit
                ?? base.sort.limit
                ?? InlineViewBlockSpec.defaultLimit
            var merged = ViewDocument.merge(
                base: base,
                override: self,
                id: resolvedID,
                showUnreadIndicator: false
            )
            merged.sort = merged.sort.withLimit(resolvedLimit)
            let hasOverrides = !(filter?.children.isEmpty ?? true)
                || (sort != nil && merged.sort != base.sort)
                || (viewAs != nil && merged.viewAs != base.viewAs)
                || (todoLayout != nil && merged.todoLayout != base.todoLayout)
                || (notesLayout != nil && merged.notesLayout != base.notesLayout)
                || (rowProperties != nil && merged.rowProperties != base.rowProperties)
                || (calendarLayout != nil && merged.calendarLayout != base.calendarLayout)
            return .resolved(
                view: merged,
                baseViewPath: base.id,
                hasInlineOverrides: hasOverrides
            )
        case .none:
            let resolvedPresentation = viewAs ?? (todoLayout != nil ? .todos : .notes)
            let defaultTitle = resolvedPresentation == .todos ? "Todos" : resolvedPresentation.label
            let resolvedLimit = self.limit.map(InlineViewBlockSpec.clampedLimit)
                ?? self.sort?.limit
                ?? InlineViewBlockSpec.defaultLimit
            let standalone = WorkspaceView(
                id: resolvedID,
                title: (title?.isEmpty == false ? title! : defaultTitle),
                icon: icon,
                extendsPath: nil,
                filter: filter ?? FilterGroup(id: "where"),
                sort: (sort ?? .defaultRecent).withLimit(resolvedLimit),
                viewAs: resolvedPresentation,
                notesLayout: notesLayout ?? .list,
                todoLayout: todoLayout ?? .nested,
                calendarLayout: calendarLayout ?? .month,
                kanbanConfig: kanbanConfig,
                showMatchingCount: true,
                showUnreadIndicator: false,
                rowProperties: rowProperties
            )
            return .resolved(
                view: standalone,
                baseViewPath: nil,
                hasInlineOverrides: true
            )
        }
    }
}

public enum InlineViewBlockParser {
    public static func parse(_ code: String) -> InlineViewBlockSpec? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
              let data = trimmed.data(using: .utf8),
              let spec = try? ViewDocument.decodeExecutionPayload(data),
              spec.hasMeaningfulConfiguration else {
            return nil
        }
        return spec
    }

    public static func serialize(_ spec: InlineViewBlockSpec) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(spec),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
