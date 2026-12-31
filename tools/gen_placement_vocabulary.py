#!/usr/bin/env python3
"""Deterministic code generator for Spiti+ placement vocabulary & Kanban open targets.

Reads:
  - schema/placement_vocabulary.json (generic placement wire vocabulary)
  - schema/kanban_open_targets.json  (Kanban-owned allowed open targets)

Emits:
  - apps/ios/SpitiExtensionPoints/Sources/SpitiExtensionPoints/PlacementVocabulary.generated.swift
  - crates/notes-peer/src/placement_vocabulary.generated.rs
  - apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/PlacementVocabulary.generated.kt
  - apps/ios/SpitiKit/Sources/SpitiCore/Models/KanbanOpenTargets.generated.swift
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

    kind_cases = "\n".join(f'    case {d["swiftCase"]} = "{d["wireValue"]}"' for d in dispositions)
    wire_cases = ", ".join(f'.{d["swiftCase"]}' for d in dispositions if d["isWire"])
    split_entries = [d for d in dispositions if d["splitDirection"] is not None]
    non_split_entries = [d for d in dispositions if d["splitDirection"] is None]

    split_dir_cases = "\n".join(f'    case {d["splitDirection"]}' for d in split_entries)
    split_dir_axis_arms = "\n".join(
        f'        case .{d["splitDirection"]}: return .{d["splitAxis"]}' for d in split_entries
    )
    split_dir_kind_arms = "\n".join(
        f'        case .{d["splitDirection"]}: return .{d["swiftCase"]}' for d in split_entries
    )
    kind_split_dir_arms = "\n".join(
        f'        case .{d["swiftCase"]}: return .{d["splitDirection"]}' for d in split_entries
    )
    kind_default_disp_arms = "\n".join(
        f'        case .{d["swiftCase"]}: return .split(.{d["splitDirection"]}, nil)'
        if d["splitDirection"] is not None
        else f'        case .{d["swiftCase"]}: return .{d["swiftCase"]}'
        for d in dispositions
    )
    non_split_disp_cases = "\n".join(f'    case {d["swiftCase"]}' for d in non_split_entries)
    split_static_lets = "\n".join(
        f'    public static let {d["swiftCase"]}: Disposition = .split(.{d["splitDirection"]}, nil)'
        for d in split_entries
    )
    split_static_funcs = "\n".join(
        f'    public static func {d["swiftCase"]}(_ size: SplitPaneSize?) -> Disposition {{ .split(.{d["splitDirection"]}, size) }}'
        for d in split_entries
    )
    disp_kind_non_split_arms = "\n".join(
        f'        case .{d["swiftCase"]}: return .{d["swiftCase"]}' for d in non_split_entries
    )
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
}}

public enum SplitAxis: String, Codable, Equatable, Hashable, Sendable {{
    /// Side-by-side panes separated by a vertical divider.
    case vertical
    /// Stacked top-and-bottom panes separated by a horizontal divider.
    case horizontal
}}

public enum SplitDirection: String, CaseIterable, Codable, Equatable, Hashable, Sendable {{
{split_dir_cases}

    public var splitAxis: SplitAxis {{
        switch self {{
{split_dir_axis_arms}
        }}
    }}

    public var dispositionKind: DispositionKind {{
        switch self {{
{split_dir_kind_arms}
        }}
    }}
}}

/// Finite kebab-case disposition kind for capabilities, modifier maps, and pickers.
public enum DispositionKind: String, CaseIterable, Equatable, Hashable, Codable, Identifiable, Sendable {{
{kind_cases}

    public var id: String {{ rawValue }}

    /// Canonical wire string (identical to `rawValue`).
    public var wireValue: String {{ rawValue }}

    /// Disposition kinds accepted on wire/CLI/URL surfaces.
    public static let wireKinds: [DispositionKind] = [{wire_cases}]

    /// Canonical display order for target pickers.
    public static let pickerOrder: [DispositionKind] = allCases

    public var splitDirection: SplitDirection? {{
        switch self {{
{kind_split_dir_arms}
        default: return nil
        }}
    }}

    public var defaultDisposition: Disposition {{
        switch self {{
{kind_default_disp_arms}
        }}
    }}

    /// Strict canonical kebab-case parser.
    public init?(wireValue raw: String?) {{
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let parsed = DispositionKind(rawValue: trimmed) else {{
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
            let rounded = pct.rounded()
            if rounded >= 1, rounded <= 99, abs(rounded - pct) < 0.01 {{
                return "\\(Int(rounded))%"
            }}
            return String(value)
        case .pixels(let px):
            let rounded = px.rounded()
            if px >= 1, rounded <= 1e15, abs(rounded - px) < 0.01 {{
                return "\\(Int(rounded))px"
            }}
            return "\\(px)px"
        }}
    }}
}}

/// Tagged-union open disposition where only split variants carry an optional `SplitPaneSize`.
/// Serializes as a single wire token (`current`, `new-tab`, `split-right`, `split-right:33%`, `split-right:360px`).
public enum Disposition: Equatable, Hashable, Sendable {{
{non_split_disp_cases}
    case split(SplitDirection, SplitPaneSize? = nil)

{split_static_lets}

{split_static_funcs}

    public var kind: DispositionKind {{
        switch self {{
{disp_kind_non_split_arms}
        case .split(let direction, _): return direction.dispositionKind
        }}
    }}

    public var splitDirection: SplitDirection? {{
        if case .split(let direction, _) = self {{ return direction }}
        return nil
    }}

    public var splitSize: SplitPaneSize? {{
        if case .split(_, let size) = self {{ return size }}
        return nil
    }}

    public var wireValue: String {{
        switch self {{
        case .split(_, let size?):
            return "\\(kind.wireValue):\\(size.wireValue)"
        default:
            return kind.wireValue
        }}
    }}

    /// Strict single-token wire parser (`current`, `split-right`, `split-right:33%`, `split-right:360px`).
    public init?(wireValue raw: String?) {{
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {{
            return nil
        }}
        if let colon = trimmed.firstIndex(of: ":") {{
            let kindToken = String(trimmed[..<colon])
            let sizeToken = String(trimmed[trimmed.index(after: colon)...])
            guard let kind = DispositionKind(wireValue: kindToken),
                  let direction = kind.splitDirection,
                  let size = SplitPaneSize.parse(sizeToken) else {{
                return nil
            }}
            self = .split(direction, size)
            return
        }}
        guard let kind = DispositionKind(wireValue: trimmed) else {{
            return nil
        }}
        self = kind.defaultDisposition
    }}
}}

extension Disposition: Codable {{
    public init(from decoder: Decoder) throws {{
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Disposition(wireValue: raw) else {{
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid canonical Disposition '\\(raw)'"
            )
        }}
        self = parsed
    }}

    public func encode(to encoder: Encoder) throws {{
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }}
}}
"""


