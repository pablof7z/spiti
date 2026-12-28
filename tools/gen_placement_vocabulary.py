#!/usr/bin/env python3
"""Deterministic code generator for Spiti+ placement vocabulary & Kanban open targets.

Reads:
  - schema/placement_vocabulary.json (generic placement wire vocabulary)
  - schema/kanban_open_targets.json  (Kanban-owned allowed open targets)

Emits:
  - apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PlacementVocabulary.generated.swift
  - crates/notes-peer/src/placement_vocabulary.generated.rs
  - apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/PlacementVocabulary.generated.kt
  - apps/ios/Spiti/KanbanOpenTargets.generated.swift
  - apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/KanbanOpenTargets.generated.kt

Use --check in CI/guardrails to fail if any generated file is missing or out of sync.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import sys

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
PLACEMENT_SCHEMA_PATH = REPO_ROOT / "schema" / "placement_vocabulary.json"
KANBAN_SCHEMA_PATH = REPO_ROOT / "schema" / "kanban_open_targets.json"


def load_schemas(root: pathlib.Path) -> tuple[dict, dict]:
    placement = json.loads((root / "schema" / "placement_vocabulary.json").read_text(encoding="utf-8"))
    kanban = json.loads((root / "schema" / "kanban_open_targets.json").read_text(encoding="utf-8"))
    valid_wire = {d["wireValue"] for d in placement["dispositions"]}
    if kanban["defaultTarget"] not in valid_wire:
        raise ValueError(f"Kanban defaultTarget {kanban['defaultTarget']!r} not in placement_vocabulary.json")
    for target in kanban["allowedTargets"]:
        if target not in valid_wire:
            raise ValueError(f"Kanban allowedTarget {target!r} not in placement_vocabulary.json")
    if kanban["defaultTarget"] not in kanban["allowedTargets"]:
        raise ValueError("Kanban defaultTarget must be in allowedTargets")
    return placement, kanban


def render_swift_placement(schema: dict) -> str:
    params = schema["parameterIDs"]
    dispositions = schema["dispositions"]
    presets = schema["splitPaneSize"]["presets"]

    cases = "\n".join(f'    case {d["swiftCase"]} = "{d["wireValue"]}"' for d in dispositions)
    wire_cases = ", ".join(f'.{d["swiftCase"]}' for d in dispositions if d["isWire"])
    split_cases = ", ".join(f'.{d["swiftCase"]}' for d in dispositions if d["isSplit"])
    vertical_cases = ", ".join(f'.{d["swiftCase"]}' for d in dispositions if d["splitAxis"] == "vertical")
    horizontal_cases = ", ".join(f'.{d["swiftCase"]}' for d in dispositions if d["splitAxis"] == "horizontal")
    preset_lines = "\n".join(
        f'        ("{p["label"]}", .fraction({p["fraction"]})),' for p in presets
    )

    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

import Foundation

/// Canonical wire parameter IDs for pane placement across Spiti+.
public enum CommandParameterID {{
    public static let disposition = "{params["disposition"]}"
    public static let splitSize = "{params["splitSize"]}"
}}

/// Canonical kebab-case disposition for opening any navigation target across Spiti+.
public enum OpenDisposition: String, CaseIterable, Equatable, Hashable, Codable, Identifiable, Sendable {{
{cases}

    public var id: String {{ rawValue }}

    /// Canonical wire string (identical to `rawValue`).
    public var wireValue: String {{ rawValue }}

    /// Dispositions accepted on wire/CLI/URL surfaces.
    public static let wireDispositions: [OpenDisposition] = [{wire_cases}]

    /// Canonical display order for target pickers.
    public static let pickerOrder: [OpenDisposition] = allCases

    public var isSplit: Bool {{
        switch self {{
        case {split_cases}: return true
        default: return false
        }}
    }}

    public var isVerticalSplit: Bool {{
        switch self {{
        case {vertical_cases}: return true
        default: return false
        }}
    }}

    public var isHorizontalSplit: Bool {{
        switch self {{
        case {horizontal_cases}: return true
        default: return false
        }}
    }}

    /// Strict canonical kebab-case parser.
    public init?(wireValue raw: String?) {{
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let parsed = OpenDisposition(rawValue: trimmed) else {{
            return nil
        }}
        self = parsed
    }}
}}

/// Explicit size for a newly created split pane along the split's axis
/// (width for left/right splits, height for up/down splits).
public enum SplitPaneSize: Equatable, Hashable, Codable, Sendable {{
    case fraction(Double)
    case pixels(Double)

    public static let presets: [(label: String, size: SplitPaneSize)] = [
{preset_lines}
    ]

    public static func parse(_ raw: String?) -> SplitPaneSize? {{
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else {{
            return nil
        }}
        if trimmed.hasSuffix("%") {{
            guard let number = Double(trimmed.dropLast()), number > 0, number < 100, number.isFinite else {{
                return nil
            }}
            return .fraction(number / 100.0)
        }}
        let isExplicitPixels = trimmed.hasSuffix("px")
        let cleaned = isExplicitPixels ? String(trimmed.dropLast(2)) : trimmed
        guard let number = Double(cleaned), number > 0, number.isFinite else {{
            return nil
        }}
        if !isExplicitPixels && number < 1.0 {{
            return .fraction(number)
        }}
        return .pixels(number)
    }}

    public var shortLabel: String {{
        switch self {{
        case .fraction(let value):
            return "\\(Int((value * 100).rounded()))%"
        case .pixels(let px):
            return "\\(Int(px.rounded()))px"
        }}
    }}

    public var wireValue: String {{
        switch self {{
        case .fraction(let value):
            let pct = value * 100
            if abs(pct.rounded() - pct) < 0.01 {{
                return "\\(Int(pct.rounded()))%"
            }}
            return String(format: "%.4g", value)
        case .pixels(let px):
            return "\\(Int(px.rounded()))px"
        }}
    }}
}}
"""


