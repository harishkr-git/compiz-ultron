import AppKit

/// The About window: version, update check, licence and credits.
final class AboutWindowController: EffectWindowController {
    private let updateButton = NSButton(title: "Check for Updates", target: nil, action: nil)
    private let updateStatus = NSTextField(labelWithString: "")
    private var isChecking = false

    convenience init() {
        let window = WobblyWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 480),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "About Compiz Ultron"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        self.init(window: window)
        window.delegate = self
        buildUI()
        window.center()
    }

    private func buildUI() {
        guard let window, let contentView = window.contentView else { return }
        // Layer-backed from the start, for `captureOwnWindowFrame`.
        contentView.wantsLayer = true

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        icon.widthAnchor.constraint(equalToConstant: 128).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 128).isActive = true

        let name = NSTextField(labelWithString: "Compiz Ultron")
        name.font = .systemFont(ofSize: 24, weight: .bold)
        let version = NSTextField(labelWithString: "Version \(UpdateChecker.currentVersion?.description ?? "unknown")")
        version.textColor = .secondaryLabelColor

        updateButton.bezelStyle = .rounded
        updateButton.target = self
        updateButton.action = #selector(checkForUpdates)
        updateStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        updateStatus.textColor = .secondaryLabelColor
        // A space, so the line keeps its height before there's anything to say.
        updateStatus.stringValue = " "

        let line = NSBox()
        line.boxType = .separator

        let credits = text([
            ("Effects from ", nil),
            ("Burn-My-Windows", "https://github.com/Schneegans/Burn-My-Windows"),
            (" by Simon Schneegans and contributors, ", nil),
            ("Compiz", "https://github.com/compiz-reloaded"),
            (" and its plugin authors, and ", nil),
            ("animationjc", "https://github.com/Eignar17/animationjc-compiz-0.8"),
            (" by Eignar17.", nil)], color: .labelColor)
        let licence = text([
            ("Free software under the GNU General Public License, version 3 or later. "
                + "You may use, change and share it. It comes with absolutely no warranty.", nil)],
            color: .secondaryLabelColor)

        let links = NSStackView(views: [
            smallButton("Licence", #selector(openLicence)),
            smallButton("All Credits", #selector(openCredits)),
            smallButton("Source Code", #selector(openSourceCode))])
        links.spacing = 8

        let stack = NSStackView(views: [icon, name, version, updateButton, updateStatus, line, credits, licence, links])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.setCustomSpacing(4, after: icon)
        stack.setCustomSpacing(2, after: name)
        stack.setCustomSpacing(16, after: version)
        stack.setCustomSpacing(6, after: updateButton)
        stack.setCustomSpacing(16, after: licence)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -32),
            stack.widthAnchor.constraint(equalToConstant: 316),
            line.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        window.setContentSize(contentView.fittingSize)
    }

    /// Small centred text in which some parts are links.
    private func text(_ parts: [(String, String?)], color: NSColor) -> NSTextField {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let string = NSMutableAttributedString()
        for (part, link) in parts {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: color, .paragraphStyle: paragraph]
            if let link { attributes[.link] = URL(string: link) }
            string.append(NSAttributedString(string: part, attributes: attributes))
        }
        let field = NSTextField(wrappingLabelWithString: "")
        // Links in a text field only work with these two on.
        field.allowsEditingTextAttributes = true
        field.isSelectable = true
        field.attributedStringValue = string
        field.preferredMaxLayoutWidth = 316
        return field
    }

    private func smallButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return button
    }

    // MARK: Updates

    @objc func checkForUpdates() {
        guard !isChecking, let current = UpdateChecker.currentVersion else { return }
        isChecking = true
        updateButton.isEnabled = false
        updateStatus.stringValue = "Checking for updates…"
        Task { @MainActor [weak self] in
            let outcome = await UpdateChecker().check(against: current)
            guard let self else { return }
            self.isChecking = false
            self.updateButton.isEnabled = true
            self.show(outcome)
        }
    }

    func show(_ outcome: UpdateChecker.Outcome) {
        updateButton.title = "Check for Updates"
        updateButton.action = #selector(checkForUpdates)
        switch outcome {
        case .upToDate:
            updateStatus.stringValue = "You have the latest version."
        case .available(let version):
            updateStatus.stringValue = "Version \(version) is available."
            updateButton.title = "Get Version \(version)…"
            updateButton.action = #selector(openReleasePage)
        case .noReleases:
            updateStatus.stringValue = "No release has been published yet."
        case .failed:
            updateStatus.stringValue = "Couldn't check with GitHub. Try again later."
        }
        NSAccessibility.post(element: updateStatus, notification: .announcementRequested, userInfo: [
            .announcement: updateStatus.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    @objc private func openReleasePage() {
        NSWorkspace.shared.open(UpdateChecker.releasePage)
    }

    // MARK: Licence and credits

    @objc private func openLicence() { openDocument("LICENSE") }
    @objc private func openCredits() { openDocument("THIRD_PARTY_NOTICES.md") }
    @objc private func openSourceCode() { NSWorkspace.shared.open(UpdateChecker.projectPage) }

    /// Opens the copy inside the app, in TextEdit because neither file has a
    /// type every Mac can open. Without an app bundle (`swift run`) there's
    /// no copy, so the project's page shows it.
    private func openDocument(_ name: String) {
        guard let file = Bundle.main.url(forResource: name, withExtension: nil),
              let textEdit = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            NSWorkspace.shared.open(UpdateChecker.projectPage.appendingPathComponent("blob/main/\(name)"))
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }
}