def render_rust_placement(schema: dict) -> str:
    params = schema["parameterIDs"]
    dispositions = schema["dispositions"]
    split_entries = [d for d in dispositions if d["splitDirection"] is not None]
    non_split_entries = [d for d in dispositions if d["splitDirection"] is None]

    dir_variants = "\n".join(f"    {d['splitDirection'].capitalize()}," for d in split_entries)
    dir_wire_arms = "\n".join(
        f'            Self::{d["splitDirection"].capitalize()} => "{d["splitDirection"]}",'
        for d in split_entries
    )
    dir_parse_arms = "\n".join(
        f'            "{d["splitDirection"]}" => Some(Self::{d["splitDirection"].capitalize()}),'
        for d in split_entries
    )
    dir_kind_arms = "\n".join(
        f'            Self::{d["splitDirection"].capitalize()} => DispositionKind::{d["rustVariant"]},'
        for d in split_entries
    )

    kind_variants = "\n".join(f"    {d['rustVariant']}," for d in dispositions)
    kind_wire_arms = "\n".join(
        f'            Self::{d["rustVariant"]} => "{d["wireValue"]}",' for d in dispositions
    )
    kind_parse_arms = "\n".join(
        f'            "{d["wireValue"]}" => Some(Self::{d["rustVariant"]}),' for d in dispositions
    )
    kind_split_dir_arms = "\n".join(
        f'            Self::{d["rustVariant"]} => Some(SplitDirection::{d["splitDirection"].capitalize()}),'
        for d in split_entries
    )
    kind_default_disp_arms = "\n".join(
        f'            Self::{d["rustVariant"]} => Disposition::Split {{\n'
        f'                direction: SplitDirection::{d["splitDirection"].capitalize()},\n'
        f'                size: None,\n'
        f'            }},'
        if d["splitDirection"] is not None
        else f'            Self::{d["rustVariant"]} => Disposition::{d["rustVariant"]},'
        for d in dispositions
    )
    wire_variants = "\n".join(f"        Self::{d['rustVariant']}," for d in dispositions if d["isWire"])

    non_split_disp_variants = "\n".join(f"    {d['rustVariant']}," for d in non_split_entries)
    disp_kind_arms = "\n".join(
        f'            Self::{d["rustVariant"]} => DispositionKind::{d["rustVariant"]},'
        for d in non_split_entries
    )

    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

