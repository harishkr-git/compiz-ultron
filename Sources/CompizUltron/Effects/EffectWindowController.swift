import AppKit

/// Shows and closes one of Compiz Ultron's own windows with the chosen open
/// and close effects. `WindowWatcher` leaves the app's own windows alone, so
/// Preferences and About get their effects from here.
class EffectWindowController: NSWindowController, NSWindowDelegate {
    private var isClosingForReal = false
    private var isCapturingForClose = false

    override func showWindow(_ sender: Any?) {
        let alreadyVisible = window?.isVisible ?? false
        guard Settings.shared.isEnabled, !alreadyVisible, let window else {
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
        Task { @MainActor in
            let image = await captureOwnWindow(window)
            window.alphaValue = 0
            window.setFrame(onScreenFrame, display: false)
            guard let image else {
                window.alphaValue = 1
                return
            }
            EffectPlayer.playOpen(Settings.shared.openEffect, image: image, frame: window.frame,
                                  onComplete: {
                                      window.alphaValue = 1
                                      // Wobbly's Map Effect, once the window is really up.
                                      (window as? WobblyWindow)?.didMap()
                                  })
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !isClosingForReal else { return true }
        guard Settings.shared.isEnabled, let window = window else { return true }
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
            EffectPlayer.playClose(Settings.shared.closeEffect, image: image, frame: window.frame,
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
}
