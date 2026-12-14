# Feature Specification: Markdown Code Block Editor with Live Syntax Highlighting

**Feature Branch**: `043-markdown-code-blocks`

**Created**: 2026-12-14

**Status**: Draft

**Input**: User description: "Upgrade fenced Markdown code blocks in Spiti+ so they render as a single unified container inside the note editor (no separate scrolling card) with live syntax highlighting as you type (like Obsidian), Obsidian-style collapsing of fence lines with a subtle language badge when the cursor leaves, auto-closing fences on Enter after typing ```[optional-language], proper code-editor indentation (Tab/Shift-Tab, Return preserving and increasing indentation after opening delimiters, smart outdenting on closing delimiters), code-friendly text input (no smart quotes or autocorrect inside code), and matching syntax highlighting in read mode."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Unified Code Block Surface & Obsidian-Style Fence Visibility (Priority: P1)

When a household member writes or views a fenced Markdown code block in edit mode, the entire block renders as one continuous, evenly padded, rounded code surface rather than disconnected per-line gray bars. While the cursor is inside the code block, the opening and closing fence lines appear in a subtle, dimmed style so the language tag or fences can be edited directly. When the cursor moves outside the code block, the raw fence lines collapse out of view and a subtle language badge identifies the block's language (if specified).

**Why this priority**: Disconnected per-line gray bars, inter-line gaps, and stubby closing-fence boxes are the primary visual defect making code blocks feel broken today.

**Independent Test**: Open a note in edit mode, type a multi-line fenced code block with a language tag (e.g., `json`), verify that all lines sit inside one continuous rounded surface with uniform padding and no gaps in both Light and Dark mode; move the cursor outside the block and verify the fence lines collapse while a subtle language badge remains visible; move the cursor back in and verify the fences reveal cleanly for editing.

**Acceptance Scenarios**:

1. **Given** a note in edit mode, **When** a fenced code block spans multiple lines (including blank lines and the closing fence), **Then** the entire block renders inside a single continuous rounded surface with uniform horizontal and vertical padding, tight monospace line spacing, and no gaps or stubby background boxes on the last line.
2. **Given** a fenced code block with a language tag (such as `json`) in edit mode, **When** the cursor is outside the code block, **Then** the raw opening and closing fence lines are hidden and a subtle language badge is shown inside the unified container.
3. **Given** a fenced code block with collapsed fences in edit mode, **When** the user moves the cursor into the block (via tap, click, or arrow keys), **Then** the opening and closing fence lines reveal in a dimmed style inside the same unified container without jumping layout or breaking text selection.
4. **Given** a note with prose above and below a fenced code block in edit mode, **When** the user selects text starting in prose and dragging into or past the code block, **Then** text selection, copy, cut, paste, and undo work seamlessly across the prose and code boundary as a single document.

---

### User Story 2 - Auto-Closing Fences & Code-Editor Typing Ergonomics (Priority: P1)

When a user types an opening code fence with an optional language tag (e.g., ```` ``` ```` or ```` ```json ````) and presses Return, the editor automatically inserts the matching closing fence on the line below and places the cursor on the empty line between them. While typing inside a code block, the editor behaves like a real code editor: pressing Return preserves the current line's indentation and adds an extra indent level after opening delimiters (such as `{`, `[`, `(`, or trailing `:` in indentation-based formats); typing a closing delimiter on an indented line aligns it back; Tab indents and Shift-Tab outdents; and prose conveniences like smart quotes, smart dashes, and autocorrect do not mangle code.

**Why this priority**: Without auto-closing fences, predictable indentation, and suppression of prose text substitutions, typing JSON or code inside a fenced block feels hostile and requires constant manual fixes.

**Independent Test**: In edit mode, type `hello world`, press Return, type ```` ```json ````, and press Return; verify the closing ```` ``` ```` is inserted below with the cursor on the blank line between fences. Type `{`, press Return, verify the cursor is automatically indented; type `"here": {`, press Return, verify indentation increases again; type `}`, verify closing alignment; press Tab and Shift-Tab to verify indent/outdent; verify straight quotes `"..."` are never converted to curly quotes.

**Acceptance Scenarios**:

