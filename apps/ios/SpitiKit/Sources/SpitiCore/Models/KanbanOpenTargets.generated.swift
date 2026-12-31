// GENERATED FILE — DO NOT EDIT.
// Source: schema/kanban_open_targets.json
// Generator: tools/gen_placement_vocabulary.py

import SpitiExtensionPoints

/// Kanban-owned allowed open targets (subset of generic `DispositionKind`).
public enum KanbanOpenTargets {
    public static let defaultDisposition: DispositionKind = .currentPane
    public static let allowed: [DispositionKind] = [.currentPane, .splitRight, .splitDown, .newTab, .backgroundTab, .newWindow]
    public static let capabilities = OpenTargetCapabilities(
        defaultDisposition: defaultDisposition,
        supported: Set(allowed)
    )
}