pub const DISPOSITION_PARAM_ID: &str = "{params["disposition"]}";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SplitDirection {{
{dir_variants}
}}

impl SplitDirection {{
    pub fn wire_value(self) -> &'static str {{
        match self {{
{dir_wire_arms}
        }}
    }}

    pub fn parse_wire(raw: &str) -> Option<Self> {{
        match raw.trim().to_ascii_lowercase().as_str() {{
{dir_parse_arms}
            _ => None,
        }}
    }}

    pub fn disposition_kind(self) -> DispositionKind {{
        match self {{
{dir_kind_arms}
        }}
    }}
}}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DispositionKind {{
{kind_variants}
}}

impl DispositionKind {{
    pub const WIRE_KINDS: &'static [DispositionKind] = &[
{wire_variants}
    ];

    pub fn wire_value(self) -> &'static str {{
        match self {{
{kind_wire_arms}
        }}
    }}

    pub fn parse_wire(raw: &str) -> Option<Self> {{
        match raw.trim() {{
{kind_parse_arms}
            _ => None,
        }}
    }}

    pub fn split_direction(self) -> Option<SplitDirection> {{
        match self {{
{kind_split_dir_arms}
            _ => None,
        }}
    }}

    pub fn default_disposition(self) -> Disposition {{
        match self {{
{kind_default_disp_arms}
        }}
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
                let rounded = pct.round();
                if (1.0..=99.0).contains(&rounded) && (rounded - pct).abs() < 0.01 {{
                    format!("{{}}%", rounded as i64)
                }} else {{
                    format!("{{}}", value)
                }}
            }}
            Self::Pixels(px) => {{
                let rounded = px.round();
                if px >= 1.0 && rounded <= 1e15 && (rounded - px).abs() < 0.01 {{
                    format!("{{}}px", rounded as i64)
                }} else {{
                    format!("{{}}px", px)
                }}
            }}
        }}
    }}
}}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Disposition {{
{non_split_disp_variants}
    Split {{
        direction: SplitDirection,
        size: Option<SplitPaneSize>,
    }},
}}

impl Disposition {{
    pub fn kind(self) -> DispositionKind {{
        match self {{
{disp_kind_arms}
            Self::Split {{ direction, .. }} => direction.disposition_kind(),
        }}
    }}