def render_rust_placement(schema: dict) -> str:
    params = schema["parameterIDs"]
    dispositions = schema["dispositions"]

    variants = "\n".join(f"    {d['rustVariant']}," for d in dispositions)
    wire_arms = "\n".join(f'            Self::{d["rustVariant"]} => "{d["wireValue"]}",' for d in dispositions)
    parse_arms = "\n".join(f'            "{d["wireValue"]}" => Some(Self::{d["rustVariant"]}),' for d in dispositions)
    split_variants = " | ".join(f"Self::{d['rustVariant']}" for d in dispositions if d["isSplit"])
    wire_variants = "\n".join(f"        Self::{d['rustVariant']}," for d in dispositions if d["isWire"])

    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

pub const DISPOSITION_PARAM_ID: &str = "{params["disposition"]}";
pub const SPLIT_SIZE_PARAM_ID: &str = "{params["splitSize"]}";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OpenDisposition {{
{variants}
}}

impl OpenDisposition {{
    pub const WIRE_DISPOSITIONS: &'static [OpenDisposition] = &[
{wire_variants}
    ];

    pub fn wire_value(self) -> &'static str {{
        match self {{
{wire_arms}
        }}
    }}

    pub fn parse_wire(raw: &str) -> Option<Self> {{
        match raw.trim() {{
{parse_arms}
            _ => None,
        }}
    }}

    pub fn is_split(self) -> bool {{
        matches!(
            self,
            {split_variants}
        )
    }}
}}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum SplitPaneSize {{
    Fraction(f64),
    Pixels(f64),
}}

impl SplitPaneSize {{
    pub fn parse(raw: &str) -> Option<Self> {{
        let trimmed = raw.trim().to_ascii_lowercase();
        if trimmed.is_empty() {{
            return None;
        }}
        if let Some(pct_str) = trimmed.strip_suffix('%') {{
            let num: f64 = pct_str.parse().ok()?;
            if num.is_finite() && num > 0.0 && num < 100.0 {{
                return Some(Self::Fraction(num / 100.0));
            }}
            return None;
        }}
        let (is_px, cleaned) = match trimmed.strip_suffix("px") {{
            Some(rest) => (true, rest),
            None => (false, trimmed.as_str()),
        }};
        let num: f64 = cleaned.parse().ok()?;
        if !num.is_finite() || num <= 0.0 {{
            return None;
        }}
        if !is_px && num < 1.0 {{
            return Some(Self::Fraction(num));
        }}
        Some(Self::Pixels(num))
    }}

