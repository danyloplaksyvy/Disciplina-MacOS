import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct PresenceTests {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let task = UUID()

    func sample(_ seconds: Double, idle: Double = 0, app: String? = "com.apple.dt.Xcode", running: UUID? = nil) -> PresenceSample {
        PresenceSample(date: start.addingTimeInterval(seconds), idleSeconds: idle, frontmostBundleID: app, runningTaskID: running)
    }

    /// Feeds one sample every 5 s from `from` up to and including `to`, returning every event.
    func run(_ policy: inout PresencePolicy, from: Double, to: Double, idle: (Double) -> Double = { _ in 0 },
             app: String? = "com.apple.dt.Xcode", running: UUID? = nil) -> [(Double, PresenceEvent)] {
        var events: [(Double, PresenceEvent)] = []
        var t = from
        while t <= to {
            for event in policy.observe(sample(t, idle: idle(t), app: app, running: running)) { events.append((t, event)) }
            t += 5
        }
        return events
    }

    // MARK: Idle pause

    @Test func idlePauseFiresOnceAtThreshold() {
        var policy = PresencePolicy()
        let events = run(&policy, from: 0, to: 600, idle: { $0 }, running: task)
        #expect(events.count == 1)
        #expect(events.first?.0 == 300)
        #expect(events.first?.1 == .idlePause(lastInputAt: start))
        // Once the pause lands the timer is stopped; input coming back is reported once.
        let back = policy.observe(sample(900, idle: 1))
        #expect(back == [.returnedFromIdle])
        #expect(policy.observe(sample(905, idle: 1)).isEmpty)
    }

    @Test func secondsUnitScalesThresholdsAndDetectsReturnByNewInput() {
        var policy = PresencePolicy(settings: PresenceSettings(idlePauseMinutes: 5), unit: 1)
        #expect(policy.observe(sample(0, idle: 4, running: task)).isEmpty)
        #expect(policy.observe(sample(1, idle: 5, running: task)) == [.idlePause(lastInputAt: start.addingTimeInterval(-4))])
        // Still no input: idle keeps growing, even though it is far below a minute.
        #expect(policy.observe(sample(2, idle: 6)).isEmpty)
        #expect(policy.observe(sample(3, idle: 0.2)) == [.returnedFromIdle])
    }

    @Test func returnRightAfterWakeIsNoticed() {
        var policy = PresencePolicy(settings: PresenceSettings(idlePauseMinutes: 5), unit: 1)
        _ = policy.observe(sample(0, idle: 5, running: task))
        policy.reset()
        #expect(policy.observe(sample(100, idle: 0.5)) == [.returnedFromIdle])
    }

    @Test func noIdlePauseInExcludedAppsOrWhenOff() {
        var excluded = PresencePolicy(settings: PresenceSettings(excludedBundleIDs: ["org.videolan.vlc"]))
        #expect(run(&excluded, from: 0, to: 900, idle: { $0 }, app: "org.videolan.vlc", running: task).isEmpty)
        var off = PresencePolicy(settings: PresenceSettings(idlePauseEnabled: false))
        #expect(run(&off, from: 0, to: 900, idle: { $0 }, running: task).isEmpty)
    }

    @Test func noIdlePauseWithoutTimer() {
        var policy = PresencePolicy(settings: PresenceSettings(nudgeEnabled: false))
        #expect(run(&policy, from: 0, to: 900, idle: { $0 }).isEmpty)
    }

    // MARK: Nudge

    @Test func nudgeAfterActiveMinutes() {
        var policy = PresencePolicy()
        let events = run(&policy, from: 0, to: 1200)
        #expect(events.map(\.1) == [.nudge(bundleID: "com.apple.dt.Xcode")])
        #expect(events.first?.0 == 600)
    }

    @Test func longIdleResetsTheStreak() {
        var policy = PresencePolicy()
        // Active 8 min, away 3 min, active again: the count starts over after the break.
        let events = run(&policy, from: 0, to: 1500, idle: { t in (480...660).contains(t) ? t - 480 : 0 })
        #expect(events.map(\.1) == [.nudge(bundleID: "com.apple.dt.Xcode")])
        #expect(events.first!.0 >= 1260)
    }

    @Test func shortPausesDoNotCountButKeepTheStreak() {
        var policy = PresencePolicy()
        // 90 s without input is not "active" but is shorter than the reset.
        let events = run(&policy, from: 0, to: 1200, idle: { t in (300...390).contains(t) ? t - 300 : 0 })
        #expect(events.first.map { $0.0 > 600 && $0.0 < 720 } == true)
    }

    @Test func excludedAppsDoNotCount() {
        var policy = PresencePolicy(settings: PresenceSettings(excludedBundleIDs: ["com.valve.steam"]))
        #expect(run(&policy, from: 0, to: 1800, app: "com.valve.steam").isEmpty)
    }

    @Test func snoozeWaitsThirtyMinutes() {
        var policy = PresencePolicy()
        _ = run(&policy, from: 0, to: 600)
        policy.snooze(at: start.addingTimeInterval(600))
        let events = run(&policy, from: 605, to: 3000)
        #expect(events.count == 1)
        #expect(events.first!.0 >= 600 + PresencePolicy.snoozeInterval)
    }

    @Test func startingATimerClearsTheNudge() {
        var policy = PresencePolicy()
        _ = run(&policy, from: 0, to: 600)
        #expect(policy.nudged)
        #expect(policy.observe(sample(605, running: task)) == [.clearNudge])
        #expect(policy.activeSeconds == 0)
    }

    @Test func turningNudgesOffClearsTheNudge() {
        var policy = PresencePolicy()
        _ = run(&policy, from: 0, to: 600)
        policy.settings.nudgeEnabled = false
        #expect(policy.observe(sample(605)) == [.clearNudge])
    }

    @Test func sleepGapsDoNotCountAsWork() {
        var policy = PresencePolicy()
        _ = policy.observe(sample(0))
        // A 2 hour gap between samples counts for at most one step.
        #expect(policy.observe(sample(7200)).isEmpty)
        #expect(policy.activeSeconds == PresencePolicy.maximumStep)
    }

    @Test func remembersTheTaskTimedInAnApp() {
        var policy = PresencePolicy()
        _ = run(&policy, from: 0, to: 60, running: task)
        #expect(policy.memory.isEmpty)
        _ = run(&policy, from: 65, to: 130, running: task)
        #expect(policy.memory["com.apple.dt.Xcode"] == task)
    }

    @Test func settingsAreClampedAndRoundTrip() throws {
        let defaults = try #require(UserDefaults(suiteName: "PresenceTests-\(UUID())"))
        PresenceSettings(idlePauseMinutes: 0, nudgeMinutes: 500, excludedBundleIDs: ["a", "a", ""]).save(to: defaults)
        let loaded = PresenceSettings.load(from: defaults)
        #expect(loaded.idlePauseMinutes == 1)
        #expect(loaded.nudgeMinutes == 60)
        #expect(loaded.excludedBundleIDs == ["a"])
    }

    // MARK: Suggestion

    @Test func suggestionOrder() {
        func item(_ title: String, status: TaskStatus = .todo, deleted: Bool = false) -> TodoItem {
            TodoItem(id: UUID(), title: title, createdAt: start, updatedAt: start, completedAt: status == .completed ? start : nil,
                     status: status, deletedAt: deleted ? start : nil)
        }
        let remembered = item("Remembered"), planned = item("Planned"), progress = item("Progress", status: .inProgress)
        let done = item("Done", status: .completed), gone = item("Gone", deleted: true)
        let all = [remembered, planned, progress, done, gone]
        func pick(_ memory: [String: UUID], planned plan: [TodoItem] = [planned], progress list: [TodoItem] = [progress]) -> String? {
            NudgeSuggestion.pick(bundleID: "app", memory: memory, items: all, plannedToday: plan, inProgress: list)?.title
        }
        #expect(pick(["app": remembered.id]) == "Remembered")
        #expect(pick(["app": done.id]) == "Planned")
        #expect(pick(["app": gone.id]) == "Planned")
        #expect(pick(["other": remembered.id]) == "Planned")
        #expect(pick([:], planned: []) == "Progress")
        #expect(pick([:], planned: [], progress: []) == nil)
    }

    // MARK: Timer trimming

    func fixture(calendar: Calendar = LocalDay.calendar()) throws -> (MemoryRepository, FakeTime, TimerCoordinator, UUID) {
        let repository = MemoryRepository()
        let clock = FakeTime()
        let service = TaskService(repository: repository, now: { clock.date })
        try service.create(title: "A")
        let timer = TimerCoordinator(repository: repository, sample: clock.sample, calendar: { calendar })
        return (repository, clock, timer, repository.items[0].id)
    }

    @Test func idlePauseEndsAtLastInput() throws {
        let (repo, clock, timer, a) = try fixture()
        try timer.start(taskID: a)
        clock.advance(60); timer.tick()
        let lastInput = clock.date
        clock.advance(300); timer.tick()
        let trim = try #require(try timer.pauseIdle(lastInputAt: lastInput))
        #expect(timer.running == nil)
        #expect(trim.trimmedMilliseconds == 300_000)
        let session = repo.sessions[0]
        #expect(session.endReason == .idle)
        #expect(session.accumulatedMilliseconds == 60_000)
        #expect(session.endedAt == lastInput)
        #expect(session.allocations?.reduce(0) { $0 + $1.milliseconds } == 60_000)
        try repo.snapshot().validate()
        #expect(repo.items[0].status == .inProgress)
    }

    @Test func idleTrimCrossesMidnightAndNeverGoesNegative() throws {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let (repo, clock, timer, a) = try fixture(calendar: utc)
        clock.date = Date(timeIntervalSince1970: 86_400 - 60)
        try timer.start(taskID: a)
        clock.advance(120)
        // Last input 90 s ago: 60 s after midnight and 30 s before it are removed.
        try timer.pauseIdle(lastInputAt: clock.date.addingTimeInterval(-90))
        let allocations = try #require(repo.sessions[0].allocations)
        #expect(allocations.count == 1)
        #expect(allocations[0].day == LocalDay(Date(timeIntervalSince1970: 0), calendar: utc))
        #expect(allocations[0].milliseconds == 30_000)
        try repo.snapshot().validate()

        try timer.start(taskID: a)
        clock.advance(10)
        let trim = try #require(try timer.pauseIdle(lastInputAt: Date(timeIntervalSince1970: 0)))
        #expect(trim.trimmedMilliseconds == 10_000)
        #expect(repo.sessions[1].accumulatedMilliseconds == 0)
        #expect(repo.sessions[1].endedAt == repo.sessions[1].startedAt)
        try repo.snapshot().validate()
    }

    @Test func lastInputInTheFutureTrimsNothing() throws {
        let (repo, clock, timer, a) = try fixture()
        try timer.start(taskID: a); clock.advance(30)
        let trim = try #require(try timer.pauseIdle(lastInputAt: clock.date.addingTimeInterval(10)))
        #expect(trim.trimmedMilliseconds == 0)
        #expect(repo.sessions[0].accumulatedMilliseconds == 30_000)
        #expect(repo.sessions[0].endReason == .idle)
    }

    @Test func keepIdleTimeRestoresTheSession() throws {
        let (repo, clock, timer, a) = try fixture()
        try timer.start(taskID: a); clock.advance(400)
        let trim = try #require(try timer.pauseIdle(lastInputAt: clock.date.addingTimeInterval(-300)))
        try timer.restoreIdle(trim)
        #expect(repo.sessions[0] == trim.before)
        #expect(repo.sessions[0].accumulatedMilliseconds == 400_000)
        #expect(timer.running == nil)
        try repo.snapshot().validate()
    }

    @Test func keepIdleTimeIsRefusedAfterAnEdit() throws {
        let (repo, clock, timer, a) = try fixture()
        try timer.start(taskID: a); clock.advance(400)
        let trim = try #require(try timer.pauseIdle(lastInputAt: clock.date.addingTimeInterval(-300)))
        try timer.editSession(taskID: a, sessionID: trim.after.id, milliseconds: 50_000)
        #expect(throws: SessionEditError.self) { try timer.restoreIdle(trim) }
        #expect(repo.sessions[0].accumulatedMilliseconds == 50_000)
    }

    @Test func idlePauseWithNothingRunningDoesNothing() throws {
        let (repo, _, timer, _) = try fixture()
        #expect(try timer.pauseIdle(lastInputAt: Date()) == nil)
        #expect(repo.sessions.isEmpty)
    }
}
