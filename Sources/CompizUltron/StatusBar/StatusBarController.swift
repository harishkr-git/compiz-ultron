import AppKit

/// The menu bar icon and the menu that drops from it. The menu is a popover
/// rather than an `NSMenu`, because only a popover has a beak pointing at
/// the icon. It takes the keyboard without making Compiz Ultron the active
/// app, so the window you were in stays in front and isn't pictured again.
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let menu = StatusMenuViewController()
    private var preferencesWindowController: PreferencesWindowController?
    private var aboutWindowController: AboutWindowController?
    private var outsideClicks: Any?
    /// The click that closed the menu, if one did.
    private var closingClick: TimeInterval?

    override init() {
        super.init()
        if let button = statusItem.button {
            button.image = StatusIcon.image
            button.target = self
            button.action = #selector(toggleMenu)
            // On the press, as menus open.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        menu.dismiss = { [weak self] in self?.popover.close() }
        menu.openPreferences = { [weak self] in self?.openPreferences() }
        menu.openAbout = { [weak self] in self?.openAbout(checkingForUpdates: false) }
        menu.checkForUpdates = { [weak self] in self?.openAbout(checkingForUpdates: true) }
        popover.contentViewController = menu
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
    }

    @objc private func toggleMenu() {
        // A click on the icon while the menu is open first closes it as a
        // click outside it, then arrives here. It mustn't open it again.
        if let click = NSApp.currentEvent?.timestamp, click == closingClick { return }
        guard !popover.isShown, let button = statusItem.button else {
            popover.close()
            return
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        let window = menu.view.window
        window?.makeKey()
        // Otherwise the switch starts out with a focus ring around it.
        window?.makeFirstResponder(nil)
        // The button clears its highlight once the click is over.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusItem.button?.highlight(self.popover.isShown)
        }
        // Clicks in other apps, which a popover in an inactive app can miss.
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.popover.close()
        }
    }

    func popoverWillClose(_ notification: Notification) {
        closingClick = NSApp.currentEvent?.timestamp
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    private func openPreferences() {
        let controller = preferencesWindowController ?? PreferencesWindowController()
        preferencesWindowController = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func openAbout(checkingForUpdates: Bool) {
        let controller = aboutWindowController ?? AboutWindowController()
        aboutWindowController = controller
        // First, so the window's open effect already shows it checking.
        if checkingForUpdates { controller.checkForUpdates() }
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
