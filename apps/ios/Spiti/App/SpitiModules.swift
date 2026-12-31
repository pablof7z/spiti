import Foundation
import SpitiBrowserPlugin
import SpitiExtensionPoints
import SpitiMosaicoPlugin
import SpitiPadPlugin
#if targetEnvironment(macCatalyst) || os(macOS)
import SpitiTerminalPlugin
import SpitiTTS29Plugin
#endif

/// Composition root registering all first-party `SpitiModule` feature modules
/// into each workspace's `ExtensionHost`.
@MainActor
enum SpitiModules {
    /// Process-scoped resource bag shared across workspaces in the running app.
    static let sharedProcessResources = ModuleProcessResources()

    static func registerAll(
        into host: ExtensionHost,
        padStoreProvider: @escaping @MainActor () -> (any PadStoreClient)? = { nil },
        mosaicoClientProvider: @escaping @MainActor (String) -> (any MosaicoBackendClient)? = { _ in nil }
    ) {
        host.register(BrowserModule())
        host.register(MosaicoModule(makeClient: { mosaicoClientProvider(MosaicoModule.moduleID) }))
        host.register(PadModule(makeStore: padStoreProvider))
        #if targetEnvironment(macCatalyst) || os(macOS)
        host.register(TerminalModule())
        host.register(TTS29Module())
        #endif
    }
}
