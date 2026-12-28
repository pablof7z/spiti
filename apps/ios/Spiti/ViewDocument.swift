import Foundation
import NotesPeer

/// Parses and serializes `spiti-view` JSON payloads for both file-backed `type: view` notes
/// and inline `` ```spiti-view `` blocks, and resolves 1-level `extends` inheritance.
enum ViewDocument {
    static let fenceLanguage = "spiti-view"

    /// Canonical `spiti-view` JSON schema shared by standalone view notes and inline view blocks.
    struct BlockPayload: Codable, Equatable, Sendable {
        static let defaultLimit = 10
        static let minLimit = 1
        static let maxLimit = 100

        var title: String?
        var icon: String?
        var extendsPath: String?
        var filter: FilterGroup?

        var sort: SortSpec?
        var viewAs: ViewPresentation?
        var notesLayout: NotesViewLayout?
        var todoLayout: TodoViewLayout?
        var calendarLayout: CalendarViewLayout?
        var kanbanConfig: KanbanBoardConfig?
        var showMatchingCount: Bool?
        var showUnreadIndicator: Bool?
        var rowProperties: [RowPropertyKey]?
        var limit: Int?

        init(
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

        init(from view: WorkspaceView) {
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

        func resolvedSort(inheriting base: SortSpec) -> SortSpec {
            let ordered = sort ?? base
            return SortSpec(clauses: ordered.clauses, limit: limit ?? ordered.limit)
        }

        private static func trimmedNonEmpty(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        init(from decoder: Decoder) throws {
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

        func encode(to encoder: Encoder) throws {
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

        static func clampedLimit(_ raw: Int) -> Int {
            min(max(raw, minLimit), maxLimit)
        }

        var effectiveLimit: Int {
            Self.clampedLimit(limit ?? Self.defaultLimit)
        }

        var hasMeaningfulConfiguration: Bool {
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

    enum BaseLookupResult {
        case none
        case found(WorkspaceView)
        case unresolvedBase(missingPath: String)
        case chainedExtensionNotAllowed(basePath: String)
    }

    static func resolveBase(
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

    static func merge(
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

    static func extractViewBlockJSON(from body: String) -> String? {
        readFencedMarkdownBody(markdown: body, language: fenceLanguage)
    }

    static func parse(path: String, markdown: String) -> WorkspaceView? {
        let doc = NoteDocument(markdown)
        guard doc.isView else { return nil }
        let noteSummary = NoteSummary(text: doc.body, pending: false, blocked: false, showsApproval: false)
        let fallbackTitle = WorkspacePath.displayName(for: path)
        let title = noteSummary.isUntitled ? fallbackTitle : noteSummary.title
        let icon = doc.rawIconProperty

        guard let json = extractViewBlockJSON(from: doc.body),
              let data = json.data(using: .utf8),
              let payload = try? JSONDecoder().decode(BlockPayload.self, from: data) else {
            return WorkspaceView(id: path, title: title, icon: icon, filter: FilterGroup(id: "where"))
        }

        return materialize(payload, path: path, title: title, icon: icon)
    }

    /// Execution keeps absent overrides distinct from presentation defaults and rejects
    /// malformed definitions. The editor's parse path can still open them for repair.
    static func executionView(
        path: String,
        markdown: String,
        directory: CanonicalLogicalPath?,
        lookup: (String) -> (path: String, markdown: String, directory: CanonicalLogicalPath?)?
    ) throws -> WorkspaceView {
        let (decoded, title, icon) = try executionDefinition(path: path, markdown: markdown)
        var payload = decoded
        if let directory, let filter = payload.filter {
            payload.filter = try ViewEvaluator.prepare(filter, directory: directory)
        }
        guard let basePath = payload.extendsPath else {
            return materialize(payload, path: path, title: title, icon: icon)
        }
        guard let base = lookup(basePath) else {
            throw ViewQueryError.missingBase(view: path, base: basePath)
        }
        let (basePayload, baseTitle, baseIcon) = try executionDefinition(path: base.path, markdown: base.markdown)
        guard basePayload.extendsPath == nil else {
            throw ViewQueryError.chainedBase(view: path, base: base.path)
        }
        var baseView = materialize(basePayload, path: base.path, title: baseTitle, icon: baseIcon)
        if let directory = base.directory {
            baseView = try ViewEvaluator.prepare(baseView, directory: directory)
        }
        return merge(
            base: baseView,
            override: payload,
            id: path,
            fallbackTitle: title,
            fallbackIcon: icon,
            inheritBaseIcon: false
        )
    }

    static func executionSourceView(path: String, markdown: String) throws -> WorkspaceView {
        let (payload, title, icon) = try executionDefinition(path: path, markdown: markdown)
        return materialize(payload, path: path, title: title, icon: icon)
    }

    private static func executionDefinition(
        path: String,
        markdown: String
    ) throws -> (BlockPayload, String, String?) {
        let document = NoteDocument(markdown)
        guard document.isView, let json = extractViewBlockJSON(from: document.body) else {
            throw ViewQueryError.invalid("View '\(path)' does not contain a spiti-view definition.")
        }
        let payload = try decodeExecutionPayload(Data(json.utf8))
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let title = summary.isUntitled ? WorkspacePath.displayName(for: path) : summary.title
        return (payload, title, document.rawIconProperty)
    }

    static func decodeExecutionPayload(_ data: Data) throws -> BlockPayload {
        let decoder = JSONDecoder()
        decoder.userInfo[.requireCanonicalViewQuery] = true
        decoder.userInfo[.allowRetiredViewOptions] = true
        return try decoder.decode(BlockPayload.self, from: data)
    }

    static func executionQuery(_ payload: BlockPayload) throws -> WorkspaceView {
        guard payload.extendsPath == nil else {
            throw ViewQueryError.invalid("A query file cannot extend a View. Use --view with the workspace View path.")
        }
        let view = materialize(payload, path: "__cli_search__", title: payload.title ?? "Search", icon: payload.icon)
        return try ViewEvaluator.prepare(view, directory: nil)
    }

    private static func materialize(
        _ payload: BlockPayload,
        path: String,
        title: String,
        icon: String?
    ) -> WorkspaceView {
        let trimmedExtends = payload.extendsPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkspaceView(
            id: path,
            title: title,
            icon: icon,
            extendsPath: (trimmedExtends?.isEmpty == false) ? trimmedExtends : nil,
            filter: payload.filter ?? FilterGroup(id: "where"),

            sort: payload.resolvedSort(inheriting: .defaultRecent),
            viewAs: payload.viewAs ?? .notes,
            notesLayout: payload.notesLayout ?? .list,
            todoLayout: payload.todoLayout ?? .nested,
            calendarLayout: payload.calendarLayout ?? .month,
            kanbanConfig: payload.kanbanConfig,
            showMatchingCount: payload.showMatchingCount ?? true,
            showUnreadIndicator: payload.showUnreadIndicator ?? false,
            rowProperties: payload.rowProperties
        )
    }

    static func serialize(_ view: WorkspaceView, existingMarkdown: String? = nil) -> String {
        let payload = BlockPayload(from: view)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonString: String
        if let data = try? encoder.encode(payload), let str = String(data: data, encoding: .utf8) {
            jsonString = str
        } else {
            jsonString = "{}"
        }

        let cleanTitle = view.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = cleanTitle.isEmpty ? WorkspacePath.displayName(for: view.id) : cleanTitle
        let body = "# \(heading)\n\n```\(fenceLanguage)\n\(jsonString)\n```\n"

        if let existingMarkdown {
            var working = existingMarkdown
            var doc = NoteDocument(working)
            if !doc.isView {
                working = (try? doc.settingProperty(key: "type", value: "view")) ?? working
                doc = NoteDocument(working)
            }
            let desiredIcon = view.icon?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let desiredIcon, !desiredIcon.isEmpty {
                working = (try? doc.settingRawIconProperty(desiredIcon)) ?? working
                doc = NoteDocument(working)
            } else if doc.rawIconProperty != nil {
                working = (try? doc.settingRawIconProperty(nil)) ?? working
                doc = NoteDocument(working)
            }
            return doc.replacingBody(with: body)
        }

        var frontmatterLines = ["---", "type: view"]
        if let icon = view.icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty {
            frontmatterLines.append("icon: \(icon)")
        }
        frontmatterLines.append("---")
        return frontmatterLines.joined(separator: "\n") + "\n\n" + body
    }

    static func conjoin(_ base: FilterGroup, _ overlay: FilterGroup) -> FilterGroup {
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
typealias InlineViewBlockSpec = ViewDocument.BlockPayload

enum InlineViewResolution: Equatable {
    case resolved(view: WorkspaceView, baseViewPath: String?, hasInlineOverrides: Bool)
    case unresolvedBase(missingPath: String)
    case chainedExtensionNotAllowed(basePath: String)
}

extension InlineViewBlockSpec {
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

enum InlineViewBlockParser {
    static func parse(_ code: String) -> InlineViewBlockSpec? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
              let data = trimmed.data(using: .utf8),
              let spec = try? ViewDocument.decodeExecutionPayload(data),
              spec.hasMeaningfulConfiguration else {
            return nil
        }
        return spec
    }

    static func serialize(_ spec: InlineViewBlockSpec) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(spec),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
