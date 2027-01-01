import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UIKit
import SpitiCore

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
    let resolveLinkPresentation: (String) -> LinkPresentation?
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void

    let onUpdate: (SegmentedTable, Bool) -> Void
    let onDelete: () -> Void
    let onFocusChange: (Bool) -> Void

    private struct CellID: Hashable {
        let row: Int // -1 for header, 0+ for body rows
        let col: Int
    }

    private struct GridWidthObservation: Equatable {
        let gridWidth: CGFloat
        let containerWidth: CGFloat
    }

    @State private var focusedCell: CellID?
    @State private var editingCell: CellID?
    @State private var confirmsDelete = false
    @State private var containerWidth: CGFloat = 0
    @State private var requiresHorizontalScroll = false

    private var columnCount: Int {
        max(1, table.columnCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: requiresHorizontalScroll) {
                AutoTableGridLayout(
                    columnCount: columnCount,
                    availableWidth: containerWidth,
                    isEditing: allowsEditing && editingCell != nil
                ) {
                    ForEach(0..<columnCount, id: \.self) { col in
                        cellView(
                            row: -1,
                            col: col,
                            text: col < table.header.count ? table.header[col] : "",
                            isHeader: true
                        )
                    }

                    ForEach(0..<table.rows.count, id: \.self) { row in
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
                }
                .onGeometryChange(for: GridWidthObservation.self) { proxy in
                    GridWidthObservation(
                        gridWidth: proxy.size.width,
                        containerWidth: containerWidth
                    )
                } action: { observation in
                    guard observation.containerWidth > 0 else { return }
                    let next = TableColumnLayout.requiresHorizontalScroll(
                        contentWidth: observation.gridWidth,
                        availableWidth: observation.containerWidth
                    )
                    if next != requiresHorizontalScroll {
                        requiresHorizontalScroll = next
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .scrollDisabled(!requiresHorizontalScroll)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                if abs(newWidth - containerWidth) > 0.25 {
                    containerWidth = newWidth
                }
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
        let isLastRow = (row == table.rows.count - 1)

        Group {
            if isCellEditing {
                TableCellTextView(
                    text: Binding(
                        get: { cellText(row: row, col: col) },
                        set: { updateCell(row: row, col: col, value: $0) }
                    ),
                    placeholder: isHeader ? "Header" : "",
                    font: uiFont,
                    textAlignment: uiTextAlignment(for: align),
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
                    },
                    onTab: {
                        if col + 1 < columnCount {
                            let next = CellID(row: row, col: col + 1)
                            editingCell = next
                            focusedCell = next
                        } else if row < table.rows.count - 1 {
                            let next = CellID(row: row + 1, col: 0)
                            editingCell = next
                            focusedCell = next
                        } else {
                            editingCell = nil
                            focusedCell = nil
                        }
                    }
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: topAlignment(for: align))
            } else {
                MarkdownInlineTextView(
                    markdown: text,
                    textStyle: .subheadline,
                    weight: isHeader ? .bold : .regular,
                    alignment: textAlignment(for: align),
                    contentInsets: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12),
                    fillsContainerHeight: true,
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
            }
        }
        .background(isHeader ? Color(uiColor: .secondarySystemGroupedBackground) : Color.clear)
        .overlay(alignment: .bottom) {
            if !isLastRow {
                Rectangle()
                    .fill(Color(uiColor: .separator))
                    .frame(height: 0.5)
            }
        }
        .contentShape(Rectangle())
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

    private func topAlignment(for align: MarkdownTableAlignment) -> Alignment {
        switch align {
        case .left: return .topLeading
        case .center: return .top
        case .right: return .topTrailing
        }
    }
}

private struct AutoTableGridLayout: Layout {
    let columnCount: Int
    let availableWidth: CGFloat
    let isEditing: Bool

    struct LockKey: Equatable {
        let columnCount: Int
        let roundedAvailableWidth: Int
    }

    struct Cache {
        var lastSolvedColumnWidths: [CGFloat]?
        var lockKey: LockKey?
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        // Preserve cached column widths when cell subviews swap between read and edit modes.
    }

    private func measureNaturalColumnWidths(subviews: Subviews, cols: Int) -> [CGFloat] {
        var maxWidths = Array(repeating: CGFloat(0), count: cols)
        for (index, subview) in subviews.enumerated() {
            let col = index % cols
            let naturalWidth = subview.sizeThatFits(.unspecified).width
            if naturalWidth.isFinite {
                maxWidths[col] = max(maxWidths[col], naturalWidth)
            }
        }
        return maxWidths
    }

    private func resolveColumnWidths(subviews: Subviews, cache: inout Cache) -> [CGFloat] {
        let cols = max(1, columnCount)
        let roundedWidth = (availableWidth.isFinite && availableWidth > 0)
            ? Int(availableWidth.rounded())
            : 0
        let currentKey = LockKey(columnCount: cols, roundedAvailableWidth: roundedWidth)

        if isEditing,
           cache.lockKey == currentKey,
           let locked = cache.lastSolvedColumnWidths,
           locked.count == cols {
            let lockedTotal = locked.reduce(CGFloat(0), +)
            if !availableWidth.isFinite
                || availableWidth <= 0
                || lockedTotal >= availableWidth - TableColumnLayout.overflowTolerance {
                return locked
            }

            let freshMaxWidths = measureNaturalColumnWidths(subviews: subviews, cols: cols)
            let resolved = TableColumnLayout.resolveEditingWidths(
                locked: locked,
                freshMaxWidths: freshMaxWidths,
                availableWidth: availableWidth
            )
            cache.lastSolvedColumnWidths = resolved
            return resolved
        }

        let maxWidths = measureNaturalColumnWidths(subviews: subviews, cols: cols)
        let solved = TableColumnLayout.solve(
            maxWidths: maxWidths,
            availableWidth: availableWidth
        )
        cache.lastSolvedColumnWidths = solved.columnWidths
        cache.lockKey = currentKey
        return solved.columnWidths
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) -> CGSize {
        let cols = max(1, columnCount)
        let columnWidths = resolveColumnWidths(subviews: subviews, cache: &cache)
        let rowCount = (subviews.count + cols - 1) / cols
        var totalHeight: CGFloat = 0

        for row in 0..<rowCount {
            var rowHeight: CGFloat = 0
            for col in 0..<cols {
                let idx = row * cols + col
                guard idx < subviews.count else { break }
                let measured = subviews[idx].sizeThatFits(
                    ProposedViewSize(width: columnWidths[col], height: nil)
                )
                if measured.height.isFinite {
                    rowHeight = max(rowHeight, measured.height)
                }
            }
            totalHeight += rowHeight
        }

        let totalWidth = columnWidths.reduce(CGFloat(0), +)
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let cols = max(1, columnCount)
        let columnWidths = resolveColumnWidths(subviews: subviews, cache: &cache)
        let rowCount = (subviews.count + cols - 1) / cols
        var y = bounds.minY

        for row in 0..<rowCount {
            var rowHeight: CGFloat = 0
            for col in 0..<cols {
                let idx = row * cols + col
                guard idx < subviews.count else { break }
                let measured = subviews[idx].sizeThatFits(
                    ProposedViewSize(width: columnWidths[col], height: nil)
                )
                if measured.height.isFinite {
                    rowHeight = max(rowHeight, measured.height)
                }
            }

            var x = bounds.minX
            for col in 0..<cols {
                let idx = row * cols + col
                guard idx < subviews.count else { break }
                let colWidth = columnWidths[col]
                subviews[idx].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: colWidth, height: rowHeight)
                )
                x += colWidth
            }
            y += rowHeight
        }
    }
}

struct TableCellTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    let textAlignment: NSTextAlignment
    @Binding var isFocused: Bool
    var documentUndoManager: UndoManager? = nil
    let onSubmit: () -> Void
    var onTab: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = DocumentUndoUITextView()
        tv.documentUndoManager = documentUndoManager
        tv.delegate = context.coordinator
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.font = font
        tv.textColor = .label
        tv.textAlignment = textAlignment
        tv.returnKeyType = .done
        tv.adjustsFontForContentSizeCategory = true
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.configurePlainMacCatalystTyping()
        tv.text = text

        let placeholderLabel = UILabel()
        placeholderLabel.text = placeholder
        placeholderLabel.font = font
        placeholderLabel.textColor = .secondaryLabel
        placeholderLabel.textAlignment = textAlignment
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isHidden = !text.isEmpty || placeholder.isEmpty
        tv.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: tv.frameLayoutGuide.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: tv.frameLayoutGuide.trailingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: tv.frameLayoutGuide.topAnchor)
        ])
        context.coordinator.placeholderLabel = placeholderLabel
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if let docTV = uiView as? DocumentUndoUITextView {
            docTV.documentUndoManager = documentUndoManager
        }
        if uiView.font != font {
            uiView.font = font
            context.coordinator.placeholderLabel?.font = font
        }
        if uiView.textAlignment != textAlignment {
            uiView.textAlignment = textAlignment
            context.coordinator.placeholderLabel?.textAlignment = textAlignment
        }
        if context.coordinator.placeholderLabel?.text != placeholder {
            context.coordinator.placeholderLabel?.text = placeholder
        }
        if !context.coordinator.isSyncing && uiView.text != text {
            uiView.text = text
        }
        context.coordinator.placeholderLabel?.isHidden = !(uiView.text ?? "").isEmpty || placeholder.isEmpty

        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                if self.isFocused && !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
            }
        } else if !isFocused && uiView.isFirstResponder {
            DispatchQueue.main.async {
                if !self.isFocused && uiView.isFirstResponder {
                    uiView.resignFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let minHeight = ceil(font.lineHeight)
        guard let rawWidth = proposal.width, rawWidth.isFinite else {
            let current = uiView.text ?? ""
            let probeText = current.isEmpty ? placeholder : current
            let measuredWidth = ceil((probeText as NSString).size(withAttributes: [.font: font]).width) + 4
            return CGSize(width: max(1, measuredWidth), height: minHeight)
        }
        let width = max(1, rawWidth)
        let height = context.coordinator.heightCache.height(
            for: uiView,
            width: width,
            text: uiView.text ?? "",
            style: font,
            minHeight: minHeight
        )
        return CGSize(width: width, height: height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: TableCellTextView
        weak var placeholderLabel: UILabel?
        var isSyncing = false
        var heightCache = TextKitWrappedHeightCache<UIFont>()

        init(_ parent: TableCellTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            let value = textView.text ?? ""
            placeholderLabel?.isHidden = !value.isEmpty || parent.placeholder.isEmpty
            isSyncing = true
            parent.text = value
            isSyncing = false
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            if text == "\n" || text == "\r" {
                parent.onSubmit()
                return false
            }
            if text == "\t" {
                parent.onTab?()
                return false
            }
            if text.contains("\n") || text.contains("\r") || text.contains("\t") {
                let sanitized = text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\t", with: " ")
                let current = (textView.text ?? "") as NSString
                let updated = current.replacingCharacters(in: range, with: sanitized)
                textView.text = updated
                let nextLoc = range.location + (sanitized as NSString).length
                textView.selectedRange = NSRange(location: nextLoc, length: 0)
                textViewDidChange(textView)
                return false
            }
            return true
        }
    }
}
