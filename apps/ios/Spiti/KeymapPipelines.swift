import Foundation

/// Atomic ownership of `LauncherPreset`s and `CommandPipeline`s inside `KeymapStore`
/// so renaming or deleting either atomically updates/removes any bound hotkey override.
extension KeymapStore {
    // MARK: - Launcher Presets

    func preset(id: UUID) -> LauncherPreset? {
        presets.first(where: { $0.id == id })
    }

    func savePreset(_ preset: LauncherPreset) {
        guard !preset.title.isEmpty else { return }
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset
        } else {
            presets.insert(preset, at: 0)
        }
        if case .custom(let binding, _) = overrides[.launcherPreset(id: preset.id)] {
            overrides[.launcherPreset(id: preset.id)] = .custom(binding: binding, lastKnownTitle: preset.title)
        }
        persistAndNotify()
    }

    /// Atomically removes the preset and any shortcut override bound to it.
    func deletePreset(id: UUID) {
        let removedPreset = presets.contains(where: { $0.id == id })
        presets.removeAll(where: { $0.id == id })
        let removedOverride = overrides.removeValue(forKey: .launcherPreset(id: id)) != nil
        if removedPreset || removedOverride {
            persistAndNotify()
        }
    }

    // MARK: - Composite Command Pipelines

    func pipeline(id: UUID) -> CommandPipeline? {
        pipelines.first(where: { $0.id == id })
    }

    func savePipeline(_ pipeline: CommandPipeline) {
        guard !pipeline.title.isEmpty, !pipeline.steps.isEmpty else { return }
        if let index = pipelines.firstIndex(where: { $0.id == pipeline.id }) {
            pipelines[index] = CommandPipeline(
                id: pipeline.id, title: pipeline.title, steps: pipeline.steps,
                commandID: pipelines[index].commandID
            )
        } else {
            pipelines.insert(pipeline, at: 0)
        }
        if case .custom(let binding, _) = overrides[.pipeline(id: pipeline.id)] {
            overrides[.pipeline(id: pipeline.id)] = .custom(binding: binding, lastKnownTitle: pipeline.title)
        }
        persistAndNotify()
    }

    /// Atomically removes the composite pipeline and any shortcut override bound to it.
    func deletePipeline(id: UUID) {
        let removedPipeline = pipelines.contains(where: { $0.id == id })
        pipelines.removeAll(where: { $0.id == id })
        let removedOverride = overrides.removeValue(forKey: .pipeline(id: id)) != nil
        if removedPipeline || removedOverride {
            persistAndNotify()
        }
    }
}
