#if targetEnvironment(macCatalyst)
import Foundation
import OSLog

/// Loads the embedded native AppKit `SpitiMacBridge.bundle` from `Contents/PlugIns/`
/// to host the macOS menu-bar status item and manage `NSApplication.ActivationPolicy`
/// (`.regular` when windows are open vs `.accessory` when running windowless in the menu bar).
@MainActor
final class MacMenuBarBridge {
    static let shared = MacMenuBarBridge()
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "MacMenuBarBridge")

    private var pluginInstance: NSObject?
    private(set) var isLoaded: Bool = false

    private init() {}

    func install(
        initiallyVisible: Bool,
        onOpen: @escaping @MainActor () -> Void,
        onNewWindow: @escaping @MainActor () -> Void,
        onQuit: @escaping @MainActor () -> Void
    ) {
        guard pluginInstance == nil else { return }
        guard let plugInsURL = Bundle.main.builtInPlugInsURL else {
            Self.logger.warning("Built-in PlugIns URL unavailable; skipping Mac menu-bar bridge")
            return
        }
        let bundleURL = plugInsURL.appendingPathComponent("SpitiMacBridge.bundle", isDirectory: true)
        guard let bundle = Bundle(url: bundleURL), bundle.load() else {
            Self.logger.warning("Could not load SpitiMacBridge.bundle at \(bundleURL.path, privacy: .public)")
            return
        }
        guard let principalClass = bundle.principalClass as? NSObject.Type else {
            Self.logger.error("SpitiMacBridge.bundle missing NSObject principalClass")
            return
        }

        let instance = principalClass.init()
        let selector = NSSelectorFromString("configureWithInitiallyVisible:onOpen:onNewWindow:onQuit:")
        guard let imp = instance.method(for: selector) else {
            Self.logger.error("SpitiMacBridgePlugin missing configure selector")
            return
        }

        typealias ConfigureFn = @convention(c) (
            AnyObject,
            Selector,
            Bool,
            @convention(block) () -> Void,
            @convention(block) () -> Void,
            @convention(block) () -> Void
        ) -> Void
        let fn = unsafeBitCast(imp, to: ConfigureFn.self)
        let openBlock: @convention(block) () -> Void = {
            Task { @MainActor in onOpen() }
        }
        let newWindowBlock: @convention(block) () -> Void = {
            Task { @MainActor in onNewWindow() }
        }
        let quitBlock: @convention(block) () -> Void = {
            MainActor.assumeIsolated { onQuit() }
        }
        fn(instance, selector, initiallyVisible, openBlock, newWindowBlock, quitBlock)

        pluginInstance = instance
        isLoaded = true
    }

    func setWindowVisible(_ visible: Bool) {
        guard let instance = pluginInstance else { return }
        let selector = NSSelectorFromString("setWindowVisible:")
        guard let imp = instance.method(for: selector) else { return }
        typealias SetVisibleFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(imp, to: SetVisibleFn.self)
        fn(instance, selector, visible)
    }

    func activateApp() {
        if let instance = pluginInstance {
            let selector = NSSelectorFromString("activateApp")
            if let imp = instance.method(for: selector) {
                typealias VoidFn = @convention(c) (AnyObject, Selector) -> Void
                let fn = unsafeBitCast(imp, to: VoidFn.self)
                fn(instance, selector)
                return
            }
        }
        MacAppCommandServer.activateApplication()
    }

    func tearDown() {
        guard let instance = pluginInstance else { return }
        let selector = NSSelectorFromString("tearDown")
        if let imp = instance.method(for: selector) {
            typealias VoidFn = @convention(c) (AnyObject, Selector) -> Void
            let fn = unsafeBitCast(imp, to: VoidFn.self)
            fn(instance, selector)
        }
        pluginInstance = nil
        isLoaded = false
    }
}
#endif
