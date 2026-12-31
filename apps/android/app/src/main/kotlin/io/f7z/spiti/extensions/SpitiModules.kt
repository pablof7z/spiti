package io.f7z.spiti.extensions

import io.f7z.spiti.plugin.mosaico.MosaicoModule
import io.f7z.spiti.plugin.pad.PadModule
import io.f7z.spiti.extensionpoints.ExtensionHost
import io.f7z.spiti.extensionpoints.SpitiModule
import kotlinx.coroutines.CoroutineScope

/** Single manual composition root for compiled Android feature modules (zero `plugins.yaml` codegen). */
object SpitiModules {
    val expectedProductionModuleIds: Set<String> = setOf("mosaico", "pad")

    fun defaultModules(
        mosaicoClientProvider: () -> MosaicoClientBridge?,
        padStoreProvider: () -> PadStoreBridge?,
        scope: CoroutineScope,
    ): List<SpitiModule> = listOf(
        MosaicoModule(
            makeClient = mosaicoClientProvider,
            scope = scope,
        ),
        PadModule(
            makeStore = padStoreProvider,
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
