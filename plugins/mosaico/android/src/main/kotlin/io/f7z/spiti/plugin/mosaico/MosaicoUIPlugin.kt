package io.f7z.spiti.plugin.mosaico

import io.f7z.spiti.pluginkit.SpitiUIPlugin

/**
 * Compiled Android UI plugin for Mosaico (direct NIP-29 channels, sessions, roster, questions).
 * Full Material 3 Mosaico surfaces ship in Slice 3; Slice 1 wires identity, host registration,
 * and per-group Settings enablement.
 */
class MosaicoUIPlugin : SpitiUIPlugin {
    override val pluginId: String = "mosaico"
    override val displayName: String = "Mosaico"
}
