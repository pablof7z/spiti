import SpitiPluginKit
import SwiftUI
import UIKit

/// Native editable GFM table widget rendered in-place with borderless inline cell editing.
struct SegmentedTableSection: View {
    let table: SegmentedTable
    let appearance: AppearanceSettings
    let accentColor: Color
    let roster: HouseholdRoster?
    var storeID: ObjectIdentifier? = nil
    let workspaceRevisionTick: Int
    var linkPresentationRevision: Int = 0
    let allowsEditing: Bool
    var sourcePath: String = ""
    var documentUndoManager: UndoManager? = nil
    let resolveLinkPresentation: (String) -> PluginLinkPresentation?
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void

    let onUpdate: (SegmentedTable, Bool) -> Void
    let onDelete: () -> Void
    let onFocusChange: (Bool) -> Void

    private struct CellID: Hashable {
        let row: Int // -1 for header, 0+ for body rows
        let col: Int
    }

    @State private var focusedCell: CellID?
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
        let uiFont = AppearanceTypography.uiFont(
            for: appearance.bodyFont,
            textStyle: .subheadline,
            weight: isHeader ? .bold : .regular,
            fontSize: appearance.fontSize
        )

        let isCellEditing = allowsEditing && editingCell == cellID

        Group {
            if isCellEditing {
                EditorInlineTextField(
                    text: Binding(
                        get: { cellText(row: row, col: col) },
                        set: { updateCell(row: row, col: col, value: $0) }
                    ),
                    placeholder: isHeader ? "Header" : "",
                    font: uiFont,
                    textColor: .label,
                    textAlignment: uiTextAlignment(for: align),
                    returnKeyType: .done,
                    isFocused: Binding(
                        get: { focusedCell == cellID },
                        set: { focused in
                            if focused {
                                focusedCell = cellID
                            } else if focusedCell == cellID {
                                focusedCell = nil
                            }
                        }
                    ),
                    documentUndoManager: documentUndoManager,
                    onSubmit: {
                        if row < table.rows.count - 1 {
                            let next = CellID(row: row + 1, col: col)
                            editingCell = next
                            focusedCell = next
                        } else {
                            editingCell = nil
                            focusedCell = nil
                        }
                    }
                )
                .frame(minWidth: 80, maxWidth: .infinity, alignment: frameAlignment(for: align))
            } else {
                MarkdownInlineTextView(
                    markdown: text,
                    textStyle: .subheadline,
                    weight: isHeader ? .bold : .regular,
                    alignment: textAlignment(for: align),
                    appearance: appearance,
                    accentColor: accentColor,
                    roster: roster,
                    storeID: storeID,
                    sourcePath: sourcePath,
                    linkMetadataTick: workspaceRevisionTick,
                    linkPresentationRevision: linkPresentationRevision,
                    resolveLinkPresentation: resolveLinkPresentation,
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

    private func uiTextAlignment(for align: MarkdownTableAlignment) -> NSTextAlignment {
        switch align {
        case .left: return .natural
        case .center: return .center
        case .right: return .right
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