    pub fn wire_value(self) -> String {{
        match self {{
            Self::Fraction(value) => {{
                let pct = value * 100.0;
                if (pct.round() - pct).abs() < 0.01 {{
                    format!("{{}}%", pct.round() as i64)
                }} else {{
                    let mut s = format!("{{:.4}}", value);
                    while s.ends_with('0') {{
                        s.pop();
                    }}
                    if s.ends_with('.') {{
                        s.pop();
                    }}
                    s
                }}
            }}
            Self::Pixels(px) => format!("{{}}px", px.round() as i64),
        }}
    }}
}}
"""


def render_kotlin_placement(schema: dict) -> str:
    params = schema["parameterIDs"]
    dispositions = schema["dispositions"]
    presets = schema["splitPaneSize"]["presets"]

    entries = ",\n".join(
        f'    {d["kotlinCase"]}("{d["wireValue"]}", isSplit = {"true" if d["isSplit"] else "false"})'
        for d in dispositions
    )
    preset_lines = ",\n".join(
        f'            Preset("{p["label"]}", Fraction({p["fraction"]}))' for p in presets
    )

    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

import kotlin.math.abs
import kotlin.math.roundToInt

object CommandParameterID {{
    const val DISPOSITION: String = "{params["disposition"]}"
    const val SPLIT_SIZE: String = "{params["splitSize"]}"
}}

enum class OpenDisposition(
    val wireValue: String,
    val isSplit: Boolean,
) {{
{entries};

    companion object {{
        fun parseWire(raw: String?): OpenDisposition? {{
            val trimmed = raw?.trim()?.takeIf {{ it.isNotEmpty() }} ?: return null
            return entries.firstOrNull {{ it.wireValue == trimmed }}
        }}
    }}
}}

sealed interface SplitPaneSize {{
    data class Fraction(val value: Double) : SplitPaneSize
    data class Pixels(val value: Double) : SplitPaneSize

    data class Preset(val label: String, val size: SplitPaneSize)

    val wireValue: String
        get() = when (this) {{
            is Fraction -> {{
                val pct = value * 100.0
                if (abs(pct.roundToInt() - pct) < 0.01) {{
                    "${{pct.roundToInt()}}%"
                }} else {{
                    "%.4g".format(value)
                }}
            }}
            is Pixels -> "${{value.roundToInt()}}px"
        }}

    companion object {{
        val presets: List<Preset> = listOf(
{preset_lines}
        )

        fun parse(raw: String?): SplitPaneSize? {{
            val trimmed = raw?.trim()?.lowercase()?.takeIf {{ it.isNotEmpty() }} ?: return null
            if (trimmed.endsWith("%")) {{
                val num = trimmed.dropLast(1).toDoubleOrNull() ?: return null
                return if (num.isFinite() && num > 0.0 && num < 100.0) Fraction(num / 100.0) else null
            }}
            val isPx = trimmed.endsWith("px")
            val cleaned = if (isPx) trimmed.dropLast(2) else trimmed
            val num = cleaned.toDoubleOrNull() ?: return null
            if (!num.isFinite() || num <= 0.0) return null
            return if (!isPx && num < 1.0) Fraction(num) else Pixels(num)
        }}
    }}
}}
"""


def render_swift_kanban(placement: dict, kanban: dict) -> str:
    by_wire = {d["wireValue"]: d["swiftCase"] for d in placement["dispositions"]}
    default_case = by_wire[kanban["defaultTarget"]]
    allowed_cases = ", ".join(f".{by_wire[w]}" for w in kanban["allowedTargets"])
    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

import SpitiPluginKit

/// Kanban-owned allowed open targets (subset of generic `OpenDisposition`).
enum KanbanOpenTargets {{
    static let defaultDisposition: OpenDisposition = .{default_case}
    static let allowed: [OpenDisposition] = [{allowed_cases}]
    static let capabilities = OpenTargetCapabilities(
        defaultDisposition: defaultDisposition,
        supported: Set(allowed)
    )
}}
"""


def render_kotlin_kanban(placement: dict, kanban: dict) -> str:
    by_wire = {d["wireValue"]: d["kotlinCase"] for d in placement["dispositions"]}
    default_case = by_wire[kanban["defaultTarget"]]
    allowed_cases = ", ".join(f"OpenDisposition.{by_wire[w]}" for w in kanban["allowedTargets"])
    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

object KanbanOpenTargets {{
    val defaultDisposition: OpenDisposition = OpenDisposition.{default_case}
    val allowed: List<OpenDisposition> = listOf({allowed_cases})
    val allowedSet: Set<OpenDisposition> = allowed.toSet()

    fun parseAllowed(raw: String?): OpenDisposition? =
        OpenDisposition.parseWire(raw)?.takeIf {{ it in allowedSet }}
}}
"""


def expected_outputs(root: pathlib.Path) -> dict[pathlib.Path, str]:
    placement, kanban = load_schemas(root)
    return {
        root / "apps/ios/SpitiPluginKit/Sources/SpitiPluginKit/PlacementVocabulary.generated.swift": render_swift_placement(placement),
        root / "crates/notes-peer/src/placement_vocabulary.generated.rs": render_rust_placement(placement),
        root / "apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/PlacementVocabulary.generated.kt": render_kotlin_placement(placement),
        root / "apps/ios/Spiti/KanbanOpenTargets.generated.swift": render_swift_kanban(placement, kanban),
        root / "apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/KanbanOpenTargets.generated.kt": render_kotlin_kanban(placement, kanban),
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Generate Spiti+ placement vocabulary & Kanban open targets.")
    parser.add_argument("--check", action="store_true", help="Verify generated files match schemas without writing.")
    parser.add_argument("--root", type=pathlib.Path, default=REPO_ROOT, help="Repository root.")
    args = parser.parse_args(argv)

    root = args.root.resolve()
    outputs = expected_outputs(root)
    if args.check:
        drifted: list[str] = []
        for path, content in outputs.items():
            rel = path.relative_to(root).as_posix()
            if not path.is_file() or path.read_text(encoding="utf-8") != content:
                drifted.append(rel)
        if drifted:
            print(
                "Placement vocabulary generated files out of sync (run `python3 tools/gen_placement_vocabulary.py`): "
                + ", ".join(drifted),
                file=sys.stderr,
            )
            return 1
        return 0

    for path, content in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"wrote {path.relative_to(root).as_posix()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
