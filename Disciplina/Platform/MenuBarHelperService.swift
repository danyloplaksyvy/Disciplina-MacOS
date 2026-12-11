import AppKit
import Observation
import ServiceManagement

/// The parts of `SMAppService` the helper service uses, so tests can substitute it.
@MainActor
protocol HelperRegistration: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: HelperRegistration {}

/// Keeps Disciplina's menu bar icon after quitting by running `DisciplinaHelper`,
/// a login item embedded in the app that shows the icon while Disciplina is closed.
@MainActor @Observable
final class MenuBarHelperService {
    static let helperIdentifier = "com.danyloplaksyvy.DisciplinaHelper"
    static let preferenceKey = "keepMenuBarIconAfterQuitting"

    @ObservationIgnored private let registration: HelperRegistration
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let launch: () -> Void
    private(set) var enabled: Bool
    private(set) var status: SMAppService.Status
    private(set) var errorMessage: String?

    init(registration: HelperRegistration = SMAppService.loginItem(identifier: helperIdentifier),
         defaults: UserDefaults = .standard, launch: (() -> Void)? = nil) {
        self.registration = registration
        self.defaults = defaults
        self.launch = launch ?? MenuBarHelperService.launchEmbeddedHelper
        enabled = defaults.object(forKey: Self.preferenceKey) as? Bool ?? true
        status = registration.status
    }

    /// Called once per launch: re-registers and starts the helper when the setting is on.
    func start() {
        if enabled { apply(true) } else { status = registration.status }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.preferenceKey)
        apply(value)
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    private func apply(_ value: Bool) {
        do {
            if value {
                if registration.status != .enabled { try registration.register() }
                launch()
            } else if registration.status != .notRegistered {
                // Unregistering also stops the running helper.
                try registration.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        status = registration.status
    }

    private static func launchEmbeddedHelper() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: helperIdentifier).isEmpty else { return }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/DisciplinaHelper.app")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}
