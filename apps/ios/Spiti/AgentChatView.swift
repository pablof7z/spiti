import SwiftUI

struct AgentChatView: View {
    @ObservedObject var agentStore: AgentStore
    let initialSessionID: UUID?
    let onOpenNote: (String) -> Void

    @State private var sessionID: UUID?
    @State private var draftText: String = ""
    @FocusState private var composerFocused: Bool

    init(agentStore: AgentStore, initialSessionID: UUID?, onOpenNote: @escaping (String) -> Void) {
        self.agentStore = agentStore
        self.initialSessionID = initialSessionID
        self.onOpenNote = onOpenNote
        _sessionID = State(initialValue: initialSessionID)
    }

    private var currentSession: AgentSessionSummary? {
        guard let sessionID else { return nil }
        return agentStore.sessions.first { $0.id == sessionID }
    }

    private var messages: [AgentTranscriptItem] {
        guard let sessionID else { return [] }
        return agentStore.transcripts[sessionID] ?? []
    }

    private var isStreaming: Bool {
        guard let sessionID else { return false }
        return agentStore.streamingSessionIDs.contains(sessionID) || currentSession?.status == .running
    }

    var body: some View {
        VStack(spacing: 0) {
            if agentStore.isPaused {
                bannerRow(
                    icon: "pause.circle.fill",
                    text: "Agent is paused. Ask an operator to resume it.",
                    tint: .orange
                )
            } else if agentStore.isOffline {
                bannerRow(
                    icon: "wifi.slash",
                    text: "Offline — reconnect to send messages.",
                    tint: HighContrastTint.secondaryText
                )
            }

            if let err = agentStore.sendErrorMessage, !err.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("Dismiss") {
                        agentStore.sendErrorMessage = nil
                    }
                    .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))
                .accessibilityIdentifier("agent-send-error-banner")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.largeTitle)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                Text("Start a Household Agent Session")
                                    .font(.headline)
                                Text("Ask it to research options, summarize notes, or update unlocked Spiti+ documents live.")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                            .padding(.horizontal, 24)
                        } else {
                            ForEach(messages) { item in
                                AgentMessageBubble(item: item, onOpenNote: onOpenNote)
                                    .id(item.id)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .onChange(of: messages.last?.text) { _, _ in
                    if let lastID = messages.last?.id {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: messages.count) { _, _ in
                    if let lastID = messages.last?.id {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }

            Divider()
            composerBar
        }
        .navigationTitle(currentSession?.title ?? "New Session")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sessionID) {
            if let sessionID {
                await agentStore.openSession(sessionID)
            } else {
                composerFocused = true
            }
        }
    }

    private func bannerRow(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground))
    }

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Ask the household agent…", text: $draftText, axis: .vertical)
                .lineLimit(1...6)
                .submitLabel(.send)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .focused($composerFocused)
                .disabled(agentStore.isPaused || agentStore.isLocalFolderOnly)
                .onSubmit {
                    if canSend && !isStreaming {
                        sendCurrentDraft()
                    }
                }
                .onKeyPress(keys: [.return], phases: .down) { press in
                    // Shift+Return or Option+Return inserts a newline; plain Return / Cmd+Return sends.
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                        return .ignored
                    }
                    if canSend && !isStreaming {
                        sendCurrentDraft()
                    }
                    return .handled
                }
                .accessibilityIdentifier("agent-composer-field")

            if isStreaming, let activeID = sessionID {
                Button {
                    Task { await agentStore.stop(sessionID: activeID) }
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.red)
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Stop agent")
                .accessibilityIdentifier("agent-stop-button")
            } else {
                Button {
                    sendCurrentDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSend ? HighContrastTint.linkText : Color(.tertiaryLabel))
                }
                .disabled(!canSend)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Send message")
                .accessibilityIdentifier("agent-send-button")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var canSend: Bool {
        !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !agentStore.isPaused
            && !agentStore.isLocalFolderOnly
    }

    private func sendCurrentDraft() {
        let pending = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pending.isEmpty else { return }
        draftText = ""
        Task {
            let previousError = agentStore.sendErrorMessage
            let resolvedID = await agentStore.sendPrompt(text: pending, in: sessionID)
            if let resolvedID {
                sessionID = resolvedID
            }
            // Preserve user's draft if sending failed so nothing is lost.
            if agentStore.sendErrorMessage != nil && agentStore.sendErrorMessage != previousError {
                draftText = pending
            }
        }
    }
}

private struct AgentMessageBubble: View {
    let item: AgentTranscriptItem
    let onOpenNote: (String) -> Void

