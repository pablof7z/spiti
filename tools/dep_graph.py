#!/usr/bin/env python3
"""Cross-boundary effect/dependency graph verifier and visualizer.

Analyzes Swift <-> UniFFI / query_plugin <-> Rust in Spiti+ (household):
  1. Maps Swift Views, Stores, Plugin Feeds, FFI/plugin queries, Rust handlers,
     and effect sinks (FS_IO, CRYPTO_DERIVE, PROCESS_SPAWN, FULL_SCAN,
     STATE_MUTATION, GLOBAL_BROADCAST).
  2. Flags three discrete selectable architectural rules:
       - rust-query-purity (Tier 1 hard gate): read/query/wait FFI bridges,
         PathProvider read/wait methods, and #[uniffi::export] read/wait FFI
         functions reaching side-effect sinks (FS_IO, CRYPTO_DERIVE,
         PROCESS_SPAWN, STATE_MUTATION as error; FULL_SCAN as warning).
       - inverted-signal-fanout (Tier 1 hard gate): background/plugin feeds or
         polling loops mutating a GlobalBroadcaster (@Published / @Observable /
         objectWillChange.send() observed by >= 5 SwiftUI Views) instead of a
         scoped signal.
       - swift-ui-render-purity (Tier 2 advisory / optional gate): SwiftUI
         `body` render passes synchronously reaching side-effect sinks.
  3. Renders collision-free, crisp Mermaid subgraphs scoped to an entry point
     or hunk-level git diff, accurately highlighting violating edges.
"""

from __future__ import annotations

import argparse
import bisect
import collections
import dataclasses
import functools
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys

SKIP_DIRS = {
    "build",
    ".build",
    ".swiftpm",
    "target",
    "DerivedData",
    "Tests",
    "SpitiTests",
    "SpitiUIReviewTests",
    ".git",
    ".worktrees",
    "node_modules",
}

VALID_RULES = (
    "rust-query-purity",
    "inverted-signal-fanout",
    "swift-ui-render-purity",
)

# ---------------------------------------------------------------------------
# Graph data model
# ---------------------------------------------------------------------------


@dataclasses.dataclass
class Node:
    id: str
    label: str
    kind: str  # SwiftView, SwiftStore, SwiftFunc, PluginFeed, FfiBridge, RustFunc, GlobalBroadcaster, ScopedSignal, EffectSink
    lang: str  # swift, rust, bridge, sink
    file: str = ""
    line: int = 0
    end_line: int = 0
    owner: str = ""
    meta: dict = dataclasses.field(default_factory=dict)


@dataclasses.dataclass
class Edge:
    src: str
    dst: str
    kind: str  # calls, reads_signal, mutates_broadcast, mutates_scoped, observes_store, ffi_query, sink_effect, sink_bridge
    file: str = ""
    line: int = 0
    detail: str = ""
    deferred: bool = False
    cold_init: bool = False


@dataclasses.dataclass
class Violation:
    rule: str  # rust-query-purity | inverted-signal-fanout | swift-ui-render-purity
    severity: str  # error | warning
    summary: str
    entry: str
    target: str
    path: list[str]
    edges: list[Edge]
    details: dict = dataclasses.field(default_factory=dict)


class DepGraph:
    def __init__(self) -> None:
        self.nodes: dict[str, Node] = {}
        self.edges: list[Edge] = []
        self._edge_by_key: dict[tuple[str, str, str, str], Edge] = {}
        self.out_adj: dict[str, list[Edge]] = collections.defaultdict(list)
        self.in_adj: dict[str, list[Edge]] = collections.defaultdict(list)

    def add_node(self, node: Node) -> Node:
        existing = self.nodes.get(node.id)
        if existing is None:
            self.nodes[node.id] = node
            return node
        if not existing.file and node.file:
            existing.file = node.file
            existing.line = node.line
            existing.end_line = node.end_line
        elif existing.end_line < node.end_line and existing.file == node.file:
            existing.end_line = node.end_line
        if existing.kind == "SwiftFunc" and node.kind != "SwiftFunc":
            existing.kind = node.kind
        existing.meta.update(node.meta)
        return existing

    def add_edge(self, edge: Edge) -> None:
        if edge.src == edge.dst:
            return
        key = (edge.src, edge.dst, edge.kind, edge.detail)
        existing = self._edge_by_key.get(key)
        if existing is not None:
            if not edge.deferred:
                existing.deferred = False
            if not edge.cold_init:
                existing.cold_init = False
            return
        self._edge_by_key[key] = edge
        self.edges.append(edge)
        self.out_adj[edge.src].append(edge)
        self.in_adj[edge.dst].append(edge)


# ---------------------------------------------------------------------------
# Fast line index & blanking helpers
# ---------------------------------------------------------------------------

_NON_NL_RE = re.compile(r"[^\n]+")


def _blank_preserving_newlines(s: str) -> str:
    if "\n" not in s:
        return " " * len(s)
    return _NON_NL_RE.sub(lambda m: " " * len(m.group(0)), s)


def _blank_spans(text: str, spans: list[tuple[int, int]]) -> str:
    if not spans:
        return text
    ordered = sorted(spans)
    merged: list[tuple[int, int]] = []
    for s, e in ordered:
        if s >= e:
            continue
        if merged and s <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(merged[-1][1], e))
        else:
            merged.append((s, e))
    if not merged:
        return text
    parts: list[str] = []
    cur = 0
    for s, e in merged:
        if cur < s:
            parts.append(text[cur:s])
        parts.append(_blank_preserving_newlines(text[s:e]))
        cur = e
    if cur < len(text):
        parts.append(text[cur:])
    return "".join(parts)


class LineIndex:
    """O(log N) offset -> 1-based line number lookup."""

    __slots__ = ("_nl",)

    def __init__(self, text: str) -> None:
        nl: list[int] = []
        pos = text.find("\n")
        while pos != -1:
            nl.append(pos)
            pos = text.find("\n", pos + 1)
        self._nl = nl

    def line_at(self, pos: int) -> int:
        return bisect.bisect_left(self._nl, pos) + 1


def line_number_at(text: str, pos: int) -> int:
    return text.count("\n", 0, pos) + 1


# ---------------------------------------------------------------------------
# Regex-accelerated single-pass Rust & Swift lexers (exact length & lines)
# ---------------------------------------------------------------------------

_RUST_LEX_TRIGGER_RE = re.compile(
    r'//|/\*|(?<![A-Za-z0-9_])(?:[bc]?r#*"|[bc]"|b\')|"|\''
)
_BLOCK_COMMENT_TOKEN_RE = re.compile(r"/\*|\*/")


def _is_ident_char(ch: str) -> bool:
    return ch.isalnum() or ch == "_"


def lex_rust(text: str) -> tuple[str, str]:
    """Return `(clean_no_strings, clean_with_strings)` in a single fast pass.

    Preserves exact string length and line numbers in both outputs.
    Handles // comments, nested /* /* */ */ block comments, raw strings
    (r"...", r#"..."#, br#"..."#, cr#"..."#), regular/byte/c strings, and
    char/byte-char literals ('{', '}', '"', '\\'', '\\u{7d}', b'{') while
    preserving lifetimes ('a, 'static, '_).
    """
    n = len(text)
    no_str: list[str] = []
    with_str: list[str] = []
    pos = 0

    while pos < n:
        m = _RUST_LEX_TRIGGER_RE.search(text, pos)
        if not m:
            tail = text[pos:]
            no_str.append(tail)
            with_str.append(tail)
            break

        start = m.start()
        if start > pos:
            chunk = text[pos:start]
            no_str.append(chunk)
            with_str.append(chunk)

        tok = m.group(0)

        # 1. Line comment //
        if tok == "//":
            nl = text.find("\n", m.end())
            end = nl if nl != -1 else n
            blank = " " * (end - start)
            no_str.append(blank)
            with_str.append(blank)
            pos = end
            continue

        # 2. Nested block comment /* ... */
        if tok == "/*":
            depth = 1
            cur = m.end()
            while depth > 0:
                bm = _BLOCK_COMMENT_TOKEN_RE.search(text, cur)
                if not bm:
                    cur = n
                    break
                if bm.group(0) == "/*":
                    depth += 1
                else:
                    depth -= 1
                cur = bm.end()
            blank = _blank_preserving_newlines(text[start:cur])
            no_str.append(blank)
            with_str.append(blank)
            pos = cur
            continue

        # 3. Raw strings: r"...", r#"..."#, br#"..."#, cr#"..."#
        if tok.endswith('"') and "r" in tok:
            hashes = tok.count("#")
            close_seq = '"' + ("#" * hashes)
            end_q = text.find(close_seq, m.end())
            end = (end_q + len(close_seq)) if end_q != -1 else n
            seg = text[start:end]
            no_str.append(_blank_preserving_newlines(seg))
            with_str.append(seg)
            pos = end
            continue

        # 4. Regular / byte / c string: "...", b"...", c"..."
        if tok.endswith('"'):
            i = m.end()
            while i < n:
                ch = text[i]
                if ch == "\\":
                    i += 2
                elif ch == '"':
                    i += 1
                    break
                else:
                    i += 1
            end = min(i, n)
            seg = text[start:end]
            no_str.append(_blank_preserving_newlines(seg))
            with_str.append(seg)
            pos = end
            continue

        # 5. Char literal '...' or byte char literal b'...' (preserving lifetimes 'a / 'static / '_)
        quote_pos = m.end() - 1
        matched_end = -1
        if quote_pos + 1 < n:
            nxt = text[quote_pos + 1]
            if nxt == "\\" and quote_pos + 2 < n:
                esc = text[quote_pos + 2]
                if esc == "u" and quote_pos + 3 < n and text[quote_pos + 3] == "{":
                    j = text.find("}", quote_pos + 4)
                    if j != -1 and j + 1 < n and text[j + 1] == "'" and "\n" not in text[quote_pos + 4 : j]:
                        matched_end = j + 2
                elif esc == "x" and quote_pos + 5 < n and text[quote_pos + 5] == "'":
                    matched_end = quote_pos + 6
                elif quote_pos + 3 < n and text[quote_pos + 3] == "'":
                    matched_end = quote_pos + 4
            elif nxt not in ("'", "\n", "\r", "\\") and quote_pos + 2 < n and text[quote_pos + 2] == "'":
                matched_end = quote_pos + 3

        if matched_end != -1:
            seg = text[start:matched_end]
            no_str.append(" " * len(seg))
            with_str.append(seg)
            pos = matched_end
        else:
            # Lifetime token (e.g. 'a, 'static, '_): keep verbatim!
            no_str.append(tok)
            with_str.append(tok)
            pos = m.end()

    return "".join(no_str), "".join(with_str)


def strip_rust_comments_and_strings(text: str, keep_strings: bool = False) -> str:
    clean, with_str = lex_rust(text)
    return with_str if keep_strings else clean


_SWIFT_LEX_TRIGGER_RE = re.compile(r'//|/\*|#+"|"')


def lex_swift(text: str) -> tuple[str, str]:
    """Return `(clean_no_strings, clean_with_strings)` in a single fast pass."""
    n = len(text)
    no_str: list[str] = []
    with_str: list[str] = []
    pos = 0

    while pos < n:
        m = _SWIFT_LEX_TRIGGER_RE.search(text, pos)
        if not m:
            tail = text[pos:]
            no_str.append(tail)
            with_str.append(tail)
            break

        start = m.start()
        if start > pos:
            chunk = text[pos:start]
            no_str.append(chunk)
            with_str.append(chunk)

        tok = m.group(0)

        # 1. Line comment //
        if tok == "//":
            nl = text.find("\n", m.end())
            end = nl if nl != -1 else n
            blank = " " * (end - start)
            no_str.append(blank)
            with_str.append(blank)
            pos = end
            continue

        # 2. Nested block comment /* ... */
        if tok == "/*":
            depth = 1
            cur = m.end()
            while depth > 0:
                bm = _BLOCK_COMMENT_TOKEN_RE.search(text, cur)
                if not bm:
                    cur = n
                    break
                if bm.group(0) == "/*":
                    depth += 1
                else:
                    depth -= 1
                cur = bm.end()
            blank = _blank_preserving_newlines(text[start:cur])
            no_str.append(blank)
            with_str.append(blank)
            pos = cur
            continue

        # 3. Raw strings #"..."# or #"""..."""#
        if tok.startswith("#"):
            hashes = len(tok) - 1
            if text.startswith('"""', m.end() - 1):
                close_seq = '"""' + ("#" * hashes)
                end_q = text.find(close_seq, m.end() + 2)
                end = (end_q + len(close_seq)) if end_q != -1 else n
            else:
                close_seq = '"' + ("#" * hashes)
                esc_seq = "\\" + ("#" * hashes)
                i = m.end()
                while i < n:
                    if text.startswith(esc_seq, i):
                        i += len(esc_seq) + 1
                    elif text.startswith(close_seq, i):
                        i += len(close_seq)
                        break
                    elif text[i] == "\n":
                        break
                    else:
                        i += 1
                end = min(i, n)
            seg = text[start:end]
            no_str.append(_blank_preserving_newlines(seg))
            with_str.append(seg)
            pos = end
            continue

        # 4. Multiline string """..."""
        if text.startswith('"""', start):
            i = start + 3
            while i < n:
                if text[i] == "\\" and i + 1 < n:
                    i += 2
                elif text.startswith('"""', i):
                    i += 3
                    break
                else:
                    i += 1
            end = min(i, n)
            seg = text[start:end]
            no_str.append(_blank_preserving_newlines(seg))
            with_str.append(seg)
            pos = end
            continue

        # 5. Regular string "..." (handling \( ... ) interpolations with nested quotes)
        i = start + 1
        while i < n:
            ch = text[i]
            if ch == "\\" and i + 1 < n:
                if text[i + 1] == "(":
                    i += 2
                    pdepth = 1
                    while i < n and pdepth > 0:
                        c2 = text[i]
                        if c2 == '"':
                            i += 1
                            while i < n:
                                if text[i] == "\\" and i + 1 < n:
                                    i += 2
                                elif text[i] == '"':
                                    i += 1
                                    break
                                elif text[i] == "\n":
                                    break
                                else:
                                    i += 1
                        elif c2 == "(":
                            pdepth += 1
                            i += 1
                        elif c2 == ")":
                            pdepth -= 1
                            i += 1
                        elif c2 == "\n":
                            break
                        else:
                            i += 1
                else:
                    i += 2
            elif ch == '"':
                i += 1
                break
            elif ch == "\n":
                break
            else:
                i += 1
        end = min(i, n)
        seg = text[start:end]
        no_str.append(_blank_preserving_newlines(seg))
        with_str.append(seg)
        pos = end

    return "".join(no_str), "".join(with_str)


def strip_swift_comments_and_strings(text: str, keep_strings: bool = False) -> str:
    clean, with_str = lex_swift(text)
    return with_str if keep_strings else clean


@functools.lru_cache(maxsize=16)
def _delim_regex(open_ch: str, close_ch: str) -> re.Pattern[str]:
    return re.compile(f"[{re.escape(open_ch)}{re.escape(close_ch)}]")


def find_matching_delim(code: str, open_idx: int, open_ch: str, close_ch: str) -> int:
    if open_idx < 0 or open_idx >= len(code) or code[open_idx] != open_ch:
        return -1
    depth = 0
    for m in _delim_regex(open_ch, close_ch).finditer(code, open_idx):
        if m.group(0) == open_ch:
            depth += 1
        else:
            depth -= 1
            if depth == 0:
                return m.start()
    return -1


def find_matching_brace(code: str, open_idx: int) -> int:
    return find_matching_delim(code, open_idx, "{", "}")


# ---------------------------------------------------------------------------
# Balanced-paren SwiftUI deferred closure stripper
# ---------------------------------------------------------------------------

_DEFERRED_SWIFT_MODIFIERS = {
    "task",
    "onAppear",
    "onDisappear",
    "onChange",
    "onReceive",
    "onSubmit",
    "onTapGesture",
    "onLongPressGesture",
    "onDelete",
    "onMove",
    "onOpenURL",
    "refreshable",
    "swipeActions",
    "contextMenu",
    "confirmationDialog",
    "alert",
    "sheet",
    "fullScreenCover",
    "popover",
    "fileImporter",
    "fileExporter",
    "dropDestination",
    "draggable",
    "onHover",
    "onKeyPress",
    "onExitCommand",
}

_MULTI_TRAILING_DEFERRED_MODIFIERS = {
    "alert",
    "confirmationDialog",
    "sheet",
    "fullScreenCover",
    "popover",
    "swipeActions",
    "contextMenu",
}

_DEFERRED_SWIFT_MOD_ALT = "|".join(sorted(_DEFERRED_SWIFT_MODIFIERS))

_DEFERRED_SWIFT_STARTER_RE = re.compile(
    rf"""
      (?P<mod>\.(?P<mod_name>{_DEFERRED_SWIFT_MOD_ALT})\b)
    | (?P<task>\bTask(?:\.detached)?\b)
    | (?P<dispatch>\bDispatchQueue\.[A-Za-z0-9_.]+\.async(?:After)?\b)
    | (?P<with_anim>\bwithAnimation\b)
    | (?P<button>\bButton\b)
    | (?P<navlink>\bNavigationLink\b)
    | (?P<brace_trigger>[:=][ \t\r\n]*\{{)
    """,
    re.VERBOSE,
)

_DEFERRED_LABEL_BACK_RE = re.compile(
    r"\b(?:action|perform|set|completion|handler|on[A-Z][A-Za-z0-9_]*|resolve[A-Z][A-Za-z0-9_]*)\s*$"
)

_TRAILING_LABEL_RE = re.compile(r"[ \t\r\n]*([A-Za-z_][A-Za-z0-9_]*)\s*:\s*\{")


def _skip_ws(s: str, idx: int) -> int:
    n = len(s)
    while idx < n and s[idx] in " \t\r\n":
        idx += 1
    return idx


