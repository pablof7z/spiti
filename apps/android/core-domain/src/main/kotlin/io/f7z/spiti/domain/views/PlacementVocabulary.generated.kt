// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

import kotlin.math.abs
import kotlin.math.round
import kotlin.math.roundToInt

object CommandParameterID {
    const val DISPOSITION: String = "disposition"
}

enum class SplitDirection(val wireValue: String) {
    RIGHT("right"),
    LEFT("left"),
    DOWN("down"),
    UP("up");

    val dispositionKind: DispositionKind
        get() = when (this) {
            RIGHT -> DispositionKind.SPLIT_RIGHT
            LEFT -> DispositionKind.SPLIT_LEFT
            DOWN -> DispositionKind.SPLIT_DOWN
            UP -> DispositionKind.SPLIT_UP
        }
}

enum class DispositionKind(
    val wireValue: String,
    val isWire: Boolean,
) {
    CURRENT_PANE("current", isWire = true),
    NEW_TAB("new-tab", isWire = true),
    BACKGROUND_TAB("background-tab", isWire = true),
    SPLIT_RIGHT("split-right", isWire = true),
    SPLIT_LEFT("split-left", isWire = true),
    SPLIT_DOWN("split-down", isWire = true),
    SPLIT_UP("split-up", isWire = true),
    NEW_WINDOW("new-window", isWire = true),
    EXTERNAL_APP("external", isWire = false);

    val splitDirection: SplitDirection?
        get() = when (this) {
            SPLIT_RIGHT -> SplitDirection.RIGHT
            SPLIT_LEFT -> SplitDirection.LEFT
            SPLIT_DOWN -> SplitDirection.DOWN
            SPLIT_UP -> SplitDirection.UP
            else -> null
        }

    val defaultDisposition: Disposition
        get() = when (this) {
            CURRENT_PANE -> Disposition.CurrentPane
            NEW_TAB -> Disposition.NewTab
            BACKGROUND_TAB -> Disposition.BackgroundTab
            SPLIT_RIGHT -> Disposition.Split(SplitDirection.RIGHT)
            SPLIT_LEFT -> Disposition.Split(SplitDirection.LEFT)
            SPLIT_DOWN -> Disposition.Split(SplitDirection.DOWN)
            SPLIT_UP -> Disposition.Split(SplitDirection.UP)
            NEW_WINDOW -> Disposition.NewWindow
            EXTERNAL_APP -> Disposition.ExternalApp
        }

    companion object {
        val wireKinds: List<DispositionKind> = entries.filter { it.isWire }

        fun parseWire(raw: String?): DispositionKind? {
            val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            return entries.firstOrNull { it.wireValue == trimmed }
        }
    }
}

sealed interface SplitPaneSize {
    data class Fraction(val value: Double) : SplitPaneSize
    data class Pixels(val value: Double) : SplitPaneSize

    data class Preset(val label: String, val size: SplitPaneSize)

    val shortLabel: String
        get() = when (this) {
            is Fraction -> "${(value * 100.0).roundToInt()}%"
            is Pixels -> "${value.roundToInt()}px"
        }

    val wireValue: String
        get() = when (this) {
            is Fraction -> {
                val pct = value * 100.0
                val rounded = round(pct)
                if (rounded in 1.0..99.0 && abs(rounded - pct) < 0.01) {
                    "${rounded.toLong()}%"
                } else {
                    value.toString()
                }
            }
            is Pixels -> {
                val rounded = round(value)
                if (value >= 1.0 && rounded <= 1e15 && abs(rounded - value) < 0.01) {
                    "${rounded.toLong()}px"
                } else {
                    "${value}px"
                }
            }
        }

    companion object {
        val presets: List<Preset> = listOf(
            Preset("Compact (25%)", Fraction(0.25)),
            Preset("Third (33%)", Fraction(0.3333333333333333)),
            Preset("Half (50%)", Fraction(0.5)),
            Preset("Two-Thirds (67%)", Fraction(0.6666666666666666)),
            Preset("Wide (75%)", Fraction(0.75))
        )

        fun parse(raw: String?): SplitPaneSize? {
            val trimmed = raw?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
            if (trimmed.endsWith("%")) {
                val num = trimmed.dropLast(1).toDoubleOrNull() ?: return null
                return if (num.isFinite() && num > 0.0 && num < 100.0) Fraction(num / 100.0) else null
            }
            val isPx = trimmed.endsWith("px")
            val cleaned = if (isPx) trimmed.dropLast(2) else trimmed
            val num = cleaned.toDoubleOrNull() ?: return null
            if (!num.isFinite() || num <= 0.0) return null
            return if (!isPx && num < 1.0) Fraction(num) else Pixels(num)
        }
    }
}

sealed interface Disposition {
    val kind: DispositionKind
    val wireValue: String

    data object CurrentPane : Disposition {
        override val kind: DispositionKind = DispositionKind.CURRENT_PANE
        override val wireValue: String = kind.wireValue
    }
    data object NewTab : Disposition {
        override val kind: DispositionKind = DispositionKind.NEW_TAB
        override val wireValue: String = kind.wireValue
    }
    data object BackgroundTab : Disposition {
        override val kind: DispositionKind = DispositionKind.BACKGROUND_TAB
        override val wireValue: String = kind.wireValue
    }
    data object NewWindow : Disposition {
        override val kind: DispositionKind = DispositionKind.NEW_WINDOW
        override val wireValue: String = kind.wireValue
    }
    data object ExternalApp : Disposition {
        override val kind: DispositionKind = DispositionKind.EXTERNAL_APP
        override val wireValue: String = kind.wireValue
    }

    data class Split(
        val direction: SplitDirection,
        val size: SplitPaneSize? = null,
    ) : Disposition {
        override val kind: DispositionKind = direction.dispositionKind
        override val wireValue: String
            get() = if (size != null) "${kind.wireValue}:${size.wireValue}" else kind.wireValue
    }

    companion object {
        fun parseWire(raw: String?): Disposition? {
            val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val colon = trimmed.indexOf(':')
            if (colon >= 0) {
                val kindToken = trimmed.substring(0, colon)
                val sizeToken = trimmed.substring(colon + 1)
                val kind = DispositionKind.parseWire(kindToken) ?: return null
                val direction = kind.splitDirection ?: return null
                val size = SplitPaneSize.parse(sizeToken) ?: return null
                return Split(direction, size)
            }
            return DispositionKind.parseWire(trimmed)?.defaultDisposition
        }
    }
}
