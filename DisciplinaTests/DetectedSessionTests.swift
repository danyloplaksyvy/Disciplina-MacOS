import Foundation
import Testing
@testable import Disciplina

/// Sessions with origin `detected`, which 1.5.0 created from untracked time, stay valid.
@Suite @MainActor struct DetectedSessionTests {
    func at(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + minutes * 60) }

    @Test func detectedSessionKeepsItsTimesAndBacksUp() throws {
        let repository = MemoryRepository(), clock = FakeTime()
        clock.date = at(100)
        let service = TaskService(repository: repository, now: { clock.date })
        try service.create(title: "Write report")
        let timer = TimerCoordinator(repository: repository, sample: clock.sample), task = repository.items[0].id
        try timer.addDetected(taskID: task, stretches: [.init(start: at(0), end: at(30), milliseconds: 25 * 60_000)])
        let session = try #require(repository.sessions.first)
        #expect(session.origin == .detected && session.endReason == .detected)
        #expect(session.startedAt == at(0) && session.endedAt == at(30))
        #expect(session.allocations?.allSatisfy { $0.provenance == .detected } == true)
        let snapshot = try repository.snapshot()
        let restored = try BackupDocument.decode(BackupDocument(snapshot: snapshot).encode()).validatedSnapshot()
        #expect(restored.sessions == snapshot.sessions)
        #expect(throws: (any Error).self) { try timer.addDetected(taskID: task, stretches: [.init(start: at(0), end: at(1), milliseconds: 120_000)]) }
        #expect(throws: (any Error).self) { try timer.addDetected(taskID: task, stretches: [.init(start: at(1), end: at(1), milliseconds: 1)]) }

        try timer.editSession(taskID: task, sessionID: session.id, milliseconds: 60_000)
        #expect(repository.sessions[0].allocations?.first?.provenance == .corrected)
        var bad = snapshot; bad.sessions[0].endReason = .paused
        #expect(throws: (any Error).self) { try bad.validate() }
    }

    @Test func stretchesAreSavedTogetherOrNotAtAllAndTakenBack() throws {
        let repository = MemoryRepository(), clock = FakeTime()
        clock.date = at(100)
        let service = TaskService(repository: repository, now: { clock.date })
        try service.create(title: "Write report")
        let timer = TimerCoordinator(repository: repository, sample: clock.sample), task = repository.items[0].id
        func part(_ start: Double, _ end: Double) -> DetectedStretch { .init(start: at(start), end: at(end), milliseconds: Int64((end - start) * 60_000)) }
        try timer.addSession(taskID: task, date: at(0), milliseconds: 60_000)
        let ids = try timer.addDetected(taskID: task, stretches: [part(0, 10), part(10, 20), part(30, 40)])
        #expect(ids.count == 3 && repository.sessions.count == 4)
        // One overlap stops all of it.
        #expect(throws: (any Error).self) { try timer.addDetected(taskID: task, stretches: [part(50, 60), part(39, 45)]) }
        let none = try timer.addDetected(taskID: task, stretches: [])
        #expect(none.isEmpty && repository.sessions.count == 4)
        try timer.start(taskID: task); clock.advance(600)
        #expect(throws: (any Error).self) { try timer.addDetected(taskID: task, stretches: [part(104, 106)]) }
        try timer.pause()

        let others = repository.sessions.filter { !ids.contains($0.id) }.map(\.id)
        try timer.removeDetected(others)                                        // only detected time can be taken back
        #expect(repository.sessions.count == 5)
        try timer.removeDetected(ids); try timer.removeDetected(ids)
        #expect(repository.sessions.map(\.id) == others)
    }

    @Test func timeOverMidnightIsSplitBetweenTheDays() throws {
        let repository = MemoryRepository(), clock = FakeTime(), calendar = LocalDay.calendar()
        let midnight = calendar.startOfDay(for: at(0)); clock.date = midnight + 7200
        try TaskService(repository: repository, now: { clock.date }).create(title: "Late work")
        let timer = TimerCoordinator(repository: repository, sample: clock.sample)
        try timer.addDetected(taskID: repository.items[0].id, stretches: [.init(start: midnight - 600, end: midnight + 1200, milliseconds: 1_800_000)])
        #expect(repository.sessions[0].allocations?.map(\.milliseconds) == [600_000, 1_200_000])
    }
}
