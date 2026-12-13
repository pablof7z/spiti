import SwiftUI
import UIKit

/// Native SwiftUI GitHub Flavored Markdown renderer for `.reading` and `.locked` modes.
/// Backed by `MarkdownProseParser` (`swift-markdown` / `cmark-gfm`).
struct MarkdownReadView: View {
    let markdown: String
    let accentColor: Color
    var fontSetting: FontSetting = .default
    let workspaceRevisionTick: Int
    let liveMarkers: [LiveCollaboratorMarker]
    let liveHighlights: [AuthoredRange]
    let resolveLinkedEntry: (String) -> WorkspaceEntrySummary?
    let onOpenLink: (String) -> Void
    let onOpenTag: (String) -> Void

    private static let linkScheme = "spiti-md-link"
    private static let tagScheme = "spiti-md-tag"

    private var blocks: [MarkdownReadBlock] {
        MarkdownProseParser.parseReadBlocks(markdown)
    }

    private var liveParticipants: [(name: String, editing: Bool)] {
        var seen = Set<String>()
        var participants: [(name: String, editing: Bool)] = []
        for marker in liveMarkers where seen.insert(marker.name).inserted {
            participants.append((marker.name, marker.editing))
        }
        for highlight in liveHighlights where seen.insert(highlight.author).inserted {
            participants.append((highlight.author, true))
        }
        return participants
    }

    var body: some View {
        let _ = workspaceRevisionTick
        VStack(alignment: .leading, spacing: 10) {
            if !liveParticipants.isEmpty {
                livePresenceBar
            }

            ForEach(blocks) { block in
                renderBlock(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == Self.linkScheme,
               let target = Self.decodePayload(from: url) {
                onOpenLink(target)
                return .handled
            }
            if url.scheme == Self.tagScheme,
               let tag = Self.decodePayload(from: url) {
                onOpenTag(tag)
                return .handled
            }
            onOpenLink(url.absoluteString)
            return .handled
        })
    }

    @ViewBuilder
    private var livePresenceBar: some View {
        HStack(spacing: 6) {
            ForEach(Array(liveParticipants.enumerated()), id: \.offset) { _, participant in
                HStack(spacing: 4) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 6, height: 6)
                    Text(participant.editing ? "\(participant.name) is editing…" : participant.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
            }
        }
    }

    private func renderBlock(_ block: MarkdownReadBlock) -> AnyView {
        switch block {
        case .heading(_, let level, let inlines):
            #if targetEnvironment(macCatalyst)
            return AnyView(
                MacSelectableLinkTextView(
                    attributedText: buildNSAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label, lineSpacing: 0),
                    onURL: handleMarkdownURL
                )
                .padding(.top, level <= 2 ? 6 : 3)
            )
            #else
            return AnyView(
                Text(buildAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label))
                    .textSelection(.enabled)
                    .padding(.top, level <= 2 ? 6 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            )
            #endif

        case .paragraph(_, let inlines):
            #if targetEnvironment(macCatalyst)
            return AnyView(
                MacSelectableLinkTextView(
                    attributedText: buildNSAttributedString(
                        inlines,
                        baseFont: AppearanceTypography.uiFont(for: fontSetting, textStyle: .body),
                        baseColor: .label,
                        lineSpacing: 4
                    ),
                    onURL: handleMarkdownURL
                )
            )
            #else
            return AnyView(
                Text(buildAttributedString(inlines, baseFont: AppearanceTypography.uiFont(for: fontSetting, textStyle: .body), baseColor: .label))
                    .textSelection(.enabled)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            )
            #endif

        case .blockquote(_, let children):
            return AnyView(
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(uiColor: .separator))
                        .frame(width: 3)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(children) { child in
                            renderBlock(child)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            )

        case .unorderedList(_, let items):
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•")
                                .font(.body.weight(.bold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(item.blocks) { child in
                                    renderBlock(child)
                                }
                                if let preview = standaloneBulletPreview(for: item) {
                                    Text(preview)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            )

        case .orderedList(_, let startIndex, let items):
            return AnyView(
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(startIndex + idx).")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(item.blocks) { child in
                                    renderBlock(child)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            )

        case .table(_, let alignments, let header, let rows):
            return AnyView(
                renderTable(alignments: alignments, header: header, rows: rows)
            )

        case .codeBlock(_, let language, let code):
            return AnyView(
                MarkdownCodeBlockCard(language: language, code: code)
            )

        case .thematicBreak:
            return AnyView(
                Divider()
                    .padding(.vertical, 6)
            )

        case .rawHTML(_, let text):
            return AnyView(
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            )
        }
    }

    @ViewBuilder
    private func renderTable(
        alignments: [MarkdownTableAlignment],
        header: [MarkdownReadTableCell],
        rows: [[MarkdownReadTableCell]]
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !header.isEmpty {
                    GridRow {
                        ForEach(positionedCells(header)) { positioned in
                            let cell = positioned.cell
                            let align = positioned.column < alignments.count ? alignments[positioned.column] : .left
                            Text(buildAttributedString(
                                cell.inlines,
                                baseFont: .preferredFont(forTextStyle: .subheadline).bolded(),
                                baseColor: .label
                            ))
                            .multilineTextAlignment(textAlignment(for: align))
                            .frame(maxWidth: .infinity, alignment: frameAlignment(for: align))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .gridCellColumns(max(1, cell.colspan))
                        }
                    }
                    Divider()
                }

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    GridRow {
                        ForEach(positionedCells(row)) { positioned in
                            let cell = positioned.cell
                            let align = positioned.column < alignments.count ? alignments[positioned.column] : .left
                            Text(buildAttributedString(
                                cell.inlines,
                                baseFont: .preferredFont(forTextStyle: .subheadline),
                                baseColor: .label
                            ))
                            .multilineTextAlignment(textAlignment(for: align))
                            .frame(maxWidth: .infinity, alignment: frameAlignment(for: align))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .gridCellColumns(max(1, cell.colspan))
                        }
                    }
                    if rowIdx < rows.count - 1 {
                        Divider()
                    }
                }
            }
            .textSelection(.enabled)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(.vertical, 2)
    }

