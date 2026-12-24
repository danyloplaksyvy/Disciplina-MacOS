import AppKit
import CoreGraphics
import Observation

/// Watches keyboard/mouse idleness and the frontmost app to pause idle timers and suggest starting one.
/// It reads only seconds since the last input and the frontmost app's bundle identifier. It remembers which task
/// was last timed in each app, and `UntrackedTime` logs the apps used while no timer runs.
@MainActor @Observable
final class PresenceMonitor {
    struct Nudge: Equatable {
        let taskID: UUID?
        let bundleID: String?
    }

    static let memoryKey = "presenceAppMemory"
    /// Debug builds launched with `--presence-seconds` treat every settings minute as one second.
    static var secondsMode: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--presence-seconds")
        #else
        false
        #endif
    }

    private(set) var settings: PresenceSettings
    /// A reminder to start a timer is showing.
    private(set) var nudge: Nudge?
    /// The timer was paused for idleness and the person has not chosen Resume or Keep yet.
    private(set) var idle: IdleTrim?
    /// App use without a timer, to review and assign.
    let untracked: UntrackedTime

    @ObservationIgnored private var policy: PresencePolicy
    @ObservationIgnored private weak var store: TaskStore?
    @ObservationIgnored private let notifications: NotificationService
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let idleSeconds: () -> Double
    @ObservationIgnored private let frontmost: () -> String?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let interval: Duration
    /// "min", or "s" in seconds mode, for the settings labels.
    let unitName: String
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    /// When the Mac last woke. Idle time is counted from here at most, so a night of sleep
    /// with the timer running never trims the work done before it.
    @ObservationIgnored private var wokeAt: Date?
    @ObservationIgnored var openPopover: (() -> Void)?

    init(store: TaskStore, notifications: NotificationService, defaults: UserDefaults = .standard,
         idleSeconds: @escaping () -> Double = PresenceMonitor.systemIdleSeconds,
         frontmost: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
         now: @escaping () -> Date = Date.init, secondsMode: Bool = PresenceMonitor.secondsMode, usageFile: URL? = nil) {
        untracked = UntrackedTime(file: usageFile, unit: secondsMode ? 1 : 60)
        self.store = store
        self.now = now
        interval = secondsMode ? .seconds(1) : .seconds(5)
        unitName = secondsMode ? "s" : "min"
        self.notifications = notifications
        self.defaults = defaults
        self.idleSeconds = idleSeconds
        self.frontmost = frontmost
        let settings = PresenceSettings.load(from: defaults)
        self.settings = settings
        let stored = defaults.dictionary(forKey: Self.memoryKey) as? [String: String] ?? [:]
        policy = PresencePolicy(settings: settings, memory: stored.compactMapValues(UUID.init(uuidString:)),
                                unit: secondsMode ? 1 : 60)
    }

    nonisolated static func systemIdleSeconds() -> Double {
        // kCGAnyInputEventType: keyboard, mouse, trackpad and tablet input. Allowed in the sandbox.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    func start() {
        guard loop == nil else { return }
        notifications.onAction = { [weak self] kind, action in self?.notificationAction(kind, action) }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.sample()
                guard let interval = self?.interval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stop() {
        loop?.cancel(); loop = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        untracked.flush()
        clearNudge()
        clearIdle()
    }

    func wake() {
        wokeAt = now()
        policy.reset()
        untracked.wake()
    }

    func update(_ value: PresenceSettings) {
        let value = value.normalized
        guard value != settings else { return }
        settings = value
        value.save(to: defaults)
        policy.settings = value
        sample()
    }

    // MARK: Sampling

    func sample() {
        guard let store, !store.unavailable else { return }
        let running = store.timer.runningTaskID
        if running != nil, idle != nil { clearIdle() }
        let memory = policy.memory
        let date = now()
        var idle = idleSeconds()
        if let wokeAt { idle = min(idle, max(0, date.timeIntervalSince(wokeAt))) }
        let sample = PresenceSample(date: date, idleSeconds: idle, frontmostBundleID: frontmost(), runningTaskID: running)
        untracked.observe(sample, settings: settings)
        let events = policy.observe(sample)
        for event in events { handle(event, store: store) }
        if policy.memory != memory { saveMemory() }
        // The suggested task may have been completed or deleted meanwhile.
        if let nudge, let id = nudge.taskID, !store.items.contains(where: { $0.id == id && !$0.isCompleted }) {
            showNudge(bundleID: nudge.bundleID, store: store)
        }
    }

    private func handle(_ event: PresenceEvent, store: TaskStore) {
        #if DEBUG
        if unitName == "s" { print("[presence] \(now().formatted(date: .omitted, time: .standard)) \(event)"); fflush(stdout) }
        #endif
        switch event {
        case .idlePause(let lastInputAt):
            guard let trim = store.pauseIdle(lastInputAt: lastInputAt) else { return }
            idle = trim
        case .returnedFromIdle:
            guard let idle else { return }
            notifications.post(.idle, title: "Timer paused while you were away",
                               body: "Paused “\(title(idle.taskID, store: store))” after \(settings.idlePauseMinutes) \(unitName) without activity. The idle time wasn’t counted.")
        case .nudge(let bundleID):
            // The idle banner already offers Resume, so a second reminder would only repeat it.
            // Hold it back without a snooze, so it can still come once the banner is answered.
            if idle != nil { policy.retractNudge(); return }
            showNudge(bundleID: bundleID, store: store)
            let body = nudge?.taskID.map { "Start timing “\(title($0, store: store))”?" } ?? "No timer is running. Start one for what you’re doing?"
            notifications.post(.nudge, title: "Working without a timer?", body: body)
        case .clearNudge:
            clearNudge()
        }
    }

    private func showNudge(bundleID: String?, store: TaskStore) {
        let task = NudgeSuggestion.pick(bundleID: bundleID, memory: policy.memory, items: store.items,
                                        plannedToday: store.dailyPlan.today, inProgress: store.inProgress)
        nudge = Nudge(taskID: task?.id, bundleID: bundleID)
    }

    private func title(_ id: UUID, store: TaskStore) -> String {
        store.items.first { $0.id == id }?.title ?? "your task"
    }

    private func saveMemory() { defaults.set(policy.memory.mapValues(\.uuidString), forKey: Self.memoryKey) }

    // MARK: Untracked time

    func untrackedBlocks(on day: LocalDay) -> [UntrackedBlock] {
        guard let store else { return [] }
        return untracked.blocks(on: day, store: store, settings: settings)
    }

    func suggestion(for block: UntrackedBlock) -> TodoItem? {
        guard let store else { return nil }
        return NudgeSuggestion.pick(bundleID: block.apps.first?.bundleID, memory: policy.memory, items: store.items,
                                    plannedToday: store.dailyPlan.today, inProgress: store.inProgress)
    }

    /// Records the block on the task and remembers the choice for the block's main app.
    @discardableResult func assign(_ block: UntrackedBlock, to taskID: UUID) -> Bool {
        guard let store, store.addDetected(taskID: taskID, block: block) else { return false }
        if let app = block.apps.first {
            policy.learn(app: app.bundleID, task: taskID)
            saveMemory()
        }
        return true
    }

    // MARK: Actions

    func startSuggested() {
        guard let id = nudge?.taskID, let store, store.start(id) else { openPopover?(); return }
        clearNudge()
    }

    func notNow() {
        policy.snooze(at: now())
        clearNudge()
    }

    func resumeIdle() {
        guard let idle, let store, store.start(idle.taskID) else { return }
        clearIdle()
    }

    func keepIdleTime() {
        guard let idle, let store, store.restoreIdle(idle) else { return }
        clearIdle()
    }

    func dismissIdle() { clearIdle() }

    private func clearNudge() {
        nudge = nil
        notifications.remove(.nudge)
    }

    private func clearIdle() {
        idle = nil
        notifications.remove(.idle)
    }

    private func notificationAction(_ kind: NotificationService.Kind, _ action: NotificationService.Action?) {
        switch (kind, action) {
        case (.nudge, .start): startSuggested()
        case (.nudge, .notNow): notNow()
        case (.idle, .resume): resumeIdle()
        case (.idle, .keep): keepIdleTime()
        default: openPopover?()
        }
    }
}