    pub fn wire_value(self) -> String {{
        match self {{
            Self::Split {{
                direction,
                size: Some(size),
            }} => format!(
                "{{}}:{{}}",
                direction.disposition_kind().wire_value(),
                size.wire_value()
            ),
            other => other.kind().wire_value().to_owned(),
        }}
    }}

    pub fn parse_wire(raw: &str) -> Option<Self> {{
        let trimmed = raw.trim();
        if trimmed.is_empty() {{
            return None;
        }}
        if let Some((kind_token, size_token)) = trimmed.split_once(':') {{
            let kind = DispositionKind::parse_wire(kind_token)?;
            let direction = kind.split_direction()?;
            let size = SplitPaneSize::parse(size_token)?;
            return Some(Self::Split {{
                direction,
                size: Some(size),
            }});
        }}
        Some(DispositionKind::parse_wire(trimmed)?.default_disposition())
    }}
}}
"""


def render_kotlin_placement(schema: dict) -> str:
    params = schema["parameterIDs"]
    dispositions = schema["dispositions"]
    presets = schema["splitPaneSize"]["presets"]
    split_entries = [d for d in dispositions if d["splitDirection"] is not None]
    non_split_entries = [d for d in dispositions if d["splitDirection"] is None]

    dir_entries = ",\n".join(
        f'    {d["splitDirection"].upper()}("{d["splitDirection"]}")' for d in split_entries
    )
    dir_kind_arms = "\n".join(
        f'            {d["splitDirection"].upper()} -> DispositionKind.{d["kotlinCase"]}'
        for d in split_entries
    )
    kind_entries = ",\n".join(
        f'    {d["kotlinCase"]}("{d["wireValue"]}", isWire = {"true" if d["isWire"] else "false"})'
        for d in dispositions
    )
    kind_split_dir_arms = "\n".join(
        f'            {d["kotlinCase"]} -> SplitDirection.{d["splitDirection"].upper()}'
        for d in split_entries
    )
    kind_default_disp_arms = "\n".join(
        f'            {d["kotlinCase"]} -> Disposition.Split(SplitDirection.{d["splitDirection"].upper()})'
        if d["splitDirection"] is not None
        else f'            {d["kotlinCase"]} -> Disposition.{d["rustVariant"]}'
        for d in dispositions
    )
    non_split_objects = "\n".join(
        f"""    data object {d["rustVariant"]} : Disposition {{
        override val kind: DispositionKind = DispositionKind.{d["kotlinCase"]}
        override val wireValue: String = kind.wireValue
    }}"""
        for d in non_split_entries
    )
    preset_lines = ",\n".join(
        f'            Preset("{p["label"]}", Fraction({p["fraction"]}))' for p in presets
    )

    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

import kotlin.math.abs
import kotlin.math.round
import kotlin.math.roundToInt

object CommandParameterID {{
    const val DISPOSITION: String = "{params["disposition"]}"
}}

enum class SplitDirection(val wireValue: String) {{
{dir_entries};

    val dispositionKind: DispositionKind
        get() = when (this) {{
{dir_kind_arms}
        }}
}}

enum class DispositionKind(
    val wireValue: String,
    val isWire: Boolean,
) {{
{kind_entries};

    val splitDirection: SplitDirection?
        get() = when (this) {{
{kind_split_dir_arms}
            else -> null
        }}

    val defaultDisposition: Disposition
        get() = when (this) {{
{kind_default_disp_arms}
        }}

    companion object {{
        val wireKinds: List<DispositionKind> = entries.filter {{ it.isWire }}

        fun parseWire(raw: String?): DispositionKind? {{
            val trimmed = raw?.trim()?.takeIf {{ it.isNotEmpty() }} ?: return null
            return entries.firstOrNull {{ it.wireValue == trimmed }}
        }}
    }}
}}

sealed interface SplitPaneSize {{
    data class Fraction(val value: Double) : SplitPaneSize
    data class Pixels(val value: Double) : SplitPaneSize

    data class Preset(val label: String, val size: SplitPaneSize)

    val shortLabel: String
        get() = when (this) {{
            is Fraction -> "${{(value * 100.0).roundToInt()}}%"
            is Pixels -> "${{value.roundToInt()}}px"
        }}

    val wireValue: String
        get() = when (this) {{
            is Fraction -> {{
                val pct = value * 100.0
                val rounded = round(pct)
                if (rounded in 1.0..99.0 && abs(rounded - pct) < 0.01) {{
                    "${{rounded.toLong()}}%"
                }} else {{
                    value.toString()
                }}
            }}
            is Pixels -> {{
                val rounded = round(value)
                if (value >= 1.0 && rounded <= 1e15 && abs(rounded - value) < 0.01) {{
                    "${{rounded.toLong()}}px"
                }} else {{
                    "${{value}}px"
                }}
            }}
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

sealed interface Disposition {{
    val kind: DispositionKind
    val wireValue: String

{non_split_objects}

    data class Split(
        val direction: SplitDirection,
        val size: SplitPaneSize? = null,
    ) : Disposition {{
        override val kind: DispositionKind = direction.dispositionKind
        override val wireValue: String
            get() = if (size != null) "${{kind.wireValue}}:${{size.wireValue}}" else kind.wireValue
    }}

    companion object {{
        fun parseWire(raw: String?): Disposition? {{
            val trimmed = raw?.trim()?.takeIf {{ it.isNotEmpty() }} ?: return null
            val colon = trimmed.indexOf(':')
            if (colon >= 0) {{
                val kindToken = trimmed.substring(0, colon)
                val sizeToken = trimmed.substring(colon + 1)
                val kind = DispositionKind.parseWire(kindToken) ?: return null
                val direction = kind.splitDirection ?: return null
                val size = SplitPaneSize.parse(sizeToken) ?: return null
                return Split(direction, size)
            }}
            return DispositionKind.parseWire(trimmed)?.defaultDisposition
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

import SpitiExtensionPoints

/// Kanban-owned allowed open targets (subset of generic `DispositionKind`).
public enum KanbanOpenTargets {{
    public static let defaultDisposition: DispositionKind = .{default_case}
    public static let allowed: [DispositionKind] = [{allowed_cases}]
    public static let capabilities = OpenTargetCapabilities(
        defaultDisposition: defaultDisposition,
        supported: Set(allowed)
    )
}}
"""


