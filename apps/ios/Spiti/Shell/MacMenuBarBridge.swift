import SpitiDesignSystem
#if targetEnvironment(macCatalyst)
import Foundation
import OSLog
import UIKit
import SpitiCore
import SpitiMacHost

/// Loads the embedded native AppKit `SpitiMacBridge.bundle` once per process and exposes
/// shared access for both the menu-bar status item and the live modifier monitor.
@MainActor
final class SpitiMacBridgeLoader {
    static let shared = SpitiMacBridgeLoader()
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "SpitiMacBridgeLoader")

    private(set) var instance: NSObject?
    private var hasAttemptedLoad = false

    private init() {}

    @discardableResult
    func ensureLoaded() -> NSObject? {
        if let instance { return instance }
        guard !hasAttemptedLoad else { return nil }
        hasAttemptedLoad = true
        guard let plugInsURL = Bundle.main.builtInPlugInsURL else {
            Self.logger.warning("Built-in PlugIns URL unavailable; skipping SpitiMacBridge.bundle")
            return nil
        }
        let bundleURL = plugInsURL.appendingPathComponent("SpitiMacBridge.bundle", isDirectory: true)
        guard let bundle = Bundle(url: bundleURL), bundle.load() else {
            Self.logger.warning("Could not load SpitiMacBridge.bundle at \(bundleURL.path, privacy: .public)")
            return nil
        }
        guard let principalClass = bundle.principalClass as? NSObject.Type else {
            Self.logger.error("SpitiMacBridge.bundle missing NSObject principalClass")
            return nil
        }
        let created = principalClass.init()
        instance = created
        return created
    }

    func installModifierMonitor(_ onChange: @escaping @MainActor (NavigationModifiers) -> Void) {
        guard let instance = ensureLoaded() else { return }
        let selector = NSSelectorFromString("installModifierMonitor:")
        guard let imp = instance.method(for: selector) else {
            Self.logger.error("SpitiMacBridgePlugin missing installModifierMonitor: selector")
            return
        }
        typealias InstallMonitorFn = @convention(c) (
            AnyObject,
            Selector,
            @convention(block) (UInt) -> Void
        ) -> Void
        let fn = unsafeBitCast(imp, to: InstallMonitorFn.self)
        let block: @convention(block) (UInt) -> Void = { bits in
            let mods = NavigationModifiers(rawValue: Int(bits & 0xF))
            if Thread.isMainThread {
                MainActor.assumeIsolated { onChange(mods) }
            } else {
                Task { @MainActor in onChange(mods) }
            }
        }
        fn(instance, selector, block)
    }

    func currentModifierFlags() -> NavigationModifiers? {
        guard let instance = ensureLoaded() else { return nil }
        let selector = NSSelectorFromString("currentModifierFlags")
        guard let imp = instance.method(for: selector) else { return nil }
        typealias CurrentFlagsFn = @convention(c) (AnyObject, Selector) -> UInt
        let fn = unsafeBitCast(imp, to: CurrentFlagsFn.self)
        let bits = fn(instance, selector)
        return NavigationModifiers(rawValue: Int(bits & 0xF))
    }

    func currentKeySceneID() -> String? {
        guard let instance = ensureLoaded() else { return nil }
        let selector = NSSelectorFromString("currentKeySceneID")
        guard instance.responds(to: selector) else { return nil }
        return instance.perform(selector)?.takeUnretainedValue() as? String
    }

    func installKeyWindowMonitor(_ onChange: @escaping @MainActor (String?) -> Void) {
        guard let instance = ensureLoaded() else { return }
        let selector = NSSelectorFromString("installKeyWindowMonitor:")
        guard let imp = instance.method(for: selector) else {
            Self.logger.error("SpitiMacBridgePlugin missing installKeyWindowMonitor: selector")
            return
        }
        typealias InstallKeyWindowFn = @convention(c) (
            AnyObject,
            Selector,
            @convention(block) (NSString?) -> Void
        ) -> Void
        let fn = unsafeBitCast(imp, to: InstallKeyWindowFn.self)
        let block: @convention(block) (NSString?) -> Void = { raw in
            let sceneID = raw as String?
            if Thread.isMainThread {
                MainActor.assumeIsolated { onChange(sceneID) }
            } else {
                Task { @MainActor in onChange(sceneID) }
            }
        }
        fn(instance, selector, block)
    }

    func setCursorKind(_ kind: MacCursorKind) {
        guard let instance = ensureLoaded() else { return }
        let selector = NSSelectorFromString("setCursorKind:")
        guard let imp = instance.method(for: selector) else { return }
        typealias SetCursorFn = @convention(c) (AnyObject, Selector, UInt) -> Void
        let fn = unsafeBitCast(imp, to: SetCursorFn.self)
        fn(instance, selector, kind.rawValue)
    }

    nonisolated static func genericPassword(
        bridgeInstance: NSObject?,
        service: String,
        account: String
    ) -> String? {
        guard let bridgeInstance else { return nil }
        let selector = NSSelectorFromString("genericPasswordForService:account:")
        guard bridgeInstance.responds(to: selector) else { return nil }
        return bridgeInstance.perform(
            selector,
            with: service as NSString,
            with: account as NSString
        )?.takeUnretainedValue() as? String
    }
}

/// Hosts the macOS menu-bar status item and manages `NSApplication.ActivationPolicy`
/// (`.regular` when windows are open vs `.accessory` when running windowless in the menu bar).
@MainActor
final class MacMenuBarBridge {
    static let shared = MacMenuBarBridge()
    private static let logger = Logger(subsystem: "app.pfer.spiti", category: "MacMenuBarBridge")

    private(set) var isLoaded: Bool = false

    private init() {}

    func install(
        initiallyVisible: Bool,
        onOpen: @escaping @MainActor () -> Void,
        onNewWindow: @escaping @MainActor () -> Void,
        onQuit: @escaping @MainActor () -> Void
    ) {
        guard !isLoaded else { return }
        guard let instance = SpitiMacBridgeLoader.shared.ensureLoaded() else { return }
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

        isLoaded = true
    }

    func setWindowVisible(_ visible: Bool) {
        guard isLoaded, let instance = SpitiMacBridgeLoader.shared.instance else { return }
        let selector = NSSelectorFromString("setWindowVisible:")
        guard let imp = instance.method(for: selector) else { return }
        typealias SetVisibleFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(imp, to: SetVisibleFn.self)
        fn(instance, selector, visible)
    }

    func activateApp() {
        if let instance = SpitiMacBridgeLoader.shared.instance {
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
        guard isLoaded, let instance = SpitiMacBridgeLoader.shared.instance else { return }
        let selector = NSSelectorFromString("tearDown")
        if let imp = instance.method(for: selector) {
            typealias VoidFn = @convention(c) (AnyObject, Selector) -> Void
            let fn = unsafeBitCast(imp, to: VoidFn.self)
            fn(instance, selector)
        }
        isLoaded = false
    }
}
#endif
