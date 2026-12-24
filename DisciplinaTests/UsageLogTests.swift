import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct UsageLogTests {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
    var day: DateInterval { DateInterval(start: at(-600), end: at(840)) }
    func log(_ spans: (String, Double, Double)...) -> UsageLog {
        var log = UsageLog()
        for (app, start, end) in spans { log.record(app, from: at(start), to: at(end)) }
        return log
    }

    @Test func shortSwitchesStayInOneBlock() {
        let blocks = log(("xcode", 0, 20), ("slack", 20, 21), ("xcode", 21, 40), ("safari", 40, 44)).blocks(in: day)
        #expect(blocks.count == 1)
        #expect(blocks[0].start == at(0) && blocks[0].end == at(44))
        #expect(blocks[0].apps.map(\.bundleID) == ["xcode", "safari", "slack"])
    }

    @Test func longStayInAnotherAppAndLongGapsStartNewBlocks() {
        let blocks = log(("xcode", 0, 20), ("figma", 20, 40), ("figma", 50, 60)).blocks(in: day)
        #expect(blocks.map(\.start) == [at(0), at(20), at(50)])
    }

    @Test func shortBlocksAreHiddenAndGapsAreNotCounted() {
        #expect(log(("xcode", 0, 4)).blocks(in: day).isEmpty)
        let blocks = log(("xcode", 0, 4), ("xcode", 7, 10)).blocks(in: day)
        #expect(blocks.count == 1)
        #expect(blocks[0].milliseconds == 7 * 60_000)
    }

    @Test func recordedSessionsAreCutOutAndSplitBlocks() {
        let usage = log(("xcode", 0, 30))
        let session = DateInterval(start: at(10), end: at(12))
        #expect(usage.blocks(in: day, recorded: [session]).map(\.milliseconds) == [10 * 60_000, 18 * 60_000])
        #expect(usage.blocks(in: day, recorded: [DateInterval(start: at(0), end: at(30))]).isEmpty)
    }

    @Test func blocksStopAtMidnightAndSkipExcludedApps() {
        let usage = log(("xcode", 0, 30), ("game", 30, 60))
        let split = DateInterval(start: at(10), end: at(100))
        #expect(usage.blocks(in: split, excluding: ["game"]).map(\.start) == [at(10)])
        #expect(usage.blocks(in: split, excluding: ["game"]).map(\.end) == [at(30)])
    }

    @Test func clockSetBackAndPruneDropWrongOrOldSpans() {
        var usage = log(("xcode", 0, 10), ("xcode", 500, 510))
        usage.record("xcode", from: at(20), to: at(21))
        #expect(usage.spans.map(\.end) == [at(10), at(21)])
        usage.prune(before: at(15))
        #expect(usage.spans.count == 1)
    }

    /// Feeds one sample per 5 s.
    func feed(_ recorder: inout UsageRecorder, from start: Double, to end: Double, app: String = "xcode", task: UUID? = nil,
              settings: PresenceSettings = .init(), idle: (Double) -> Double = { _ in 0 }) {
        for step in 0...Int((end - start) * 12) {
            let minute = start + Double(step) / 12
            recorder.observe(PresenceSample(date: at(minute), idleSeconds: idle(minute), frontmostBundleID: app, runningTaskID: task), settings: settings)
        }
    }

    @Test func recorderSkipsTimersIgnoredExcludedAndDisabled() {
        var recorder = UsageRecorder(ignored: ["disciplina"])
        feed(&recorder, from: 0, to: 10, task: UUID())
        feed(&recorder, from: 11, to: 20, app: "disciplina")
        feed(&recorder, from: 21, to: 30, app: "com.apple.loginwindow")
        feed(&recorder, from: 31, to: 40, app: "game", settings: PresenceSettings(excludedBundleIDs: ["game"]))
        feed(&recorder, from: 41, to: 50, settings: PresenceSettings(recordUntracked: false))
        #expect(recorder.log.spans.isEmpty)
        feed(&recorder, from: 60, to: 70)
        #expect(recorder.log.spans == [UsageSpan(bundleID: "xcode", start: at(60), end: at(70))])
    }

    @Test func recorderTakesBackIdleTime() {
        var recorder = UsageRecorder()
        // Last input at minute 10, back at minute 30.
        feed(&recorder, from: 0, to: 40) { $0 > 10 && $0 < 30 ? ($0 - 10) * 60 : 0 }
        #expect(recorder.log.spans.count == 2)
        #expect(abs(recorder.log.spans[0].end.timeIntervalSince(at(10))) < 1)
        #expect(recorder.log.spans[1].start >= at(30) && recorder.log.spans[1].end == at(40))
    }

    @Test func recorderSkipsSleepAndTheQuietMinutesBeforeIt() {
        var recorder = UsageRecorder()
        feed(&recorder, from: 0, to: 12) { max(0, $0 - 9) * 60 }
        recorder.wake()
        feed(&recorder, from: 400, to: 410)
        #expect(recorder.log.spans.count == 2)
        #expect(abs(recorder.log.spans[0].end.timeIntervalSince(at(9))) < 1)
        #expect(recorder.log.spans[1].start == at(400))
    }

    @Test func olderSettingsKeepTheirValues() throws {
        let old = #"{"idlePauseEnabled":false,"idlePauseMinutes":7,"nudgeEnabled":true,"nudgeMinutes":15,"excludedBundleIDs":["game"]}"#
        let settings = try JSONDecoder().decode(PresenceSettings.self, from: Data(old.utf8))
        #expect(settings == PresenceSettings(idlePauseEnabled: false, idlePauseMinutes: 7, nudgeMinutes: 15, excludedBundleIDs: ["game"]))
        #expect(settings.recordUntracked && settings.retentionDays == 14)
    }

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
