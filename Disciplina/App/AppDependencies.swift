import AppKit
import SwiftUI
import ServiceManagement
import Observation

@MainActor @Observable
final class AppDependencies {
    private(set) var store: TaskStore?
    private(set) var startupError: String?
    var dataError: String?
    let login = LoginItemService()
    let menuHelper = MenuBarHelperService()
    let notifications = NotificationService()
    private(set) var presence: PresenceMonitor?
    /// UI tests start on Tasks, which nearly all of them use; `--open-default-page` checks the real first page.
    let route = MainRoute(isTestEnvironment && !ProcessInfo.processInfo.arguments.contains("--open-default-page") ? .tasks : .overview)
    private var testingMode = false
    private var simulatedFailureConsumed = false
    private var persistence: PersistenceController?
    private var location: StoreLocation?
    private var capture: QuickCapturePanel?
    private var hotkeys: HotkeyService?
    private var menuBar: MenuBarCoordinator?
    private let automation = AutomationServer(tools: AutomationTools(store: IntentBridge.store))
    private var mainWindow: NSWindowController?
    private var ticker: Task<Void, Never>?
    private var dayTimer: Timer?
    private var calendarObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var sleepObserver: NSObjectProtocol?
    private var openMain: (() -> Void)?
    private var openSettings: (() -> Void)?
    private var lastAnnouncement: String?
    private var lastDeletionAnnouncementID: UUID?
    var pendingRestore: BackupDocument?
    private var presenceInTests: Bool { ProcessInfo.processInfo.arguments.contains("--enable-presence") }
    var shortcutUnavailable: Bool { !KeyboardShortcuts.isEnabled(for: .quickCapture) || KeyboardShortcuts.getShortcut(for: .quickCapture) == nil }

    /// UI tests pass `--ui-testing`. Xcode-hosted unit tests launch this app with no
    /// arguments (the scheme's TestAction reuses the launch environment), so detect the
    /// XCTest host directly. Either way the app must never open the user's real store.
    static var isTestEnvironment: Bool {
        let process = ProcessInfo.processInfo
        return process.arguments.contains("--ui-testing")
            || process.environment["DISCIPLINA_TESTING"] == "1"
            || process.environment["XCTestConfigurationFilePath"] != nil
    }