    private func standaloneBulletPreview(for item: MarkdownReadListItem) -> String? {
        guard item.blocks.count == 1,
              case .paragraph(_, let inlines) = item.blocks[0],
              inlines.count == 1,
              case .link(let target, _, _, _, _) = inlines[0] else {
            return nil
        }
        let resolved = resolveLinkedEntry(target)
        let descriptions = SegmentedProseTextView.bulletLinkDescriptions(for: resolved)
        return [descriptions.short, descriptions.long]
            .compactMap { $0 }
            .joined(separator: "\n")
            .nilIfEmpty
    }

    private func handleMarkdownURL(_ url: URL) {
        if url.scheme == Self.linkScheme,
           let target = Self.decodePayload(from: url) {
            onOpenLink(target)
            return
        }
        if url.scheme == Self.tagScheme,
           let tag = Self.decodePayload(from: url) {
            onOpenTag(tag)
            return
        }
        onOpenLink(url.absoluteString)
    }

    private func buildAttributedString(
        _ inlines: [MarkdownReadInline],
        baseFont: UIFont,
        baseColor: UIColor
    ) -> AttributedString {
        let combined = buildNSAttributedString(inlines, baseFont: baseFont, baseColor: baseColor, lineSpacing: 0)
        return (try? AttributedString(combined, including: \.uiKit)) ?? AttributedString(combined.string)
    }

    private func buildNSAttributedString(
        _ inlines: [MarkdownReadInline],
        baseFont: UIFont,
        baseColor: UIColor,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        let combined = NSMutableAttributedString()
        let codeFont = UIFont.monospacedSystemFont(ofSize: max(12, baseFont.pointSize - 1.5), weight: .regular)
        let accentUI = UIColor(accentColor)

        for inline in inlines {
            switch inline {
            case .text(let s, let traits):
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: traits.contains(.strikethrough) ? UIColor.secondaryLabel : baseColor
                ]
                if traits.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.strikethroughColor] = UIColor.secondaryLabel
                }
                combined.append(NSAttributedString(string: s, attributes: attrs))

            case .code(let code):
                combined.append(NSAttributedString(string: code, attributes: [
                    .font: codeFont,
                    .foregroundColor: UIColor.label,
                    .backgroundColor: UIColor.secondarySystemFill
                ]))

