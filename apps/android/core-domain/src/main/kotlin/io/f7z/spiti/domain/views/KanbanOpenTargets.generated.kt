// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

object KanbanOpenTargets {
    val defaultDisposition: DispositionKind = DispositionKind.CURRENT_PANE
    val allowed: List<DispositionKind> = listOf(DispositionKind.CURRENT_PANE, DispositionKind.SPLIT_RIGHT, DispositionKind.SPLIT_DOWN, DispositionKind.NEW_TAB, DispositionKind.BACKGROUND_TAB, DispositionKind.NEW_WINDOW)
    val allowedSet: Set<DispositionKind> = allowed.toSet()

    fun isAllowed(kind: DispositionKind): Boolean = kind in allowedSet

    fun parseAllowed(raw: String?): DispositionKind? =
        DispositionKind.parseWire(raw)?.takeIf { it in allowedSet }
}
