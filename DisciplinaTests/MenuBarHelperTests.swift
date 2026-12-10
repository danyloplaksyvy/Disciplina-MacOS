import Foundation
import ServiceManagement
import Testing
@testable import Disciplina

@MainActor final class FakeRegistration: HelperRegistration {
    var status: SMAppService.Status = .notRegistered
    var registrations = 0
    var failure: Error?
    func register() throws {
        if let failure { throw failure }
        registrations += 1; status = .enabled
    }
    func unregister() throws { status = .notRegistered }
}

@Suite @MainActor struct MenuBarHelperTests {
    func defaults() -> UserDefaults {
        let name = "MenuBarHelperTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func enabledByDefaultRegistersAndLaunchesOnStart() {
        let registration = FakeRegistration()
        var launches = 0
        let service = MenuBarHelperService(registration: registration, defaults: defaults(), launch: { launches += 1 })
        #expect(service.enabled)
        service.start()
        #expect(registration.status == .enabled)
        #expect(launches == 1)
        service.start()
        #expect(registration.registrations == 1)
        #expect(launches == 2)
    }

    @Test func turningOffUnregistersAndIsRemembered() {
        let registration = FakeRegistration()
        let store = defaults()
        var launches = 0
        let service = MenuBarHelperService(registration: registration, defaults: store, launch: { launches += 1 })
        service.start()
        service.setEnabled(false)
        #expect(registration.status == .notRegistered)
        let relaunched = MenuBarHelperService(registration: registration, defaults: store, launch: { launches += 1 })
        relaunched.start()
        #expect(!relaunched.enabled)
        #expect(registration.status == .notRegistered)
        #expect(launches == 1)
    }

    @Test func registrationFailureIsReported() {
        let registration = FakeRegistration()
        registration.failure = CocoaError(.featureUnsupported)
        let service = MenuBarHelperService(registration: registration, defaults: defaults(), launch: {})
        service.start()
        #expect(service.errorMessage != nil)
        #expect(service.status == .notRegistered)
    }
}
