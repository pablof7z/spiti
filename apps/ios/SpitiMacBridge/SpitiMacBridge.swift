import AppKit
import Foundation

@objc(SpitiMacBridgePlugin)
public final class SpitiMacBridgePlugin: NSObject {
    private var statusItem: NSStatusItem?
    private var onOpenHandler: (() -> Void)?
    private var onNewWindowHandler: (() -> Void)?
    private var onQuitHandler: (() -> Void)?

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
