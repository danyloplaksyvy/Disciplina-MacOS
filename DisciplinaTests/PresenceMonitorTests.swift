import Foundation
import Testing
@testable import Disciplina

/// Runs the monitor against a real store and timer in seconds mode, with a fake clock and idle reading.
@Suite @MainActor struct PresenceMonitorTests {
    final class Input {
        var idle: Double = 0
    }

    func fixture() throws -> (MemoryRepository, FakeTime, TaskStore, PresenceMonitor, Input, UUID) {
        let repository = MemoryRepository()
        let clock = FakeTime()
        let service = TaskService(repository: repository, now: { clock.date })
        try service.create(title: "Write report")
        let timer = TimerCoordinator(repository: repository, sample: clock.sample)
        let store = TaskStore(service: service, timer: timer)
        let input = Input()
        let defaults = try #require(UserDefaults(suiteName: "PresenceMonitorTests-\(UUID())"))
        let monitor = PresenceMonitor(store: store, notifications: NotificationService(), defaults: defaults,
                                      idleSeconds: { input.idle }, frontmost: { "com.apple.TextEdit" },
                                      now: { clock.date }, secondsMode: true)
        return (repository, clock, store, monitor, input, repository.items[0].id)
    }

    /// Advances one second per sample. `idle` gives the idle reading for each second.
    func run(_ seconds: Int, _ clock: FakeTime, _ store: TaskStore, _ monitor: PresenceMonitor, _ input: Input, idle: (Int) -> Double) {
        for second in 1...seconds {
            clock.advance(1); input.idle = idle(second)
            store.timer.tick()
            monitor.sample()
        }
    }

    @Test func idlePauseThenKeepIdleTime() throws {
        let (repo, clock, store, monitor, input, task) = try fixture()
        monitor.update(PresenceSettings(idlePauseMinutes: 5, nudgeEnabled: false))
        #expect(store.start(task))
        // Active for 3 s, then hands off the keyboard.
        run(3, clock, store, monitor, input) { _ in 0 }
        run(4, clock, store, monitor, input) { Double($0) }
        #expect(store.timer.running != nil)
        run(1, clock, store, monitor, input) { _ in 5 }
        #expect(store.timer.running == nil)
        let trim = try #require(monitor.idle)
        #expect(trim.trimmedMilliseconds == 5000)
        #expect(repo.sessions[0].endReason == .idle)
        #expect(repo.sessions[0].accumulatedMilliseconds == 3000)

        // Coming back keeps the banner until a choice is made; Keep puts the 5 s back.
        run(1, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.idle != nil)
        monitor.keepIdleTime()
        #expect(monitor.idle == nil)
        #expect(repo.sessions[0].accumulatedMilliseconds == 8000)
        #expect(store.timer.running == nil)
    }

    @Test func idlePauseThenResume() throws {
        let (repo, clock, store, monitor, input, task) = try fixture()
        monitor.update(PresenceSettings(idlePauseMinutes: 2, nudgeEnabled: false))
        #expect(store.start(task))
        run(3, clock, store, monitor, input) { Double($0) }
        #expect(monitor.idle != nil)
        monitor.resumeIdle()
        #expect(store.timer.runningTaskID == task)
        #expect(monitor.idle == nil)
        #expect(repo.sessions.count == 2)
    }

    @Test func reminderSuggestsAndStartsTheTask() throws {
        let (_, clock, store, monitor, input, task) = try fixture()
        monitor.update(PresenceSettings(idlePauseEnabled: false, nudgeMinutes: 5))
        #expect(store.planToday(task))
        run(4, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge == nil)
        run(1, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge == PresenceMonitor.Nudge(taskID: task, bundleID: "com.apple.TextEdit"))
        monitor.startSuggested()
        #expect(store.timer.runningTaskID == task)
        #expect(monitor.nudge == nil)
    }

    @Test func reminderWaitsForTheIdleBannerWithoutSnoozing() throws {
        let (_, clock, store, monitor, input, task) = try fixture()
        monitor.update(PresenceSettings(idlePauseMinutes: 2, nudgeMinutes: 5))
        #expect(store.start(task))
        run(2, clock, store, monitor, input) { Double($0) }
        #expect(monitor.idle != nil)
        // Back at the keyboard but the idle banner is unanswered: no reminder on top of it.
        run(8, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge == nil)
        monitor.dismissIdle()
        run(1, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge?.taskID == task)
    }

