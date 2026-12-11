import AppKit

/// The adjustments of one effect: a slider, colour well or pop-up per
/// parameter, plus Reset to Defaults. Rebuilt by `show(_:)` whenever a
/// different effect is picked; every change is saved immediately.
final class EffectSettingsView: NSStackView {
    private let settings = Settings.shared
    private var effect: TunableEffect?
    private var valueLabels: [Int: NSTextField] = [:]
    /// An extra control shown beside Reset to Defaults (e.g. Try Shiver).
    var accessory: NSView?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ effect: TunableEffect) {
        self.effect = effect
        valueLabels = [:]
        arrangedSubviews.forEach { $0.removeFromSuperview() }

        let parameters = effect.parameters
        guard !parameters.isEmpty else {
            let text = effect is FocusEffect ? "No effect when a window becomes active."
                                             : "No adjustments — macOS's own animation is used."
            let note = NSTextField(labelWithString: text)
            note.textColor = .secondaryLabelColor
            addArrangedSubview(note)
            return
        }

        let values = settings.values(for: effect)
        var toggles: [NSButton] = []
        func flushToggles() {
            // Two per row: three side by side overflow the tab.
            for start in stride(from: 0, to: toggles.count, by: 2) {
                addArrangedSubview(toggleRow(Array(toggles[start..<min(start + 2, toggles.count)])))
            }
            toggles = []
        }
        for (index, parameter) in parameters.enumerated() {
            if case .toggle = parameter.kind {
                toggles.append(checkbox(for: parameter, index: index, on: values.isOn(parameter.key)))
                continue
            }
            flushToggles()
            addArrangedSubview(row(for: parameter, index: index, value: values.values(parameter.key)))
        }
        flushToggles()

        let reset = NSButton(title: "Reset to Defaults", target: self, action: #selector(resetToDefaults))
        reset.controlSize = .small
        reset.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let resetRow = NSStackView(views: [spacer(), reset] + (accessory.map { [$0] } ?? []))
        addArrangedSubview(resetRow)
    }

    private func row(for parameter: EffectParameter, index: Int, value: [Double]) -> NSStackView {
        let label = NSTextField(labelWithString: parameter.title)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let control: NSView
        switch parameter.kind {
        case let .slider(range, format):
            let slider = NSSlider(value: value[0], minValue: range.lowerBound, maxValue: range.upperBound,
                                  target: self, action: #selector(sliderChanged(_:)))
            slider.tag = index
            slider.isContinuous = true
            slider.widthAnchor.constraint(equalToConstant: 170).isActive = true
            let valueLabel = NSTextField(labelWithString: String(format: format, value[0]))
            valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            valueLabels[index] = valueLabel
            let pair = NSStackView(views: [slider, valueLabel])
            pair.spacing = 8
            control = pair
        case .color:
            let well = NSColorWell(style: .minimal)
            well.color = NSColor(srgbRed: value[0], green: value[1], blue: value[2], alpha: 1)
            well.tag = index
            well.target = self
            well.action = #selector(colorChanged(_:))
            well.widthAnchor.constraint(equalToConstant: 44).isActive = true
            well.heightAnchor.constraint(equalToConstant: 22).isActive = true
            control = well
        case let .choice(options):
            let popup = NSPopUpButton()
            popup.addItems(withTitles: options)
            popup.selectItem(at: Int(value[0]))
            popup.tag = index
            popup.target = self
            popup.action = #selector(choiceChanged(_:))
            control = popup
        case .toggle:
            // Toggles are laid out by `show(_:)` as checkboxes in a shared row.
            control = checkbox(for: parameter, index: index, on: value[0] >= 0.5)
        }

        let row = NSStackView(views: [label, control])
        row.spacing = 8
        row.alignment = .centerY
        return row
    }

    private func checkbox(for parameter: EffectParameter, index: Int, on: Bool) -> NSButton {
        let box = NSButton(checkboxWithTitle: parameter.title, target: self, action: #selector(toggleChanged(_:)))
        box.state = on ? .on : .off
        box.tag = index
        return box
    }

    /// On/off options side by side, lined up with the other controls.
    private func toggleRow(_ boxes: [NSButton]) -> NSStackView {
        let row = NSStackView(views: [spacer()] + boxes)
        row.spacing = 8
        row.alignment = .centerY
        return row
    }

    private func spacer() -> NSView {
        let view = NSView()
        view.widthAnchor.constraint(equalToConstant: 110 + 8).isActive = true
        return view
    }

    private func parameter(_ index: Int) -> EffectParameter? {
        guard let effect, effect.parameters.indices.contains(index) else { return nil }
        return effect.parameters[index]
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let effect, let parameter = parameter(sender.tag),
              case let .slider(_, format) = parameter.kind else { return }
        settings.setValue([sender.doubleValue], for: parameter.key, of: effect)
        valueLabels[sender.tag]?.stringValue = String(format: format, sender.doubleValue)
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        guard let effect, let parameter = parameter(sender.tag),
              let color = sender.color.usingColorSpace(.sRGB) else { return }
        settings.setValue([color.redComponent, color.greenComponent, color.blueComponent],
                          for: parameter.key, of: effect)
    }

    @objc private func toggleChanged(_ sender: NSButton) {
        guard let effect, let parameter = parameter(sender.tag) else { return }
        settings.setValue([sender.state == .on ? 1 : 0], for: parameter.key, of: effect)
    }

    @objc private func choiceChanged(_ sender: NSPopUpButton) {
        guard let effect, let parameter = parameter(sender.tag) else { return }
        settings.setValue([Double(sender.indexOfSelectedItem)], for: parameter.key, of: effect)
    }

    @objc private func resetToDefaults() {
        guard let effect else { return }
        settings.resetValues(of: effect)
        show(effect)
    }
}
