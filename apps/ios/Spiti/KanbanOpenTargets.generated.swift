// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

import SpitiPluginKit

/// Kanban-owned allowed open targets (subset of generic `OpenDisposition`).
enum KanbanOpenTargets {
    static let defaultDisposition: OpenDisposition = .currentPane
    static let allowed: [OpenDisposition] = [.currentPane, .splitRight, .splitDown, .newTab, .backgroundTab, .newWindow]
    static let capabilities = OpenTargetCapabilities(
        defaultDisposition: defaultDisposition,
        supported: Set(allowed)
    )
}