def render_kotlin_kanban(placement: dict, kanban: dict) -> str:
    by_wire = {d["wireValue"]: d["kotlinCase"] for d in placement["dispositions"]}
    default_case = by_wire[kanban["defaultTarget"]]
    allowed_cases = ", ".join(f"DispositionKind.{by_wire[w]}" for w in kanban["allowedTargets"])
    return f"""// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

object KanbanOpenTargets {{
    val defaultDisposition: DispositionKind = DispositionKind.{default_case}
    val allowed: List<DispositionKind> = listOf({allowed_cases})
    val allowedSet: Set<DispositionKind> = allowed.toSet()

    fun isAllowed(kind: DispositionKind): Boolean = kind in allowedSet

    fun parseAllowed(raw: String?): DispositionKind? =
        DispositionKind.parseWire(raw)?.takeIf {{ it in allowedSet }}
}}
"""


def expected_outputs(root: pathlib.Path) -> dict[pathlib.Path, str]:
    placement, kanban = load_schemas(root)
    return {
        root / "apps/ios/SpitiExtensionPoints/Sources/SpitiExtensionPoints/PlacementVocabulary.generated.swift": render_swift_placement(placement),
        root / "crates/notes-peer/src/placement_vocabulary.generated.rs": render_rust_placement(placement),
        root / "apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/PlacementVocabulary.generated.kt": render_kotlin_placement(placement),
        root / "apps/ios/SpitiKit/Sources/SpitiCore/Models/KanbanOpenTargets.generated.swift": render_swift_kanban(placement, kanban),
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
