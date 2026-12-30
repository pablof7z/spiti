import AppKit
import Foundation
import Security

@objc(SpitiMacBridgePlugin)
public final class SpitiMacBridgePlugin: NSObject {
    private var statusItem: NSStatusItem?
    private var onOpenHandler: (() -> Void)?
    private var onNewWindowHandler: (() -> Void)?
    private var onQuitHandler: (() -> Void)?
    private var modifierMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var onModifiersChangedHandler: ((UInt) -> Void)?
    private var didBecomeKeyObserver: NSObjectProtocol?
    private var willCloseObserver: NSObjectProtocol?
    private var onKeySceneChangedHandler: ((NSString?) -> Void)?
    private var sceneIDByWindowNumber: [Int: String] = [:]

    public override init() {
        super.init()
    }

    @objc(configureWithInitiallyVisible:onOpen:onNewWindow:onQuit:)
    public func configure(
        initiallyVisible: Bool,
        onOpen: @escaping @convention(block) () -> Void,
        onNewWindow: @escaping @convention(block) () -> Void,
        onQuit: @escaping @convention(block) () -> Void
    ) {
        self.onOpenHandler = onOpen
        self.onNewWindowHandler = onNewWindow
        self.onQuitHandler = onQuit

        let installBlock = { [weak self] in
            guard let self else { return }
            self.installStatusItemIfNeeded()
            self.applyActivationPolicy(visible: initiallyVisible)
        }
        if Thread.isMainThread {
            installBlock()
        } else {
            DispatchQueue.main.async(execute: installBlock)
        }
    }

    @objc(setWindowVisible:)
    public func setWindowVisible(_ visible: Bool) {
        let block: () -> Void = { [weak self] in
            self?.applyActivationPolicy(visible: visible)
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    @objc(activateApp)
    public func activateApp() {
        let block = {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    @objc(installModifierMonitor:)
    public func installModifierMonitor(_ onChange: @escaping @convention(block) (UInt) -> Void) {
        let block = { [weak self] in
            guard let self else { return }
            self.onModifiersChangedHandler = onChange
            if self.modifierMonitor == nil {
                self.modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                    let bits = Self.modifierBitmask(from: event.modifierFlags)
                    self?.onModifiersChangedHandler?(bits)
                    return event
                }
            }
            if self.resignActiveObserver == nil {
                self.resignActiveObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didResignActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    self?.onModifiersChangedHandler?(0)
                }
            }
            onChange(Self.modifierBitmask(from: NSEvent.modifierFlags))
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    @objc(currentModifierFlags)
    public func currentModifierFlags() -> UInt {
        Self.modifierBitmask(from: NSEvent.modifierFlags)
    }

    @objc(currentKeySceneID)
    public func currentKeySceneID() -> NSString? {
        sceneIdentifier(for: NSApp.keyWindow) as NSString?
    }

    @objc(installKeyWindowMonitor:)
    public func installKeyWindowMonitor(_ onChange: @escaping @convention(block) (NSString?) -> Void) {
        let block = { [weak self] in
            guard let self else { return }
            self.onKeySceneChangedHandler = onChange
            if self.didBecomeKeyObserver == nil {
                self.didBecomeKeyObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    guard let self else { return }
                    let window = notification.object as? NSWindow ?? NSApp.keyWindow
                    let sceneID = self.sceneIdentifier(for: window) as NSString?
                    self.onKeySceneChangedHandler?(sceneID)
                }
            }
            if self.willCloseObserver == nil {
                self.willCloseObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    guard let self, let window = notification.object as? NSWindow else { return }
                    self.sceneIDByWindowNumber.removeValue(forKey: window.windowNumber)
                }
            }
            onChange(self.sceneIdentifier(for: NSApp.keyWindow) as NSString?)
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func sceneIdentifier(for window: NSWindow?) -> String? {
        var cursor = window
        let uiWindowsSelector = NSSelectorFromString("uiWindows")
        let windowSceneSelector = NSSelectorFromString("windowScene")
        let sessionSelector = NSSelectorFromString("session")
        let persistentIDSelector = NSSelectorFromString("persistentIdentifier")
        while let current = cursor {
            let windowNumber = current.windowNumber
            if let cached = sceneIDByWindowNumber[windowNumber] {
                return cached
            }
            if current.responds(to: uiWindowsSelector),
               let uiWindows = current.perform(uiWindowsSelector)?.takeUnretainedValue() as? [NSObject] {
                for uiWindow in uiWindows {
                    guard uiWindow.responds(to: windowSceneSelector),
                          let scene = uiWindow.perform(windowSceneSelector)?.takeUnretainedValue() as? NSObject,
                          scene.responds(to: sessionSelector),
                          let session = scene.perform(sessionSelector)?.takeUnretainedValue() as? NSObject,
                          session.responds(to: persistentIDSelector),
                          let persistentID = session.perform(persistentIDSelector)?.takeUnretainedValue() as? String,
                          !persistentID.isEmpty else {
                        continue
                    }
                    sceneIDByWindowNumber[windowNumber] = persistentID
                    return persistentID
                }
            }
            cursor = current.sheetParent ?? current.parent
        }
        return nil
    }

    @objc(genericPasswordForService:account:)
    public func genericPassword(service: String, account: String) -> NSString? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8),
              !password.isEmpty else {
            return nil
        }
        return password as NSString
    }

    @objc(setCursorKind:)
    public func setCursorKind(_ rawKind: UInt) {
        let apply = {
            switch rawKind {
            case 4:
                NSCursor.resizeUpDown.set()
            case 3:
                NSCursor.resizeLeftRight.set()
            case 2:
                NSCursor.pointingHand.set()
            case 1:
                NSCursor.iBeam.set()
            default:
                NSCursor.arrow.set()
            }
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    private static func modifierBitmask(from flags: NSEvent.ModifierFlags) -> UInt {
        var bits: UInt = 0
        if flags.contains(.control) { bits |= 1 << 0 }
        if flags.contains(.option) { bits |= 1 << 1 }
        if flags.contains(.shift) { bits |= 1 << 2 }
        if flags.contains(.command) { bits |= 1 << 3 }
        return bits
    }

    @objc(tearDown)
    public func tearDown() {
        let block = { [weak self] in
            if let item = self?.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                self?.statusItem = nil
            }
        }
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let symbol = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Spiti+") {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "S+"
            }
            button.toolTip = "Spiti+"
        }

        let menu = NSMenu()
        let openItem = NSMenuItem(title: "Open Spiti+", action: #selector(handleOpen(_:)), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let newWindowItem = NSMenuItem(title: "New Window", action: #selector(handleNewWindow(_:)), keyEquivalent: "")
        newWindowItem.target = self
        menu.addItem(newWindowItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Spiti+", action: #selector(handleQuit(_:)), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    private func applyActivationPolicy(visible: Bool) {
        let desired: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    @objc private func handleOpen(_ sender: Any?) {
        activateApp()
        onOpenHandler?()
    }

    @objc private func handleNewWindow(_ sender: Any?) {
        activateApp()
        onNewWindowHandler?()
    }

    @objc private func handleQuit(_ sender: Any?) {
        onQuitHandler?()
        NSApp.terminate(nil)
    }
}