    init() {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--verify-migration-copy"), args.indices.contains(index + 1) {
            do {
                let location = try StoreLocation(root: URL(fileURLWithPath: args[index + 1]))
                let persistence = try location.open()
                let state = try SwiftDataTaskRepository(context: persistence.container.mainContext).snapshot()
                try state.validate()
                print("Migration verification passed: \(state.tasks.count) tasks; \(state.sessions.count) sessions")
                exit(EXIT_SUCCESS)
            } catch {
                print("Migration verification failed: \(error.localizedDescription)")
                exit(EXIT_FAILURE)
            }
        }
        #if DEBUG
        if args.contains("--screen-check") { Self.checkScreenReading() }
        #endif
        IntentBridge.dependencies = self
        AppCoordinator.showMain = { [weak self] in self?.showMain() }
        AppCoordinator.startServices = { [weak self] in self?.startServices() }
    }
    #if DEBUG
    /// Reports whether the sandboxed app can read and judge the front window, then quits. Never prints the text.
    private static func checkScreenReading() -> Never {
        print("sandboxed=\(ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil) allowed=\(ScreenReader.isAllowed)")
        guard ScreenReader.isAllowed || ScreenReader.requestAccess() else { print("permission needed"); exit(2) }
        guard let target = ScreenReader.frontWindow() else { print("no front window"); exit(3) }
        print("window found, title length \(target.title.count)")
        let done = DispatchSemaphore(value: 0), start = Date()
        Task.detached {
            do {
                let result = try await ScreenReader.read(target)
                print("text length \(result?.text.count ?? -1) in \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
                if #available(macOS 26, *), let result, JudgeStatus.current == .ready {
                    // Sample tasks: this only shows that reading and judging work together.
                    let tasks = ["Write the monthly report", "Learn Spanish"].map { ActivityCandidate(id: UUID(), title: $0) }
                    let judged = Date(), decision = await ActivityJudge.shared.decide(result, candidates: tasks)
                    print("judged \(decision.choice.kind.rawValue) sure=\(decision.sure) in \(String(format: "%.1f", Date().timeIntervalSince(judged)))s")
                }
            } catch { print("read failed: \(error)") }
            done.signal()
        }
        done.wait()
        exit(EXIT_SUCCESS)
    }
    #endif
    func startServices() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--unregister-menu-helper") {
            try? SMAppService.loginItem(identifier: MenuBarHelperService.helperIdentifier).unregister()
            exit(EXIT_SUCCESS)
        }
        #endif
        load()
        if !testingMode || presenceInTests { notifications.configure() }
        ensureMenu()
        if !testingMode { menuHelper.start() }
        // UI tests use a separate port, so an assistant never reaches a test store by accident.
        automation.start(testing: testingMode)
        if hotkeys == nil && (!testingMode || ProcessInfo.processInfo.arguments.contains("--enable-test-shortcut")) {
            hotkeys = HotkeyService { [weak self] in self?.showCapture() }
        }
    }
    func load() {
        guard store == nil else { return }
        defer { if store == nil, menuBar != nil { updateMenuContent() } }

        do {
            let testing = Self.isTestEnvironment
            testingMode = testing
            if testing && !simulatedFailureConsumed && ProcessInfo.processInfo.arguments.contains("--simulate-storage-failure") {
                simulatedFailureConsumed = true
                throw CocoaError(.fileReadCorruptFile)
            }
            let persistence: PersistenceController
            if testing {
                location = try StoreLocation(root: FileManager.default.temporaryDirectory.appendingPathComponent("Disciplina-ui-\(UUID().uuidString)"))
                persistence = try PersistenceController(inMemory: true)
            }
            else {
                let location = try StoreLocation(); self.location = location
                persistence = try location.open()
            }
            #if DEBUG || SEARCH_PROFILING
            if testing && ProcessInfo.processInfo.arguments.contains("--seed-goals-performance") {
                var snapshot = TaskSnapshot()
                let date = Date(timeIntervalSince1970: 1700000000)
                let dragFixture = ProcessInfo.processInfo.arguments.contains("--seed-drag-performance")
                let today = LocalDay(Date())
                for g in 0..<100 {
                    let goal = Goal(id: UUID(), title: "Performance Goal \(g)", successCriteria: "Verify responsive navigation", createdAt: date, updatedAt: date)
                    snapshot.goals.append(goal)
                    for t in 0..<100 {
                        let task = TodoItem(id: UUID(), title: "Work \(g)-\(t)", createdAt: date, updatedAt: date, completedAt: nil, goalID: goal.id)
                        snapshot.tasks.append(task)
                        if dragFixture && g == 42 && t < 3 { snapshot.appendToPlan(id: task.id, day: today) }
                    }
                }
                try SwiftDataTaskRepository(context: persistence.container.mainContext).commit(snapshot)
            }
            if testing && ProcessInfo.processInfo.arguments.contains("--seed-drag-demo") {
                // A long mixed list: planned today, several creation dates, every status. Taller than the window.
                var snapshot = TaskSnapshot()
                let calendar = LocalDay.calendar()
                let now = Date()
                for d in 0..<8 {
                    let created = calendar.date(byAdding: .day, value: -d, to: now)!.addingTimeInterval(-60)
                    for t in 0..<4 {
                        let status: TaskStatus = t == 0 ? .inProgress : t < 3 ? .todo : .completed
                        let date = created.addingTimeInterval(Double(-t))
                        let task = TodoItem(id: UUID(), title: "Day \(d) task \(t)", createdAt: date, updatedAt: date,
                                            completedAt: status == .completed ? date : nil, status: status)
                        snapshot.tasks.append(task)
                        if d == 0 && (t == 1 || t == 2) { snapshot.appendToPlan(id: task.id, day: LocalDay(now)) }
                    }
                }
                try SwiftDataTaskRepository(context: persistence.container.mainContext).commit(snapshot)
            }
            if testing && ProcessInfo.processInfo.arguments.contains("--seed-overview") {
                try SwiftDataTaskRepository(context: persistence.container.mainContext).commit(Self.overviewDemo())
            }
            if testing && ProcessInfo.processInfo.arguments.contains("--seed-goal-types") {
                try SwiftDataTaskRepository(context: persistence.container.mainContext).commit(Self.goalTypesDemo())
            }
            if testing && ProcessInfo.processInfo.arguments.contains("--seed-trial"), let location {
                let now = Date(), task = try SwiftDataTaskRepository(context: persistence.container.mainContext).snapshot().tasks.first
                func entry(_ minutes: Double, _ app: String, _ title: String, _ choice: ActivityChoice, sure: Bool) -> TrialEntry {
                    TrialEntry(id: UUID(), start: now - minutes * 60, end: now - (minutes - 8) * 60, bundleID: app, windowTitle: title, choice: choice, sure: sure)
                }
                let log = TrialLog(entries: [
                    entry(40, "com.apple.Safari", "Kotlin coroutines explained - YouTube", ActivityChoice(kind: .task, taskID: task?.id, title: task?.title), sure: true),
                    entry(54, "com.apple.dt.Xcode", "Lesson 4 - Coroutines.kt", ActivityChoice(kind: .task, taskID: task?.id, title: task?.title), sure: true),
                    entry(30, "com.apple.Safari", "Funny cats compilation - YouTube", .leisure, sure: true),
                    entry(20, "com.apple.mail", "Lease renewal", ActivityChoice(kind: .newTask, title: "Renew the apartment lease"), sure: false)])
                try JSONEncoder().encode(log).write(to: location.root.appendingPathComponent(ActivityTrial.fileName))
            }
            #endif
            install(persistence, testing: testing)
            #if DEBUG || SEARCH_PROFILING
            if testing && ProcessInfo.processInfo.arguments.contains("--seed-running-timer"),
               let store, let first = store.todo.first { store.start(first.id) }
            #endif
            startupError = nil
        } catch {
            startupError = "Disciplina could not open your task database. Your existing data has not been replaced. \(error.localizedDescription)"
        }
    }
    #if DEBUG || SEARCH_PROFILING
    /// One goal behind, one on pace, one without a date, and work that belongs to no goal.
    static func overviewDemo(now: Date = Date()) -> TaskSnapshot {
        var snapshot = TaskSnapshot()
        let calendar = LocalDay.calendar(), today = LocalDay(now)
        func ago(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now)! }
        func goal(_ title: String, _ criteria: String, created: Int, target: Int?, done: Int, steps: [String], doneAgo: Int) -> UUID {
            let id = UUID()
            snapshot.goals.append(Goal(id: id, title: title, successCriteria: criteria, targetDay: target.map { today.adding($0) }, createdAt: ago(created), updatedAt: ago(created)))
            for (index, step) in steps.enumerated() {
                snapshot.milestones.append(Milestone(id: UUID(), goalID: id, title: step, sortOrder: index, createdAt: ago(created), updatedAt: ago(created), completedAt: index < done ? ago(doneAgo) : nil))
            }
            return id
        }
        func task(_ title: String, goal: UUID?, created: Int, type: TaskType?, minutes: [Int: Int] = [:]) -> UUID {
            let id = UUID()
            snapshot.tasks.append(TodoItem(id: id, title: title, createdAt: ago(created), updatedAt: ago(created), completedAt: nil, goalID: goal, taskType: type))
            for (day, value) in minutes {
                let start = ago(day), session = UUID(), time = Int64(value) * 60_000
                snapshot.sessions.append(WorkSession(id: session, taskID: id, startedAt: start, endedAt: start, accumulatedMilliseconds: time, lastCheckpointAt: start,
                    endReason: .manuallyAdded, origin: .manual, goalIDAtStart: goal,
                    allocations: [DailyAllocation(id: UUID(), sessionID: session, day: LocalDay(start), timeZoneID: calendar.timeZone.identifier, milliseconds: time, provenance: .manual)]))
            }
            return id
        }
        let course = goal("Finish the Kotlin course", "Pass the final exercise", created: 20, target: 20, done: 2,
                          steps: ["Basics", "Functions", "Classes", "Generics", "Coroutines", "Flow", "Testing", "Final project"], doneAgo: 6)
        _ = goal("3000 push-ups this month", "100 a day", created: 18, target: 12, done: 18, steps: (1...30).map { "\($0 * 100)" }, doneAgo: 0)
        _ = goal("Find a new job", "A signed offer", created: 4, target: nil, done: 1, steps: ["Update CV", "Apply to ten companies", "Interviews"], doneAgo: 2)
        _ = task("Read the Generics chapter", goal: course, created: 3, type: .work, minutes: [6: 80, 8: 45])
        let app = task("Side project", goal: nil, created: 2, type: nil, minutes: [0: 95, 1: 60, 2: 30])
        _ = task("Chess", goal: nil, created: 2, type: .leisure, minutes: [1: 25])
        snapshot.appendToPlan(id: app, day: today)
        return snapshot
    }
    /// The overview demo with a one-time and a repeating number, a habit, and a goal with weekly time.
    static func goalTypesDemo(now: Date = Date()) -> TaskSnapshot {
        var snapshot = overviewDemo(now: now)
        let today = LocalDay(now), active = [today.ordinal, today.ordinal - 1, today.ordinal - 2, today.ordinal - 4, today.ordinal - 5, today.ordinal - 6].map(LocalDay.weekday)
        func goal(_ title: String, _ criteria: String, created: Int, target: Int? = nil, measure: GoalMeasure?, weekdays: [Int]? = nil, weekly: Int? = nil, amounts: [Int: Int] = [:]) -> UUID {
            let date = LocalDay.calendar().date(byAdding: .day, value: -created, to: now)!, id = UUID()
            snapshot.goals.append(Goal(id: id, title: title, successCriteria: criteria, targetDay: target.map { today.adding($0) }, createdAt: date, updatedAt: date,
                                       measure: measure, activeDays: weekdays.map { [ActiveDays(from: today, weekdays: $0.sorted())] }, weeklyMinutes: weekly))
            for (day, amount) in amounts.sorted(by: { $0.key < $1.key }) {
                snapshot.goalEntries.append(GoalEntry(id: UUID(), goalID: id, amount: amount, day: today.adding(-day), createdAt: now, updatedAt: now))
            }
            return id
        }
        let pages = goal("Read 1200 pages", "Three books finished", created: 10, target: 20, measure: .number(target: 1200, unit: "pages", start: today.adding(-10)),
                         amounts: [1: 40, 2: 35, 4: 40, 8: 60])
        _ = goal("Run every month", "80 km a month", created: 70, measure: .number(target: 80, unit: "km", period: .monthly, start: today.adding(-70)), amounts: [0: 5, 32: 12, 40: 38, 62: 51])
        _ = goal("Stretch", "Ten minutes, with one rest day", created: 21, measure: .habit(start: today.adding(-21)), weekdays: active, amounts: [1: 1, 2: 1, 4: 1, 5: 1])
        _ = goal("Learn Spanish", "Hold a conversation", created: 40, measure: nil, weekly: 300)
        let date = now.addingTimeInterval(-3600)
        snapshot.tasks.append(TodoItem(id: UUID(), title: "30 pages before bed", createdAt: date, updatedAt: date, completedAt: nil, goalID: pages, taskType: .leisure, goalAmount: 30))
        return snapshot
    }
    #endif
    /// 1.5.0 logged app use and kept it for 14 days. Nothing writes that log any more, so it goes once it is that old.
    static func removeOldUsageLog(in root: URL, now: Date = Date()) {
        let file = root.appendingPathComponent("Disciplina-usage.json")
        guard let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              now.timeIntervalSince(changed) > 14 * 86_400 else { return }
        try? FileManager.default.removeItem(at: file)
    }
    private func install(_ persistence: PersistenceController, testing: Bool = false) {
        ticker?.cancel()
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        let repository = SwiftDataTaskRepository(context: persistence.container.mainContext)
        let store = TaskStore(service: TaskService(repository: repository))
        self.persistence = persistence; self.store = store
        observeAnnouncements(store)
        self.capture?.invalidate()
        let capture = QuickCapturePanel(store: store); self.capture = capture
        if (!testing || ProcessInfo.processInfo.arguments.contains("--enable-test-shortcut")), hotkeys == nil {
            hotkeys = HotkeyService { [weak self] in self?.showCapture() }
        }
        ticker = Task { @MainActor [weak store] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                store?.timer.tick()
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main) { [weak store] _ in
            MainActor.assumeIsolated { store?.timer.timeEnvironmentChanged() }
        }
        AppCoordinator.prepareToQuit = { [weak self, weak store] in
            self?.presence?.trial.stop()
            guard let store else { return true }
            guard store.timer.running != nil || store.timer.failure != nil else { return true }
            if store.unavailable { store.reload(); if store.unavailable { return false } }
            return store.pause(.appQuit)
        }
        presence?.stop()
        // UI tests opt in with `--enable-presence` and keep its settings apart from the real ones.
        let presenceDefaults: UserDefaults
        if testing, let suite = UserDefaults(suiteName: "Disciplina-presence-testing") {
            suite.removePersistentDomain(forName: "Disciplina-presence-testing")
            presenceDefaults = suite
        } else { presenceDefaults = .standard }
        if let root = location?.root { Self.removeOldUsageLog(in: root) }
        let presence = PresenceMonitor(store: store, notifications: notifications, defaults: presenceDefaults,
                                       trial: ActivityTrial(store: store, file: location?.root.appendingPathComponent(ActivityTrial.fileName),
                                                            unit: PresenceMonitor.secondsMode ? 1 : 60))
        presence.openPopover = { [weak self] in self?.menuBar?.open() }
        presence.advice.open = { [weak self] target in
            guard let self else { return }
            switch target {
            case .overview: route.destination = .overview
            case .goal(let id): route.openGoal(id)
            }
            openMain?()
        }
        route.forgetSelection()
        self.presence = presence
        if !testing || presenceInTests { presence.start() }
        observeCalendar()
        store.calendarChanged()
        if menuBar != nil { updateMenuContent() }
    }
    private func observeAnnouncements(_ store: TaskStore) {
        withObservationTracking {
            let feedback = store.deletionFeedback
            let error = store.timer.failure ?? store.errorMessage
            let feedbackID = error == nil ? feedback?.id : nil
            let message = error ?? feedback?.message
            if let message, message != lastAnnouncement || feedbackID != lastDeletionAnnouncementID {
                NSAccessibility.post(element: NSApp!, notification: .announcementRequested,
                                     userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
            lastAnnouncement = message
            lastDeletionAnnouncementID = feedbackID
        } onChange: { [weak self, weak store] in
            Task { @MainActor in
                guard let self, let store, self.store === store else { return }
                self.observeAnnouncements(store)
            }
        }
    }

    func configureMenu(openMain: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.openMain = openMain; self.openSettings = openSettings
    }
    func showMain() {
        if mainWindow == nil {
            let window = TaskWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Disciplina"; window.identifier = NSUserInterfaceItemIdentifier("main")
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 760, height: 400)
            window.collectionBehavior = [.fullScreenPrimary]
            let hosting = NSHostingController(rootView: MainWindowContent(dependencies: self,
                openSettings: { [weak self] in self?.openSettings?() }))
            hosting.sizingOptions = .minSize
            window.contentViewController = hosting
            // NSHostingController initially proposes its minimum size. Apply the
            // intended initial content size after installing it, once per window.
            let available = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1100, height: 700)
            window.setContentSize(NSSize(width: min(1100, available.width), height: min(700, available.height - 40)))
            window.center()
            let controller = NSWindowController(window: window)
            // The window is already positioned within the visible screen. AppKit
            // cascading can otherwise move a new controller below the Dock.
            controller.shouldCascadeWindows = false
            mainWindow = controller
        }
        mainWindow?.showWindow(nil)
        mainWindow?.window?.makeKeyAndOrderFront(nil)
        WindowCoordinator.activate()
    }
    private func ensureMenu() {
        guard menuBar == nil else { return }
        menuBar = MenuBarCoordinator(dependencies: self,
            openMain: { [weak self] in self?.openMain?() }, openSettings: { [weak self] in self?.openSettings?() })
    }
    private func updateMenuContent() {
        menuBar?.setContent(dependencies: self,
            openMain: { [weak self] in self?.openMain?() }, openSettings: { [weak self] in self?.openSettings?() })
    }
    func showCapture() {
        menuBar?.close()
        if let capture { capture.show() } else { openMain?() }
    }
    private func observeCalendar() {
        for (center, observer) in calendarObservers { center.removeObserver(observer) }
        calendarObservers = []
        let events: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didBecomeActiveNotification),
            (.default, .NSSystemTimeZoneDidChange),
            (.default, .NSSystemClockDidChange),
            (.default, NSLocale.currentLocaleDidChangeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)]
        for (center, name) in events {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == .NSSystemTimeZoneDidChange || name == .NSSystemClockDidChange || name == NSWorkspace.didWakeNotification {
                        self?.store?.timer.timeEnvironmentChanged()
                    }
                    self?.calendarEvent()
                }
            }
            calendarObservers.append((center, observer))
        }
        scheduleMidnight()
    }
    private func calendarEvent() { store?.calendarChanged(); scheduleMidnight() }
    private func scheduleMidnight() {
        dayTimer?.invalidate()
        let calendar = LocalDay.calendar()
        guard let next = calendar.dateInterval(of: .day, for: Date())?.end else { return }
        dayTimer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.calendarEvent() }
        }
        if let dayTimer { RunLoop.main.add(dayTimer, forMode: .common) }
    }
    func showBackups() {
        if let root = location?.root { NSWorkspace.shared.open(root) }
    }
    func exportData() {
        guard let store else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Disciplina-backup.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let state = try store.service.repository.snapshot(); try state.validate()
            try BackupDocument(snapshot: state).encode().write(to: url, options: .atomic)
            dataError = nil
        } catch { dataError = error.localizedDescription }
    }
    func chooseRestore() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let document = try BackupDocument.decode(Data(contentsOf: url))
            _ = try document.validatedSnapshot()
            pendingRestore = document; dataError = nil
        } catch { dataError = error.localizedDescription }
    }
    func restoreData() {
        guard let document = pendingRestore else { return }
        pendingRestore = nil
        do {
            var snapshot = try document.validatedSnapshot(); snapshot.closeInterrupted()
            if let store, !store.pause() { throw DataError.timerUnavailable }
            let location = try self.location ?? StoreLocation(); self.location = location
            let replacement = try location.restore(snapshot, currentURL: persistence?.url)
            NSApp.windows.forEach { $0.undoManager?.removeAllActions() }
            install(replacement, testing: testingMode); startupError = nil; dataError = nil
        } catch { dataError = "Restore did not replace your current data. \(error.localizedDescription)" }
    }
}

import KeyboardShortcuts
import UniformTypeIdentifiers

private struct MainWindowContent: View {
    let dependencies: AppDependencies
    let openSettings: () -> Void
    var body: some View {
        Group {
            if let store = dependencies.store, let presence = dependencies.presence {
                MainNavigationView(store: store, presence: presence, route: dependencies.route, openSettings: openSettings).id(ObjectIdentifier(store))
            } else { StartupFailureView(dependencies: dependencies) }
        }
    }
}
