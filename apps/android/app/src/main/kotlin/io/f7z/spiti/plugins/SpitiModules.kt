package io.f7z.spiti.plugins

import io.f7z.spiti.plugin.mosaico.MosaicoModule
import io.f7z.spiti.plugin.pad.PadModule
import io.f7z.spiti.pluginkit.ExtensionHost
import io.f7z.spiti.pluginkit.SpitiModule
import kotlinx.coroutines.CoroutineScope
import uniffi.notes_peer.LocalNotes

/** Single manual composition root for compiled Android feature modules (zero `plugins.yaml` codegen). */
object SpitiModules {
    val expectedProductionModuleIds: Set<String> = setOf("mosaico", "pad")

    fun defaultModules(
        peerProvider: () -> LocalNotes?,
        documentRevisionProvider: (String) -> Int,
        scope: CoroutineScope,
    ): List<SpitiModule> = listOf(
        MosaicoModule(
            makeClient = { peerProvider()?.let { MosaicoClientBridge(it.mosaicoClient()) } },
            scope = scope,
        ),
        PadModule(
            makeStore = { peerProvider()?.let { PadStoreBridge(it.padStore(), documentRevisionProvider) } },
            scope = scope,
        ),
    )

    fun registerAll(
        host: ExtensionHost,
        modules: List<SpitiModule>,
    ) {
        for (module in modules) {
            host.register(module)
        }
    }
}