    var body: some View {
        VStack(alignment: item.role == .user ? .trailing : .leading, spacing: 8) {
            if item.role == .assistant && !item.activities.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(item.activities) { activity in
                        HStack(spacing: 6) {
                            if activity.state == .running {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: activity.state == .error ? "exclamationmark.circle" : "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(activity.state == .error ? .red : HighContrastTint.linkText)
                            }
                            Text(activity.label)
                                .font(.caption)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                    }
                }
            }

            if !item.text.isEmpty || item.status == .streaming {
                HStack {
                    if item.role == .user { Spacer(minLength: 40) }
                    Group {
                        if item.text.isEmpty && item.status == .streaming {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Thinking…")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        } else if item.role == .user {
                            Text(item.text)
                                .font(.body)
                                .foregroundStyle(Color.white)
                                .textSelection(.enabled)
                        } else {
                            AgentMarkdownView(markdown: item.text, onOpenNote: onOpenNote)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(item.role == .user ? Self.userBubbleFill : Color(.secondarySystemBackground))
                    )
                    if item.role == .assistant { Spacer(minLength: 24) }
                }
            }

            if item.role == .assistant && !item.editedPaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(item.editedPaths, id: \.self) { path in
                            Button {
                                onOpenNote(path)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(HighContrastTint.linkText)
                                    Text("Open \(WorkspacePath.displayName(for: path))")
                                        .foregroundStyle(Color(.label))
                                }
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(Color(.secondarySystemBackground))
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color(.separator), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("agent-note-chip-\(path)")
                        }
                    }
                }
            }

            if item.status == .stopped {
                Text("Stopped")
                    .font(.caption2)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
    }

    private static let userBubbleFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.45, green: 0.19, blue: 0.06, alpha: 1.0)
            : UIColor(red: 0.56, green: 0.22, blue: 0.07, alpha: 1.0)
    })
}

enum AgentMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case bulletItem(indent: Int, text: String)
    case numberedItem(indent: Int, number: String, text: String)
    case blockquote(text: String)
    case codeBlock(language: String?, code: String)
    case divider
    case paragraph(text: String)

    static func parse(_ source: String) -> [AgentMarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [AgentMarkdownBlock] = []
        var paragraphLines: [String] = []
        var inCodeBlock = false
        var codeLanguage: String?
        var codeLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphLines.removeAll(keepingCapacity: true)
            if !joined.isEmpty {
                blocks.append(.paragraph(text: joined))
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeBlock {
                    blocks.append(.codeBlock(language: codeLanguage, code: codeLines.joined(separator: "\n")))
                    codeLines.removeAll(keepingCapacity: true)
                    codeLanguage = nil
                    inCodeBlock = false
                } else {
                    flushParagraph()
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLanguage = lang.isEmpty ? nil : lang
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            // Horizontal rule: --- / *** / ___
            if trimmed.count >= 3,
               let first = trimmed.first,
               (first == "-" || first == "*" || first == "_"),
               trimmed.allSatisfy({ $0 == first || $0 == " " }) {
                flushParagraph()
                blocks.append(.divider)
                continue
            }

            // Heading: # .. ######
            if let heading = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: heading.level, text: heading.text))
                continue
            }

            // Blockquote: > ...
            if trimmed.hasPrefix(">") {
                flushParagraph()
                let content = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                blocks.append(.blockquote(text: content))
                continue
            }

            // Bullet list: -, *, +
            if let bullet = parseBullet(line) {
                flushParagraph()
                blocks.append(.bulletItem(indent: bullet.indent, text: bullet.text))
                continue
            }

            // Ordered list: 1. ...
            if let numbered = parseNumbered(line) {
                flushParagraph()
                blocks.append(.numberedItem(indent: numbered.indent, number: numbered.number, text: numbered.text))
                continue
            }

            paragraphLines.append(line)
        }

        if inCodeBlock {
            blocks.append(.codeBlock(language: codeLanguage, code: codeLines.joined(separator: "\n")))
        } else {
            flushParagraph()
        }

        return blocks
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.first == " " else { return nil }
        let text = rest.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (level, text)
    }

    private static func leadingIndentLevel(_ line: String) -> (indent: Int, rest: Substring) {
        var spaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            if line[idx] == " " {
                spaces += 1
            } else if line[idx] == "\t" {
                spaces += 2
            } else {
                break
            }
            idx = line.index(after: idx)
        }
        return (spaces / 2, line[idx...])
    }

    private static func parseBullet(_ line: String) -> (indent: Int, text: String)? {
        let (indent, rest) = leadingIndentLevel(line)
        guard let first = rest.first, first == "-" || first == "*" || first == "+" else { return nil }
        let afterMarker = rest.dropFirst()
        guard afterMarker.first == " " else { return nil }
        return (indent, String(afterMarker.dropFirst()))
    }

    private static func parseNumbered(_ line: String) -> (indent: Int, number: String, text: String)? {
        let (indent, rest) = leadingIndentLevel(line)
        var digits = ""
        var idx = rest.startIndex
        while idx < rest.endIndex, rest[idx].isNumber {
            digits.append(rest[idx])
            idx = rest.index(after: idx)
        }
        guard !digits.isEmpty, idx < rest.endIndex, rest[idx] == "." else { return nil }
        let afterDot = rest.index(after: idx)
        guard afterDot < rest.endIndex, rest[afterDot] == " " else { return nil }
        let textStart = rest.index(after: afterDot)
        return (indent, digits, String(rest[textStart...]))
    }

    private static let markdownLinkOrURLPattern = try! NSRegularExpression(
        pattern: #"\[[^\]\n]+\]\([^)\n]+\)|https?://\S+"#
    )
    private static let standaloneNotePathPattern = try! NSRegularExpression(
        pattern: #"`?([A-Za-z0-9_\p{L}\-]+(?:/[A-Za-z0-9_\p{L}\-]+)*\.md)`?"#
    )

    /// Converts standalone `.md` workspace paths (bare or inline-code wrapped) into clickable
    /// `spiti-note://` Markdown links while leaving existing Markdown links and web URLs intact.
    static func linkifyNotePaths(_ text: String) -> String {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let protectedRanges = markdownLinkOrURLPattern.matches(in: text, range: fullRange).map(\.range)
        let matches = standaloneNotePathPattern.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return text }

        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            if protectedRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            // Skip paths preceded by `/` (like `/Users/.../foo.md`) or `(` (already a link target).
            if match.range.location > 0 {
                let prev = ns.substring(with: NSRange(location: match.range.location - 1, length: 1))
                if prev == "/" || prev == "(" || prev == ":" {
                    continue
                }
            }
            let path = ns.substring(with: match.range(at: 1))
            guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { continue }
            let replacement = "[\(path)](spiti-note://open/\(encoded))"
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    static func resolveNotePath(from url: URL) -> String? {
        if url.scheme == "spiti-note" {
            let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return raw.isEmpty ? nil : raw
        }
        if url.scheme == nil {
            let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if raw.lowercased().hasSuffix(".md"), !raw.isEmpty {
                return raw
            }
        }
        return nil
    }
}