1. **Given** a note in edit mode with the cursor at the end of a line containing ```` ``` ```` or ```` ```json ```` (not already inside a code block), **When** the user presses Return, **Then** the editor inserts a newline for the cursor and a matching closing ```` ``` ```` on the following line, positioning the cursor on the blank line between them in one undoable step.
2. **Given** the cursor is inside a fenced code block on a line indented by one or more levels, **When** the user presses Return, **Then** the new line automatically carries the same leading indentation.
3. **Given** the cursor is inside a fenced code block at the end of a line ending with an opening delimiter (such as `{`, `[`, `(`, or `:`), **When** the user presses Return, **Then** the new line indents one level deeper; if the cursor is directly between a matched pair like `{|}`, pressing Return places the closing delimiter on its own properly aligned line below with the cursor indented in between.
4. **Given** the cursor or a multi-line selection is inside a fenced code block, **When** the user presses Tab or Shift-Tab, **Then** the line or selected lines indent or outdent consistently by one indentation unit without moving focus out of the editor.
5. **Given** the cursor is inside a fenced code block, **When** the user types straight quotes (`"`, `'`), double hyphens (`--`), or technical identifiers, **Then** the editor preserves exact ASCII characters without applying smart quotes, smart dashes, auto-capitalization, or autocorrect.

---

### User Story 3 - Live Syntax Highlighting in Edit and Read Modes (Priority: P1)

As a user types inside a language-tagged fenced code block (such as ```` ```json ````, ```` ```swift ````, ```` ```yaml ````, ```` ```bash ````, ```` ```python ````, ```` ```js ````, ```` ```ts ````, ```` ```rust ````, ```` ```sql ````, ```` ```html ````, ```` ```css ````, or ```` ```markdown ````), syntax tokens (keys, strings, numbers, keywords, booleans, types, comments, punctuation) highlight live with readable, theme-aware colors in both Light and Dark mode. When viewing the same note in read mode, the code block card displays the exact same syntax highlighting alongside its language label, horizontal scrolling, and copy action.

**Why this priority**: Live syntax highlighting is explicitly requested by the user ("ideally with syntax markdown as I type, like obsidian does") and makes structured snippets immediately scannable in both edit and read modes.

**Independent Test**: Create a note with `json`, `swift`, `yaml`, and `bash` fenced code blocks. Verify live token coloring updates immediately on each keystroke in edit mode (e.g., typing `"key": 42` in a `json` block colors keys, strings, and numbers distinctly), switch between Light and Dark appearance to confirm legible contrast, and exit edit mode to verify read mode renders the same syntax colors.

**Acceptance Scenarios**:

1. **Given** a fenced code block tagged with a supported language (e.g., `json`), **When** the user types keys, strings, numbers, booleans, `null`, and braces, **Then** each token category is colored live as the user types without visible flicker or typing lag.
2. **Given** a fenced code block whose language tag is edited (e.g., changed from empty to `json`, or from `json` to `yaml`), **When** the language tag changes, **Then** syntax highlighting updates immediately to reflect the new language.
3. **Given** a fenced code block with an unknown or omitted language tag, **When** viewed or edited, **Then** it still renders inside the unified code surface in clean monospace without errors or broken styling.
4. **Given** a note containing language-tagged fenced code blocks, **When** the user switches between Edit mode and Read mode (or between Light and Dark appearance), **Then** both modes display consistent, high-contrast syntax colors.

---

### Edge Cases

- **Unclosed fences while typing**: If a user deletes the closing fence or pastes an unclosed ```` ``` ```` block, the block still renders cleanly as a unified surface without crashing, corrupting surrounding prose, or swallowing checklists/images outside the block.
- **Tilde fences and 4+ backtick fences**: Blocks opened with `~~~` or ````` ```` ````` match their exact delimiter character and minimum length when auto-closing and when parsing.
- **Special Markdown syntax inside code**: Hashtags (`#tag`), wikilinks (`[[Note]]`), emphasis (`*a*`, `**b**`), URLs, and checklist markers (`- [ ]`) inside fenced code blocks MUST remain literal code text and never trigger link/tag pills, autocomplete popups, or checklist conversion.
- **Existing closing fence below**: Pressing Return after an opening fence line when a matching closing fence already exists (e.g., editing an existing block's language line) MUST NOT insert a duplicate closing fence.
- **Undo/Redo**: Auto-inserted closing fences, auto-indentation, and Tab/Shift-Tab edits undo cleanly with standard Undo (`⌘Z`) without corrupting cursor position or Markdown syntax.
- **Multibyte / Emoji / CJK text inside code**: Strings or comments containing emoji or non-ASCII characters highlight at exact boundaries without range crashes or shifted colors.
- **Pasting multi-line code**: Pasting code into an existing fenced code block preserves its exact indentation and immediately syntax-highlights it.
- **Dynamic Type & Accessibility**: Code blocks scale cleanly with the user's configured font size and Dynamic Type settings, maintain readable contrast in Light, Dark, and Increased Contrast appearances, and preserve VoiceOver reading of code content.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: In edit mode, every fenced code block MUST render inside a single continuous, rounded, evenly padded code surface with uniform monospace typography and tight code line spacing, with zero inter-line background gaps and no truncated highlight on the final line.
- **FR-002**: Fenced code blocks MUST remain inline within the unified document editor so text selection, copy/cut/paste, cursor navigation, and undo operate seamlessly across prose and code blocks.
- **FR-003**: When the cursor is outside a fenced code block in edit mode, the raw opening and closing fence lines MUST collapse out of view and display a subtle language badge when a language tag is present. When the cursor enters the block, the fence lines MUST reveal in a subtle dimmed style for direct editing.
- **FR-004**: When the user types a valid opening fence line (such as ```` ``` ````, ```` ```json ````, or `~~~yaml`) outside an existing code block and presses Return, the editor MUST automatically insert a matching closing fence on the line below and place the cursor on the empty line between them—unless a matching closing fence already closes that block.
- **FR-005**: Inside a fenced code block, pressing Return MUST preserve the current line's leading indentation, increase indentation by one level after opening delimiters (such as `{`, `[`, `(`, or trailing `:`), and split an empty matched bracket pair (such as `{|}`) onto three properly aligned lines with the cursor indented on the middle line.
- **FR-006**: Inside a fenced code block, typing a closing delimiter (`}`, `]`, `)`) on a whitespace-only indented line MUST outdent that line by one indentation level when appropriate so closing braces align with their opener.
- **FR-007**: Inside a fenced code block, Tab MUST insert indentation (or indent all selected lines when a multi-line selection is active) and Shift-Tab MUST outdent the current line or selected lines without moving focus away from the editor.
- **FR-008**: Inside a fenced code block, prose text substitutions (smart quotes, smart dashes, auto-capitalization, autocorrect, and spell-checking) MUST be suppressed so code characters remain literal, and MUST restore normally when the cursor returns to prose.
- **FR-009**: Inside a fenced code block, syntax highlighting MUST color tokens live as the user types according to the block's language tag, supporting common formats and languages (at minimum: JSON, YAML, Swift, Bash/Shell, Python, JavaScript/TypeScript, Rust, SQL, HTML/XML, CSS, Markdown, C/Go, plus common aliases like `sh`, `zsh`, `js`, `ts`, `py`, `yml`, `md`, `rb`, `toml`, `diff`) with a clean monochrome fallback for unrecognized or empty language tags.
- **FR-010**: Read mode code block cards MUST apply the same syntax highlighting and Light/Dark theme palette as edit mode while preserving their existing language header, horizontal scrolling, and copy action.
- **FR-011**: All edits inside and around fenced code blocks MUST preserve underlying plain-text Markdown byte-for-byte with no proprietary metadata or hidden characters written to disk (aligning with Household Apps Constitution Principle III).
- **FR-012**: Special Markdown constructs (`#tags`, `[[wikilinks]]`, URLs, emphasis markers, checklist syntax) inside fenced code blocks MUST never be styled as prose, converted to links/tags/checklists, or trigger prose autocomplete popups.
- **FR-013**: The feature MUST respect the note's locked/read-only state (Constitution Principle I & IV): locked notes remain strictly non-editable while still rendering syntax-highlighted code blocks.

### Key Entities

- **Fenced Code Block**: A contiguous Markdown block delimited by matching opening and closing fence lines (backticks or tildes), with an optional language info string, code body lines, and source character bounds.
- **Syntax Token Span**: A typed range within a code block's body (such as keyword, string, key, number, comment, type, function, operator, punctuation, or constant) mapped to an adaptive Light/Dark semantic color.
- **Code Block Edit Action**: A deterministic text-edit transformation (auto-close fence, smart Return indentation, closing-delimiter outdent, Tab/Shift-Tab indent, Backspace indent step) applied to a code block's source text and cursor selection.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Typing ```` ```json ```` followed by Return, `{`, Return, `"here": {`, Return produces a properly closed, cleanly indented, live syntax-highlighted JSON block inside a single gap-free rounded container with zero manual fence closing or quote fixes.
- **SC-002**: Visual inspection on iPhone, iPad, and Mac Catalyst in both Light and Dark mode (and at standard and large accessibility text sizes) shows zero inter-line background gaps, zero stubby closing-fence boxes, and readable token contrast across both edit and read modes.
- **SC-003**: 100% of automated round-trip and editing behavior tests pass, confirming lossless Markdown persistence, accurate auto-closing, indentation/outdentation, undo/redo, and multibyte character safety.
- **SC-004**: Keystroke response inside notes containing multiple code blocks remains instantaneous (highlighting completes well within a single display frame with no perceived typing lag or flicker).

## Assumptions

- Indentation inside code blocks defaults to 2 spaces (consistent with JSON, YAML, and Markdown conventions in Spiti+ notes), while respecting tabs if the current line already uses tab indentation.
- The feature targets iOS 26.0+ (iPhone and iPad) and Mac Catalyst; Android is out of scope until an Android note editor exists.
- Line numbers, code folding, and IDE-style code completion are intentionally excluded to keep notes clean and calm for household use.
- Permissions and data boundaries: all syntax highlighting and editing logic runs 100% locally on device with zero network calls or external data sharing (Constitution Principle II).
