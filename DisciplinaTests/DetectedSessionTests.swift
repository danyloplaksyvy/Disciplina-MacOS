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
        try timer.addDetected(taskID: task, start: at(0), end: at(30), milliseconds: 25 * 60_000)
        let session = try #require(repository.sessions.first)
        #expect(session.origin == .detected && session.endReason == .detected)
        #expect(session.startedAt == at(0) && session.endedAt == at(30))
        #expect(session.allocations?.allSatisfy { $0.provenance == .detected } == true)
        let snapshot = try repository.snapshot()
        let restored = try BackupDocument.decode(BackupDocument(snapshot: snapshot).encode()).validatedSnapshot()
        #expect(restored.sessions == snapshot.sessions)
        #expect(throws: (any Error).self) { try timer.addDetected(taskID: task, start: at(0), end: at(1), milliseconds: 120_000) }
        #expect(throws: (any Error).self) { try timer.addDetected(taskID: task, start: at(1), end: at(1), milliseconds: 1) }

        try timer.editSession(taskID: task, sessionID: session.id, milliseconds: 60_000)
        #expect(repository.sessions[0].allocations?.first?.provenance == .corrected)
        var bad = snapshot; bad.sessions[0].endReason = .paused
        #expect(throws: (any Error).self) { try bad.validate() }
    }
}
