import Foundation
import SpitiExtensionPoints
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

    static func registerAll(into host: ExtensionHost) {
        #if targetEnvironment(macCatalyst) || os(macOS)
        host.register(TerminalModule())
        host.register(TTS29Module())
        #endif
    }
}
