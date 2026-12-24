import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct AdviceMonitorTests {
    final class Box { var now: Date; var sent: [Recommendation] = []; var opened: [AdviceMonitor.Target] = []; init(_ now: Date) { self.now = now } }
    static let calendar = LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Kyiv")!)
    static func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// One goal without progress for 30 days, with an open task.
    func fixture(at now: Date = date(24, 10), advice: Bool = true) throws -> (TaskStore, Box, UserDefaults, () -> AdviceMonitor) {
        let repository = MemoryRepository(), box = Box(now), old = Self.date(24, 10) - 30 * 86_400
        let goal = Goal(id: UUID(), title: "Kotlin", successCriteria: "Done", createdAt: old, updatedAt: old)
        if advice {
            let task = TodoItem(id: UUID(), title: "Read", createdAt: old, updatedAt: old, completedAt: nil, goalID: goal.id)
            try repository.commit(TaskSnapshot(tasks: [task], goals: [goal]))
        }
        let store = TaskStore(service: TaskService(repository: repository, now: { box.now }))
        store.calendarChanged(now: now, calendar: Self.calendar)
        let defaults = try #require(UserDefaults(suiteName: "AdviceMonitorTests-\(UUID())"))
        return (store, box, defaults, {
            let monitor = AdviceMonitor(store: store, defaults: defaults, now: { box.now }, calendar: { Self.calendar }, send: { box.sent.append($0) })
            monitor.open = { box.opened.append($0) }
            return monitor
        })
    }

    func use(_ monitor: AdviceMonitor, _ box: Box, minutes: Double, idle: Double = 0, app: String? = "com.apple.TextEdit", settings: PresenceSettings = PresenceSettings()) {
        for _ in 0..<Int(minutes * 12) {
            box.now += 5
            monitor.observe(PresenceSample(date: box.now, idleSeconds: idle, frontmostBundleID: app), settings: settings)
        }
    }

    @Test func oneNotificationADayAfterTenActiveMinutes() throws {
        let (_, box, _, make) = try fixture(), monitor = make()
        use(monitor, box, minutes: 9.9)
        #expect(box.sent.isEmpty)
        use(monitor, box, minutes: 0.3)
        #expect(box.sent.map(\.kind) == [.stalled])
        use(monitor, box, minutes: 120)
        #expect(box.sent.count == 1)
        // Relaunching on the same day sends nothing more; the next morning does.
        let relaunched = make()
        use(relaunched, box, minutes: 30)
        #expect(box.sent.count == 1)
        box.now = Self.date(25, 9)
        use(relaunched, box, minutes: 11)
        #expect(box.sent.count == 2)
    }

    @Test func notBeforeSixEvenAfterWorkingPastMidnight() throws {
        let (_, box, _, make) = try fixture(at: Self.date(24, 0, 5)), monitor = make()
        use(monitor, box, minutes: 60)
        #expect(box.sent.isEmpty)
        box.now = Self.date(24, 5, 50)
        use(monitor, box, minutes: 9.5)
        #expect(box.sent.isEmpty)
        use(monitor, box, minutes: 1)
        #expect(box.sent.count == 1)
    }

    @Test func idleExcludedAndOwnWindowsDoNotTriggerIt() throws {
        let (_, box, _, make) = try fixture(), monitor = make()
        use(monitor, box, minutes: 30, idle: 90)
        use(monitor, box, minutes: 30, app: "game", settings: PresenceSettings(excludedBundleIDs: ["game"]))
        use(monitor, box, minutes: 30, settings: PresenceSettings(dailyAdvice: false))
        #expect(box.sent.isEmpty)
        use(monitor, box, minutes: 30, app: Bundle.main.bundleIdentifier)
        #expect(box.sent.isEmpty, "the advice is already on Disciplina’s first page")
        use(monitor, box, minutes: 0.1)
        #expect(box.sent.count == 1)
    }

    @Test func withoutAdviceNothingIsSentUntilThereIsSome() throws {
        let (store, box, _, make) = try fixture(advice: false), monitor = make()
        use(monitor, box, minutes: 20)
        #expect(box.sent.isEmpty && monitor.history.notifiedOn == nil)
        let goal = try #require(store.createGoal(title: "Job", criteria: "Offer", targetDay: nil, milestones: ["CV"]))
        use(monitor, box, minutes: 6)
        #expect(box.sent.map(\.action) == [.openGoal(goal)])
    }

    @Test func notificationButtonPlansTheTask() throws {
        let (store, box, _, make) = try fixture(), monitor = make()
        use(monitor, box, minutes: 11)
        monitor.answerNotification(.plan)
        #expect(store.dailyPlan.today.map(\.title) == ["Read"] && box.opened.isEmpty)
        #expect(monitor.history.entries.map(\.used) == [true])
        monitor.answerNotification(.plan)
        #expect(box.opened == [.overview], "a second answer has nothing to plan")
    }

    @Test func clickOrOutdatedAdviceOpensOverview() throws {
        let (store, box, _, make) = try fixture(), monitor = make()
        use(monitor, box, minutes: 11)
        store.setCompleted(id: store.items[0].id, isCompleted: true)
        monitor.answerNotification(.plan)
        monitor.answerNotification(nil)
        #expect(box.opened == [.overview, .overview] && monitor.history.entries.isEmpty)
    }

    @Test func dismissedAdviceStaysHiddenAfterRelaunchUntilShownAgain() throws {
        let (_, _, _, make) = try fixture(), monitor = make()
        let before = try #require(monitor.data()), item = try #require(monitor.current(before).first)
        monitor.dismiss(item)
        let relaunched = make(), data = try #require(relaunched.data())
        #expect(relaunched.current(data).isEmpty)
        relaunched.showHidden()
        #expect(relaunched.current(data) == [item])
    }

    @Test func choicesAreSavedOnTheTask() throws {
        let (store, _, _, make) = try fixture(), monitor = make()
        let task = store.items[0].id, other = try #require(store.createGoal(title: "Other", criteria: "x", targetDay: nil, milestones: []))
        func item(_ kind: Recommendation.Kind, _ action: Recommendation.Action) -> Recommendation { Recommendation(kind: kind, subject: "t", title: "", reason: "", action: action) }
        #expect(!monitor.perform(item(.unlinked, .linkGoal([task]))), "a goal has to be chosen")
        #expect(monitor.perform(item(.unlinked, .linkGoal([task])), goalID: other))
        #expect(monitor.perform(item(.untyped, .setType([task])), type: .leisure))
        #expect(store.items[0].goalID == other && store.items[0].taskType == .leisure)
        #expect(!monitor.perform(item(.leftover, .plan(UUID()))), "a missing task is not planned")
        #expect(monitor.history.entries.count == 2)
    }

    @Test func settingsSavedEarlierTurnTheNotificationOn() throws {
        let old = #"{"idlePauseEnabled":false,"nudgeMinutes":15,"judgeScreen":true}"#
        let settings = try JSONDecoder().decode(PresenceSettings.self, from: Data(old.utf8))
        #expect(settings.dailyAdvice && settings.judgeScreen && !settings.idlePauseEnabled && settings.nudgeMinutes == 15)
    }

    @Test func demoDataIsValidAndShowsEachPart() throws {
        let snapshot = AppDependencies.overviewDemo()
        try snapshot.validate()
        let data = ProgressData(tasks: snapshot.tasks, goals: snapshot.goals, milestones: snapshot.milestones,
                                activity: ActivitySummary(sessions: snapshot.sessions), now: Date(), calendar: AdviceMonitor.weekCalendar())
        #expect(Recommendation.make(data).map(\.kind) == [.behind, .unlinked, .undated])
    }
}
