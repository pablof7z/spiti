// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

package io.f7z.spiti.domain.views

object KanbanOpenTargets {
    val defaultDisposition: OpenDisposition = OpenDisposition.CURRENT_PANE
    val allowed: List<OpenDisposition> = listOf(OpenDisposition.CURRENT_PANE, OpenDisposition.SPLIT_RIGHT, OpenDisposition.SPLIT_DOWN, OpenDisposition.NEW_TAB, OpenDisposition.BACKGROUND_TAB, OpenDisposition.NEW_WINDOW)
    val allowedSet: Set<OpenDisposition> = allowed.toSet()

    fun parseAllowed(raw: String?): OpenDisposition? =
        OpenDisposition.parseWire(raw)?.takeIf { it in allowedSet }
}