private struct AgentMarkdownView: View {
    let markdown: String
    let onOpenNote: (String) -> Void
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif

    private var blocks: [AgentMarkdownBlock] {
        AgentMarkdownBlock.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block, isFirst: index == 0)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            if let notePath = AgentMarkdownBlock.resolveNotePath(from: url) {
                onOpenNote(notePath)
                return .handled
            }
            #if targetEnvironment(macCatalyst)
            if let webURL = WorkspacePath.webURL(from: url.absoluteString), let openWebLink {
                if MacKeyModifiers.isCommandPressed {
                    MacKeyModifiers.clear()
                    openWebLink(webURL, .backgroundTab)
                    return .handled
                }
                if MacKeyModifiers.isShiftPressed {
                    MacKeyModifiers.clear()
                    openWebLink(webURL, .splitVertical)
                    return .handled
                }
            }
            #endif
            return .systemAction
        })
    }

    @ViewBuilder
    private func blockView(_ block: AgentMarkdownBlock, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            inlineText(text)
                .font(headingFont(for: level))
                .foregroundStyle(.primary)
                .padding(.top, isFirst ? 0 : 8)

        case .bulletItem(let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(indent == 0 ? "•" : "◦")
                    .font(.body)
                    .foregroundStyle(HighContrastTint.secondaryText)
                inlineText(text)
                    .font(.body)
                    .foregroundStyle(.primary)
            }
            .padding(.leading, CGFloat(min(indent, 4)) * 14)

        case .numberedItem(let indent, let number, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(number).")
                    .font(.body)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .monospacedDigit()
                inlineText(text)
                    .font(.body)
                    .foregroundStyle(.primary)
            }
            .padding(.leading, CGFloat(min(indent, 4)) * 14)

        case .blockquote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(HighContrastTint.linkText.opacity(0.6))
                    .frame(width: 3)
                inlineText(text)
                    .font(.body)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
            .padding(.vertical, 2)

        case .codeBlock(_, let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.callout.monospaced())
                    .foregroundStyle(.primary)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
            )

        case .divider:
            Divider()
                .padding(.vertical, 4)

        case .paragraph(let text):
            inlineText(text)
                .font(.body)
                .foregroundStyle(.primary)
        }
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .title3.weight(.bold)
        case 2: return .headline.weight(.bold)
        default: return .subheadline.weight(.bold)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        let linked = AgentMarkdownBlock.linkifyNotePaths(raw)
        if let attributed = try? AttributedString(
            markdown: linked,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(raw)
    }
}
