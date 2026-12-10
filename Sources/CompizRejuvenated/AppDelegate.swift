import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusBarController = StatusBarController()

        let accessibilityGranted = PermissionsManager.ensureAccessibilityPermission()

        Task {
            let screenRecordingGranted = await PermissionsManager.ensureScreenRecordingPermission()
            if accessibilityGranted && screenRecordingGranted {
                WindowWatcher.shared.start()
            } else {
                NSLog("Compiz Rejuvenated: waiting for permissions (accessibility: \(accessibilityGranted), screen recording: \(screenRecordingGranted))")
                // Keep retrying quietly; the user grants these via System
                // Settings while the app is already running.
                self.retryStartUntilPermitted()
            }
        }
    }

    private func retryStartUntilPermitted() {
        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { timer in
            guard PermissionsManager.isAccessibilityTrusted else { return }
            Task {
                guard await PermissionsManager.ensureScreenRecordingPermission() else { return }
                timer.invalidate()
                WindowWatcher.shared.start()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
