import AppKit

/// What's inside the menu that drops from the menu bar icon: an on/off
/// switch, the four effect pickers, and the commands.
final class StatusMenuViewController: NSViewController {
    /// Closes the menu; called before anything that opens a window.
    var dismiss: () -> Void = {}
    var openPreferences: () -> Void = {}
    var openAbout: () -> Void = {}
    var checkForUpdates: () -> Void = {}

    private let settings = Settings.shared
    private let enabledSwitch = NSSwitch()
    private let pickers: [EffectPicker]
    private static let width: CGFloat = 272

    init() {
        let settings = settings
        pickers = [
            EffectPicker("Close", CloseEffect.menuOrder, name: \.displayName, settings, \.closeEffect),
            EffectPicker("Open", OpenEffect.menuOrder, name: \.displayName, settings, \.openEffect),
            EffectPicker("Adjust", AdjustEffect.menuOrder, name: \.displayName, settings, \.adjustEffect),
            EffectPicker("Focus", FocusEffect.menuOrder, name: \.displayName, settings, \.focusEffect),
        ]
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let name = NSTextField(labelWithString: "Compiz Ultron")
        name.font = .systemFont(ofSize: 14, weight: .semibold)
        enabledSwitch.target = self
        enabledSwitch.action = #selector(enabledChanged)
        enabledSwitch.setAccessibilityLabel("Enable window effects")
        enabledSwitch.toolTip = "Turn all effects on or off"
        let header = row(icon, name, enabledSwitch)
        header.spacing = 8

        var rows: [NSView] = [header, separator()]
        for picker in pickers {
            let label = NSTextField(labelWithString: picker.title)
            picker.popup.widthAnchor.constraint(equalToConstant: 172).isActive = true
            rows.append(row(label, picker.popup))
        }
        rows.append(separator())
        let commands = NSStackView(views: [
            MenuCommand("Preferences…", key: ",") { [weak self] in self?.dismiss(); self?.openPreferences() },
            MenuCommand("Check for Updates…") { [weak self] in self?.dismiss(); self?.checkForUpdates() },
            MenuCommand("About Compiz Ultron") { [weak self] in self?.dismiss(); self?.openAbout() },
            MenuCommand("Quit Compiz Ultron", key: "q") { NSApp.terminate(nil) }])
        commands.orientation = .vertical
        commands.spacing = 0
        rows.append(commands)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 8, right: 14)
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        for view in rows where view !== commands {
            view.widthAnchor.constraint(equalToConstant: Self.width - 28).isActive = true
        }
        for command in commands.arrangedSubviews {
            // Reaches closer to the edges than the rest, as menu highlights do.
            command.widthAnchor.constraint(equalToConstant: Self.width - 12).isActive = true
        }
        view = stack
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        enabledSwitch.state = settings.isEnabled ? .on : .off
        pickers.forEach { $0.reload() }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    @objc private func enabledChanged() {
        settings.isEnabled = enabledSwitch.state == .on
    }

    /// The first views at the left, the last at the right.
    private func row(_ views: NSView...) -> NSStackView {
        let row = NSStackView()
        row.distribution = .gravityAreas
        for view in views.dropLast() { row.addView(view, in: .leading) }
        row.addView(views[views.count - 1], in: .trailing)
        return row
    }

    private func separator() -> NSBox {
        let line = NSBox()
        line.boxType = .separator
        return line
    }
}

/// A pop-up button tied to one of the effect settings.
private final class EffectPicker: NSObject {
    let title: String
    let popup = NSPopUpButton()
    private let selectedIndex: () -> Int
    private let choose: (Int) -> Void

    init<Effect: Equatable>(_ title: String, _ effects: [Effect], name: (Effect) -> String,
                            _ settings: Settings, _ setting: ReferenceWritableKeyPath<Settings, Effect>) {
        self.title = title
        selectedIndex = { effects.firstIndex(of: settings[keyPath: setting]) ?? 0 }
        choose = { settings[keyPath: setting] = effects[$0] }
        super.init()
        for effect in effects { popup.addItem(withTitle: name(effect)) }
        popup.target = self
        popup.action = #selector(changed)
        popup.setAccessibilityLabel("\(title) effect")
    }

    func reload() { popup.selectItem(at: selectedIndex()) }

    @objc private func changed() { choose(popup.indexOfSelectedItem) }
}

/// A command that looks and highlights like a menu item.
private final class MenuCommand: NSButton {
    private let perform: () -> Void
    private var isHovered = false { didSet { needsDisplay = true } }

    init(_ title: String, key: String = "", perform: @escaping () -> Void) {
        self.perform = perform
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        keyEquivalent = key
        if !key.isEmpty { keyEquivalentModifierMask = .command }
        target = self
        action = #selector(run)
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { perform() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    /// The menu can close under the pointer, which then never "exits".
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = isHovered || isHighlighted
        if highlighted {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        let font = NSFont.menuFont(ofSize: 0)
        func draw(_ text: String, color: NSColor, atRight: Bool) {
            let string = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: highlighted ? NSColor.alternateSelectedControlTextColor : color])
            let size = string.size()
            string.draw(at: NSPoint(x: atRight ? bounds.maxX - 8 - size.width : 8, y: (bounds.height - size.height) / 2))
        }
        draw(title, color: .labelColor, atRight: false)
        if !keyEquivalent.isEmpty { draw("⌘" + keyEquivalent.uppercased(), color: .tertiaryLabelColor, atRight: true) }
    }
}
