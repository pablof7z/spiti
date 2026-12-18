import SwiftUI
import UIKit

/// Native editable GFM table widget rendered in-place with borderless inline cell editing.
struct SegmentedTableSection: View, Equatable {
    let table: SegmentedTable
    let appearance: AppearanceSettings
    let accentColor: Color
    let roster: HouseholdRoster?
    let workspaceRevisionTick: Int
    let allowsEditing: Bool
    let resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void

    let onUpdate: (SegmentedTable, Bool) -> Void
    let onDelete: () -> Void
    let onFocusChange: (Bool) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.table == rhs.table
            && lhs.appearance == rhs.appearance
            && lhs.accentColor == rhs.accentColor
            && lhs.workspaceRevisionTick == rhs.workspaceRevisionTick
            && lhs.allowsEditing == rhs.allowsEditing
            && WorkspaceMentions.RosterSignature(roster: lhs.roster) == WorkspaceMentions.RosterSignature(roster: rhs.roster)
    }

    private struct CellID: Hashable {
        let row: Int // -1 for header, 0+ for body rows
        let col: Int
    }

    @FocusState private var focusedCell: CellID?
    @State private var editingCell: CellID?
    @State private var confirmsDelete = false

    private var columnCount: Int {
        max(1, table.columnCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: true) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    // Header row
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { col in
                            cellView(
                                row: -1,
                                col: col,
                                text: col < table.header.count ? table.header[col] : "",
                                isHeader: true
                            )
                        }
                    }

                    Divider()

                    // Body rows
                    ForEach(0..<table.rows.count, id: \.self) { row in
                        GridRow {
                            ForEach(0..<columnCount, id: \.self) { col in
                                let rowValues = table.rows[row]
                                cellView(
                                    row: row,
                                    col: col,
                                    text: col < rowValues.count ? rowValues[col] : "",
                                    isHeader: false
                                )
                            }
                        }
                        if row < table.rows.count - 1 {
                            Divider()
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if allowsEditing && focusedCell != nil {
                HStack(spacing: 12) {
                    Button {
                        addRow(after: focusedCell?.row ?? table.rows.count - 1)
                    } label: {
                        Label("Row", systemImage: "plus")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        addColumn(after: focusedCell?.col ?? columnCount - 1)
                    } label: {
                        Label("Column", systemImage: "plus")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 2)
        .accessibilityIdentifier("segmented-table")
        .onChange(of: focusedCell) { _, newValue in
            if newValue == nil {
                editingCell = nil
            }
            onFocusChange(newValue != nil)
        }
        .confirmationDialog("Delete table?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Table", role: .destructive) {
                focusedCell = nil
                onDelete()
            }
        }
    }

    @ViewBuilder
    private func cellView(row: Int, col: Int, text: String, isHeader: Bool) -> some View {
        let align = col < table.alignments.count ? table.alignments[col] : .left
        let cellID = CellID(row: row, col: col)
        let font = AppearanceTypography.swiftUIFont(
            for: appearance.bodyFont,
            textStyle: .subheadline,
            weight: isHeader ? .bold : .regular,
            fontSize: appearance.fontSize
        )

        let isCellEditing = allowsEditing && editingCell == cellID

        Group {
            if isCellEditing {
                TextField(
                    isHeader ? "Header" : "",
                    text: Binding(
                        get: { cellText(row: row, col: col) },
                        set: { updateCell(row: row, col: col, value: $0) }
                    )
                )
                .font(font)
                .foregroundStyle(.primary)
                .multilineTextAlignment(textAlignment(for: align))
                .focused($focusedCell, equals: cellID)
                .submitLabel(.done)
                .onSubmit {
                    if row < table.rows.count - 1 {
                        let next = CellID(row: row + 1, col: col)
                        editingCell = next
                        DispatchQueue.main.async { focusedCell = next }
                    } else {
                        editingCell = nil
                        focusedCell = nil
                    }
                }
                .frame(minWidth: 80, maxWidth: .infinity, alignment: frameAlignment(for: align))
            } else {
                MarkdownInlineCellView(
                    markdown: text,
                    isHeader: isHeader,
                    alignment: textAlignment(for: align),
                    appearance: appearance,
                    accentColor: accentColor,
                    roster: roster,
                    workspaceRevisionTick: workspaceRevisionTick,
                    resolveLinkedEntry: resolveLinkedEntry,
                    onOpenLink: onOpenLink,
                    onOpenTag: onOpenTag,
                    onTapNonLink: allowsEditing ? {
                        editingCell = cellID
                        DispatchQueue.main.async {
                            focusedCell = cellID
                        }
                    } : nil
                )
                .frame(minWidth: 80, maxWidth: .infinity, alignment: frameAlignment(for: align))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isHeader ? Color(uiColor: .secondarySystemGroupedBackground) : Color.clear)
        .contextMenu {
            if allowsEditing {
                Button {
                    editingCell = cellID
                    DispatchQueue.main.async {
                        focusedCell = cellID
                    }
                } label: {
                    Label("Edit Cell", systemImage: "pencil")
                }

                Divider()

                Button {
                    addRow(after: row)
                } label: {
                    Label("Add Row Below", systemImage: "plus.rectangle.on.rectangle")
                }

                Button {
                    addColumn(after: col)
                } label: {
                    Label("Add Column Right", systemImage: "rectangle.badge.plus")
                }

                Menu {
                    Button {
                        setAlignment(.left, for: col)
                    } label: {
                        Label("Left", systemImage: align == .left ? "checkmark" : "text.alignleft")
                    }
                    Button {
                        setAlignment(.center, for: col)
                    } label: {
                        Label("Center", systemImage: align == .center ? "checkmark" : "text.aligncenter")
                    }
                    Button {
                        setAlignment(.right, for: col)
                    } label: {
                        Label("Right", systemImage: align == .right ? "checkmark" : "text.alignright")
                    }
                } label: {
                    Label("Column Alignment", systemImage: "text.alignleft")
                }

                Divider()

                if !isHeader && table.rows.count > 1 {
                    Button(role: .destructive) {
                        deleteRow(row)
                    } label: {
                        Label("Delete Row", systemImage: "minus.circle")
                    }
                }

                if columnCount > 1 {
                    Button(role: .destructive) {
                        deleteColumn(col)
                    } label: {
                        Label("Delete Column", systemImage: "minus.rectangle")
                    }
                }

                Divider()

                Button(role: .destructive) {
                    confirmsDelete = true
                } label: {
                    Label("Delete Table", systemImage: "trash")
                }
            }
        }
    }

    private func cellText(row: Int, col: Int) -> String {
        if row < 0 {
            return col < table.header.count ? table.header[col] : ""
        }
        guard row < table.rows.count, col < table.rows[row].count else { return "" }
        return table.rows[row][col]
    }

    private func focusCell(_ cell: CellID?) {
        editingCell = cell
        if let cell {
            DispatchQueue.main.async {
                focusedCell = cell
            }
        } else {
            focusedCell = nil
        }
    }

    private func updateCell(row: Int, col: Int, value: String) {
        var next = normalizedTable()
        if row < 0 {
            guard col >= 0, col < next.header.count else { return }
            next.header[col] = value
        } else if row < next.rows.count {
            guard col >= 0, col < next.rows[row].count else { return }
            next.rows[row][col] = value
        } else {
            return
        }
        onUpdate(next, true)
    }

    private func addRow(after row: Int) {
        var next = normalizedTable()
        let insertIndex = max(0, min(row + 1, next.rows.count))
        next.rows.insert(Array(repeating: "", count: next.header.count), at: insertIndex)
        onUpdate(next, false)
        focusCell(CellID(row: insertIndex, col: 0))
    }

    private func deleteRow(_ row: Int) {
        var next = normalizedTable()
        guard next.rows.indices.contains(row) else { return }
        next.rows.remove(at: row)
        focusCell(nil)
        onUpdate(next, false)
    }

    private func addColumn(after col: Int) {
        var next = normalizedTable()
        let insertIndex = max(0, min(col + 1, next.header.count))
        next.header.insert("Column \(next.header.count + 1)", at: insertIndex)
        next.alignments.insert(.left, at: insertIndex)
        for idx in next.rows.indices {
            next.rows[idx].insert("", at: insertIndex)
        }
        onUpdate(next, false)
        focusCell(CellID(row: -1, col: insertIndex))
    }

    private func deleteColumn(_ col: Int) {
        var next = normalizedTable()
        guard next.header.count > 1, next.header.indices.contains(col) else { return }
        next.header.remove(at: col)
        if next.alignments.indices.contains(col) {
            next.alignments.remove(at: col)
        }
        for idx in next.rows.indices where next.rows[idx].indices.contains(col) {
            next.rows[idx].remove(at: col)
        }
        focusCell(nil)
        onUpdate(next, false)
    }

    private func setAlignment(_ alignment: MarkdownTableAlignment, for col: Int) {
        var next = normalizedTable()
        guard next.alignments.indices.contains(col) else { return }
        next.alignments[col] = alignment
        onUpdate(next, false)
    }

    private func normalizedTable() -> SegmentedTable {
        let cols = max(1, table.columnCount)
        var header = table.header
        if header.count < cols { header.append(contentsOf: Array(repeating: "", count: cols - header.count)) }
        var alignments = table.alignments
        if alignments.count < cols { alignments.append(contentsOf: Array(repeating: .left, count: cols - alignments.count)) }
        let rows = table.rows.map { row -> [String] in
            row.count < cols ? row + Array(repeating: "", count: cols - row.count) : Array(row.prefix(cols))
        }
        return SegmentedTable(alignments: alignments, header: header, rows: rows)
    }

    private func textAlignment(for align: MarkdownTableAlignment) -> TextAlignment {
        switch align {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func frameAlignment(for align: MarkdownTableAlignment) -> Alignment {
        switch align {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

@MainActor
private enum MarkdownInlineCellCache {
    struct Key: Hashable {
        let markdown: String
        let isHeader: Bool
        let bodyFont: String
        let fontSize: String
        let accentRGBA: UInt32
        let rosterMembers: [String]
        let linkMetadataTick: Int
    }

    static func rgbaKey(for color: Color) -> UInt32 {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = UInt32(max(0, min(255, Int((r * 255).rounded()))))
        let gi = UInt32(max(0, min(255, Int((g * 255).rounded()))))
        let bi = UInt32(max(0, min(255, Int((b * 255).rounded()))))
        let ai = UInt32(max(0, min(255, Int((a * 255).rounded()))))
        return (ri << 24) | (gi << 16) | (bi << 8) | ai
    }

    private static var entries: [Key: AttributedString] = [:]
    private static let maxEntries = 512

    static func attributedString(for key: Key, build: () -> AttributedString) -> AttributedString {
        if let cached = entries[key] {
            return cached
        }
        if entries.count >= maxEntries {
            entries.removeAll(keepingCapacity: true)
        }
        let built = build()
        entries[key] = built
        return built
    }
}

/// Lightweight inline Markdown text renderer for unfocused table cells.
/// Uses `MarkdownProseParser` directly (no per-cell `BlockCache`, `VStack`, or `confirmationDialog`)
/// so large tables stay fast while matching Spiti+ link, inline-code, hashtag, and mention styling.
private struct MarkdownInlineCellView: View {
    let markdown: String
    let isHeader: Bool
    let alignment: TextAlignment
    let appearance: AppearanceSettings
    let accentColor: Color
    let roster: HouseholdRoster?
    let workspaceRevisionTick: Int
    let resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void
    let onTapNonLink: (() -> Void)?

    @State private var didHandleLinkTap = false

    private static let linkScheme = "spiti-cell-link"
    private static let tagScheme = "spiti-cell-tag"

    var body: some View {
        let _ = workspaceRevisionTick
        Text(attributedText)
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture(count: 1).onEnded {
                    DispatchQueue.main.async {
                        if didHandleLinkTap {
                            didHandleLinkTap = false
                            return
                        }
                        onTapNonLink?()
                    }
                },
                isEnabled: onTapNonLink != nil
            )
            .environment(\.openURL, OpenURLAction { url in
                didHandleLinkTap = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    didHandleLinkTap = false
                }
                if url.scheme == Self.linkScheme, let target = Self.decodePayload(from: url) {
                    onOpenLink(target)
                    return .handled
                }
                if url.scheme == Self.tagScheme, let tag = Self.decodePayload(from: url) {
                    onOpenTag(tag)
                    return .handled
                }
                onOpenLink(url.absoluteString)
                return .handled
            })
    }

    private var attributedText: AttributedString {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AttributedString(" ") }
        let cacheKey = MarkdownInlineCellCache.Key(
            markdown: markdown,
            isHeader: isHeader,
            bodyFont: appearance.bodyFont.rawValue,
            fontSize: appearance.fontSize.rawValue,
            accentRGBA: MarkdownInlineCellCache.rgbaKey(for: accentColor),
            rosterMembers: roster?.choices.map { "\($0.id.uuidString)|\($0.name)" } ?? [],
            linkMetadataTick: workspaceRevisionTick
        )
        return MarkdownInlineCellCache.attributedString(for: cacheKey) {
            buildAttributedText()
        }
    }

    private func buildAttributedText() -> AttributedString {
        let baseFont = AppearanceTypography.uiFont(
            for: appearance.bodyFont,
            textStyle: .subheadline,
            weight: isHeader ? .bold : .regular,
            fontSize: appearance.fontSize
        )
        let monoFont = AppearanceTypography.uiFont(
            for: .mono,
            textStyle: .subheadline,
            fontSize: appearance.fontSize
        )
        let inlines = MarkdownProseParser.parseInlineNodes(markdown, roster: roster)

        guard !inlines.isEmpty else {
            var plain = AttributedString(markdown)
            plain.font = Font(baseFont)
            plain.foregroundColor = .primary
            return plain
        }

        let result = NSMutableAttributedString()
        for inline in inlines {
            switch inline {
            case .text(let s, let traits):
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: UIColor.label
                ]
                if traits.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.foregroundColor] = UIColor.secondaryLabel
                }
                result.append(NSAttributedString(string: s, attributes: attrs))
            case .code(let code):
                if let parsedColor = CardColorSpec.parseInlineCodeColor(code) {
                    result.append(NSAttributedString(string: code, attributes: [
                        .font: monoFont,
                        .foregroundColor: parsedColor.contrastingTextUIColor,
                        .backgroundColor: parsedColor.uiColor
                    ]))
                } else {
                    result.append(NSAttributedString(string: code, attributes: [
                        .font: monoFont,
                        .foregroundColor: UIColor.label,
                        .backgroundColor: UIColor.secondarySystemFill
                    ]))
                }
            case .link(let target, let label, let alias, let usesWikilink, let traits):
                let resolved = resolveLinkedEntry(target)
                let display: String
                if usesWikilink {
                    display = alias ?? resolved?.title ?? label
                } else {
                    display = label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: target)) : label
                }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: UIColor(accentColor)
                ]
                if let url = Self.encodeURL(scheme: Self.linkScheme, payload: target) {
                    attrs[.link] = url
                }
                result.append(NSAttributedString(string: display, attributes: attrs))
            case .mention(let displayText, let traits):
                result.append(NSAttributedString(string: displayText, attributes: [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: UIColor(accentColor)
                ]))
            case .hashtag(let tag, let displayText, let traits):
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: HashtagColor.foreground(for: tag)
                ]
                if let url = Self.encodeURL(scheme: Self.tagScheme, payload: tag) {
                    attrs[.link] = url
                }
                result.append(NSAttributedString(string: displayText, attributes: attrs))
            case .softBreak:
                result.append(NSAttributedString(string: " ", attributes: [.font: baseFont]))
            case .lineBreak:
                result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
            }
        }
        return AttributedString(result)
    }

    private func fontWithTraits(_ base: UIFont, traits: MarkdownInlineTraits) -> UIFont {
        var symbolic: UIFontDescriptor.SymbolicTraits = base.fontDescriptor.symbolicTraits
        if traits.contains(.bold) { symbolic.insert(.traitBold) }
        if traits.contains(.italic) { symbolic.insert(.traitItalic) }
        guard let desc = base.fontDescriptor.withSymbolicTraits(symbolic) else { return base }
        return UIFont(descriptor: desc, size: base.pointSize)
    }

    private static func encodeURL(scheme: String, payload: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "v", value: payload)]
        return components.url
    }

    private static func decodePayload(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "v" })?
            .value
    }
}