def _collect_deferred_swift_spans(clean: str, base_offset: int = 0) -> list[tuple[int, int]]:
    """Collect `(start, end)` spans of deferred closure bodies using balanced-paren scanning."""
    spans: list[tuple[int, int]] = []
    n = len(clean)
    pos = 0

    while pos < n:
        m = _DEFERRED_SWIFT_STARTER_RE.search(clean, pos)
        if not m:
            break

        if m.group("brace_trigger") is not None:
            trig_pos = m.start()
            trig_ch = clean[trig_pos]
            open_idx = m.end() - 1
            if trig_ch == ":":
                # Check if label preceding `:` is action:/perform:/on*:/resolve*: etc.
                pre = clean[max(0, trig_pos - 48) : trig_pos]
                if not _DEFERRED_LABEL_BACK_RE.search(pre):
                    pos = m.end()
                    continue
                close_idx = find_matching_brace(clean, open_idx)
                if close_idx != -1:
                    spans.append((base_offset + open_idx + 1, base_offset + close_idx))
                    pos = close_idx + 1
                else:
                    pos = m.end()
                continue
            else:
                # `= { ... }`: reject `==`, `!=`, `<=`, `>=`, `=>`, and IIFE `= { ... }()`
                if trig_pos > 0 and clean[trig_pos - 1] in "=!<>":
                    pos = m.end()
                    continue
                close_idx = find_matching_brace(clean, open_idx)
                if close_idx != -1:
                    after = _skip_ws(clean, close_idx + 1)
                    if after < n and clean[after] == "(":
                        pos = open_idx + 1
                    else:
                        spans.append((base_offset + open_idx + 1, base_offset + close_idx))
                        pos = close_idx + 1
                else:
                    pos = m.end()
                continue

        if m.group("mod") is not None:
            mod_name = m.group("mod_name")
            cur = _skip_ws(clean, m.end())
            if cur < n and clean[cur] == "(":
                p_close = find_matching_delim(clean, cur, "(", ")")
                if p_close == -1:
                    pos = m.end()
                    continue
                inner = clean[cur + 1 : p_close]
                if "{" in inner:
                    spans.extend(_collect_deferred_swift_spans(inner, base_offset + cur + 1))
                cur = _skip_ws(clean, p_close + 1)
            if cur < n and clean[cur] == "{":
                close_idx = find_matching_brace(clean, cur)
                if close_idx != -1:
                    spans.append((base_offset + cur + 1, base_offset + close_idx))
                    end_pos = close_idx + 1
                    if mod_name in _MULTI_TRAILING_DEFERRED_MODIFIERS:
                        while True:
                            tm = _TRAILING_LABEL_RE.match(clean, end_pos)
                            if not tm:
                                break
                            t_open = tm.end() - 1
                            t_close = find_matching_brace(clean, t_open)
                            if t_close == -1:
                                break
                            spans.append((base_offset + t_open + 1, base_offset + t_close))
                            end_pos = t_close + 1
                    pos = end_pos
                    continue
            pos = cur if cur > m.end() else m.end()
            continue

        kind_is_button = m.group("button") is not None
        kind_is_navlink = m.group("navlink") is not None
        cur = _skip_ws(clean, m.end())
        paren_inner = ""
        if cur < n and clean[cur] == "(":
            p_close = find_matching_delim(clean, cur, "(", ")")
            if p_close == -1:
                pos = m.end()
                continue
            paren_inner = clean[cur + 1 : p_close]
            if "{" in paren_inner:
                spans.extend(_collect_deferred_swift_spans(paren_inner, base_offset + cur + 1))
            cur = _skip_ws(clean, p_close + 1)

        if cur < n and clean[cur] == "{":
            if kind_is_button and "action:" in paren_inner.replace(" ", ""):
                pos = cur + 1
                continue
            if kind_is_navlink and "destination:" in paren_inner.replace(" ", ""):
                pos = cur + 1
                continue
            close_idx = find_matching_brace(clean, cur)
            if close_idx != -1:
                spans.append((base_offset + cur + 1, base_offset + close_idx))
                pos = close_idx + 1
                continue

        pos = cur if cur > m.end() else m.end()

    return spans


def strip_deferred_swift_closures(clean: str) -> str:
    """Blank out bodies of deferred SwiftUI/async closures while preserving exact length and line numbers."""
    if "{" not in clean:
        return clean
    spans = _collect_deferred_swift_spans(clean)
    if not spans:
        return clean
    return _blank_spans(clean, spans)


# ---------------------------------------------------------------------------
# Fast os.walk file discovery (prunes SKIP_DIRS in-place)
# ---------------------------------------------------------------------------


def _walk_matching_files(base_dir: pathlib.Path, suffix: str) -> list[pathlib.Path]:
    out: list[pathlib.Path] = []
    if not base_dir.is_dir():
        return out
    for dirpath, dirnames, filenames in os.walk(base_dir):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for fname in sorted(filenames):
            if fname.endswith(suffix):
                out.append(pathlib.Path(dirpath) / fname)
    return out


def iter_swift_files(root: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    seen: set[pathlib.Path] = set()

    def add_all(paths: list[pathlib.Path]) -> None:
        for p in paths:
            rp = p.resolve()
            if rp not in seen:
                seen.add(rp)
                files.append(p)

    for rel in (("apps", "ios", "Spiti"), ("apps", "ios", "SpitiPluginKit")):
        add_all(_walk_matching_files(root.joinpath(*rel), ".swift"))

    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        for dirpath, dirnames, filenames in os.walk(plugins_dir):
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
            cur = pathlib.Path(dirpath)
            if cur.name == "Sources":
                add_all(_walk_matching_files(cur, ".swift"))
                dirnames[:] = []

    return files


def iter_rust_files(root: pathlib.Path) -> list[pathlib.Path]:
    files: list[pathlib.Path] = []
    seen: set[pathlib.Path] = set()

    def add_all(paths: list[pathlib.Path]) -> None:
        for p in paths:
            rp = p.resolve()
            if rp not in seen:
                seen.add(rp)
                files.append(p)

    plugins_dir = root / "plugins"
    if plugins_dir.is_dir():
        for entry in sorted(plugins_dir.iterdir()):
            if entry.is_dir() and entry.name not in SKIP_DIRS:
                add_all(_walk_matching_files(entry / "rust" / "src", ".rs"))

    crates_dir = root / "crates"
    if crates_dir.is_dir():
        for entry in sorted(crates_dir.iterdir()):
            if entry.is_dir() and entry.name not in SKIP_DIRS:
                add_all(_walk_matching_files(entry / "src", ".rs"))

    return files


# ---------------------------------------------------------------------------
# Swift extractor (stack-based brace-aware type scoping)
# ---------------------------------------------------------------------------

SWIFT_TYPE_RE = re.compile(
    r"\b(struct|class|enum|actor|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)"
    r"(?:<[^>{}\n]*>)?[ \t]*(?::[ \t]*([^{}\n]+))?[ \t]*\{"
)

SWIFT_FUNC_SIMPLE_RE = re.compile(r"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^>{}\n]*>)?\s*\(")

SWIFT_BODY_RE = re.compile(r"\bvar\s+body\s*:\s*some\s+View\s*\{")

SWIFT_PUBLISHED_RE = re.compile(
    r"@Published\s+(?:(?:private\(set\)|internal\(set\)|fileprivate\(set\)|public|internal|private|fileprivate)\s+)*var\s+([A-Za-z_][A-Za-z0-9_]*)"
)

SWIFT_STORED_VAR_RE = re.compile(
    r"\bvar\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*[^=\n{]+)?(?:=[^\n]+|(?=[ \t]*(?:\n|$)))"
)

SWIFT_SUBJECT_RE = re.compile(
    r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*|=\s*)(?:PassthroughSubject|CurrentValueSubject)<"
)

SWIFT_OBSERVED_TYPED_RE = re.compile(
    r"@(?:ObservedObject|EnvironmentObject|StateObject|Bindable)\s+"
    r"(?:(?:private|public|internal|fileprivate)\s+)*"
    r"var\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([A-Za-z_][A-Za-z0-9_.]*)"
)

SWIFT_OBSERVED_INIT_RE = re.compile(
    r"@(?:ObservedObject|EnvironmentObject|StateObject)\s+"
    r"(?:(?:private|public|internal|fileprivate)\s+)*"
    r"var\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([A-Z][A-Za-z0-9_.]*)\s*\("
)

SWIFT_ENV_OBSERVABLE_RE = re.compile(
    r"@Environment\s*\(\s*([A-Z][A-Za-z0-9_.]*)\.self\s*\)\s+"
    r"(?:(?:private|public|internal|fileprivate)\s+)*"
    r"var\s+([A-Za-z_][A-Za-z0-9_]*)"
)

