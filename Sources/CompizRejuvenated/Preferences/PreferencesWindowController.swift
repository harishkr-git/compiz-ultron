import AppKit

/// Plain AppKit preferences panel. SwiftUI is intentionally avoided here:
/// modern `@State`/`@Observable` are macro-based and the macro plugins they
/// need ship inside Xcode.app, which isn't installed on this machine (only
/// the Command Line Tools are) — so building against them fails outside Xcode.
final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    private let settings = Settings.shared
    private var isClosingForReal = false
    private var isCapturingForClose = false

    private let enabledCheckbox = NSButton(checkboxWithTitle: "Enable window effects", target: nil, action: nil)
    private let closePopup = NSPopUpButton()
    private let openPopup = NSPopUpButton()
    private let adjustPopup = NSPopUpButton()
    private let focusPopup = NSPopUpButton()
    /// Compiz's Shiver action, to preview Wobbly's shiver on this window.
    private let shiverButton = NSButton(title: "Try Shiver", target: nil, action: nil)
    private let focusSettings = EffectSettingsView()
    private let closeSettings = EffectSettingsView()
    private let openSettings = EffectSettingsView()
    private let adjustSettings = EffectSettingsView()
    private let excludedTextView = NSTextView()
    private let accessibilityStatusLabel = NSTextField(labelWithString: "")
    private let screenRecordingStatusLabel = NSTextField(labelWithString: "")

    convenience init() {
        let window = WobblyWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 720),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: false)
        window.title = "Compiz Rejuvenated Preferences"
        window.center()
        self.init(window: window)
        window.delegate = self
        buildUI()
        reloadFromSettings()
    }

    private func labeled(_ title: String, _ view: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .right
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 125).isActive = true
        let row = NSStackView(views: [label, view])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .firstBaseline
        return row
    }

    private func sectionHeader(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: 13)
        return label
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        // Layer-back the content view now, well before any capture happens,
        // so by the time captureOwnWindowFrame runs (on open/close/wobble)
        // every sublayer has already gone through a normal Core Animation
        // display cycle — flipping this on for the first time *at* capture
        // time instead leaves freshly-created, never-drawn empty layers.
        contentView.wantsLayer = true
        // The window's dark backdrop is normally painted by AppKit's own
        // window chrome (NSThemeFrame), which sits *behind* contentView and
        // isn't part of its layer tree — so capturing contentView.layer alone
        // misses it entirely, leaving only the opaque controls/text floating
        // with no backdrop. Giving the content view its own explicit
        // background fill makes that backdrop part of what we actually capture.
        contentView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        for effect in CloseEffect.menuOrder {
            closePopup.addItem(withTitle: effect.displayName)
        }
        for effect in OpenEffect.menuOrder {
            openPopup.addItem(withTitle: effect.displayName)
        }
        for effect in AdjustEffect.menuOrder {
            adjustPopup.addItem(withTitle: effect.displayName)
        }
        for effect in FocusEffect.menuOrder {
            focusPopup.addItem(withTitle: effect.displayName)
        }
        focusPopup.target = self
        focusPopup.action = #selector(focusEffectChanged)

        closePopup.target = self
        closePopup.action = #selector(closeEffectChanged)
        openPopup.target = self
        openPopup.action = #selector(openEffectChanged)
        adjustPopup.target = self
        adjustPopup.action = #selector(adjustEffectChanged)

        enabledCheckbox.target = self
        enabledCheckbox.action = #selector(enabledChanged)

        excludedTextView.isRichText = false
        excludedTextView.font = .systemFont(ofSize: 12)
        excludedTextView.isEditable = true
        let excludedScroll = NSScrollView()
        excludedScroll.hasVerticalScroller = true
        excludedScroll.documentView = excludedTextView
        excludedScroll.heightAnchor.constraint(equalToConstant: 70).isActive = true
        excludedTextView.minSize = NSSize(width: 0, height: 0)
        excludedTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        excludedTextView.isVerticallyResizable = true
        excludedTextView.isHorizontallyResizable = false
        excludedTextView.autoresizingMask = [.width]
        excludedTextView.textContainer?.containerSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        excludedTextView.textContainer?.widthTracksTextView = true

        let applyExcludedButton = NSButton(title: "Apply Excluded Apps", target: self, action: #selector(applyExcludedApps))

        let accessibilityButton = NSButton(title: "Open Accessibility Settings", target: self, action: #selector(openAccessibilitySettings))
        let screenRecordingButton = NSButton(title: "Open Screen Recording Settings", target: self, action: #selector(openScreenRecordingSettings))

        // One tab per kind of effect: its picker, then the picked effect's
        // own adjustments (duration included) underneath.
        let tabs = NSTabView()
        tabs.addTabViewItem(effectTab("Close", picker: closePopup, settings: closeSettings))
        tabs.addTabViewItem(effectTab("Open", picker: openPopup, settings: openSettings))
        shiverButton.target = self
        shiverButton.action = #selector(tryShiver)
        shiverButton.controlSize = .small
        shiverButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        adjustSettings.accessory = shiverButton
        tabs.addTabViewItem(effectTab("Adjust", picker: adjustPopup, settings: adjustSettings))
        tabs.addTabViewItem(effectTab("Focus", picker: focusPopup, settings: focusSettings))
        tabs.translatesAutoresizingMaskIntoConstraints = false
        tabs.widthAnchor.constraint(equalToConstant: 420).isActive = true
        tabs.heightAnchor.constraint(equalToConstant: 340).isActive = true

        let stack = NSStackView(views: [
            enabledCheckbox,
            tabs,
            sectionHeader("Excluded Apps (one bundle ID per line, e.g. com.apple.Terminal)"),
            excludedScroll,
            applyExcludedButton,
            sectionHeader("Permissions"),
            labeled("Accessibility", accessibilityStatusLabel),
            accessibilityButton,
            labeled("Screen Recording", screenRecordingStatusLabel),
            screenRecordingButton
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

        contentView.addSubview(stack)
        // Pin all four edges (not just top/leading/trailing) so the stack
        // is sized *by* the window's content area instead of dictating it —
        // otherwise, once `.resizable` is in the style mask (needed for the
        // zoom/maximize button to be clickable), AppKit auto-grows the
        // window to the stack's full intrinsic content height on first
        // layout, which is much taller than intended.
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
        ])
        excludedScroll.translatesAutoresizingMaskIntoConstraints = false
        excludedScroll.widthAnchor.constraint(equalToConstant: 420).isActive = true
        window?.setContentSize(NSSize(width: 460, height: 720))
    }

    private func effectTab(_ title: String, picker: NSPopUpButton, settings: EffectSettingsView) -> NSTabViewItem {
        let pickerLabel = NSTextField(labelWithString: "Effect")
        pickerLabel.alignment = .right
        pickerLabel.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let pickerRow = NSStackView(views: [pickerLabel, picker])
        pickerRow.spacing = 8
        pickerRow.alignment = .firstBaseline

        let content = NSStackView(views: [pickerRow, settings])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 14
        content.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            content.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
        ])

        let item = NSTabViewItem(identifier: title)
        item.label = title
        item.view = container
        return item
    }

    private func reloadFromSettings() {
        enabledCheckbox.state = settings.isEnabled ? .on : .off
        closePopup.selectItem(at: CloseEffect.menuOrder.firstIndex(of: settings.closeEffect) ?? 0)
        openPopup.selectItem(at: OpenEffect.menuOrder.firstIndex(of: settings.openEffect) ?? 0)
        adjustPopup.selectItem(at: AdjustEffect.menuOrder.firstIndex(of: settings.adjustEffect) ?? 0)
        closeSettings.show(settings.closeEffect)
        openSettings.show(settings.openEffect)
        adjustSettings.show(settings.adjustEffect)
        shiverButton.isHidden = settings.adjustEffect != .wobbly
        focusPopup.selectItem(at: FocusEffect.menuOrder.firstIndex(of: settings.focusEffect) ?? 0)
        focusSettings.show(settings.focusEffect)
        excludedTextView.string = settings.excludedBundleIDs.sorted().joined(separator: "\n")
        accessibilityStatusLabel.stringValue = PermissionsManager.isAccessibilityTrusted ? "Granted" : "Not granted"
        screenRecordingStatusLabel.stringValue = CGPreflightScreenCaptureAccess() ? "Granted" : "Not granted"
    }

    override func showWindow(_ sender: Any?) {
        reloadFromSettings()
        let alreadyVisible = window?.isVisible ?? false
        guard settings.isEnabled, !alreadyVisible, let window else {
            super.showWindow(sender)
            return
        }

        // Capture the window just off every display — an alpha-0 window
        // captures as blank, and it mustn't be seen before the effect — then
        // put it back invisible and reveal it the instant the effect
        // finishes. No Accessibility or Screen Recording permission needed
        // since this is our own window.
        let onScreenFrame = window.frame
        window.alphaValue = 0
        super.showWindow(sender)
        window.setFrameOrigin(NSPoint(x: 1_000_000, y: 1_000_000))
        window.alphaValue = 1
        Task { @MainActor [weak self] in
            let image = await captureOwnWindow(window)
            window.alphaValue = 0
            window.setFrame(onScreenFrame, display: false)
            guard let self, let image else {
                window.alphaValue = 1
                return
            }
            EffectPlayer.playOpen(self.settings.openEffect, image: image, frame: window.frame,
                                  onComplete: {
                                      window.alphaValue = 1
                                      // Wobbly's Map Effect, once the window is really up.
                                      (window as? WobblyWindow)?.didMap()
                                  })
        }
    }

    /// Choices made from the menu bar while this window was open show up
    /// as soon as it's back in front.
    func windowDidBecomeKey(_ notification: Notification) {
        reloadFromSettings()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !isClosingForReal else { return true }
        guard settings.isEnabled, let window = window else { return true }
        guard !isCapturingForClose else { return false }

        isCapturingForClose = true
        Task { @MainActor [weak self] in
            let image = await captureOwnWindow(window)
            guard let self else { return }
            self.isCapturingForClose = false
            guard let image else {
                self.closeForReal()
                return
            }
            // The effect plays on its own copy of the window, so the window
            // is really closed the moment the effect covers it, not when the
            // effect ends. Particle effects (Burn (Compiz), Bonanza) can
            // linger for seconds with a long particle life; closing only
            // then used to shut the window again if it had been reopened in
            // the meantime.
            EffectPlayer.playClose(self.settings.closeEffect, image: image, frame: window.frame,
                                   onReady: { [weak self] in
                                       window.orderOut(nil)
                                       self?.closeForReal()
                                   })
        }
        return false
    }

    private func closeForReal() {
        isClosingForReal = true
        window?.close()
        isClosingForReal = false
    }

    @objc private func enabledChanged() {
        settings.isEnabled = enabledCheckbox.state == .on
    }

    @objc private func closeEffectChanged() {
        settings.closeEffect = CloseEffect.menuOrder[closePopup.indexOfSelectedItem]
        closeSettings.show(settings.closeEffect)
    }

    @objc private func adjustEffectChanged() {
        settings.adjustEffect = AdjustEffect.menuOrder[adjustPopup.indexOfSelectedItem]
        adjustSettings.show(settings.adjustEffect)
        shiverButton.isHidden = settings.adjustEffect != .wobbly
    }

    @objc private func tryShiver() {
        (window as? WobblyWindow)?.shiver()
    }

    @objc private func focusEffectChanged() {
        settings.focusEffect = FocusEffect.menuOrder[focusPopup.indexOfSelectedItem]
        focusSettings.show(settings.focusEffect)
    }

    @objc private func openEffectChanged() {
        settings.openEffect = OpenEffect.menuOrder[openPopup.indexOfSelectedItem]
        openSettings.show(settings.openEffect)
    }

    @objc private func applyExcludedApps() {
        let lines = excludedTextView.string
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        settings.excludedBundleIDs = Set(lines)
    }

    @objc private func openAccessibilitySettings() {
        PermissionsManager.openAccessibilitySettings()
    }

    @objc private func openScreenRecordingSettings() {
        PermissionsManager.openScreenRecordingSettings()
    }
}
