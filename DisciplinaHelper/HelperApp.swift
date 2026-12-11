import AppKit

/// Keeps Disciplina's icon in the menu bar while Disciplina itself is not running.
/// Disciplina registers this agent as a login item and starts it; it shows its icon only
/// after Disciplina quits, so the two icons never appear together.
@MainActor
final class HelperDelegate: NSObject, NSApplicationDelegate {
    static let mainBundleIdentifier = "com.danyloplaksyvy.Disciplina"
    private var item: NSStatusItem?

    /// Disciplina.app/Contents/Library/LoginItems/DisciplinaHelper.app
    private var mainApplicationURL: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private var mainIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.mainBundleIdentifier).isEmpty
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(applicationsChanged(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationsChanged(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        refresh()
    }

    @objc private func applicationsChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == Self.mainBundleIdentifier else { return }
        refresh()
    }

    private func refresh() {
        if mainIsRunning { removeItem() } else { showItem() }
    }

    private func showItem() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Disciplina")
        item.button?.toolTip = "Disciplina is not running"
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Disciplina", action: #selector(openMain), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide Icon Until Next Launch", action: #selector(quit), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        item.menu = menu
        self.item = item
    }

    private func removeItem() {
        guard let item else { return }
        NSStatusBar.system.removeStatusItem(item)
        self.item = nil
    }

    @objc private func openMain() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: mainApplicationURL, configuration: configuration) { _, error in
            guard let error else { return }
            Task { @MainActor in
                let alert = NSAlert(error: error)
                alert.messageText = "Disciplina could not be opened"
                alert.runModal()
            }
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

@main
enum HelperMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = HelperDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