    @Test func sleepIsNotTreatedAsTimeAway() throws {
        let (repo, clock, store, monitor, input, task) = try fixture()
        monitor.update(PresenceSettings(idlePauseMinutes: 5, nudgeEnabled: false))
        #expect(store.start(task))
        run(60, clock, store, monitor, input) { _ in 0 }
        // The lid closes; the timer's awake clock skips the night, but the input reading may not.
        clock.date += 8 * 3600; clock.continuous += 8 * 3600
        monitor.wake()
        input.idle = 8 * 3600
        monitor.sample()
        #expect(store.timer.running != nil)
        // Nobody touches the Mac after waking: only the time since wake is trimmed.
        run(5, clock, store, monitor, input) { 8 * 3600 + Double($0) }
        let trim = try #require(monitor.idle)
        #expect(trim.trimmedMilliseconds == 5000)
        #expect(repo.sessions[0].accumulatedMilliseconds == 60_000)
    }

    @Test func notNowWaitsBeforeRemindingAgain() throws {
        let (_, clock, store, monitor, input, _) = try fixture()
        monitor.update(PresenceSettings(idlePauseEnabled: false, nudgeMinutes: 5))
        run(5, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge != nil)
        monitor.notNow()
        // Snooze is 30 settings minutes: 30 s in seconds mode.
        run(29, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge == nil)
        run(2, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge != nil)
    }

    @Test func excludedAppNeverReminds() throws {
        let (_, clock, store, monitor, input, _) = try fixture()
        monitor.update(PresenceSettings(idlePauseEnabled: false, nudgeMinutes: 5, excludedBundleIDs: ["com.apple.TextEdit"]))
        run(20, clock, store, monitor, input) { _ in 0 }
        #expect(monitor.nudge == nil)
    }

    /// Seconds mode: blocks need 5 s of use and the log is published every second.
    @Test func untrackedTimeIsAssignedAndComesBackWhenTheSessionIsDeleted() throws {
        let (repo, clock, store, monitor, input, task) = try fixture()
        clock.date = Date(timeIntervalSince1970: 1_700_000_000)
        monitor.update(PresenceSettings(nudgeEnabled: false))
        let day = LocalDay(clock.date)
        run(10, clock, store, monitor, input) { _ in 0 }
        let block = try #require(monitor.untrackedBlocks(on: day).first)
        #expect(block.apps.map(\.bundleID) == ["com.apple.TextEdit"])
        #expect(monitor.assign(block, to: task))
        #expect(monitor.untrackedBlocks(on: day).isEmpty)
        #expect(repo.sessions.first?.origin == .detected)
        #expect(store.activity.days[day]?.first?.provenance == .detected)

        #expect(store.deleteSession(taskID: task, sessionID: repo.sessions[0].id))
        #expect(monitor.untrackedBlocks(on: day) == [block])
        monitor.untracked.dismiss(block)
        #expect(monitor.untrackedBlocks(on: day).isEmpty)
    }

    @Test func assigningTeachesTheAppAndFailedSavesKeepTheBlock() throws {
        let (repo, clock, store, monitor, input, first) = try fixture()
        clock.date = Date(timeIntervalSince1970: 1_700_000_000)
        try store.service.create(title: "Other"); store.reload()
        let other = try #require(repo.items.first { $0.id != first }?.id)
        run(8, clock, store, monitor, input) { _ in 0 }
        let day = LocalDay(clock.date)
        let block = try #require(monitor.untrackedBlocks(on: day).first)
        repo.failWrite = true
        #expect(!monitor.assign(block, to: other))
        #expect(repo.sessions.isEmpty)
        repo.failWrite = false; store.reload()
        #expect(monitor.untrackedBlocks(on: day) == [block])
        #expect(monitor.assign(block, to: other))
        #expect(monitor.suggestion(for: block)?.id == other)
    }

    @Test func usageLogIsSavedAndDeleted() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let usage = UntrackedTime(file: file, unit: 60)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for step in 0...6 {
            usage.observe(PresenceSample(date: start + Double(step) * 5, idleSeconds: 0, frontmostBundleID: "xcode", runningTaskID: nil),
                          settings: PresenceSettings())
        }
        usage.flush()
        let reopened = UntrackedTime(file: file, unit: 60)
        #expect(reopened.log.spans == [UsageSpan(bundleID: "xcode", start: start, end: start + 30)])
        reopened.deleteLog()
        #expect(UntrackedTime(file: file, unit: 60).log.spans.isEmpty)
    }
}
