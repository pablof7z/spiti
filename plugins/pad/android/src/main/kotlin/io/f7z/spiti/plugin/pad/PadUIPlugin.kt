package io.f7z.spiti.plugin.pad

import io.f7z.spiti.pluginkit.SpitiUIPlugin

/**
 * Compiled Android UI plugin for Pad (highlights, anchored comments, and annotations).
 * Full anchored-comments UI ships in Slice 2; Slice 1 wires identity, host registration,
 * and per-group Settings enablement.
 */
class PadUIPlugin : SpitiUIPlugin {
    override val pluginId: String = "pad"
    override val displayName: String = "Pad"
}