SWIFT_CALL_SIMPLE_RE = re.compile(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\(")
_SWIFT_RECV_BACK_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*\??\.\s*$")
SWIFT_PARAM_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:any\s+)?([A-Za-z_][A-Za-z0-9_.]*)")
SWIFT_FIELD_TYPED_RE = re.compile(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:any\s+)?([A-Za-z_][A-Za-z0-9_.]*)")
SWIFT_FIELD_INIT_RE = re.compile(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([A-Z][A-Za-z0-9_.]*)\s*\(")
SWIFT_LOCAL_TYPED_RE = re.compile(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:any\s+)?([A-Z][A-Za-z0-9_.]*)")
SWIFT_QUERY_PLUGIN_RE = re.compile(r'queryPlugin\s*\(\s*pluginID\s*:\s*"([^"]+)"\s*,\s*queryID\s*:\s*"([^"]+)"')
SWIFT_QUERY_SOURCE_RE = re.compile(r'([A-Za-z_][A-Za-z0-9_]*)\s*\??\.\s*query\s*\(\s*queryID\s*:\s*"([^"]+)"')

SWIFT_KEYWORDS = {
    "if", "for", "while", "switch", "guard", "catch", "return", "throw", "let", "var",
    "func", "init", "deinit", "case", "where", "in", "as", "is", "try", "await",
    "struct", "class", "enum", "actor", "extension", "protocol", "typealias", "import",
    "String", "Int", "UInt64", "Double", "Bool", "UUID", "Date", "Data", "URL", "Set", "Array", "Dictionary",
    "Task", "MainActor", "Binding", "State", "Environment", "VStack", "HStack", "ZStack", "Group",
    "Text", "Button", "Image", "Label", "Spacer", "Divider", "ScrollView", "List", "ForEach", "Section",
    "EmptyView", "Color", "Font", "AnyHashable", "Optional", "Result",
}

SWIFT_EFFECT_PATTERNS: list[tuple[str, re.Pattern[str], str]] = [
    ("PROCESS_SPAWN", re.compile(r"\b(?:posix_spawn|forkpty)\s*\(|\bProcess\s*\(\s*\)"), "process spawn"),
    (
        "FS_IO",
        re.compile(
            r"\bFileManager\.default\.(?:contents|createFile|removeItem|moveItem|copyItem|contentsOfDirectory|fileExists|isExecutableFile)\b"
            r"|\bData\s*\(\s*contentsOf\s*:"
            r"|\.\s*write\s*\(\s*to\s*:"
        ),
        "filesystem I/O",
    ),
    ("CRYPTO_DERIVE", re.compile(r"\b(?:SecKeyCreate|CCKeyDerivationPBKDF|HKDF|SymmetricKey)\b"), "crypto key derivation"),
]

SWIFT_MUTATING_METHODS = (
    "append",
    "insert",
    "remove",
    "removeAll",
    "removeValue",
    "removeFirst",
    "removeLast",
    "removeSubrange",
    "replaceSubrange",
    "toggle",
    "sort",
    "reverse",
    "updateValue",
    "formUnion",
    "formIntersection",
    "subtract",
)

_SWIFT_MUTATING_METHOD_ALT = "|".join(SWIFT_MUTATING_METHODS)
_SWIFT_WRITE_OP_PART = rf"(?:\s*\[[^\]\n]+\])?\s*(?:&?\+=|&?-=|\*=|/=|=(?!=))|\s*\.\s*(?:{_SWIFT_MUTATING_METHOD_ALT})\s*\("

SWIFT_POLL_STATIC_RE = re.compile(
    r"\bwhile\s+!Task\.isCancelled\b"
    r"|\bfor\s+(?:try\s+)?await\b"
    r"|\bTimer\.(?:publish|scheduledTimer)\s*\("
    r"|\bwaitFor[A-Z][A-Za-z0-9_]*\s*\("
    r"|\bwait_session_properties\b"
    r"|\b(?:run)?[Pp]ollLoop\b"
)

SWIFT_ASYNC_BG_CTX_RE = re.compile(
    r"\bTask(?:\.detached)?\s*(?:\([^)]*\))?\s*\{"
    r"|\bDispatchQueue\.[A-Za-z0-9_.]+\.async(?:After)?\b"
    r"|\.\s*sink\s*\{"
    r"|\bsubscribe[A-Z][A-Za-z0-9_]*\s*(?:\([^)]*\))?\s*\{"
)

CORE_SYNC_TYPE_RE = re.compile(
    r"(?:Sync|Coordinator|Feed|Poller|Watcher|Monitor|Daemon|Background)"
)

_SWIFT_PREV_WORD_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)$")
_SWIFT_WHILE_RE = re.compile(r"\bwhile\b")
_SWIFT_AWAIT_RE = re.compile(r"\bawait\b")


@functools.lru_cache(maxsize=512)
def _swift_prop_self_re(prop: str) -> re.Pattern[str]:
    return re.compile(rf"\bself\s*\??\.\s*{re.escape(prop)}(?:{_SWIFT_WRITE_OP_PART})")


@functools.lru_cache(maxsize=512)
def _swift_prop_bare_re(prop: str) -> re.Pattern[str]:
    return re.compile(rf"\b{re.escape(prop)}(?:{_SWIFT_WRITE_OP_PART})")


@functools.lru_cache(maxsize=1024)
def _swift_prop_recv_re(receiver: str, prop: str) -> re.Pattern[str]:
    return re.compile(rf"\b{re.escape(receiver)}\s*\??\.\s*{re.escape(prop)}(?:{_SWIFT_WRITE_OP_PART})")


@functools.lru_cache(maxsize=512)
def _swift_shadow_re(prop: str) -> re.Pattern[str]:
    return re.compile(rf"\b(?:let|var)\s+{re.escape(prop)}\b")


def _has_swift_while_await_loop(code: str) -> bool:
    if "while" not in code or "await" not in code:
        return False
    for wm in _SWIFT_WHILE_RE.finditer(code):
        brace = code.find("{", wm.end())
        if brace == -1:
            continue
        header = code[wm.end() : brace]
        if "\n\n" in header or ";" in header:
            continue
        if _SWIFT_AWAIT_RE.search(header):
            return True
        close = find_matching_brace(code, brace)
        if close != -1 and _SWIFT_AWAIT_RE.search(code[brace + 1 : close]):
            return True
    return False


def _has_swift_polling_loop(body_clean: str, body_raw: str) -> bool:
    if SWIFT_POLL_STATIC_RE.search(body_clean) or '"wait_session_properties"' in body_raw:
        return True
    return _has_swift_while_await_loop(body_clean)


def _find_swift_prop_write_line(
    code: str,
    prop: str,
    base_line: int,
    *,
    receiver: str | None = None,
    allow_bare: bool = False,
) -> int | None:
    """Return 1-based line number of a write to `<receiver>.<prop>` or bare `<prop>`, excluding local `let`/`var` decls."""
    if prop not in code:
        return None
    if receiver is not None:
        if receiver not in code:
            return None
        m = _swift_prop_recv_re(receiver, prop).search(code)
        if m:
            return base_line + code[: m.start()].count("\n")
        return None

    m = _swift_prop_self_re(prop).search(code)
    if m:
        return base_line + code[: m.start()].count("\n")

    if not allow_bare:
        return None

    for m in _swift_prop_bare_re(prop).finditer(code):
        line_start = code.rfind("\n", 0, m.start()) + 1
        prefix = code[line_start : m.start()].rstrip()
        if prefix.endswith("."):
            continue
        prev_word_m = _SWIFT_PREV_WORD_RE.search(prefix)
        if prev_word_m and prev_word_m.group(1) in {"let", "var", "case", "for", "func", "in"}:
            continue
        return base_line + code[: m.start()].count("\n")
    return None


@dataclasses.dataclass
class SwiftTypeInfo:
    name: str
    kind: str
    conformances: set[str]
    is_view: bool
    is_observable: bool
    is_observable_macro: bool
    is_plugin_feed: bool
    file: str
    line: int
    end_line: int
    published_props: dict[str, int]
    scoped_signals: dict[str, int]
    observed_stores: dict[str, str]
    field_types: dict[str, str]


@dataclasses.dataclass
class SwiftFuncInfo:
    node_id: str
    owner: str
    name: str
    file: str
    line: int
    end_line: int
    body_start_line: int
    body_raw: str
    body_clean: str
    is_view_body: bool
    is_static: bool
    is_async: bool
    has_polling_loop: bool
    has_async_bg_ctx: bool
    params: dict[str, str]


def infer_plugin_id_from_path(rel_path: str) -> str | None:
    parts = pathlib.Path(rel_path).parts
    if len(parts) >= 2 and parts[0] == "plugins":
        return parts[1]
    return None


def _resolve_swift_type_name(owner: str, raw_type: str, known_types: dict[str, SwiftTypeInfo]) -> str:
    if not raw_type:
        return raw_type
    if owner:
        parts = owner.split(".")
        for k in range(len(parts), 0, -1):
            candidate = ".".join(parts[:k]) + "." + raw_type
            if candidate in known_types:
                return candidate
    if raw_type in known_types:
        return raw_type
    return raw_type


def extract_swift(root: pathlib.Path, graph: DepGraph, compute_deferred: bool = True) -> dict:
    swift_files = iter_swift_files(root)
    types: dict[str, SwiftTypeInfo] = {}
    funcs: list[SwiftFuncInfo] = []
    funcs_by_owner_name: dict[tuple[str, str], SwiftFuncInfo] = {}
    query_source_plugin_map: dict[str, str] = {}

    for path in swift_files:
        rel = str(path.relative_to(root))
        raw = path.read_text(encoding="utf-8", errors="replace")
        clean, clean_with_str = lex_swift(raw)
        lidx = LineIndex(clean)
        plugin_id = infer_plugin_id_from_path(rel)

        raw_decls: list[dict] = []
        for m in SWIFT_TYPE_RE.finditer(clean):
            # Ensure keyword is at declaration line start (after optional modifiers like public/final)
            line_start = clean.rfind("\n", 0, m.start()) + 1
            line_prefix = clean[line_start : m.start()].strip()
            if line_prefix and not re.match(r"^(?:(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?|public|internal|private|fileprivate|open|final|indirect)\s*)+$", line_prefix):
                continue
            decl_kind, raw_name, inherits = m.group(1), m.group(2), m.group(3) or ""
            open_brace = m.end() - 1
            close_brace = find_matching_brace(clean, open_brace)
            if close_brace == -1:
                continue
            raw_decls.append({
                "decl_start": line_start,
                "open_brace": open_brace,
                "close_brace": close_brace,
                "decl_kind": decl_kind,
                "raw_name": raw_name,
                "inherits": inherits,
                "children": [],
            })

        raw_decls.sort(key=lambda d: d["open_brace"])

        # Stack-based lexical nesting: qualify nested types as `Outer.Inner`
        stack: list[dict] = []
        for decl in raw_decls:
            while stack and stack[-1]["close_brace"] < decl["open_brace"]:
                stack.pop()
            if stack:
                parent = stack[-1]
                parent["children"].append(decl)
                decl["qualified_name"] = f"{parent['qualified_name']}.{decl['raw_name']}"
            else:
                decl["qualified_name"] = decl["raw_name"]
            stack.append(decl)

        for decl in raw_decls:
            decl_kind = decl["decl_kind"]
            type_name = decl["qualified_name"]
            inherits = decl["inherits"]
            open_brace = decl["open_brace"]
            close_brace = decl["close_brace"]
            start_line = lidx.line_at(decl["decl_start"])
            end_line = lidx.line_at(close_brace)

            child_spans = [
                (
                    max(0, c["decl_start"] - (open_brace + 1)),
                    min(close_brace - (open_brace + 1), c["close_brace"] + 1 - (open_brace + 1)),
                )
                for c in decl["children"]
            ]
            base_block_clean = clean[open_brace + 1 : close_brace]
            base_block_raw = clean_with_str[open_brace + 1 : close_brace]
            own_clean = _blank_spans(base_block_clean, child_spans)
            own_raw = _blank_spans(base_block_raw, child_spans)

            conformances = {c.strip().split("<")[0].strip() for c in inherits.split(",") if c.strip()}
            is_view = bool(conformances & {"View", "UIViewControllerRepresentable", "UIViewRepresentable"})
            prefix_slice = clean[max(0, decl["decl_start"] - 120) : open_brace]
            last_sep = max(prefix_slice.rfind("}"), prefix_slice.rfind(";"))
            if last_sep != -1:
                prefix_slice = prefix_slice[last_sep + 1 :]
            is_observable_macro = "@Observable" in prefix_slice and bool(re.search(r"@Observable\b", prefix_slice))
            is_observable = ("ObservableObject" in conformances) or is_observable_macro
            is_plugin_feed = bool(plugin_id) and (
                "Feed" in type_name
                or "Poller" in type_name
                or "PluginComputedPropertyProviding" in conformances
                or "PluginSidebarAccessoryProviding" in conformances
                or "PluginMetadataSink" in own_clean
                or "PluginSidebarAccessorySink" in own_clean
            )

            tinfo = types.get(type_name)
            if tinfo is None:
                tinfo = SwiftTypeInfo(
                    name=type_name,
                    kind=decl_kind,
                    conformances=set(conformances),
                    is_view=is_view,
                    is_observable=is_observable,
                    is_observable_macro=is_observable_macro,
                    is_plugin_feed=is_plugin_feed,
                    file=rel,
                    line=start_line,
                    end_line=end_line,
                    published_props={},
                    scoped_signals={},
                    observed_stores={},
                    field_types={},
                )
                types[type_name] = tinfo
            else:
                tinfo.conformances |= conformances
                tinfo.is_view = tinfo.is_view or is_view
                tinfo.is_observable = tinfo.is_observable or is_observable
                tinfo.is_observable_macro = tinfo.is_observable_macro or is_observable_macro
                tinfo.is_plugin_feed = tinfo.is_plugin_feed or is_plugin_feed
                if decl_kind != "extension" and tinfo.kind == "extension":
                    tinfo.kind = decl_kind
                    tinfo.file = rel
                    tinfo.line = start_line
                    tinfo.end_line = end_line

            member_body_spans: list[tuple[int, int]] = []

            if "body" in own_clean:
                for bm in SWIFT_BODY_RE.finditer(own_clean):
                    b_open = bm.end() - 1
                    b_close = find_matching_brace(own_clean, b_open)
                    if b_close == -1:
                        continue
                    if any(s <= bm.start() <= e for s, e in member_body_spans):
                        continue
                    member_body_spans.append((b_open, b_close + 1))
                    f_line = lidx.line_at(open_brace + 1 + bm.start())
                    f_end_line = lidx.line_at(open_brace + 1 + b_close)
                    body_start_line = lidx.line_at(open_brace + 1 + b_open + 1)
                    nid = f"swift::{type_name}.body"
                    fi = SwiftFuncInfo(
                        node_id=nid,
                        owner=type_name,
                        name="body",
                        file=rel,
                        line=f_line,
                        end_line=f_end_line,
                        body_start_line=body_start_line,
                        body_raw=own_raw[b_open + 1 : b_close],
                        body_clean=own_clean[b_open + 1 : b_close],
                        is_view_body=True,
                        is_static=False,
                        is_async=False,
                        has_polling_loop=False,
                        has_async_bg_ctx=False,
                        params={},
                    )
                    funcs.append(fi)
                    funcs_by_owner_name[(type_name, "body")] = fi

            if "func " in own_clean:
                for fm in SWIFT_FUNC_SIMPLE_RE.finditer(own_clean):
                    if any(s <= fm.start() < e for s, e in member_body_spans):
                        continue
                    line_start = own_clean.rfind("\n", 0, fm.start()) + 1
                    stmt_start = max(
                        line_start,
                        own_clean.rfind("{", line_start, fm.start()) + 1,
                        own_clean.rfind(";", line_start, fm.start()) + 1,
                    )
                    line_prefix = own_clean[stmt_start : fm.start()].strip()
                    if line_prefix and not re.match(
                        r"^(?:(?:@[A-Za-z_][A-Za-z0-9_]*(?:\([^)]*\))?|public|internal|private|fileprivate|open|static|class|override|mutating|nonmutating|nonisolated|final|convenience|async)\s*)+$",
                        line_prefix,
                    ):
                        continue
                    fname = fm.group(1)
                    paren_open = fm.end() - 1
                    paren_close = find_matching_delim(own_clean, paren_open, "(", ")")
                    if paren_close == -1:
                        continue
                    fparams_raw = own_clean[paren_open + 1 : paren_close]
                    f_open = own_clean.find("{", paren_close + 1)
                    semi_pos = own_clean.find(";", paren_close + 1)
                    if f_open == -1 or (semi_pos != -1 and semi_pos < f_open):
                        continue
                    between = own_clean[paren_close + 1 : f_open]
                    if "\n\n" in between or "func " in between:
                        continue
                    f_close = find_matching_brace(own_clean, f_open)
                    if f_close == -1:
                        continue
                    member_body_spans.append((f_open, f_close + 1))
                    sig_text = line_prefix + " func"
                    f_line = lidx.line_at(open_brace + 1 + line_start)
                    f_end_line = lidx.line_at(open_brace + 1 + f_close)
                    body_start_line = lidx.line_at(open_brace + 1 + f_open + 1)
                    nid = f"swift::{type_name}.{fname}"
                    params: dict[str, str] = {}
                    for pm in SWIFT_PARAM_RE.finditer(fparams_raw):
                        params[pm.group(1)] = pm.group(2)
                    b_clean = own_clean[f_open + 1 : f_close]
                    b_raw = own_raw[f_open + 1 : f_close]
                    is_static = ("static" in line_prefix or "class" in line_prefix) and bool(
                        re.search(r"\b(?:static|class)\b", line_prefix)
                    )
                    is_async = "async" in between and bool(re.search(r"\basync\b", between))
                    need_poll_check = bool(plugin_id) or is_plugin_feed or bool(CORE_SYNC_TYPE_RE.search(type_name))
                    need_bg_check = bool(plugin_id) or is_plugin_feed
                    fi = SwiftFuncInfo(
                        node_id=nid,
                        owner=type_name,
                        name=fname,
                        file=rel,
                        line=f_line,
                        end_line=f_end_line,
                        body_start_line=body_start_line,
                        body_raw=b_raw,
                        body_clean=b_clean,
                        is_view_body=False,
                        is_static=is_static,
                        is_async=is_async,
                        has_polling_loop=_has_swift_polling_loop(b_clean, b_raw) if need_poll_check else False,
                        has_async_bg_ctx=(is_async or bool(SWIFT_ASYNC_BG_CTX_RE.search(b_clean))) if need_bg_check else False,
                        params=params,
                    )
                    funcs.append(fi)
                    funcs_by_owner_name[(type_name, fname)] = fi

            # Also blank init / deinit / subscript bodies so their local vars never leak into type-level properties
            for im in re.finditer(r"\b(?:init\??|deinit|subscript)\b[^{\n]*\{", own_clean):
                if any(s <= im.start() < e for s, e in member_body_spans):
                    continue
                i_open = im.end() - 1
                i_close = find_matching_brace(own_clean, i_open)
                if i_close != -1:
                    member_body_spans.append((i_open, i_close + 1))

            type_props_clean = _blank_spans(own_clean, member_body_spans)

            if "@Published" in type_props_clean:
                for pm in SWIFT_PUBLISHED_RE.finditer(type_props_clean):
                    tinfo.published_props[pm.group(1)] = lidx.line_at(open_brace + 1 + pm.start())

            if is_observable_macro and decl_kind == "class":
                for vm in SWIFT_STORED_VAR_RE.finditer(type_props_clean):
                    vname = vm.group(1)
                    line_start = type_props_clean.rfind("\n", 0, vm.start()) + 1
                    prev_ctx = type_props_clean[max(0, line_start - 40) : vm.start()]
                    if "@ObservationIgnored" in prev_ctx:
                        continue
                    line_end = type_props_clean.find("\n", vm.start() + 1)
                    line_txt = type_props_clean[line_start : (line_end if line_end != -1 else len(type_props_clean))]
                    if "PassthroughSubject" in line_txt or "CurrentValueSubject" in line_txt:
                        continue
                    tinfo.published_props.setdefault(vname, lidx.line_at(open_brace + 1 + vm.start()))

            if "Subject<" in type_props_clean:
                for sm in SWIFT_SUBJECT_RE.finditer(type_props_clean):
                    tinfo.scoped_signals[sm.group(1)] = lidx.line_at(open_brace + 1 + sm.start())

            if "@" in type_props_clean:
                for om in SWIFT_OBSERVED_TYPED_RE.finditer(type_props_clean):
                    var_name, store_type = om.group(1), om.group(2)
                    tinfo.observed_stores[var_name] = store_type
                    tinfo.field_types[var_name] = store_type
                for om in SWIFT_OBSERVED_INIT_RE.finditer(type_props_clean):
                    var_name, store_type = om.group(1), om.group(2)
                    tinfo.observed_stores.setdefault(var_name, store_type)
                    tinfo.field_types.setdefault(var_name, store_type)
                for om in SWIFT_ENV_OBSERVABLE_RE.finditer(type_props_clean):
                    store_type, var_name = om.group(1), om.group(2)
                    tinfo.observed_stores[var_name] = store_type
                    tinfo.field_types[var_name] = store_type

            for fm in SWIFT_FIELD_TYPED_RE.finditer(type_props_clean):
                tinfo.field_types.setdefault(fm.group(1), fm.group(2))
            for fm in SWIFT_FIELD_INIT_RE.finditer(type_props_clean):
                tinfo.field_types.setdefault(fm.group(1), fm.group(2))

            if "queryPlugin" in own_raw:
                qpm = re.search(r'queryPlugin\s*\(\s*pluginID\s*:\s*"([^"]+)"', own_raw)
                if qpm:
                    query_source_plugin_map[type_name] = qpm.group(1)

    for tname, tinfo in types.items():
        tinfo.observed_stores = {
            v: _resolve_swift_type_name(tname, st, types) for v, st in tinfo.observed_stores.items()
        }
        tinfo.field_types = {
            v: _resolve_swift_type_name(tname, ft, types) for v, ft in tinfo.field_types.items()
        }
    for fi in funcs:
        fi.params = {
            p: _resolve_swift_type_name(fi.owner, pt, types) for p, pt in fi.params.items()
        }

    store_subscribers: dict[str, set[str]] = collections.defaultdict(set)
    for tname, tinfo in types.items():
        if tinfo.is_view:
            for _, store_type in tinfo.observed_stores.items():
                store_subscribers[store_type].add(tname)

    # Map wrapper types (e.g. WorkspaceStore, WorkspaceSyncCoordinator) to their owned
    # @Observable sub-store fields and forwarded property names so Swift Observation's
    # transitive per-property tracking is modeled accurately.
    observable_macro_types: set[str] = {
        tname
        for tname, tinfo in types.items()
        if tinfo.is_observable_macro and "ObservableObject" not in tinfo.conformances
    }
    wrapper_observable_fields: dict[str, list[tuple[str, str]]] = collections.defaultdict(list)
    wrapper_forwarded_props: dict[str, dict[str, tuple[str, str]]] = collections.defaultdict(dict)
    for wname, winfo in types.items():
        if winfo.is_view:
            continue
        for fname, ftype in winfo.field_types.items():
            if ftype in observable_macro_types:
                wrapper_observable_fields[wname].append((fname, ftype))
                sub_info = types[ftype]
                for prop in sub_info.published_props:
                    wrapper_forwarded_props[wname].setdefault(prop, (ftype, prop))

    # Count per-property SwiftUI View subscribers for @Observable macro types (both direct
    # and transitive via wrapper properties like `let store: WorkspaceStore` reading `store.roster`).
    observable_prop_subscribers: dict[tuple[str, str], set[str]] = collections.defaultdict(set)
    for sub_type in observable_macro_types:
        direct_views = store_subscribers.get(sub_type, set())
        if direct_views:
            for prop in types[sub_type].published_props:
                observable_prop_subscribers[(sub_type, prop)] |= direct_views

    view_body_funcs: dict[str, list[SwiftFuncInfo]] = collections.defaultdict(list)
    for fi in funcs:
        if fi.is_view_body:
            view_body_funcs[fi.owner].append(fi)

    for vname, vinfo in types.items():
        if not vinfo.is_view:
            continue
        bodies = view_body_funcs.get(vname, [])
        if not bodies:
            continue
        sync_body = "\n".join(strip_deferred_swift_closures(b.body_clean) for b in bodies)
        if not sync_body.strip():
            continue
        candidate_vars: dict[str, str] = {}
        candidate_vars.update(vinfo.field_types)
        candidate_vars.update(vinfo.observed_stores)
        for var_name, var_type in candidate_vars.items():
            if var_name not in sync_body:
                continue
            if var_type in observable_macro_types:
                for prop in types[var_type].published_props:
                    if prop in sync_body and re.search(rf"\b{re.escape(var_name)}\s*\??\.\s*{re.escape(prop)}\b", sync_body):
                        observable_prop_subscribers[(var_type, prop)].add(vname)
            elif var_type in wrapper_observable_fields:
                for sub_field, sub_type in wrapper_observable_fields[var_type]:
                    for prop in types[sub_type].published_props:
                        if prop not in sync_body:
                            continue
                        if re.search(
                            rf"\b{re.escape(var_name)}\s*\??\.\s*(?:{re.escape(sub_field)}\s*\??\.\s*)?{re.escape(prop)}\b",
                            sync_body,
                        ):
                            observable_prop_subscribers[(sub_type, prop)].add(vname)

    global_broadcaster_props: dict[str, dict[str, set[str]]] = collections.defaultdict(dict)
    for store_type, views in store_subscribers.items():
        st = types.get(store_type)
        if st and "ObservableObject" in st.conformances and len(views) >= 5:
            for prop in st.published_props:
                global_broadcaster_props[store_type][prop] = set(views)
    for (sub_type, prop), views in observable_prop_subscribers.items():
        if len(views) >= 5:
            global_broadcaster_props[sub_type][prop] = set(views)
            store_subscribers[sub_type] |= views

    global_broadcasters: set[str] = set(global_broadcaster_props.keys())

    for tname, tinfo in types.items():
        if tinfo.is_view:
            graph.add_node(Node(
                id=f"swift::{tname}",
                label=tname,
                kind="SwiftView",
                lang="swift",
                file=tinfo.file,
                line=tinfo.line,
                end_line=tinfo.end_line,
                owner=tname,
            ))
        elif tname in global_broadcasters:
            subs = sorted(store_subscribers[tname])
            graph.add_node(Node(
                id=f"swift::{tname}",
                label=f"{tname} (GlobalBroadcaster: {len(subs)} views)",
                kind="GlobalBroadcaster",
                lang="swift",
                file=tinfo.file,
                line=tinfo.line,
                end_line=tinfo.end_line,
                owner=tname,
                meta={"subscriber_count": len(subs), "subscribers": subs},
            ))
        elif tinfo.is_plugin_feed:
            graph.add_node(Node(
                id=f"swift::{tname}",
                label=tname,
                kind="PluginFeed",
                lang="swift",
                file=tinfo.file,
                line=tinfo.line,
                end_line=tinfo.end_line,
                owner=tname,
            ))
        elif tinfo.is_observable:
            subs = sorted(store_subscribers.get(tname, set()))
            graph.add_node(Node(
                id=f"swift::{tname}",
                label=f"{tname} (Store: {len(subs)} views)",
                kind="SwiftStore",
                lang="swift",
                file=tinfo.file,
                line=tinfo.line,
                end_line=tinfo.end_line,
                owner=tname,
                meta={"subscriber_count": len(subs), "subscribers": subs},
            ))

        if tname in global_broadcasters:
            prop_tag = "@Observable" if tinfo.is_observable_macro and "ObservableObject" not in tinfo.conformances else "@Published"
            for prop, prop_subs in global_broadcaster_props.get(tname, {}).items():
                pline = tinfo.published_props.get(prop, tinfo.line)
                graph.add_node(Node(
                    id=f"broadcast::{tname}.{prop}",
                    label=f"{prop_tag} {tname}.{prop}",
                    kind="GlobalBroadcaster",
                    lang="swift",
                    file=tinfo.file,
                    line=pline,
                    end_line=pline,
                    owner=tname,
                    meta={
                        "store": tname,
                        "property": prop,
                        "subscriber_count": len(prop_subs),
                        "subscribers": sorted(prop_subs),
                    },
                ))
            if "ObservableObject" in tinfo.conformances:
                graph.add_node(Node(
                    id=f"broadcast::{tname}.objectWillChange",
                    label=f"{tname}.objectWillChange.send()",
                    kind="GlobalBroadcaster",
                    lang="swift",
                    file=tinfo.file,
                    line=tinfo.line,
                    end_line=tinfo.line,
                    owner=tname,
                    meta={
                        "store": tname,
                        "property": "objectWillChange",
                        "subscriber_count": len(store_subscribers[tname]),
                        "subscribers": sorted(store_subscribers[tname]),
                    },
                ))

        for prop, pline in tinfo.scoped_signals.items():
            graph.add_node(Node(
                id=f"signal::{tname}.{prop}",
                label=f"Scoped {tname}.{prop}",
                kind="ScopedSignal",
                lang="swift",
                file=tinfo.file,
                line=pline,
                end_line=pline,
                owner=tname,
            ))

        if tinfo.is_view:
            for var_name, store_type in tinfo.observed_stores.items():
                if store_type in types:
                    graph.add_edge(Edge(
                        src=f"swift::{tname}",
                        dst=f"swift::{store_type}",
                        kind="observes_store",
                        file=tinfo.file,
                        line=tinfo.line,
                        detail=f"observes {var_name}",
                    ))

    metadata_sink_factories = [fi.node_id for fi in funcs if fi.name == "makeMetadataSink"]
    sidebar_sink_factories = [fi.node_id for fi in funcs if fi.name == "makeSidebarAccessorySink"]
    if ("SpitiPluginHost", "makeMetadataSink") in funcs_by_owner_name:
        metadata_sink_factories = ["swift::SpitiPluginHost.makeMetadataSink"]
    if ("SpitiPluginHost", "makeSidebarAccessorySink") in funcs_by_owner_name:
        sidebar_sink_factories = ["swift::SpitiPluginHost.makeSidebarAccessorySink"]

    for fi in funcs:
        tinfo = types.get(fi.owner)
        plugin_id = infer_plugin_id_from_path(fi.file)
        is_plugin_type = bool(plugin_id) or (tinfo is not None and tinfo.is_plugin_feed)
        is_core_sync_type = bool(CORE_SYNC_TYPE_RE.search(fi.owner))

        calls_plugin_sink = (
            ("replaceMetadata(" in fi.body_clean and fi.owner != "PluginMetadataSink")
            or ("replaceAccessories(" in fi.body_clean and fi.owner != "PluginSidebarAccessorySink")
        )
        is_bg_poll = (not fi.is_view_body) and fi.has_polling_loop and (is_plugin_type or is_core_sync_type)
        is_named_feed_type = bool(
            re.search(r"(?:Feed|Poller|Watcher|Monitor|Bridge|Stream|Roster)$", fi.owner)
        )
        is_plugin_bg_source = (
            (not fi.is_view_body)
            and is_plugin_type
            and (
                (calls_plugin_sink and (not (tinfo and tinfo.is_view) or fi.has_async_bg_ctx))
                or (fi.has_async_bg_ctx and not (tinfo and tinfo.is_view))
                or (is_named_feed_type and not (tinfo and tinfo.is_view))
            )
        )
        is_bg_feed = is_bg_poll or is_plugin_bg_source

        kind = "SwiftView" if fi.is_view_body else ("PluginFeed" if is_bg_feed else "SwiftFunc")
        graph.add_node(Node(
            id=fi.node_id,
            label=f"{fi.owner}.{fi.name}",
            kind=kind,
            lang="swift",
            file=fi.file,
            line=fi.line,
            end_line=fi.end_line,
            owner=fi.owner,
            meta={
                "is_view_body": fi.is_view_body,
                "is_background_feed": is_bg_feed,
                "is_bg_poll": is_bg_poll,
                "is_plugin_type": is_plugin_type,
                "is_view_member": bool(tinfo and tinfo.is_view),
            },
        ))
        if fi.is_view_body and f"swift::{fi.owner}" in graph.nodes:
            graph.add_edge(Edge(
                src=f"swift::{fi.owner}",
                dst=fi.node_id,
                kind="calls",
                file=fi.file,
                line=fi.line,
                detail="render body",
            ))

        deferred_spans = (
            _collect_deferred_swift_spans(fi.body_clean)
            if (compute_deferred and "{" in fi.body_clean)
            else []
        )

        local_types: dict[str, str] = {}
        if "let " in fi.body_clean or "var " in fi.body_clean:
            for lm in SWIFT_LOCAL_TYPED_RE.finditer(fi.body_clean):
                local_types[lm.group(1)] = _resolve_swift_type_name(fi.owner, lm.group(2), types)
            for lm in SWIFT_FIELD_INIT_RE.finditer(fi.body_clean):
                local_types.setdefault(lm.group(1), _resolve_swift_type_name(fi.owner, lm.group(2), types))

        var_type_map: dict[str, str] = {}
        if tinfo:
            var_type_map.update(tinfo.field_types)
            var_type_map.update(tinfo.observed_stores)
        var_type_map.update(fi.params)
        var_type_map.update(local_types)

        ext_broadcaster_vars = [
            (vname, vtype, types[vtype])
            for vname, vtype in var_type_map.items()
            if vtype in global_broadcasters and vtype in types
        ]

        scan_clean = fi.body_clean
        scan_raw = fi.body_raw

        # 2a. Own-type @Published / @Observable writes, wrapper-forwarded writes,
        # objectWillChange.send(), and ScopedSignal.send()
        if tinfo:
            if fi.owner in global_broadcasters and not fi.is_static:
                for prop in global_broadcaster_props.get(fi.owner, ()):
                    if prop not in scan_clean:
                        continue
                    is_shadowed = (prop in fi.params) or bool(_swift_shadow_re(prop).search(scan_clean))
                    wline = _find_swift_prop_write_line(
                        scan_clean, prop, fi.body_start_line, allow_bare=not is_shadowed
                    )
                    if wline is not None:
                        graph.add_edge(Edge(
                            src=fi.node_id,
                            dst=f"broadcast::{fi.owner}.{prop}",
                            kind="mutates_broadcast",
                            file=fi.file,
                            line=wline,
                            detail=f"writes {prop}",
                            deferred=False,
                        ))
                if "ObservableObject" in tinfo.conformances and "objectWillChange" in scan_clean:
                    owc = re.search(r"\b(?:self\s*\??\.\s*)?objectWillChange\.send\s*\(", scan_clean)
                    if owc:
                        graph.add_edge(Edge(
                            src=fi.node_id,
                            dst=f"broadcast::{fi.owner}.objectWillChange",
                            kind="mutates_broadcast",
                            file=fi.file,
                            line=fi.body_start_line + scan_clean[: owc.start()].count("\n"),
                            detail="objectWillChange.send()",
                            deferred=_in_any_span(owc.start(), deferred_spans),
                        ))
            if fi.owner in wrapper_forwarded_props and not fi.is_static:
                for prop, (sub_type, sub_prop) in wrapper_forwarded_props[fi.owner].items():
                    if sub_prop not in global_broadcaster_props.get(sub_type, ()):
                        continue
                    if prop not in scan_clean:
                        continue
                    is_shadowed = (prop in fi.params) or bool(_swift_shadow_re(prop).search(scan_clean))
                    wline = _find_swift_prop_write_line(
                        scan_clean, prop, fi.body_start_line, allow_bare=not is_shadowed
                    )
                    if wline is not None:
                        graph.add_edge(Edge(
                            src=fi.node_id,
                            dst=f"broadcast::{sub_type}.{sub_prop}",
                            kind="mutates_broadcast",
                            file=fi.file,
                            line=wline,
                            detail=f"writes {prop} -> {sub_type}.{sub_prop}",
                            deferred=False,
                        ))
            if tinfo.scoped_signals and ".send" in scan_clean:
                for prop in tinfo.scoped_signals:
                    if prop not in scan_clean:
                        continue
                    sm = re.search(rf"\b(?:self\s*\??\.\s*)?{re.escape(prop)}\.send\s*\(", scan_clean)
                    if sm:
                        graph.add_edge(Edge(
                            src=fi.node_id,
                            dst=f"signal::{fi.owner}.{prop}",
                            kind="mutates_scoped",
                            file=fi.file,
                            line=fi.body_start_line + scan_clean[: sm.start()].count("\n"),
                            detail=f"{prop}.send()",
                            deferred=_in_any_span(sm.start(), deferred_spans),
                        ))

        # 2a-ext. External writes `<storeVar>.<prop>`, chained `<wrapperVar>.<subField>.<prop>`,
        # wrapper-forwarded `<wrapperVar>.<prop>`, or `<storeVar>.objectWillChange.send()`
        for vname, vtype, st in ext_broadcaster_vars:
            if vname not in scan_clean:
                continue
            for prop in global_broadcaster_props.get(vtype, ()):
                wline = _find_swift_prop_write_line(
                    scan_clean, prop, fi.body_start_line, receiver=vname
                )
                if wline is not None:
                    graph.add_edge(Edge(
                        src=fi.node_id,
                        dst=f"broadcast::{vtype}.{prop}",
                        kind="mutates_broadcast",
                        file=fi.file,
                        line=wline,
                        detail=f"writes {vname}.{prop}",
                        deferred=False,
                    ))
            if "ObservableObject" in st.conformances and "objectWillChange" in scan_clean:
                owc = re.search(rf"\b{re.escape(vname)}\s*\??\.\s*objectWillChange\.send\s*\(", scan_clean)
                if owc:
                    graph.add_edge(Edge(
                        src=fi.node_id,
                        dst=f"broadcast::{vtype}.objectWillChange",
                        kind="mutates_broadcast",
                        file=fi.file,
                        line=fi.body_start_line + scan_clean[: owc.start()].count("\n"),
                        detail=f"{vname}.objectWillChange.send()",
                        deferred=_in_any_span(owc.start(), deferred_spans),
                    ))

        for vname, vtype in var_type_map.items():
            if vtype not in wrapper_observable_fields or vname not in scan_clean:
                continue
            for prop, (sub_type, sub_prop) in wrapper_forwarded_props[vtype].items():
                if sub_prop not in global_broadcaster_props.get(sub_type, ()) or prop not in scan_clean:
                    continue
                wline = _find_swift_prop_write_line(
                    scan_clean, prop, fi.body_start_line, receiver=vname
                )
                if wline is not None:
                    graph.add_edge(Edge(
                        src=fi.node_id,
                        dst=f"broadcast::{sub_type}.{sub_prop}",
                        kind="mutates_broadcast",
                        file=fi.file,
                        line=wline,
                        detail=f"writes {vname}.{prop} -> {sub_type}.{sub_prop}",
                        deferred=False,
                    ))
            for sub_field, sub_type in wrapper_observable_fields[vtype]:
                if sub_field not in scan_clean:
                    continue
                for sub_prop in global_broadcaster_props.get(sub_type, ()):
                    if sub_prop not in scan_clean:
                        continue
                    m_chain = re.search(
                        rf"\b{re.escape(vname)}\s*\??\.\s*{re.escape(sub_field)}\s*\??\.\s*{re.escape(sub_prop)}\s*(?:[+\-*/&|^]?=(?!=)|\.\s*(?:append|insert|remove|removeAll|removeLast|removeFirst|sort|reverse|toggle)\s*\()",
                        scan_clean,
                    )
                    if m_chain:
                        graph.add_edge(Edge(
                            src=fi.node_id,
                            dst=f"broadcast::{sub_type}.{sub_prop}",
                            kind="mutates_broadcast",
                            file=fi.file,
                            line=fi.body_start_line + scan_clean[: m_chain.start()].count("\n"),
                            detail=f"writes {vname}.{sub_field}.{sub_prop}",
                            deferred=False,
                        ))

        # 2b. Reads of @Published / @Observable props from observed stores inside View bodies
        if fi.is_view_body and tinfo:
            for var_name, store_type in tinfo.observed_stores.items():
                st = types.get(store_type)
                if not st or store_type not in global_broadcasters or var_name not in scan_clean:
                    continue
                for prop in st.published_props:
                    if prop not in scan_clean:
                        continue
                    for rm in re.finditer(rf"\b{re.escape(var_name)}\s*\??\.\s*{re.escape(prop)}\b", scan_clean):
                        if not _in_any_span(rm.start(), deferred_spans):
                            graph.add_edge(Edge(
                                src=fi.node_id,
                                dst=f"broadcast::{store_type}.{prop}",
                                kind="reads_signal",
                                file=fi.file,
                                line=fi.body_start_line + scan_clean[: rm.start()].count("\n"),
                                detail=f"reads {var_name}.{prop}",
                                deferred=False,
                            ))
                            break

        # 2c. Honest PluginMetadataSink / PluginSidebarAccessorySink resolution
        if "replaceMetadata(" in scan_clean and fi.owner != "PluginMetadataSink":
            m_rm = re.search(r"\breplaceMetadata\s*\(", scan_clean)
            if m_rm:
                for factory_id in metadata_sink_factories:
                    graph.add_edge(Edge(
                        src=fi.node_id,
                        dst=factory_id,
                        kind="sink_bridge",
                        file=fi.file,
                        line=fi.body_start_line + scan_clean[: m_rm.start()].count("\n"),
                        detail="PluginMetadataSink.replaceMetadata",
                        deferred=_in_any_span(m_rm.start(), deferred_spans),
                    ))
        if "replaceAccessories(" in scan_clean and fi.owner != "PluginSidebarAccessorySink":
            m_ra = re.search(r"\breplaceAccessories\s*\(", scan_clean)
            if m_ra:
                for factory_id in sidebar_sink_factories:
                    graph.add_edge(Edge(
                        src=fi.node_id,
                        dst=factory_id,
                        kind="sink_bridge",
                        file=fi.file,
                        line=fi.body_start_line + scan_clean[: m_ra.start()].count("\n"),
                        detail="PluginSidebarAccessorySink.replaceAccessories",
                        deferred=_in_any_span(m_ra.start(), deferred_spans),
                    ))

        # 2d. Cross-boundary queryPlugin / querySource.query
        if "queryPlugin" in scan_raw:
            for qm in SWIFT_QUERY_PLUGIN_RE.finditer(scan_raw):
                pid, qid = qm.group(1), qm.group(2)
                bridge_id = f"ffi::query_plugin:{pid}:{qid}"
                qline = fi.body_start_line + scan_raw[: qm.start()].count("\n")
                graph.add_node(Node(
                    id=bridge_id,
                    label=f'query_plugin("{pid}", "{qid}")',
                    kind="FfiBridge",
                    lang="bridge",
                    file=fi.file,
                    line=qline,
                    end_line=qline,
                    owner=pid,
                    meta={"plugin_id": pid, "query_id": qid},
                ))
                graph.add_edge(Edge(
                    src=fi.node_id,
                    dst=bridge_id,
                    kind="ffi_query",
                    file=fi.file,
                    line=qline,
                    detail=f'queryPlugin("{pid}", "{qid}")',
                    deferred=_in_any_span(qm.start(), deferred_spans),
                ))

        if "queryID:" in scan_raw or "queryID :" in scan_raw:
            for qm in SWIFT_QUERY_SOURCE_RE.finditer(scan_raw):
                recv, qid = qm.group(1), qm.group(2)
                recv_type = var_type_map.get(recv)
                pid = query_source_plugin_map.get(recv_type or "") or infer_plugin_id_from_path(fi.file)
                if pid:
                    bridge_id = f"ffi::query_plugin:{pid}:{qid}"
                    qline = fi.body_start_line + scan_raw[: qm.start()].count("\n")
                    graph.add_node(Node(
                        id=bridge_id,
                        label=f'query_plugin("{pid}", "{qid}")',
                        kind="FfiBridge",
                        lang="bridge",
                        file=fi.file,
                        line=qline,
                        end_line=qline,
                        owner=pid,
                        meta={"plugin_id": pid, "query_id": qid},
                    ))
                    graph.add_edge(Edge(
                        src=fi.node_id,
                        dst=bridge_id,
                        kind="ffi_query",
                        file=fi.file,
                        line=qline,
                        detail=f'{recv}.query("{qid}") -> {pid}',
                        deferred=_in_any_span(qm.start(), deferred_spans),
                    ))

        # 2e. Swift effect sinks (fast keyword pre-checks)
        swift_sink_checks = (
            ("PROCESS_SPAWN", "posix_spawn" in scan_clean or "forkpty" in scan_clean or "Process" in scan_clean, SWIFT_EFFECT_PATTERNS[0]),
            ("FS_IO", "FileManager" in scan_clean or "contentsOf" in scan_clean or "write" in scan_clean, SWIFT_EFFECT_PATTERNS[1]),
            ("CRYPTO_DERIVE", "SecKeyCreate" in scan_clean or "CCKeyDerivationPBKDF" in scan_clean or "HKDF" in scan_clean or "SymmetricKey" in scan_clean, SWIFT_EFFECT_PATTERNS[2]),
        )
        for _, should_scan, (sink_kind, pat, desc) in swift_sink_checks:
            if not should_scan:
                continue
            for sm in pat.finditer(scan_clean):
                is_def = _in_any_span(sm.start(), deferred_spans)
                sink_id = f"sink::{sink_kind}"
                graph.add_node(Node(
                    id=sink_id,
                    label=sink_kind,
                    kind="EffectSink",
                    lang="sink",
                    meta={"sink_kind": sink_kind},
                ))
                graph.add_edge(Edge(
                    src=fi.node_id,
                    dst=sink_id,
                    kind="sink_effect",
                    file=fi.file,
                    line=fi.body_start_line + scan_clean[: sm.start()].count("\n"),
                    detail=desc,
                    deferred=is_def,
                ))
                if not is_def:
                    break

        # 2f. Swift -> Swift call edges (single pass; tracks deferred via deferred_spans)
        for cm in SWIFT_CALL_SIMPLE_RE.finditer(scan_clean):
            callee = cm.group(1)
            if callee in SWIFT_KEYWORDS or len(callee) <= 2:
                continue
            recv: str | None = None
            j = cm.start() - 1
            while j >= 0 and scan_clean[j] in " \t\r\n":
                j -= 1
            if j >= 0 and scan_clean[j] == ".":
                rm = _SWIFT_RECV_BACK_RE.search(scan_clean, max(0, j - 64), cm.start())
                if rm:
                    recv = rm.group(1)
            target: SwiftFuncInfo | None = None

            if recv in (None, "self", "Self"):
                target = funcs_by_owner_name.get((fi.owner, callee))
            else:
                recv_type = None
                resolved_as_type = _resolve_swift_type_name(fi.owner, recv, types)
                if resolved_as_type in types:
                    recv_type = resolved_as_type
                elif recv in var_type_map:
                    recv_type = var_type_map[recv]
                elif recv == "store" and "WorkspaceStore" in types:
                    recv_type = "WorkspaceStore"
                elif recv == "spec" and "KanbanColumnBlockSpec" in types and fi.owner == "SegmentedKanbanColumnSection":
                    recv_type = "KanbanColumnBlockSpec"
                if recv_type:
                    target = funcs_by_owner_name.get((recv_type, callee))

            if target is not None and target.node_id != fi.node_id:
                call_line = fi.body_start_line + scan_clean[: cm.start()].count("\n")
                graph.add_edge(Edge(
                    src=fi.node_id,
                    dst=target.node_id,
                    kind="calls",
                    file=fi.file,
                    line=call_line,
                    detail=f"{recv + '.' if recv else ''}{callee}()",
                    deferred=_in_any_span(cm.start(), deferred_spans),
                ))

        if fi.owner == "ViewEvaluator" and fi.name == "evaluate":
            sink_id = "sink::FULL_SCAN"
            graph.add_node(Node(id=sink_id, label="FULL_SCAN", kind="EffectSink", lang="sink", meta={"sink_kind": "FULL_SCAN"}))
            graph.add_edge(Edge(
                src=fi.node_id,
                dst=sink_id,
                kind="sink_effect",
                file=fi.file,
                line=fi.line,
                detail="evaluates filter/sort/kanban over full WorkspaceIndex",
                deferred=False,
            ))

    return {
        "types": types,
        "funcs": funcs,
        "global_broadcasters": global_broadcasters,
        "store_subscribers": store_subscribers,
    }


# ---------------------------------------------------------------------------
# Rust extractor
# ---------------------------------------------------------------------------

RUST_IMPL_SIMPLE_RE = re.compile(r"\bimpl\b([^{;]*)\{")

RUST_STRUCT_RE = re.compile(
    r"\bstruct\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:(<[^>{}\n]*>))?[^{;]*\{"
)

RUST_FN_SIMPLE_RE = re.compile(r"\bfn\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^>{}\n]*>)?\s*\(")

RUST_CALL_SIMPLE_RE = re.compile(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\(")
_RUST_DOT_BACK_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*(?:\s*\.\s*[A-Za-z_][A-Za-z0-9_]*)*)\s*\.\s*$")
_RUST_PATH_BACK_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_:]*)::\s*$")

RUST_CONST_STR_RE = re.compile(
    r"\bconst\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*&(?:'[a-z_]+\s+)?str\s*=\s*\"([^\"]+)\"\s*;"
)

RUST_CONTROL_KEYWORDS = {
    "if", "for", "while", "loop", "match", "return", "let", "mut", "fn", "pub", "use", "mod",
    "struct", "enum", "impl", "trait", "where", "Some", "None", "Ok", "Err", "Vec", "Box", "Arc",
    "String", "vec", "println", "eprintln", "debug_assert", "assert", "assert_eq", "assert_ne",
    "panic", "unreachable", "todo", "unimplemented", "matches", "cfg",
}

RUST_COMMON_STDLIB_METHODS = {
    "replace", "len", "get", "insert", "remove", "push", "pop", "clone", "contains",
    "split", "trim", "format", "parse", "read", "write", "load", "into", "from",
    "iter", "into_iter", "map", "filter", "collect", "unwrap", "expect", "ok", "err",
    "is_empty", "starts_with", "ends_with", "chars", "bytes", "to_string", "to_owned",
    "as_str", "as_deref", "default", "new", "unwrap_or", "unwrap_or_else",
    "unwrap_or_default", "map_err", "and_then", "ok_or", "ok_or_else", "strip_prefix",
    "to_ascii_lowercase", "to_lowercase", "sort", "dedup", "lock", "spawn", "join",
    "extend", "clear", "retain", "find", "any", "all", "count", "next", "peek",
}

RUST_ALWAYS_EFFECT_PATTERNS: list[tuple[str, re.Pattern[str], str]] = [
    (
        "FS_IO",
        re.compile(
            r"\b(?:std::fs|tokio::fs)::(?:read|read_to_string|read_dir|metadata|symlink_metadata|canonicalize|exists)\b"
            r"|\b(?:std::fs::|tokio::fs::)?File::open\b"
            r"|\.\s*(?:exists|metadata|symlink_metadata)\s*\(\s*\)"
        ),
        "filesystem read",
    ),
    (
        "STATE_MUTATION",
        re.compile(
            r"\b(?:std::fs|tokio::fs)::(?:write|create_dir|create_dir_all|remove_file|remove_dir|remove_dir_all|rename|copy|hard_link|set_permissions)\b"
            r"|\b(?:std::fs::|tokio::fs::)?File::create\b"
            r"|\bOpenOptions::new\b"
        ),
        "filesystem write",
    ),
    (
        "CRYPTO_DERIVE",
        re.compile(
            r"\b(?:SecretKey::from_bech32|SecretKey::from_hex|LocalSigner::(?:new|try_from)|pbkdf2|argon2|scrypt|hkdf)\b"
        ),
        "secret key / signer derivation",
    ),
    (
        "PROCESS_SPAWN",
        re.compile(r"\b(?:std::process::Command|tokio::process::Command|Command)::new\b"),
        "process spawn",
    ),
    (
        "FULL_SCAN",
        re.compile(
            r"\bEventStore::query\b"
            r"|\.\s*query\s*\(\s*Filter::new\s*\("
            r"|\bCACHE_QUERY_LIMIT\b"
        ),
        "unbounded event/cache scan",
    ),
]

RUST_IMPORTED_FS_READ_RE = re.compile(
    r"\bfs::(?:read|read_to_string|read_dir|metadata|symlink_metadata|canonicalize|exists)\b"
)
RUST_IMPORTED_FS_WRITE_RE = re.compile(
    r"\bfs::(?:write|create_dir|create_dir_all|remove_file|remove_dir|remove_dir_all|rename|copy|hard_link|set_permissions)\b"
)

PATH_PROVIDER_READ_METHODS = {"list_children", "read", "poll_delta"}
UNIFFI_READ_PREFIXES = ("wait_", "list_", "read_", "get_", "notes_for_")
# Explicit mutating FFI ceremonies whose names happen to start with a read prefix.
UNIFFI_MUTATING_CEREMONIES = {
    ("DevicePairingHost", "wait_for_pairing"),
}
# Local-folder FFI readers whose specific read-only leaf helpers legitimately perform FS_IO
# (still gated against STATE_MUTATION, PROCESS_SPAWN, CRYPTO_DERIVE, and unrelated FS_IO callees).
UNIFFI_LOCAL_FS_READER_SINKS = {
    ("LocalNotes", "list_assets"): frozenset({
        "rust::notes-peer::LocalBlobStore::has_blob",
        "rust::notes-peer::MarkdownRoot::list_direct_attachment_assets",
        "rust::notes-peer::ignore_rules::load_global_ignore",
        "rust::notes-peer::ignore_rules::read_gitignore_nofollow",
    }),
}

RUST_WRAPPER_TYPES = {
    "Arc", "Box", "Rc", "Mutex", "RwLock", "Option", "OnceLock", "OnceCell",
    "RefCell", "Cell", "Pin", "Weak", "ManuallyDrop",
}

_RUST_CFG_TEST_RE = re.compile(
    r"#\[cfg\s*\(\s*test\s*\)\](?:\s*#\[[^\]]*\])*\s*"
    r"(?:(?:pub(?:\([^)]*\))?\s+)?mod\s+[A-Za-z_][A-Za-z0-9_]*\s*\{"
    r"|(?:pub(?:\([^)]*\))?\s+)?(?:const\s+)?(?:async\s+)?(?:unsafe\s+)?fn\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:<[^>]*>)?\s*\()"
)
_RUST_TEST_ATTR_RE = re.compile(
    r"#\[(?:[A-Za-z0-9_:]+::)?test(?:\([^)]*\))?\](?:\s*#\[[^\]]*\])*\s*"
    r"(?:pub(?:\([^)]*\))?\s+)?(?:const\s+)?(?:async\s+)?(?:unsafe\s+)?fn\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:<[^>]*>)?\s*\("
)
_RUST_USE_RE = re.compile(r"(?:^|\n)[ \t]*(?:pub(?:\([^)]*\))?\s+)?use\s+([^;]+);")
_RUST_COLD_INIT_RE = re.compile(r"(?:\.|::)\s*(?:get_or_init|get_or_try_init)\s*\(")
_RUST_LOCAL_TYPED_RE = re.compile(r"\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^=;\n]+)")
_RUST_LOCAL_CTOR_RE = re.compile(r"\blet\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:[A-Za-z_][A-Za-z0-9_]*::)*([A-Z][A-Za-z0-9_]*)::")


def _extract_last_rust_type_segment(type_expr: str) -> str:
    s = type_expr.strip()
    while True:
        ns = re.sub(r"^(?:&\s*(?:'[A-Za-z_][A-Za-z0-9_]*\s+)?|mut\s+|dyn\s+|impl\s+)", "", s).strip()
        if ns == s:
            break
        s = ns
    cut = len(s)
    for idx, ch in enumerate(s):
        if ch in "<(+ \t\r\n":
            cut = idx
            break
    path = s[:cut].strip()
    if not path:
        return ""
    return path.split("::")[-1]


def parse_rust_impl_header(header: str) -> tuple[str, str] | None:
    s = header.strip()
    if not s:
        return None

    depth_angle = 0
    depth_paren = 0
    where_pos = -1
    i = 0
    while i < len(s):
        c = s[i]
        if c == "<":
            depth_angle += 1
        elif c == ">":
            depth_angle = max(0, depth_angle - 1)
        elif c == "(":
            depth_paren += 1
        elif c == ")":
            depth_paren = max(0, depth_paren - 1)
        elif depth_angle == 0 and depth_paren == 0:
            if s.startswith("where", i) and (i == 0 or not _is_ident_char(s[i - 1])) and (
                i + 5 == len(s) or not _is_ident_char(s[i + 5])
            ):
                where_pos = i
                break
        i += 1
    if where_pos != -1:
        s = s[:where_pos].strip()

    if s.startswith("<"):
        end_g = find_matching_delim(s, 0, "<", ">")
        if end_g == -1:
            return None
        s = s[end_g + 1 :].strip()

    depth_angle = 0
    depth_paren = 0
    for_pos = -1
    i = 0
    while i < len(s):
        c = s[i]
        if c == "<":
            depth_angle += 1
        elif c == ">":
            depth_angle = max(0, depth_angle - 1)
        elif c == "(":
            depth_paren += 1
        elif c == ")":
            depth_paren = max(0, depth_paren - 1)
        elif depth_angle == 0 and depth_paren == 0:
            if s.startswith("for", i) and (i == 0 or not _is_ident_char(s[i - 1])) and (
                i + 3 == len(s) or not _is_ident_char(s[i + 3])
            ):
                for_pos = i
                break
        i += 1

    if for_pos != -1:
        trait_name = _extract_last_rust_type_segment(s[:for_pos].strip())
        type_name = _extract_last_rust_type_segment(s[for_pos + 3 :].strip())
    else:
        trait_name = ""
        type_name = _extract_last_rust_type_segment(s)

    if not type_name or not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", type_name):
        return None
    return trait_name, type_name


def _unwrap_rust_field_type(type_expr: str, generic_bounds: dict[str, str]) -> tuple[bool, str]:
    s = type_expr.strip()
    is_trait = False
    while True:
        s = re.sub(r"^(?:&\s*(?:'[A-Za-z_][A-Za-z0-9_]*\s+)?|mut\s+)", "", s).strip()
        if s.startswith("dyn ") or s.startswith("impl "):
            is_trait = True
            s = s.split(None, 1)[1].strip()
            break
        m = re.match(r"^(?:[A-Za-z_][A-Za-z0-9_]*::)*([A-Za-z_][A-Za-z0-9_]*)\s*<", s)
        if m and m.group(1) in RUST_WRAPPER_TYPES:
            open_g = s.find("<", m.start())
            close_g = find_matching_delim(s, open_g, "<", ">")
            if close_g != -1:
                s = s[open_g + 1 : close_g].strip()
                continue
        break
    name = _extract_last_rust_type_segment(s)
    if not is_trait and name in generic_bounds:
        return True, generic_bounds[name]
    return is_trait, name


def _find_rust_test_spans(clean: str) -> list[tuple[int, int]]:
    if "test" not in clean:
        return []
    spans: list[tuple[int, int]] = []
    for m in _RUST_CFG_TEST_RE.finditer(clean):
        if clean[m.end() - 1] == "{":
            open_idx = m.end() - 1
        else:
            p_close = find_matching_delim(clean, m.end() - 1, "(", ")")
            if p_close == -1:
                continue
            open_idx = clean.find("{", p_close + 1)
            semi = clean.find(";", p_close + 1)
            if open_idx == -1 or (semi != -1 and semi < open_idx):
                continue
        close_idx = find_matching_brace(clean, open_idx)
        if close_idx != -1:
            spans.append((m.start(), close_idx + 1))

    for m in _RUST_TEST_ATTR_RE.finditer(clean):
        p_close = find_matching_delim(clean, m.end() - 1, "(", ")")
        if p_close == -1:
            continue
        open_idx = clean.find("{", p_close + 1)
        semi = clean.find(";", p_close + 1)
        if open_idx == -1 or (semi != -1 and semi < open_idx):
            continue
        close_idx = find_matching_brace(clean, open_idx)
        if close_idx != -1:
            spans.append((m.start(), close_idx + 1))
    return spans


def strip_rust_cfg_test_blocks(clean: str) -> str:
    return _blank_spans(clean, _find_rust_test_spans(clean))


def _has_preceding_uniffi_export(clean: str, decl_start: int) -> bool:
    window_start = max(0, decl_start - 350)
    prefix = clean[window_start:decl_start]
    if "uniffi::export" not in prefix:
        return False
    last_sep = max(prefix.rfind(";"), prefix.rfind("}"), prefix.rfind("{"))
    if last_sep != -1:
        prefix = prefix[last_sep + 1 :]
    return bool(re.search(r"#\[uniffi::export\b", prefix))


def _find_cold_init_spans(code: str) -> list[tuple[int, int]]:
    if "get_or_" not in code:
        return []
    spans: list[tuple[int, int]] = []
    for m in _RUST_COLD_INIT_RE.finditer(code):
        open_p = m.end() - 1
        close_p = find_matching_delim(code, open_p, "(", ")")
        if close_p != -1:
            spans.append((open_p, close_p))
    return spans


def _in_any_span(pos: int, spans: list[tuple[int, int]]) -> bool:
    return any(s <= pos <= e for s, e in spans)


def _extract_rust_use_imports(clean: str) -> tuple[bool, set[str], dict[str, str]]:
    has_fs_mod = False
    imported_fs_fns: set[str] = set()
    symbol_imports: dict[str, str] = {}

    for um in _RUST_USE_RE.finditer(clean):
        stmt = re.sub(r"\s+", " ", um.group(1)).strip()
        if "fs" in stmt and re.search(r"\b(?:std|tokio)::(?:fs\b|\{[^}]*\bfs\b)", stmt):
            has_fs_mod = True
        m_fs_item = re.match(r"^(?:std|tokio)::fs::(.+)$", stmt)
        if m_fs_item:
            rhs = m_fs_item.group(1).strip()
            if rhs.startswith("{") and rhs.endswith("}"):
                for part in rhs[1:-1].split(","):
                    item = part.strip().split(" as ")[0].strip()
                    if item == "self":
                        has_fs_mod = True
                    elif item:
                        imported_fs_fns.add(item)
            else:
                imported_fs_fns.add(rhs.split(" as ")[0].strip())

        if "{" in stmt and "}" in stmt:
            brace_open = stmt.find("{")
            brace_close = stmt.rfind("}")
            prefix = stmt[:brace_open].rstrip(":").strip()
            for part in stmt[brace_open + 1 : brace_close].split(","):
                item = part.strip()
                if not item or item == "self":
                    if item == "self" and prefix:
                        symbol_imports[prefix.split("::")[-1]] = prefix
                    continue
                if " as " in item:
                    orig, alias = [x.strip() for x in item.split(" as ", 1)]
                    symbol_imports[alias] = f"{prefix}::{orig}" if prefix else orig
                else:
                    symbol_imports[item.split("::")[-1]] = f"{prefix}::{item}" if prefix else item
        else:
            if " as " in stmt:
                orig, alias = [x.strip() for x in stmt.split(" as ", 1)]
                symbol_imports[alias] = orig
            else:
                local = stmt.split("::")[-1].strip()
                if local and local != "*":
                    symbol_imports[local] = stmt

    return has_fs_mod, imported_fs_fns, symbol_imports


def _scan_balanced_rust_match_arm_expr(body_clean: str, start: int) -> int:
    n = len(body_clean)
    depth_paren = 0
    depth_bracket = 0
    depth_brace = 0
    i = start
    while i < n:
        c = body_clean[i]
        if c == "(":
            depth_paren += 1
        elif c == ")":
            depth_paren = max(0, depth_paren - 1)
        elif c == "[":
            depth_bracket += 1
        elif c == "]":
            depth_bracket = max(0, depth_bracket - 1)
        elif c == "{":
            depth_brace += 1
        elif c == "}":
            if depth_paren == 0 and depth_bracket == 0 and depth_brace == 0:
                return i
            depth_brace = max(0, depth_brace - 1)
        elif c == "," and depth_paren == 0 and depth_bracket == 0 and depth_brace == 0:
            return i
        i += 1
    return n


def _extract_query_plugin_arms(
    crate: str,
    plugin_id: str,
    rel: str,
    body_start_line: int,
    body_clean: str,
    body_raw: str,
    crate_consts: dict[str, str],
) -> list[tuple[str, str, str, int, int, str, str]]:
    arms: list[tuple[str, str, str, int, int, str, str]] = []
    n = len(body_clean)
    pos = 0
    while pos < n:
        arrow = body_clean.find("=>", pos)
        if arrow == -1:
            break
        p = arrow - 1
        d_paren = 0
        d_bracket = 0
        d_brace = 0
        while p >= 0:
            c = body_clean[p]
            if c == ")":
                d_paren += 1
            elif c == "(":
                if d_paren == 0:
                    break
                d_paren -= 1
            elif c == "]":
                d_bracket += 1
            elif c == "[":
                if d_bracket == 0:
                    break
                d_bracket -= 1
            elif c == "}":
                if d_paren == 0 and d_bracket == 0 and d_brace == 0:
                    break
                d_brace += 1
            elif c == "{":
                if d_brace == 0:
                    break
                d_brace -= 1
            elif c in (",", ";") and d_paren == 0 and d_bracket == 0 and d_brace == 0:
                break
            p -= 1
        pat_start = p + 1
        pat_raw = body_raw[pat_start:arrow].strip()

        guard_m = re.search(r"\bif\b", pat_raw)
        if guard_m:
            pat_raw = pat_raw[: guard_m.start()].strip()

        qids: list[str] = []
        for alt in pat_raw.split("|"):
            piece = alt.strip()
            if not piece or piece == "_":
                continue
            sm = re.match(r'^"([^"]+)"$', piece)
            if sm:
                qids.append(sm.group(1))
                continue
            cm = re.match(r"^(?:[A-Za-z_][A-Za-z0-9_]*::)*([A-Za-z_][A-Za-z0-9_]*)$", piece)
            if cm:
                cname = cm.group(1)
                if cname in crate_consts:
                    qids.append(crate_consts[cname])

        ws = _skip_ws(body_clean, arrow + 2)
        if ws < n and body_clean[ws] == "{":
            arm_end = find_matching_brace(body_clean, ws)
            if arm_end != -1:
                arm_code = body_clean[ws + 1 : arm_end]
                arm_line = body_start_line + body_clean[:pat_start].count("\n")
                arm_end_line = body_start_line + body_clean[:arm_end].count("\n")
                next_pos = arm_end + 1
            else:
                arm_code = body_clean[ws:]
                arm_line = body_start_line + body_clean[:pat_start].count("\n")
                arm_end_line = body_start_line + body_clean.count("\n")
                next_pos = n
        else:
            arm_end = _scan_balanced_rust_match_arm_expr(body_clean, ws)
            arm_code = body_clean[ws:arm_end]
            arm_line = body_start_line + body_clean[:pat_start].count("\n")
            arm_end_line = body_start_line + body_clean[:arm_end].count("\n")
            next_pos = arm_end + 1 if arm_end < n else n

        if qids:
            for qid in qids:
                arms.append((crate, plugin_id, qid, arm_line, arm_end_line, rel, arm_code))
            pos = next_pos
        else:
            pos = arrow + 2

    return arms


@dataclasses.dataclass
class RustFuncInfo:
    node_id: str
    crate: str
    module: str
    owner: str
    trait_name: str
    name: str
    file: str
    line: int
    end_line: int
    body_start_line: int
    body_raw: str
    body_clean: str
    is_pub: bool
    is_uniffi_export: bool
    has_fs_mod_import: bool
    imported_fs_fns: set[str]
    symbol_imports: dict[str, str]


def infer_rust_crate_and_module(root: pathlib.Path, path: pathlib.Path) -> tuple[str, str]:
    rel = path.relative_to(root)
    parts = rel.parts
    mod_name = path.parent.name if path.stem == "mod" else path.stem
    if parts[0] == "plugins" and len(parts) >= 4:
        return f"plugin:{parts[1]}", mod_name
    if parts[0] == "crates" and len(parts) >= 3:
        return parts[1], mod_name
    return parts[0], mod_name


def extract_rust(root: pathlib.Path, graph: DepGraph) -> dict:
    rust_files = iter_rust_files(root)
    funcs: list[RustFuncInfo] = []
    by_crate_owner_name: dict[tuple[str, str, str], RustFuncInfo] = {}
    by_crate_name: dict[tuple[str, str], list[RustFuncInfo]] = collections.defaultdict(list)
    struct_fields: dict[tuple[str, str], dict[str, tuple[bool, str]]] = collections.defaultdict(dict)
    trait_impls: dict[tuple[str, str], list[str]] = collections.defaultdict(list)
    global_trait_impls: dict[str, list[tuple[str, str]]] = collections.defaultdict(list)
    crate_consts: dict[str, dict[str, str]] = collections.defaultdict(dict)
    crate_aliases: dict[str, str] = {}

    parsed_files: list[dict] = []
    for path in rust_files:
        rel = str(path.relative_to(root))
        crate, mod = infer_rust_crate_and_module(root, path)
        raw = path.read_text(encoding="utf-8", errors="replace")
        raw_clean, raw_with_str = lex_rust(raw)
        test_spans = _find_rust_test_spans(raw_clean)
        clean_no_test = _blank_spans(raw_clean, test_spans)
        clean_with_str = _blank_spans(raw_with_str, test_spans)
        has_fs_mod, imported_fs_fns, symbol_imports = _extract_rust_use_imports(clean_no_test)

        if crate.startswith("plugin:"):
            pid = crate.split(":", 1)[1]
            crate_aliases[pid.replace("-", "_")] = crate
            crate_aliases[f"spiti_{pid.replace('-', '_')}_plugin"] = crate
        else:
            crate_aliases[crate.replace("-", "_")] = crate

        if "const " in clean_with_str:
            for cm in RUST_CONST_STR_RE.finditer(clean_with_str):
                crate_consts[crate][cm.group(1)] = cm.group(2)

        parsed_files.append({
            "path": path,
            "rel": rel,
            "crate": crate,
            "mod": mod,
            "clean": clean_no_test,
            "clean_with_str": clean_with_str,
            "has_fs_mod": has_fs_mod,
            "imported_fs_fns": imported_fs_fns,
            "symbol_imports": symbol_imports,
        })

    query_plugin_arms: list[tuple[str, str, str, int, int, str, str, bool, set[str], dict[str, str]]] = []

    for pf in parsed_files:
        rel = pf["rel"]
        crate = pf["crate"]
        mod = pf["mod"]
        clean = pf["clean"]
        clean_with_str = pf["clean_with_str"]
        lidx = LineIndex(clean)

        if "struct " in clean:
            for sm in RUST_STRUCT_RE.finditer(clean):
                sname = sm.group(1)
                generics = sm.group(2) or ""
                generic_bounds: dict[str, str] = {}
                if generics:
                    for gm in re.finditer(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([A-Za-z_][A-Za-z0-9_:]*)", generics):
                        generic_bounds[gm.group(1)] = _extract_last_rust_type_segment(gm.group(2))
                open_idx = sm.end() - 1
                close_idx = find_matching_brace(clean, open_idx)
                if close_idx == -1:
                    continue
                sbody = clean[open_idx + 1 : close_idx]
                for fm in re.finditer(
                    r"(?:^|,|\n)[ \t]*(?:pub(?:\([^)]*\))?\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*:\s*([^,\n}]+)",
                    sbody,
                ):
                    fname_f = fm.group(1)
                    is_trait, target_ty = _unwrap_rust_field_type(fm.group(2).strip(), generic_bounds)
                    if target_ty:
                        struct_fields[(crate, sname)][fname_f] = (is_trait, target_ty)

        impl_ranges: list[tuple[int, int, str, str, bool]] = []
        if "impl" in clean:
            for im in RUST_IMPL_SIMPLE_RE.finditer(clean):
                line_start = clean.rfind("\n", 0, im.start()) + 1
                line_prefix = clean[line_start : im.start()].strip()
                if line_prefix not in ("", "unsafe"):
                    continue
                parsed = parse_rust_impl_header(im.group(1))
                if parsed is None:
                    continue
                trait_name, type_name = parsed
                open_idx = im.end() - 1
                close_idx = find_matching_brace(clean, open_idx)
                if close_idx == -1:
                    continue
                impl_is_uniffi = _has_preceding_uniffi_export(clean, line_start)
                impl_ranges.append((open_idx, close_idx, trait_name, type_name, impl_is_uniffi))
                if trait_name:
                    if type_name not in trait_impls[(crate, trait_name)]:
                        trait_impls[(crate, trait_name)].append(type_name)
                    if (crate, type_name) not in global_trait_impls[trait_name]:
                        global_trait_impls[trait_name].append((crate, type_name))

        def owner_for_pos(pos: int) -> tuple[str, str, bool]:
            best: tuple[int, str, str, bool] | None = None
            for s, e, tr, ty, uexp in impl_ranges:
                if s < pos < e:
                    span = e - s
                    if best is None or span < best[0]:
                        best = (span, ty, tr, uexp)
            if best is not None:
                return best[1], best[2], best[3]
            return mod, "", False

        fn_spans: list[tuple[int, int]] = []
        for fm in RUST_FN_SIMPLE_RE.finditer(clean):
            if any(s < fm.start() < e for s, e in fn_spans):
                continue
            line_start = clean.rfind("\n", 0, fm.start()) + 1
            stmt_start = max(
                line_start,
                clean.rfind("{", line_start, fm.start()) + 1,
                clean.rfind(";", line_start, fm.start()) + 1,
            )
            line_prefix = clean[stmt_start : fm.start()].strip()
            if line_prefix and not re.match(
                r"^(?:(?:pub(?:\([^)]*\))?|const|async|unsafe|extern)\s+)+$",
                line_prefix + " ",
            ):
                continue
            fname = fm.group(1)
            p_close = find_matching_delim(clean, fm.end() - 1, "(", ")")
            if p_close == -1:
                continue
            brace_search = clean.find("{", p_close + 1)
            semi_search = clean.find(";", p_close + 1)
            if brace_search == -1 or (semi_search != -1 and semi_search < brace_search):
                continue
            close_idx = find_matching_brace(clean, brace_search)
            if close_idx == -1:
                continue
            fn_spans.append((brace_search, close_idx))

            owner, trait_name, impl_uniffi = owner_for_pos(stmt_start)
            is_pub = "pub" in line_prefix and bool(re.search(r"\bpub\b", line_prefix))
            fn_uniffi = _has_preceding_uniffi_export(clean, stmt_start) or (impl_uniffi and is_pub)

            f_line = lidx.line_at(stmt_start)
            f_end_line = lidx.line_at(close_idx)
            body_start_line = lidx.line_at(brace_search + 1)
            nid = f"rust::{crate}::{owner}::{fname}"
            body_clean = clean[brace_search + 1 : close_idx]
            body_raw = clean_with_str[brace_search + 1 : close_idx]
            fi = RustFuncInfo(
                node_id=nid,
                crate=crate,
                module=mod,
                owner=owner,
                trait_name=trait_name,
                name=fname,
                file=rel,
                line=f_line,
                end_line=f_end_line,
                body_start_line=body_start_line,
                body_raw=body_raw,
                body_clean=body_clean,
                is_pub=is_pub,
                is_uniffi_export=fn_uniffi,
                has_fs_mod_import=pf["has_fs_mod"],
                imported_fs_fns=pf["imported_fs_fns"],
                symbol_imports=pf["symbol_imports"],
            )
            funcs.append(fi)
            by_crate_owner_name[(crate, owner, fname)] = fi
            by_crate_name[(crate, fname)].append(fi)

            if fname == "query_plugin" and crate.startswith("plugin:"):
                plugin_id = crate.split(":", 1)[1]
                for arm in _extract_query_plugin_arms(
                    crate, plugin_id, rel, body_start_line, body_clean, body_raw, crate_consts.get(crate, {})
                ):
                    query_plugin_arms.append(
                        (*arm, pf["has_fs_mod"], pf["imported_fs_fns"], pf["symbol_imports"])
                    )

    for fi in funcs:
        is_path_provider_read = fi.trait_name == "PathProvider" and fi.name in PATH_PROVIDER_READ_METHODS
        is_uniffi_read = (
            fi.is_uniffi_export
            and any(fi.name.startswith(p) for p in UNIFFI_READ_PREFIXES)
            and (fi.owner, fi.name) not in UNIFFI_MUTATING_CEREMONIES
        )
        entry_kind = ""
        if is_path_provider_read:
            entry_kind = "PathProvider read/wait method"
        elif is_uniffi_read:
            entry_kind = "uniffi::export read/wait FFI"

        graph.add_node(Node(
            id=fi.node_id,
            label=f"{fi.owner}::{fi.name}",
            kind="RustFunc",
            lang="rust",
            file=fi.file,
            line=fi.line,
            end_line=fi.end_line,
            owner=f"{fi.crate}::{fi.owner}",
            meta={
                "crate": fi.crate,
                "module": fi.module,
                "trait_name": fi.trait_name,
                "is_rust_read_entry": is_path_provider_read or is_uniffi_read,
                "allowed_readonly_fs_sinks": UNIFFI_LOCAL_FS_READER_SINKS.get((fi.owner, fi.name), frozenset()),
                "entry_kind": entry_kind,
            },
        ))

    def resolve_rust_calls(
        src_id: str,
        crate: str,
        owner: str,
        file: str,
        base_line: int,
        code: str,
        has_fs_mod: bool,
        imported_fs_fns: set[str],
        symbol_imports: dict[str, str],
    ) -> None:
        cold_spans = _find_cold_init_spans(code)

        def record_sink(sink_kind: str, match_pos: int, desc: str) -> None:
            is_cold = _in_any_span(match_pos, cold_spans)
            if is_cold and sink_kind in {"FS_IO", "CRYPTO_DERIVE"}:
                return
            sink_id = f"sink::{sink_kind}"
            graph.add_node(Node(id=sink_id, label=sink_kind, kind="EffectSink", lang="sink", meta={"sink_kind": sink_kind}))
            graph.add_edge(Edge(
                src=src_id,
                dst=sink_id,
                kind="sink_effect",
                file=file,
                line=base_line + code[:match_pos].count("\n"),
                detail=desc,
                cold_init=is_cold,
            ))

        rust_sink_checks = (
            ("fs::" in code or "File::open" in code or "exists" in code or "metadata" in code, RUST_ALWAYS_EFFECT_PATTERNS[0]),
            ("fs::" in code or "File::create" in code or "OpenOptions" in code, RUST_ALWAYS_EFFECT_PATTERNS[1]),
            ("SecretKey" in code or "LocalSigner" in code or "pbkdf2" in code or "argon2" in code or "scrypt" in code or "hkdf" in code, RUST_ALWAYS_EFFECT_PATTERNS[2]),
            ("Command" in code, RUST_ALWAYS_EFFECT_PATTERNS[3]),
            ("EventStore::query" in code or "Filter::new" in code or "CACHE_QUERY_LIMIT" in code, RUST_ALWAYS_EFFECT_PATTERNS[4]),
        )
        for should_scan, (sink_kind, pat, desc) in rust_sink_checks:
            if not should_scan:
                continue
            for sm in pat.finditer(code):
                record_sink(sink_kind, sm.start(), desc)
                if not _in_any_span(sm.start(), cold_spans):
                    break

        if has_fs_mod and "fs::" in code:
            for sm in RUST_IMPORTED_FS_READ_RE.finditer(code):
                record_sink("FS_IO", sm.start(), "fs read")
                if not _in_any_span(sm.start(), cold_spans):
                    break
            for sm in RUST_IMPORTED_FS_WRITE_RE.finditer(code):
                record_sink("STATE_MUTATION", sm.start(), "fs write")
                if not _in_any_span(sm.start(), cold_spans):
                    break

        if imported_fs_fns:
            fs_read_names = imported_fs_fns & {"read", "read_to_string", "read_dir", "metadata", "symlink_metadata", "canonicalize", "exists"}
            fs_write_names = imported_fs_fns & {"write", "create_dir", "create_dir_all", "remove_file", "remove_dir", "remove_dir_all", "rename", "copy"}
            if fs_read_names:
                pat_r = re.compile(r"(?<![.\w:])(?:" + "|".join(re.escape(x) for x in sorted(fs_read_names)) + r")\s*\(")
                for sm in pat_r.finditer(code):
                    record_sink("FS_IO", sm.start(), "imported fs read")
                    if not _in_any_span(sm.start(), cold_spans):
                        break
            if fs_write_names:
                pat_w = re.compile(r"(?<![.\w:])(?:" + "|".join(re.escape(x) for x in sorted(fs_write_names)) + r")\s*\(")
                for sm in pat_w.finditer(code):
                    record_sink("STATE_MUTATION", sm.start(), "imported fs write")
                    if not _in_any_span(sm.start(), cold_spans):
                        break

        local_var_types: dict[str, tuple[bool, str]] = {}
        if "let " in code:
            for lm in _RUST_LOCAL_TYPED_RE.finditer(code):
                is_tr, ty = _unwrap_rust_field_type(lm.group(2), {})
                if ty:
                    local_var_types[lm.group(1)] = (is_tr, ty)
            for lm in _RUST_LOCAL_CTOR_RE.finditer(code):
                local_var_types.setdefault(lm.group(1), (False, lm.group(2)))

        for cm in RUST_CALL_SIMPLE_RE.finditer(code):
            callee = cm.group(1)
            if callee in RUST_CONTROL_KEYWORDS or len(callee) <= 2:
                continue
            dot_recv = ""
            path_prefix = ""
            j = cm.start() - 1
            while j >= 0 and code[j] in " \t\r\n":
                j -= 1
            if j >= 0 and code[j] == ".":
                dm = _RUST_DOT_BACK_RE.search(code, max(0, j - 96), cm.start())
                if dm:
                    dot_recv = dm.group(1)
            elif j >= 1 and code[j] == ":" and code[j - 1] == ":":
                pm = _RUST_PATH_BACK_RE.search(code, max(0, j - 96), cm.start())
                if pm:
                    path_prefix = pm.group(1)
            is_cold = _in_any_span(cm.start(), cold_spans)
            targets: list[RustFuncInfo] = []
            clean_recv = re.sub(r"\s+", "", dot_recv) if dot_recv else ""

            if clean_recv == "self":
                t = by_crate_owner_name.get((crate, owner, callee))
                if t:
                    targets.append(t)
            elif clean_recv.startswith("self."):
                field_parts = clean_recv.split(".")[1:]
                field_name = field_parts[-1]
                cur_owner = owner
                resolved_field: tuple[bool, str] | None = None
                for fp in field_parts:
                    finfo = struct_fields.get((crate, cur_owner), {}).get(fp)
                    if finfo is None:
                        resolved_field = None
                        break
                    resolved_field = finfo
                    cur_owner = finfo[1]

                if resolved_field is not None:
                    is_trait_obj, ftype = resolved_field
                    if is_trait_obj:
                        for ity in trait_impls.get((crate, ftype), []):
                            t = by_crate_owner_name.get((crate, ity, callee))
                            if t:
                                targets.append(t)
                        if not targets:
                            for icrate, ity in global_trait_impls.get(ftype, []):
                                t = by_crate_owner_name.get((icrate, ity, callee))
                                if t:
                                    targets.append(t)
                    else:
                        t = by_crate_owner_name.get((crate, ftype, callee))
                        if t:
                            targets.append(t)
                        elif (crate, ftype) in trait_impls:
                            for ity in trait_impls[(crate, ftype)]:
                                t2 = by_crate_owner_name.get((crate, ity, callee))
                                if t2:
                                    targets.append(t2)
                elif callee not in RUST_COMMON_STDLIB_METHODS:
                    cands = by_crate_name.get((crate, callee), [])
                    hint = field_name.lower()
                    hinted = [f for f in cands if hint in f.owner.lower() or hint in f.module.lower()]
                    if hinted:
                        targets.extend(hinted)
                    elif len(cands) == 1:
                        targets.append(cands[0])
                    elif len(cands) >= 2:
                        trait_cands = [f for f in cands if f.trait_name]
                        if trait_cands:
                            targets.extend(trait_cands)

            elif path_prefix:
                segs = [s for s in path_prefix.split("::") if s]
                first_seg = segs[0] if segs else ""
                last_seg = segs[-1] if segs else ""

                if first_seg in crate_aliases:
                    target_crate = crate_aliases[first_seg]
                    t = by_crate_owner_name.get((target_crate, last_seg, callee))
                    if t:
                        targets.append(t)
                    else:
                        targets.extend([
                            f for f in by_crate_name.get((target_crate, callee), [])
                            if len(segs) == 1 or f.module == last_seg or f.owner == last_seg
                        ])
                elif first_seg in symbol_imports:
                    expanded = symbol_imports[first_seg] + ("::" + "::".join(segs[1:]) if len(segs) > 1 else "")
                    esegs = [s for s in expanded.split("::") if s]
                    if esegs and esegs[0] in crate_aliases:
                        target_crate = crate_aliases[esegs[0]]
                        el = esegs[-1]
                        t = by_crate_owner_name.get((target_crate, el, callee))
                        if t:
                            targets.append(t)
                        else:
                            targets.extend([
                                f for f in by_crate_name.get((target_crate, callee), [])
                                if f.module == el or f.owner == el
                            ])
                if not targets:
                    if last_seg == "Self":
                        t = by_crate_owner_name.get((crate, owner, callee))
                        if t:
                            targets.append(t)
                    else:
                        t = by_crate_owner_name.get((crate, last_seg, callee))
                        if t:
                            targets.append(t)
                        else:
                            cands = [
                                f for f in by_crate_name.get((crate, callee), [])
                                if f.module == last_seg or f.owner == last_seg
                            ]
                            if len(cands) == 1:
                                targets.append(cands[0])

            elif clean_recv:
                base_var = clean_recv.split(".")[0]
                if base_var in local_var_types:
                    is_tr, vty = local_var_types[base_var]
                    if is_tr:
                        for ity in trait_impls.get((crate, vty), []):
                            t = by_crate_owner_name.get((crate, ity, callee))
                            if t:
                                targets.append(t)
                    else:
                        t = by_crate_owner_name.get((crate, vty, callee))
                        if t:
                            targets.append(t)
                elif callee not in RUST_COMMON_STDLIB_METHODS:
                    cands = by_crate_name.get((crate, callee), [])
                    if len(cands) == 1:
                        targets.append(cands[0])
                    elif len(cands) > 1:
                        hint = clean_recv.split(".")[-1].lower()
                        hinted = [f for f in cands if hint in f.owner.lower() or hint in f.module.lower()]
                        if len(hinted) == 1:
                            targets.append(hinted[0])
            else:
                if callee in symbol_imports:
                    imp_path = symbol_imports[callee]
                    isegs = [s for s in imp_path.split("::") if s]
                    if len(isegs) >= 2 and isegs[0] in crate_aliases:
                        target_crate = crate_aliases[isegs[0]]
                        imp_fn = isegs[-1]
                        imp_mod = isegs[-2]
                        t = by_crate_owner_name.get((target_crate, imp_mod, imp_fn))
                        if t:
                            targets.append(t)
                        else:
                            targets.extend([
                                f for f in by_crate_name.get((target_crate, imp_fn), [])
                                if f.module == imp_mod or f.owner == imp_mod
                            ])
                if not targets and callee not in RUST_COMMON_STDLIB_METHODS:
                    cands = by_crate_name.get((crate, callee), [])
                    if len(cands) == 1:
                        targets.append(cands[0])
                    elif len(cands) > 1:
                        same_mod = [f for f in cands if f.owner == owner or f.module == owner]
                        if len(same_mod) == 1:
                            targets.append(same_mod[0])

            if targets:
                call_line = base_line + code[: cm.start()].count("\n")
                for target in targets:
                    if target.node_id != src_id:
                        graph.add_edge(Edge(
                            src=src_id,
                            dst=target.node_id,
                            kind="calls",
                            file=file,
                            line=call_line,
                            detail=f"{(clean_recv + '.') if clean_recv else (path_prefix + '::') if path_prefix else ''}{callee}()",
                            cold_init=is_cold,
                        ))

    for fi in funcs:
        if fi.name == "query_plugin" and fi.crate.startswith("plugin:"):
            continue
        resolve_rust_calls(
            fi.node_id,
            fi.crate,
            fi.owner,
            fi.file,
            fi.body_start_line,
            fi.body_clean,
            fi.has_fs_mod_import,
            fi.imported_fs_fns,
            fi.symbol_imports,
        )

    for crate, plugin_id, qid, arm_line, arm_end_line, rel, arm_code, has_fs_mod, imported_fs_fns, symbol_imports in query_plugin_arms:
        bridge_id = f"ffi::query_plugin:{plugin_id}:{qid}"
        qp_owner = f"{plugin_id.capitalize()}Plugin"
        for fi in funcs:
            if fi.crate == crate and fi.name == "query_plugin":
                qp_owner = fi.owner
                break
        graph.add_node(Node(
            id=bridge_id,
            label=f'query_plugin("{plugin_id}", "{qid}")',
            kind="FfiBridge",
            lang="bridge",
            file=rel,
            line=arm_line,
            end_line=arm_end_line,
            owner=plugin_id,
            meta={"plugin_id": plugin_id, "query_id": qid, "rust_file": rel, "rust_line": arm_line},
        ))
        resolve_rust_calls(
            bridge_id,
            crate,
            qp_owner,
            rel,
            arm_line,
            arm_code,
            has_fs_mod,
            imported_fs_fns,
            symbol_imports,
        )

    return {"funcs": funcs, "query_arms": query_plugin_arms}


# ---------------------------------------------------------------------------
# Violation checks (3 discrete selectable rules)
# ---------------------------------------------------------------------------

MUTATING_QUERY_PREFIXES = (
    "patch_",
    "edit_",
    "create_",
    "delete_",
    "write_",
    "send_",
    "mount_filters",
    "save_",
    "set_",
    "upsert_",
    "reset_",
    "clear_",
    "toggle_",
    "archive_",
    "unarchive_",
    "pin_",
    "unpin_",
    "move_",
    "rename_",
    "sync_",
    "dispatch_",
    "reply_",
    "post_",
    "answer_",
)


def is_mutating_query_id(query_id: str) -> bool:
    ql = query_id.lower()
    candidates = [ql]
    if "." in ql:
        candidates.append(ql.split(".")[-1])
    for cand in candidates:
        if any(cand.startswith(p) for p in MUTATING_QUERY_PREFIXES):
            return True
        if cand.startswith("update_") and not cand.endswith("_preview"):
            return True
    return False


def shortest_paths_to_targets(
    graph: DepGraph,
    start: str,
    target_pred,
    allowed_edge_kinds: set[str],
    max_depth: int = 12,
    allow_deferred: bool = True,
    allow_cold_init: bool = True,
) -> list[tuple[list[str], list[Edge]]]:
    results: list[tuple[list[str], list[Edge]]] = []
    seen: set[str] = {start}
    queue: collections.deque[tuple[str, list[str], list[Edge]]] = collections.deque([(start, [start], [])])
    while queue:
        curr, path, edges = queue.popleft()
        if len(edges) >= max_depth:
            continue
        for edge in graph.out_adj.get(curr, []):
            if edge.kind not in allowed_edge_kinds:
                continue
            if not allow_deferred and edge.deferred:
                continue
            if not allow_cold_init and edge.cold_init:
                continue
            nxt = edge.dst
            if target_pred(nxt, edge):
                results.append((path + [nxt], edges + [edge]))
                continue
            if nxt not in seen:
                seen.add(nxt)
                queue.append((nxt, path + [nxt], edges + [edge]))
    return results


def check_violations(
    graph: DepGraph,
    enabled_rules: set[str] | None = None,
) -> list[Violation]:
    rules = enabled_rules if enabled_rules is not None else set(VALID_RULES)
    violations: list[Violation] = []
    seen_keys: set[tuple] = set()

    # -----------------------------------------------------------------------
    # Rule 1 (Tier 1): rust-query-purity
    # -----------------------------------------------------------------------
    if "rust-query-purity" in rules:
        purity_edges = {"calls", "ffi_query", "sink_effect"}
        for nid, node in graph.nodes.items():
            is_read_bridge = (
                node.kind == "FfiBridge"
                and not is_mutating_query_id(node.meta.get("query_id", ""))
            )
            is_rust_read_entry = node.kind == "RustFunc" and bool(node.meta.get("is_rust_read_entry"))
            if not (is_read_bridge or is_rust_read_entry):
                continue

            entry_kind = "read/query/wait FFI bridge" if is_read_bridge else (node.meta.get("entry_kind") or "Rust read/wait FFI")

            hot_hits = shortest_paths_to_targets(
                graph,
                nid,
                lambda dst, e: dst.startswith("sink::"),
                allowed_edge_kinds=purity_edges,
                max_depth=10,
                allow_deferred=True,
                allow_cold_init=False,
            )
            cold_mutation_hits = shortest_paths_to_targets(
                graph,
                nid,
                lambda dst, e: dst in {"sink::STATE_MUTATION", "sink::PROCESS_SPAWN"},
                allowed_edge_kinds=purity_edges,
                max_depth=10,
                allow_deferred=True,
                allow_cold_init=True,
            )

            for path, edges in hot_hits + cold_mutation_hits:
                sink_id = path[-1]
                sink_kind = sink_id.split("::", 1)[1]
                penultimate = path[-2] if len(path) >= 2 else nid
                if sink_kind == "FS_IO" and penultimate in node.meta.get("allowed_readonly_fs_sinks", ()):
                    continue
                vkey = ("rust-query-purity", nid, penultimate, sink_kind)
                if vkey in seen_keys:
                    continue
                seen_keys.add(vkey)
                severity = "error" if sink_kind in {"FS_IO", "CRYPTO_DERIVE", "PROCESS_SPAWN", "STATE_MUTATION"} else "warning"
                violations.append(Violation(
                    rule="rust-query-purity",
                    severity=severity,
                    summary=f"{entry_kind} `{node.label}` reaches `{sink_kind}` via `{graph.nodes[penultimate].label}`",
                    entry=nid,
                    target=sink_id,
                    path=path,
                    edges=edges,
                    details={
                        "entry_kind": entry_kind,
                        "sink_kind": sink_kind,
                        "sink_site": f"{edges[-1].file}:{edges[-1].line}",
                    },
                ))

    # -----------------------------------------------------------------------
    # Rule 2 (Tier 1): inverted-signal-fanout
    # -----------------------------------------------------------------------
    if "inverted-signal-fanout" in rules:
        signal_edges = {"calls", "sink_bridge", "mutates_broadcast"}
        feed_nodes = sorted(
            (n for n in graph.nodes.values() if n.meta.get("is_background_feed")),
            key=lambda n: (0 if n.meta.get("is_bg_poll") else 1, n.id),
        )
        for node in feed_nodes:
            hits = shortest_paths_to_targets(
                graph,
                node.id,
                lambda dst, e: dst.startswith("broadcast::"),
                allowed_edge_kinds=signal_edges,
                max_depth=10,
                allow_deferred=True,
                allow_cold_init=True,
            )
            for path, edges in hits:
                bcast_id = path[-1]
                bnode = graph.nodes[bcast_id]
                vkey = ("inverted-signal-fanout", node.owner, bcast_id)
                if vkey in seen_keys:
                    continue
                seen_keys.add(vkey)
                sub_count = bnode.meta.get("subscriber_count", 0)
                subs = bnode.meta.get("subscribers", [])
                violations.append(Violation(
                    rule="inverted-signal-fanout",
                    severity="error",
                    summary=(
                        f"Background/plugin feed `{node.label}` mutates GlobalBroadcaster "
                        f"`{bnode.label}` (fans out to {sub_count} SwiftUI Views)"
                    ),
                    entry=node.id,
                    target=bcast_id,
                    path=path,
                    edges=edges,
                    details={
                        "broadcaster": bnode.label,
                        "subscriber_count": sub_count,
                        "sample_subscribers": subs[:8],
                    },
                ))

    # -----------------------------------------------------------------------
    # Rule 3 (Tier 2 advisory): swift-ui-render-purity
    # -----------------------------------------------------------------------
    if "swift-ui-render-purity" in rules:
        purity_edges = {"calls", "ffi_query", "sink_effect"}
        for nid, node in graph.nodes.items():
            if not (node.kind == "SwiftView" and node.meta.get("is_view_body")):
                continue
            hits = shortest_paths_to_targets(
                graph,
                nid,
                lambda dst, e: dst.startswith("sink::"),
                allowed_edge_kinds=purity_edges,
                max_depth=10,
                allow_deferred=False,
                allow_cold_init=False,
            )
            for path, edges in hits:
                sink_id = path[-1]
                sink_kind = sink_id.split("::", 1)[1]
                if sink_kind == "FULL_SCAN" and any("cachedEvaluation" in p for p in path):
                    continue
                penultimate = path[-2] if len(path) >= 2 else nid
                vkey = ("swift-ui-render-purity", nid, penultimate, sink_kind)
                if vkey in seen_keys:
                    continue
                seen_keys.add(vkey)
                violations.append(Violation(
                    rule="swift-ui-render-purity",
                    severity="warning",
                    summary=f"UI render body `{node.label}` reaches `{sink_kind}` via `{graph.nodes[penultimate].label}`",
                    entry=nid,
                    target=sink_id,
                    path=path,
                    edges=edges,
                    details={
                        "entry_kind": "UI render body",
                        "sink_kind": sink_kind,
                        "sink_site": f"{edges[-1].file}:{edges[-1].line}",
                    },
                ))

    return violations


# ---------------------------------------------------------------------------
# Mermaid subgraph renderer
# ---------------------------------------------------------------------------


def sanitize_mermaid_id(nid: str) -> str:
    stem = re.sub(r"[^A-Za-z0-9_]", "_", nid)
    digest = hashlib.sha256(nid.encode("utf-8")).hexdigest()[:8]
    return f"n_{stem}_{digest}"


def scope_subgraph(
    graph: DepGraph,
    seeds: set[str],
    violations: list[Violation],
    depth: int = 5,
    direction: str = "both",
    max_nodes: int = 40,
) -> tuple[set[str], list[Edge], set[tuple[str, str, str]]]:
    violation_nodes: set[str] = set()
    for v in violations:
        violation_nodes.update(v.path)

    def seed_priority(nid: str) -> tuple[int, int, int, str]:
        in_viol = 0 if nid in violation_nodes else 1
        # Prefer seeds connected to other seeds or sinks so large --diff sets form coherent subgraphs
        touches_seed = 0 if any(
            (e.dst in seeds for e in graph.out_adj.get(nid, []) if e.kind != "observes_store")
        ) or any(
            (e.src in seeds for e in graph.in_adj.get(nid, []) if e.kind != "observes_store")
        ) else 1
        has_edges = 0 if (graph.out_adj.get(nid) or graph.in_adj.get(nid)) else 1
        return (in_viol, touches_seed, has_edges, nid)

    ordered_seeds = sorted(seeds, key=seed_priority)
    included_nodes: set[str] = set()
    included_edges: list[Edge] = []
    seen_edges: set[tuple[str, str, str]] = set()
    violating_edge_keys: set[tuple[str, str, str]] = set()
    active_seeds: set[str] = set()

    # 1. Seed violation-touching nodes first and immediately pull in their violation paths (respecting direction & max_nodes)
    viol_seeds = [s for s in ordered_seeds if s in violation_nodes]
    for s in viol_seeds:
        if len(included_nodes) >= max_nodes:
            break
        included_nodes.add(s)
        active_seeds.add(s)

    for v in violations:
        matching_indices = [i for i, p in enumerate(v.path) if p in active_seeds]
        if not matching_indices:
            continue
        if direction == "forward":
            edge_slice = v.edges[min(matching_indices) :]
        elif direction == "backward":
            edge_slice = v.edges[: max(matching_indices)]
        else:
            edge_slice = v.edges

        for e in edge_slice:
            new_nodes = [x for x in (e.src, e.dst) if x not in included_nodes]
            if len(included_nodes) + len(new_nodes) > max_nodes:
                break
            included_nodes.update(new_nodes)
            ek = (e.src, e.dst, e.kind)
            violating_edge_keys.add(ek)
            if ek not in seen_edges:
                seen_edges.add(ek)
                included_edges.append(e)

    # 2. Fill remaining slots with non-violating seeds up to max_nodes
    for s in ordered_seeds:
        if s in active_seeds:
            continue
        if len(included_nodes) >= max_nodes:
            break
        included_nodes.add(s)
        active_seeds.add(s)

    def edge_priority(e: Edge, forward: bool) -> tuple[int, int, str]:
        nxt = e.dst if forward else e.src
        is_v = 0 if (nxt in violation_nodes or (e.src, e.dst, e.kind) in violating_edge_keys) else 1
        is_sink = 0 if e.kind in {"sink_effect", "mutates_broadcast", "ffi_query", "sink_bridge", "mutates_scoped"} else 1
        return (is_v, is_sink, nxt)

    def bfs(start_nodes: list[str], forward: bool) -> None:
        visited = set(start_nodes)
        q: collections.deque[tuple[str, int]] = collections.deque((s, 0) for s in start_nodes)
        while q:
            curr, d = q.popleft()
            if d >= depth:
                continue
            adj = graph.out_adj.get(curr, []) if forward else graph.in_adj.get(curr, [])
            for e in sorted(adj, key=lambda edge: edge_priority(edge, forward)):
                if e.kind == "observes_store":
                    continue
                nxt = e.dst if forward else e.src
                if nxt not in included_nodes:
                    if len(included_nodes) >= max_nodes:
                        continue
                    included_nodes.add(nxt)
                ek = (e.src, e.dst, e.kind)
                if ek not in seen_edges:
                    seen_edges.add(ek)
                    included_edges.append(e)
                if nxt not in visited:
                    visited.add(nxt)
                    q.append((nxt, d + 1))

    active_seed_list = [s for s in ordered_seeds if s in active_seeds]
    if direction in ("both", "forward"):
        bfs(active_seed_list, forward=True)
    if direction in ("both", "backward"):
        bfs(active_seed_list, forward=False)

    # Ensure all induced edges between already-included nodes are rendered
    for nid in sorted(included_nodes):
        for e in graph.out_adj.get(nid, []):
            if e.kind == "observes_store" or e.dst not in included_nodes:
                continue
            ek = (e.src, e.dst, e.kind)
            if ek not in seen_edges:
                seen_edges.add(ek)
                included_edges.append(e)

    for v in violations:
        if direction == "forward":
            matching = [i for i, p in enumerate(v.path) if p in active_seeds]
            candidates = v.edges[min(matching) :] if matching else v.edges
        elif direction == "backward":
            matching = [i for i, p in enumerate(v.path) if p in active_seeds]
            candidates = v.edges[: max(matching)] if matching else v.edges
        else:
            candidates = v.edges
        if all(e.src in included_nodes and e.dst in included_nodes for e in candidates):
            for e in candidates:
                violating_edge_keys.add((e.src, e.dst, e.kind))

    connected = {e.src for e in included_edges} | {e.dst for e in included_edges}
    if connected:
        included_nodes = included_nodes & connected

    return included_nodes, included_edges, violating_edge_keys


def render_mermaid(
    graph: DepGraph,
    seeds: set[str],
    violations: list[Violation],
    depth: int = 5,
    direction: str = "both",
    max_nodes: int = 40,
    title: str = "",
) -> str:
    nodes_set, edges_list, violating_keys = scope_subgraph(
        graph, seeds, violations, depth=depth, direction=direction, max_nodes=max_nodes
    )

    violating_broadcasters: set[str] = {
        v.target
        for v in violations
        if v.rule == "inverted-signal-fanout" and v.target.startswith("broadcast::")
    }

    groups: dict[str, list[Node]] = {
        "Swift UI": [],
        "Swift Plugins": [],
        "Swift Store & Host": [],
        "FFI / query_plugin Bridge": [],
        "Rust": [],
        "Signals & Effect Sinks": [],
    }
    for nid in sorted(nodes_set):
        node = graph.nodes.get(nid)
        if not node:
            continue
        if nid.startswith(("sink::", "broadcast::", "signal::")):
            groups["Signals & Effect Sinks"].append(node)
        elif node.kind == "FfiBridge":
            groups["FFI / query_plugin Bridge"].append(node)
        elif node.lang == "rust":
            groups["Rust"].append(node)
        elif node.kind == "SwiftView":
            groups["Swift UI"].append(node)
        elif node.kind == "PluginFeed" or (node.file and node.file.startswith("plugins/")):
            groups["Swift Plugins"].append(node)
        else:
            groups["Swift Store & Host"].append(node)

    lines: list[str] = []
    if title:
        lines.append(f"%% {title}")
    lines.append("flowchart LR")
    lines.append("    classDef view fill:#eff6ff,stroke:#3b82f6,color:#1e3a8a")
    lines.append("    classDef plugin fill:#f5f3ff,stroke:#8b5cf6,color:#4c1d95")
    lines.append("    classDef store fill:#f0fdf4,stroke:#22c55e,color:#14532d")
    lines.append("    classDef bridge fill:#fefce8,stroke:#eab308,color:#713f12")
    lines.append("    classDef rust fill:#fff7ed,stroke:#f97316,color:#7c2d12")
    lines.append("    classDef sink fill:#fef2f2,stroke:#ef4444,color:#7f1d1d,stroke-width:2px")
    lines.append("    classDef scoped fill:#ecfdf5,stroke:#10b981,color:#065f46")

    for gname, gnodes in groups.items():
        if not gnodes:
            continue
        gid = sanitize_mermaid_id(f"sg_{gname}")
        lines.append(f'    subgraph {gid}["{gname}"]')
        for node in gnodes:
            mid = sanitize_mermaid_id(node.id)
            loc = f"\\n{pathlib.Path(node.file).name}:{node.line}" if node.file and node.line else ""
            lbl = node.label.replace('"', "'") + loc
            if node.kind == "EffectSink":
                lines.append(f'        {mid}(["{lbl}"]):::sink')
            elif node.id.startswith("broadcast::"):
                sc = node.meta.get("subscriber_count", 0)
                lbl_b = f"{node.label}\\n(fan-out: {sc} SwiftUI Views)"
                b_cls = "sink" if node.id in violating_broadcasters else "store"
                lines.append(f'        {mid}[["{lbl_b}"]]:::{b_cls}')
            elif node.kind == "ScopedSignal":
                lines.append(f'        {mid}(["{lbl}"]):::scoped')
            elif node.kind == "FfiBridge":
                lines.append(f'        {mid}{{"{lbl}"}}:::bridge')
            elif node.kind == "SwiftView":
                lines.append(f'        {mid}["{lbl}"]:::view')
            elif node.lang == "rust":
                lines.append(f'        {mid}["{lbl}"]:::rust')
            elif node.kind == "PluginFeed" or (node.file and node.file.startswith("plugins/")):
                lines.append(f'        {mid}["{lbl}"]:::plugin')
            else:
                lines.append(f'        {mid}["{lbl}"]:::store')
        lines.append("    end")

    extra_edges: list[tuple[str, str, str, bool]] = []
    emitted_count = len(nodes_set)
    for nid in sorted(nodes_set):
        if nid.startswith("broadcast::") and emitted_count < max_nodes:
            bnode = graph.nodes[nid]
            subs = bnode.meta.get("subscribers", [])
            if subs:
                fan_id = sanitize_mermaid_id(f"fanout_{nid}")
                sample = ", ".join(subs[:4])
                more = f" +{len(subs) - 4} more" if len(subs) > 4 else ""
                is_viol_bcast = nid in violating_broadcasters
                fan_cls = "sink" if is_viol_bcast else "view"
                lines.append(f'    {fan_id}["{len(subs)} observed Views\\n({sample}{more})"]:::{fan_cls}')
                extra_edges.append((sanitize_mermaid_id(nid), fan_id, "broadcaster fan-out", is_viol_bcast))
                emitted_count += 1

    violating_link_indices: list[int] = []
    link_idx = 0
    for e in edges_list:
        if e.src not in nodes_set or e.dst not in nodes_set:
            continue
        s_mid = sanitize_mermaid_id(e.src)
        d_mid = sanitize_mermaid_id(e.dst)
        lbl = e.detail.replace('"', "'") if e.detail else e.kind
        is_viol = (e.src, e.dst, e.kind) in violating_keys
        arrow = "==>" if is_viol else "-->"
        lines.append(f'    {s_mid} {arrow}|"{lbl}"| {d_mid}')
        if is_viol:
            violating_link_indices.append(link_idx)
        link_idx += 1

    for s_mid, d_mid, lbl, is_viol in extra_edges:
        arrow = "==>" if is_viol else "-->"
        lines.append(f'    {s_mid} {arrow}|"{lbl}"| {d_mid}')
        if is_viol:
            violating_link_indices.append(link_idx)
        link_idx += 1

    for idx in violating_link_indices:
        lines.append(f"    linkStyle {idx} stroke:#e11d48,stroke-width:3px,color:#e11d48")

    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Seed resolution (exact > suffix > substring; hunk-level git diff)
# ---------------------------------------------------------------------------


def resolve_seeds_by_query(graph: DepGraph, queries: list[str]) -> set[str]:
    seeds: set[str] = set()
    for q in queries:
        ql = q.lower().strip()
        if not ql:
            continue
        exact: set[str] = set()
        suffix: set[str] = set()
        substr: set[str] = set()

        for nid, node in graph.nodes.items():
            nid_l = nid.lower()
            lbl_l = node.label.lower()
            own_l = node.owner.lower()
            file_l = node.file.lower() if node.file else ""
            qid_l = str(node.meta.get("query_id", "")).lower()

            if ql in (nid_l, lbl_l, own_l, file_l) or (qid_l and ql == qid_l):
                exact.add(nid)
            elif (
                nid_l.endswith("." + ql)
                or nid_l.endswith("::" + ql)
                or nid_l.endswith(":" + ql)
                or lbl_l.endswith("." + ql)
                or lbl_l.endswith("::" + ql)
                or (file_l and pathlib.Path(file_l).name == ql)
            ):
                suffix.add(nid)
            elif ql in nid_l or ql in lbl_l or (file_l and ql in file_l):
                substr.add(nid)

        if exact:
            seeds |= exact
        elif suffix:
            seeds |= suffix
        else:
            seeds |= substr
    return seeds


class GitDiffError(RuntimeError):
    pass


_HUNK_RE = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")


def parse_unified_diff_hunks(diff_text: str) -> dict[str, list[tuple[int, int]]]:
    """Parse `git diff -U0` output into `{rel_path: [(start_line, end_line), ...]}`."""
    hunks: dict[str, list[tuple[int, int]]] = collections.defaultdict(list)
    cur_file: str | None = None
    for line in diff_text.splitlines():
        if line.startswith("+++ "):
            target = line[4:].strip()
            if target == "/dev/null":
                cur_file = None
            elif target.startswith("b/"):
                cur_file = target[2:]
            else:
                cur_file = target
        elif cur_file is not None and line.startswith("@@ "):
            hm = _HUNK_RE.match(line)
            if hm:
                start = int(hm.group(1))
                count = int(hm.group(2)) if hm.group(2) is not None else 1
                if count == 0:
                    pt = max(1, start)
                    hunks[cur_file].append((pt, pt))
                else:
                    hunks[cur_file].append((start, start + count - 1))
    return hunks


def _is_function_like_node(node: Node) -> bool:
    if node.kind in {"RustFunc", "FfiBridge", "SwiftFunc"}:
        return True
    if node.kind == "SwiftView" and node.meta.get("is_view_body"):
        return True
    if node.kind == "PluginFeed" and "." in node.id:
        return True
    if node.id.startswith(("broadcast::", "signal::")):
        return True
    return False


def resolve_seeds_by_diff(root: pathlib.Path, graph: DepGraph, diff_spec: str) -> set[str]:
    cmd = ["git", "-C", str(root), "diff", "-U0", diff_spec]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        err = proc.stderr.strip() or f"git diff exited with code {proc.returncode}"
        raise GitDiffError(f"git diff failed for '{diff_spec}': {err}")

    file_hunks = parse_unified_diff_hunks(proc.stdout)
    seeds: set[str] = set()

    for rel_path, ranges in file_hunks.items():
        file_nodes = [n for n in graph.nodes.values() if n.file == rel_path and n.line > 0]
        func_hits: set[str] = set()
        container_hits: set[str] = set()
        for node in file_nodes:
            n_start = node.line
            n_end = node.end_line if node.end_line >= node.line else node.line
            if any(n_start <= h_end and h_start <= n_end for h_start, h_end in ranges):
                if _is_function_like_node(node):
                    func_hits.add(node.id)
                else:
                    container_hits.add(node.id)
        if func_hits:
            seeds |= func_hits
        else:
            seeds |= container_hits

    if ".." not in diff_spec and not diff_spec.startswith("--"):
        untracked_proc = subprocess.run(
            ["git", "-C", str(root), "ls-files", "--others", "--exclude-standard"],
            capture_output=True,
            text=True,
            check=False,
        )
        if untracked_proc.returncode == 0:
            untracked_files = {line.strip() for line in untracked_proc.stdout.splitlines() if line.strip()}
            for node in graph.nodes.values():
                if node.file and node.file in untracked_files:
                    seeds.add(node.id)

    return seeds


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def format_violation(graph: DepGraph, v: Violation) -> str:
    out = [f"[{v.severity.upper()}] {v.rule}: {v.summary}"]
    for i, e in enumerate(v.edges):
        src_lbl = graph.nodes[e.src].label if e.src in graph.nodes else e.src
        dst_lbl = graph.nodes[e.dst].label if e.dst in graph.nodes else e.dst
        loc = f" ({e.file}:{e.line})" if e.file and e.line else ""
        out.append(f"    {i + 1}. {src_lbl} --[{e.kind}: {e.detail}]--> {dst_lbl}{loc}")
    if "sample_subscribers" in v.details:
        subs = ", ".join(v.details["sample_subscribers"])
        out.append(f"    blast radius: {v.details['subscriber_count']} SwiftUI Views (e.g. {subs})")
    return "\n".join(out)


def build_graph(root: pathlib.Path, *, compute_deferred: bool = True) -> tuple[DepGraph, dict, dict]:
    graph = DepGraph()
    sw_info = extract_swift(root, graph, compute_deferred=compute_deferred)
    rs_info = extract_rust(root, graph)
    return graph, sw_info, rs_info


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Cross-boundary effect/dependency graph verifier & Mermaid visualizer")
    ap.add_argument("--repo", default="/Users/pablofernandez/Work/household", help="Path to household repo")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_check = sub.add_parser("check", help="Run cross-boundary violation checks")
    p_check.add_argument(
        "--rule",
        action="append",
        choices=VALID_RULES,
        default=[],
        help="Rule(s) to evaluate (repeatable; defaults to all rules)",
    )
    p_check.add_argument("--scope", action="append", default=[], help="Optional symbol/path filter")
    p_check.add_argument("--json", action="store_true", help="Output JSON")

    p_mmd = sub.add_parser("mermaid", help="Render Mermaid subgraph for an entry point or git diff")
    p_mmd.add_argument(
        "--rule",
        action="append",
        choices=VALID_RULES,
        default=[],
        help="Rule(s) to highlight as violations (repeatable; defaults to all rules)",
    )
    p_mmd.add_argument("--entry", action="append", default=[], help="Entry symbol, file path, or query_id")
    p_mmd.add_argument("--diff", default="", help="Git diff spec (e.g. HEAD~1..HEAD or HEAD)")
    p_mmd.add_argument("--depth", type=int, default=5, help="Traversal depth")
    p_mmd.add_argument("--direction", choices=["both", "forward", "backward"], default="both")
    p_mmd.add_argument("--max-nodes", type=int, default=40, help="Cap subgraph node count for legibility")
    p_mmd.add_argument("--out", default="", help="Optional file path to write Mermaid output")

    args = ap.parse_args(argv)
    root = pathlib.Path(args.repo).resolve()
    enabled_rules = set(args.rule) if args.rule else set(VALID_RULES)
    graph, sw_info, _ = build_graph(root, compute_deferred=("swift-ui-render-purity" in enabled_rules))
    violations = check_violations(graph, enabled_rules=enabled_rules)

    if args.cmd == "check":
        filtered = violations
        if args.scope:
            seeds = resolve_seeds_by_query(graph, args.scope)
            if not seeds:
                print(f"Error: --scope matched 0 nodes in graph: {', '.join(args.scope)}", file=sys.stderr)
                return 2
            filtered = [v for v in violations if any(p in seeds for p in v.path)]
        if args.json:
            payload = {
                "stats": {
                    "nodes": len(graph.nodes),
                    "edges": len(graph.edges),
                    "rules": sorted(enabled_rules),
                    "global_broadcasters": sorted(sw_info["global_broadcasters"]),
                    "violations": len(filtered),
                },
                "violations": [
                    {
                        "rule": v.rule,
                        "severity": v.severity,
                        "summary": v.summary,
                        "entry": v.entry,
                        "target": v.target,
                        "path": v.path,
                        "hops": [
                            {"src": e.src, "dst": e.dst, "kind": e.kind, "detail": e.detail, "file": e.file, "line": e.line}
                            for e in v.edges
                        ],
                        "details": v.details,
                    }
                    for v in filtered
                ],
            }
            print(json.dumps(payload, indent=2))
        else:
            print(
                f"Graph: {len(graph.nodes)} nodes, {len(graph.edges)} edges | "
                f"Rules: {', '.join(sorted(enabled_rules))} | "
                f"GlobalBroadcasters: {', '.join(sorted(sw_info['global_broadcasters'])) or 'none'} | "
                f"Violations: {len(filtered)}"
            )
            print()
            for v in filtered:
                print(format_violation(graph, v))
                print()
        return 1 if any(v.severity == "error" for v in filtered) else 0

    if args.cmd == "mermaid":
        seeds: set[str] = set()
        if args.entry:
            seeds |= resolve_seeds_by_query(graph, args.entry)
        if args.diff:
            try:
                seeds |= resolve_seeds_by_diff(root, graph, args.diff)
            except GitDiffError as exc:
                print(f"Error: {exc}", file=sys.stderr)
                return 2
        if not seeds:
            print("No matching nodes found for --entry / --diff.", file=sys.stderr)
            return 2
        title = f"Scope: {', '.join(args.entry) if args.entry else args.diff}"
        mmd = render_mermaid(
            graph,
            seeds,
            violations,
            depth=args.depth,
            direction=args.direction,
            max_nodes=args.max_nodes,
            title=title,
        )
        if args.out:
            pathlib.Path(args.out).write_text(mmd + "\n", encoding="utf-8")
            print(f"Wrote {args.out} ({len(mmd.splitlines())} lines)")
        else:
            print(mmd)
        return 0

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
