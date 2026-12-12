import SwiftUI
import UIKit

/// Native SwiftUI GitHub Flavored Markdown renderer for `.reading` and `.locked` modes.
/// Backed by `MarkdownProseParser` (`swift-markdown` / `cmark-gfm`).
struct MarkdownReadView: View {
    let markdown: String
    let accentColor: Color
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

    var body: some View {
        let _ = workspaceRevisionTick
        VStack(alignment: .leading, spacing: 10) {
            if !liveMarkers.isEmpty {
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
            ForEach(Array(liveMarkers.enumerated()), id: \.offset) { _, marker in
                HStack(spacing: 4) {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 6, height: 6)
                    Text(marker.editing ? "\(marker.name) is editing…" : marker.name)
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
            return AnyView(
                Text(buildAttributedString(inlines, baseFont: headingFont(for: level), baseColor: .label))
                    .textSelection(.enabled)
                    .padding(.top, level <= 2 ? 6 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            )

        case .paragraph(_, let inlines):
            return AnyView(
                Text(buildAttributedString(inlines, baseFont: .preferredFont(forTextStyle: .body), baseColor: .label))
                    .textSelection(.enabled)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            )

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
                        ForEach(Array(header.enumerated()), id: \.element.id) { colIdx, cell in
                            let align = colIdx < alignments.count ? alignments[colIdx] : .left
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
                        ForEach(Array(row.enumerated()), id: \.element.id) { colIdx, cell in
                            let align = colIdx < alignments.count ? alignments[colIdx] : .left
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
              case .link(let target, let label, let alias, let usesWikilink, _) = inlines[0] else {
            return nil
        }
        let resolved = resolveLinkedEntry(target)
        let displayTitle = usesWikilink
            ? (alias ?? resolved?.title ?? label)
            : (label.isEmpty ? (resolved?.title ?? WorkspacePath.displayName(for: target)) : label)
        let preview = WorkspaceIndex.checklistPreview(for: resolved, itemTitle: displayTitle)
        return preview?.isEmpty == false ? preview : nil
    }

    private func buildAttributedString(
        _ inlines: [MarkdownReadInline],
        baseFont: UIFont,
        baseColor: UIColor
    ) -> AttributedString {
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
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: fontWithTraits(baseFont, traits: traits),
                    .foregroundColor: HashtagColor.foreground(for: tag)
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

        return (try? AttributedString(combined, including: \.uiKit)) ?? AttributedString(combined.string)
    }

    private func headingFont(for level: Int) -> UIFont {
        let body = UIFont.preferredFont(forTextStyle: .body)
        switch level {
        case 1: return UIFont.systemFont(ofSize: body.pointSize + 9, weight: .bold)
        case 2: return UIFont.systemFont(ofSize: body.pointSize + 4, weight: .bold)
        case 3: return UIFont.systemFont(ofSize: body.pointSize + 2, weight: .semibold)
        case 4: return UIFont.systemFont(ofSize: body.pointSize + 1, weight: .semibold)
        default: return UIFont.systemFont(ofSize: body.pointSize, weight: .semibold)
        }
    }

    private func fontWithTraits(_ base: UIFont, traits: MarkdownInlineTraits) -> UIFont {
        var symbolic = base.fontDescriptor.symbolicTraits
        if traits.contains(.bold) { symbolic.insert(.traitBold) }
        if traits.contains(.italic) { symbolic.insert(.traitItalic) }
        if let desc = base.fontDescriptor.withSymbolicTraits(symbolic) {
            return UIFont(descriptor: desc, size: base.pointSize)
        }
        return base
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

private extension UIFont {
    func bolded() -> UIFont {
        guard let desc = fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitBold)) else {
            return self
        }
        return UIFont(descriptor: desc, size: pointSize)
    }
}
