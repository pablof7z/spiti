// GENERATED FILE — DO NOT EDIT.
// Source: schema/placement_vocabulary.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

import kotlin.math.abs
import kotlin.math.roundToInt

object CommandParameterID {
    const val DISPOSITION: String = "disposition"
    const val SPLIT_SIZE: String = "split-size"
}

enum class OpenDisposition(
    val wireValue: String,
    val isSplit: Boolean,
) {
    CURRENT_PANE("current", isSplit = false),
    NEW_TAB("new-tab", isSplit = false),
    BACKGROUND_TAB("background-tab", isSplit = false),
    SPLIT_RIGHT("split-right", isSplit = true),
    SPLIT_LEFT("split-left", isSplit = true),
    SPLIT_DOWN("split-down", isSplit = true),
    SPLIT_UP("split-up", isSplit = true),
    NEW_WINDOW("new-window", isSplit = false),
    EXTERNAL_APP("external", isSplit = false);

    companion object {
        fun parseWire(raw: String?): OpenDisposition? {
            val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            return entries.firstOrNull { it.wireValue == trimmed }
        }
    }
}

sealed interface SplitPaneSize {
    data class Fraction(val value: Double) : SplitPaneSize
    data class Pixels(val value: Double) : SplitPaneSize

    data class Preset(val label: String, val size: SplitPaneSize)

    val wireValue: String
        get() = when (this) {
            is Fraction -> {
                val pct = value * 100.0
                if (abs(pct.roundToInt() - pct) < 0.01) {
                    "${pct.roundToInt()}%"
                } else {
                    "%.4g".format(value)
                }
            }
            is Pixels -> "${value.roundToInt()}px"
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
