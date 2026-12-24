import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct ActivityTests {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func fixture(_ start: String = "2026-10-23T21:59:58Z") throws -> (MemoryRepository, FakeTime, TimerCoordinator, UUID) {
        let repo = MemoryRepository(), clock = FakeTime(); clock.date = date(start)
        try TaskService(repository: repo, now: { clock.date }).create(title: "Work")
        let timer = TimerCoordinator(repository: repo, sample: clock.sample, calendar: { LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Berlin")!) })
        return (repo, clock, timer, repo.items[0].id)
    }
    @Test func midnightCheckpointIsAtomicAndConservesMilliseconds() throws {
        let (repo, clock, timer, id) = try fixture()
        try timer.start(taskID: id); clock.advance(5); timer.tick()
        let session = repo.sessions[0], allocations = try #require(session.allocations)
        #expect(allocations.map(\.milliseconds) == [2000, 3000])
        #expect(allocations.map { $0.day.day } == [23, 24])
        try session.validateAllocation()
        let before = try repo.snapshot(); repo.failWrite = true
        clock.advance(5); timer.tick()
        #expect(try repo.snapshot() == before)
        #expect(timer.elapsedMilliseconds == 5000 && timer.failure != nil)
        repo.failWrite = false; try timer.recover()
        #expect(repo.sessions[0].endReason == .interrupted)
        #expect(repo.sessions[0].allocations == allocations)
    }
    @Test func dstAndYearBoundariesUseCalendarDays() throws {
        let cal = LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Berlin")!)
        for start in ["2026-03-28T23:00:00Z", "2026-10-24T22:00:00Z", "2026-12-31T23:00:00Z"] {
            let begin = date(start), day = cal.dateInterval(of: .day, for: begin)!
            let duration = Int64(day.duration * 1000) + 123
            var session = WorkSession(id: UUID(), taskID: UUID(), startedAt: begin, accumulatedMilliseconds: duration, allocations: [])
            try session.allocate(milliseconds: duration, from: begin, calendar: cal, makeID: UUID.init)
            #expect(session.allocations?.count == 2)
            #expect(session.allocations?.last?.milliseconds == 123)
            try session.validateAllocation()
        }
    }
    @Test func dailyCorrectionPreservesIdentityAndOtherDates() throws {
        let (repo, clock, timer, id) = try fixture()
        try timer.start(taskID: id); clock.advance(5); try timer.pause()
        let before = repo.sessions[0], values = try #require(before.allocations)
        let writes = repo.writes
        try timer.editDailySession(taskID: id, sessionID: before.id, amounts: Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0.milliseconds) }))
        #expect(repo.writes == writes)
        #expect(throws: SessionEditError.self) { try timer.editSession(taskID: id, sessionID: before.id, milliseconds: 10) }
        try timer.editDailySession(taskID: id, sessionID: before.id, amounts: [values[0].id: 0, values[1].id: 1234])
        let after = repo.sessions[0]
        #expect(after.accumulatedMilliseconds == 1234 && after.id == before.id && after.startedAt == before.startedAt)
        #expect(after.allocations?.map(\.day) == values.map(\.day))
        #expect(after.allocations?.allSatisfy { $0.provenance == .corrected } == true)
        let edited = try repo.snapshot(); repo.failWrite = true
        #expect(throws: (any Error).self) { try timer.editDailySession(taskID: id, sessionID: before.id, amounts: [values[0].id: 9, values[1].id: 99]) }
        #expect(try repo.snapshot() == edited)
    }
    @Test func runningCorrectionPreservesNewDayAndUnchangedAllocations() throws {
        let (repo, clock, timer, id) = try fixture()
        try timer.start(taskID: id); clock.advance(1)
        let sessionID = try #require(timer.running?.id)
        let singleDay = try timer.sessionForEditing(taskID: id, sessionID: sessionID)
        clock.advance(4)
        try timer.correctSession(taskID: id, sessionID: sessionID, correction: .total(0), baseline: singleDay)
        #expect(timer.running?.id == sessionID)
        #expect(repo.sessions[0].allocations?.map(\.milliseconds) == [1000, 3000])

        let multipleDays = try timer.sessionForEditing(taskID: id, sessionID: sessionID)
        let days = try #require(multipleDays.session.allocations)
        clock.advance(1)
        try timer.correctSession(taskID: id, sessionID: sessionID,
                                 correction: .daily([days[0].id: 1000, days[1].id: 500]), baseline: multipleDays)
        #expect(repo.sessions[0].allocations?.map(\.milliseconds) == [1000, 1500])
        #expect(repo.sessions[0].allocations?.map(\.id) == days.map(\.id))
        #expect(timer.elapsedMilliseconds == 2500)
    }
    @Test func travelKeepsEarlierAllocationsAndReanchorsFutureWork() throws {
        let repo = MemoryRepository(), clock = FakeTime()
        clock.date = date("2026-10-23T22:00:00Z")
        try TaskService(repository: repo).create(title: "Travel")
        var cal = LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Berlin")!)
        let timer = TimerCoordinator(repository: repo, sample: clock.sample, calendar: { cal })
        try timer.start(taskID: repo.items[0].id); clock.advance(5); timer.tick()
        let values = repo.sessions[0].allocations
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        timer.timeEnvironmentChanged()
        #expect(repo.sessions[0].allocations == values && timer.running?.id == repo.sessions[0].id)
        clock.advance(5); timer.tick()
        #expect(repo.sessions[0].allocations?.first == values?.first)
        #expect(repo.sessions[0].allocations?.last?.timeZoneID == "America/Los_Angeles")
        let summary = ActivitySummary(sessions: repo.sessions, legacyCalendar: cal)
        #expect(summary.days.keys.map(\.day).sorted() == [23, 24])
    }
    @Test func manualLegacyAndBackupCompatibility() throws {
        let (repo, _, timer, id) = try fixture()
        try timer.addSession(taskID: id, date: date("2026-10-01T10:00:00Z"), milliseconds: 1234)
        #expect(repo.sessions[0].allocations?.first?.provenance == .manual)
        let snapshot = try repo.snapshot()
        let document = try BackupDocument.decode(BackupDocument(snapshot: snapshot).encode())
        #expect(document.formatVersion == 10)
        #expect(try document.validatedSnapshot() == snapshot)
        let old = try document.encode()
        var json = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any]); json["formatVersion"] = 4
        let imported = try BackupDocument.decode(JSONSerialization.data(withJSONObject: json)).validatedSnapshot()
        #expect(imported.sessions[0].allocations == nil)
        var legacy = imported.sessions[0]
        legacy.origin = .timer; legacy.durationEditedAt = legacy.startedAt
        let legacyEntry = ActivitySummary(sessions: [legacy]).days.values.first?.first
        #expect(legacyEntry?.legacy == true && legacyEntry?.provenance == .corrected)
        var invalid = snapshot; invalid.sessions[0].allocations![0].milliseconds += 1
        #expect(throws: DataError.self) { try invalid.validate() }
    }
    @Test func rejectsMalformedAllocationsAndNormalizesImportedAppearance() throws {
        let (repo, clock, timer, id) = try fixture()
        try timer.start(taskID: id); clock.advance(5); try timer.pause()
        let original = try repo.snapshot()
        var bad = original
        bad.sessions[0].allocations!.append(bad.sessions[0].allocations![0])
        #expect(throws: DataError.self) { try bad.validate() }
        bad = original; bad.sessions[0].allocations![0].provenance = .manual
        #expect(throws: DataError.self) { try bad.validate() }
        bad = original; bad.sessions[0].allocations![0].milliseconds = -1
        #expect(throws: DataError.self) { try bad.validate() }
        var document = BackupDocument(snapshot: original)
        document.tasks[0].appearance = TaskAppearance(symbol: "unknown", tint: "unknown")
        let decoded = try BackupDocument.decode(document.encode()).validatedSnapshot()
        #expect(decoded.tasks[0].appearance == TaskAppearance())
        let before = repo.writes
        clock.advance(1); timer.tick()
        #expect(repo.writes == before)
    }

    @Test func appearanceRecurrenceAndUndoFeedback() throws {
        let (repo, _, timer, id) = try fixture()
        try timer.setRepeat(taskID: id, weekdays: Array(1...7))
        let appearance = TaskAppearance(symbol: "book", tint: "Blue")
        try timer.setAppearance(taskID: id, appearance: appearance)
        #expect(repo.items[0].appearance == appearance && repo.series[0].futureAppearance == appearance)
        let store = TaskStore(service: TaskService(repository: repo), timer: timer)
        #expect(store.delete(id: id))
        let feedback = store.deletionFeedback
        #expect(feedback?.message.contains("Work") == true && store.undoActionName == "Undo Delete Task")
        #expect(store.canUndoFeedback)
        store.dismissDeletionFeedback()
        #expect(store.canUndoDeletion)
        store.undoDelete()
        #expect(store.deletionFeedback?.message.contains("Restored") == true)
        #expect(!store.canUndoFeedback)
        #expect(repo.items[0].appearance == appearance)
    }

    @Test func typeChangesReclassifyAllDaysWithoutChangingRunningTimer() throws {
        let (repo, clock, timer, id) = try fixture()
        let store = TaskStore(service: TaskService(repository: repo, now: { clock.date }), timer: timer)
        #expect(store.create(title: "Manual time"))
        let manualID = try #require(store.items.first { $0.title == "Manual time" }?.id)
        let firstDay = LocalDay(date("2026-10-23T21:59:58Z"), calendar: LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Berlin")!))
        #expect(store.addSession(taskID: manualID, date: clock.date, milliseconds: 60_000))
        #expect(store.start(id))
        clock.advance(5)
        #expect(store.pause())
        let measured = try #require(repo.sessions.first { $0.taskID == id })
        let allocations = try #require(measured.allocations)
        let amounts = Dictionary(uniqueKeysWithValues: allocations.map { ($0.id, $0.day == firstDay ? 2500 : $0.milliseconds) })
        try timer.editDailySession(taskID: id, sessionID: measured.id, amounts: amounts)
        #expect(store.start(id))
        let runningID = try #require(timer.running?.id)

        let before = repo.sessions
        func total(_ days: [LocalDay], _ type: TaskType?) -> Int64 {
            let entries = days.flatMap { store.activity.days[$0] ?? [] }
            return ActivitySummary.byTaskType(entries, types: store.activityTypes)[type]?.reduce(0) { $0 + $1.milliseconds } ?? 0
        }
        let week = store.activity.days.keys.sorted()
        #expect(week.count == 2)
        #expect(total([firstDay], nil) == 62_500 && total(week, nil) == 65_500)
        #expect(store.setType(taskID: id, type: .work))
        #expect(total([firstDay], .work) == 2500 && total(week, .work) == 5500)
        #expect(store.setType(taskID: manualID, type: .leisure))
        #expect(total(week, .leisure) == 60_000 && total(week, nil) == 0)
        #expect(store.setType(taskID: id, type: .leisure))
        #expect(total(week, .work) == 0 && total(week, .leisure) == 65_500)
        #expect(repo.sessions == before && timer.running?.id == runningID)
        repo.failWrite = true
        #expect(!store.setType(taskID: id, type: nil))
        #expect(total(week, .leisure) == 65_500 && timer.running?.id == runningID)
    }

    @Test func repeatingTasksInheritTheCurrentOccurrenceType() throws {
        let (repo, clock, timer, id) = try fixture()
        let service = TaskService(repository: repo, now: { clock.date })
        try service.setType(taskID: id, type: .work)
        try timer.setRepeat(taskID: id, weekdays: Array(1...7))
        #expect(repo.series[0].futureTaskType == .work)
        try timer.setStatus(id: id, status: .completed)
        try service.setType(taskID: id, type: .leisure)
        clock.advance(86_400)
        try timer.reconcileRecurrence()
        let successor = try #require(repo.items.first { $0.id != id })
        #expect(successor.taskType == .leisure)
        try service.setType(taskID: id, type: nil)
        #expect(repo.series[0].futureTaskType == .leisure)
        let snapshot = try repo.snapshot()
        let backup = try BackupDocument.decode(BackupDocument(snapshot: snapshot).encode())
        #expect(try backup.validatedSnapshot() == snapshot)
    }
}