            case .link(let target, let label, let alias, let usesWikilink, let traits):
                let resolved = resolveLinkedEntry(target)
                let displayTitle: String
                if usesWikilink {
                    let core = alias ?? resolved?.title ?? label
                    if let icon = resolved?.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                        displayTitle = "\(icon) \(core)"
                    } else {
                        displayTitle = core
                    }
                } else {
                    displayTitle = label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: target)) : label
                }
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits.union(usesWikilink ? [] : [])),
                    .foregroundColor: accentUI
                ]
                if usesWikilink {
                    attrs[.backgroundColor] = accentUI.withAlphaComponent(0.12)
                } else {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                if let url = Self.encodeURL(scheme: Self.linkScheme, payload: target) {
                    attrs[.link] = url
                }
                combined.append(NSAttributedString(string: displayTitle, attributes: attrs))

            case .hashtag(let tag, let displayText, let traits):
                let tagColor = HashtagColor.foreground(for: tag)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: tagColor,
                    .backgroundColor: tagColor.withAlphaComponent(0.12)
                ]
                if let url = Self.encodeURL(scheme: Self.tagScheme, payload: tag) {
                    attrs[.link] = url
                }
                combined.append(NSAttributedString(string: displayText, attributes: attrs))

            case .softBreak:
                combined.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))

            case .lineBreak:
                combined.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
            }
        }

        if lineSpacing > 0, combined.length > 0 {
            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = lineSpacing
            combined.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: combined.length))
        }

        return combined
    }

    private func headingFont(for level: Int) -> UIFont {
        let bodySize = UIFont.preferredFont(forTextStyle: .body).pointSize
        switch level {
        case 1: return AppearanceTypography.uiFont(for: fontSetting, pointSize: bodySize + 9, weight: .bold)
        case 2: return AppearanceTypography.uiFont(for: fontSetting, pointSize: bodySize + 4, weight: .bold)
        case 3: return AppearanceTypography.uiFont(for: fontSetting, pointSize: bodySize + 2, weight: .semibold)
        case 4: return AppearanceTypography.uiFont(for: fontSetting, pointSize: bodySize + 1, weight: .semibold)
        default: return AppearanceTypography.uiFont(for: fontSetting, pointSize: bodySize, weight: .semibold)
        }
    }

    private struct PositionedTableCell: Identifiable {
        let cell: MarkdownReadTableCell
        let column: Int
        var id: Int { cell.id }
    }

    private func positionedCells(_ cells: [MarkdownReadTableCell]) -> [PositionedTableCell] {
        var column = 0
        return cells.map { cell in
            defer { column += max(1, cell.colspan) }
            return PositionedTableCell(cell: cell, column: column)
        }
    }

    private func fontWithTraits(_ base: UIFont, traits: MarkdownInlineTraits) -> UIFont {
        AppearanceTypography.applyTraits(
            to: base,
            bold: traits.contains(.bold),
            italic: traits.contains(.italic)
        )
    }

    private func textAlignment(for alignment: MarkdownTableAlignment) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func frameAlignment(for alignment: MarkdownTableAlignment) -> Alignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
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

private struct MarkdownCodeBlockCard: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = code
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(copied ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Copied code" : "Copy code")
                .frame(minWidth: 44, minHeight: 44)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension UIFont {
    func bolded() -> UIFont {
        guard let desc = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitBold)) else {
            return self
        }
        return UIFont(descriptor: desc, size: pointSize)
    }
}

#if targetEnvironment(macCatalyst)
/// Read-only UITextView for Mac Catalyst Markdown blocks so hovering `.link` runs (links & #tags)
/// shows the native macOS pointing-hand cursor while preserving text selection on regular text.
private struct MacSelectableLinkTextView: UIViewRepresentable {
    let attributedText: NSAttributedString
    let onURL: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onURL: onURL)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.linkTextAttributes = [:]
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.attributedText = attributedText
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.onURL = onURL
        if !tv.attributedText.isEqual(to: attributedText) {
            tv.attributedText = attributedText
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var onURL: (URL) -> Void

        init(onURL: @escaping (URL) -> Void) {
            self.onURL = onURL
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content {
                return UIAction { [weak self] _ in
                    self?.onURL(url)
                }
            }
            return defaultAction
        }
    }
}
#endif
