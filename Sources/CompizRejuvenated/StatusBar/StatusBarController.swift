import AppKit

final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var preferencesWindowController: NSWindowController?

    override init() {
        super.init()
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "flame", accessibilityDescription: "Compiz Rejuvenated")
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = Settings.shared

        let enabledItem = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.target = self
        enabledItem.state = settings.isEnabled ? .on : .off
        menu.addItem(enabledItem)

        menu.addItem(.separator())

        let closeMenu = NSMenu()
        for effect in CloseEffect.allCases {
            let item = NSMenuItem(title: effect.displayName, action: #selector(selectCloseEffect(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = effect
            item.state = settings.closeEffect == effect ? .on : .off
            closeMenu.addItem(item)
        }
        let closeItem = NSMenuItem(title: "Close Effect", action: nil, keyEquivalent: "")
        closeItem.submenu = closeMenu
        menu.addItem(closeItem)

        let openMenu = NSMenu()
        for effect in OpenEffect.allCases {
            let item = NSMenuItem(title: effect.displayName, action: #selector(selectOpenEffect(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = effect
            item.state = settings.openEffect == effect ? .on : .off
            openMenu.addItem(item)
        }
        let openItem = NSMenuItem(title: "Open Effect", action: nil, keyEquivalent: "")
        openItem.submenu = openMenu
        menu.addItem(openItem)

        let adjustMenu = NSMenu()
        for effect in AdjustEffect.allCases {
            let item = NSMenuItem(title: effect.displayName, action: #selector(selectAdjustEffect(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = effect
            item.state = settings.adjustEffect == effect ? .on : .off
            adjustMenu.addItem(item)
        }
        let adjustItem = NSMenuItem(title: "Adjust Effect", action: nil, keyEquivalent: "")
        adjustItem.submenu = adjustMenu
        menu.addItem(adjustItem)

        let focusMenu = NSMenu()
        for effect in FocusEffect.allCases {
            let item = NSMenuItem(title: effect.displayName, action: #selector(selectFocusEffect(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = effect
            item.state = settings.focusEffect == effect ? .on : .off
            focusMenu.addItem(item)
        }
        let focusItem = NSMenuItem(title: "Focus Effect", action: nil, keyEquivalent: "")
        focusItem.submenu = focusMenu
        menu.addItem(focusItem)

        // Compiz's Shiver action, for this app's own windows.
        let shiverItem = NSMenuItem(title: "Shiver Window", action: #selector(shiverWindow), keyEquivalent: "")
        shiverItem.target = self
        menu.addItem(shiverItem)

        menu.addItem(.separator())

        let preferencesItem = NSMenuItem(title: "Preferences…", action: #selector(openPreferences), keyEquivalent: ",")
        preferencesItem.target = self
        menu.addItem(preferencesItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Compiz Rejuvenated", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    @objc private func toggleEnabled() {
        Settings.shared.isEnabled.toggle()
    }

    @objc private func selectCloseEffect(_ sender: NSMenuItem) {
        guard let effect = sender.representedObject as? CloseEffect else { return }
        Settings.shared.closeEffect = effect
    }

    @objc private func selectOpenEffect(_ sender: NSMenuItem) {
        guard let effect = sender.representedObject as? OpenEffect else { return }
        Settings.shared.openEffect = effect
    }

    @objc private func selectAdjustEffect(_ sender: NSMenuItem) {
        guard let effect = sender.representedObject as? AdjustEffect else { return }
        Settings.shared.adjustEffect = effect
    }

    @objc private func selectFocusEffect(_ sender: NSMenuItem) {
        guard let effect = sender.representedObject as? FocusEffect else { return }
        Settings.shared.focusEffect = effect
    }

    @objc private func shiverWindow() {
        let window = NSApp.windows.compactMap { $0 as? WobblyWindow }.first { $0.isVisible }
        window?.shiver()
    }

    @objc private func openPreferences() {
        if preferencesWindowController == nil {
            preferencesWindowController = PreferencesWindowController()
        }
        preferencesWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
