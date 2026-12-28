import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct ActivityTrialTests {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    func entry(_ start: Double, _ end: Double, title: String = "Chat", choice: ActivityChoice = .leisure, sure: Bool = true) -> TrialEntry {
        TrialEntry(id: UUID(), start: base + start, end: base + end, bundleID: "app", windowTitle: title, choice: choice, sure: sure)
    }

    @Test func sameWindowAndAnswerContinueOneEntry() {
        var log = TrialLog()
        let first = log.add(entry(0, 60), gap: 300)
        #expect(log.add(entry(60, 240), gap: 300) == first)
        #expect(log.entries.count == 1 && log.entries[0].end == base + 240)
        _ = log.add(entry(240, 300, choice: ActivityChoice(kind: .newTask)), gap: 300)
        _ = log.add(entry(1000, 1100, choice: ActivityChoice(kind: .newTask)), gap: 300)
        #expect(log.entries.count == 3)
    }

    @Test func reviewedEntriesAreNotExtendedAndUndoTakesOneReviewBack() {
        var log = TrialLog()
        let a = log.add(entry(0, 60), gap: 300), first = UUID(), second = UUID()
        log.review([a], answer: .leisure, isRight: { _ in true }, review: first, sessions: [])
        let b = log.add(entry(60, 120), gap: 300)
        #expect(a != b)
        log.review([a, b], answer: ActivityChoice(kind: .newTask), isRight: { _ in false }, review: second, sessions: [first])
        #expect(log.entries.map(\.review) == [first, second] && log.entries[0].correction == nil && log.entries[1].correction?.kind == .newTask)
        log.undoReview(second)
        #expect(log.entries.map(\.reviewed) == [true, false] && log.entries[1].sessions == nil && log.entries[1].correction == nil)
    }

    @Test func scoreCountsAWindowOnceADayAndOnlyWhatCouldBeRecorded() {
        let utc = LocalDay.calendar(timeZone: TimeZone(identifier: "UTC")!)
        func score(_ entries: [(TrialEntry, Bool)]) -> TrialLog.Score {
            TrialLog(entries: entries.map { var e = $0.0; e.reviewed = true; e.correction = $0.1 ? nil : .unreadable; return e }).score(sure: true, calendar: utc)
        }
        #expect(score([(entry(0, 60), true), (entry(60, 120), true)]) == .init(right: 1, total: 1))
        #expect(score([(entry(0, 60), true), (entry(60, 120), false)]) == .init(right: 0, total: 1))
        #expect(score([(entry(0, 60), true), (entry(90_000, 90_060), true), (entry(0, 60, title: "B"), true)]) == .init(right: 3, total: 3))
        #expect(score([(entry(0, 60, choice: ActivityChoice(kind: .newTask)), true), (entry(0, 60, choice: .unreadable), true), (entry(0, 60, sure: false), true)]) == .init())
        #expect(TrialLog(entries: [entry(0, 60)]).score(sure: true) == .init())
    }

    @Test func progressSaysWhatIsMissing() {
        func text(_ right: Int, _ wrong: Int, sure: Bool = true) -> String {
            TrialLog(entries: (0..<(right + wrong)).map { i in
                var e = entry(Double(i), Double(i + 1), title: "W" + String(repeating: "x", count: i), sure: sure)
                e.reviewed = true; if i >= right { e.correction = ActivityChoice(kind: .newTask) }; return e
            }).progress
        }
        #expect(TrialLog().progress.hasPrefix("Your answers"))
        #expect(text(2, 1, sure: false) == "Unsure guesses: 2 of 3 right. None was sure yet.")
        #expect(text(22, 0).hasPrefix("Sure guesses: 22 of 22 right. 28 more reviews"))
        #expect(text(57, 3).contains("is enough") && text(47, 3).hasSuffix("needs 95%."))
    }

    @Test func logsFromEarlierVersionsStillLoad() throws {
        let old = #"{"entries":[{"id":"7B0A3C2E-3C61-4E0B-9B0E-0F0C1D2E3F40","start":1,"end":61,"bundleID":"app","windowTitle":"Chat","choice":{"kind":"leisure"},"sure":true,"reviewed":true}]}"#
        let log = try JSONDecoder().decode(TrialLog.self, from: Data(old.utf8))
        #expect(log.entries.count == 1 && log.entries[0].review == nil && log.score(sure: true).right == 1)
    }

    @Test func guessesOverMidnightBelongToTheDayTheyStarted() {
        let log = TrialLog(entries: [entry(-60, 60), entry(60, 120)])
        #expect(log.entries(in: DateInterval(start: base, duration: 100)).count == 1)
        #expect(log.entries(in: DateInterval(start: base - 100, end: base)).count == 1)
    }

    @Test func privateWindowsAreRecognizedByTitleAndApp() {
        for title in ["New Tab (Incognito)", "Sign in - Google Accounts", "ING Bank - Overview", "Private Browsing", "Reset password"] {
            #expect(ScreenPrivacy.isPrivate(bundleID: "com.google.Chrome", title: title), "\(title)")
        }
        for title in ["Riverbanks of Europe", "Design inspiration", "Kotlin coroutines - YouTube", ""] {
            #expect(!ScreenPrivacy.isPrivate(bundleID: "com.google.Chrome", title: title), "\(title)")
        }
        #expect(ScreenPrivacy.isPrivate(bundleID: "com.apple.Passwords", title: "All"))
    }

    @Test func candidatesAreOpenUniqueAndPlannedFirst() {
        func task(_ title: String, _ age: Double, status: TaskStatus = .todo) -> TodoItem {
            TodoItem(id: UUID(), title: title, createdAt: base, updatedAt: base - age, completedAt: status == .completed ? base : nil, status: status)
        }
        let old = task("Interview", 900), new = task("Report", 1), same = task("report", 2), done = task("Done", 0, status: .completed)
        let picked = ActivityCandidate.pick(items: [new, same, done, old], plannedToday: [old], inProgress: [])
        #expect(picked.map(\.title) == ["Interview", "Report"])
        #expect(ActivityCandidate.pick(items: [new, old], plannedToday: [], inProgress: [], limit: 1).count == 1)
        // Ticked today, so still possible, together with what it is for.
        let goal = Goal(id: UUID(), title: "Big", successCriteria: "x", targetDay: nil, createdAt: base, updatedAt: base)
        var linked = done; linked.goalID = goal.id
        #expect(ActivityCandidate.pick(items: [linked], plannedToday: [], inProgress: [], goals: [goal], completedSince: base) == [ActivityCandidate(id: done.id, title: "Done", goal: "Big")])
        #expect(ActivityCandidate.pick(items: [linked], plannedToday: [], inProgress: [], completedSince: base + 1).isEmpty)
    }

    @Test func trialIsOffForSettingsSavedEarlier() throws {
        // 1.5.0 also saved settings that no longer exist.
        let old = #"{"idlePauseEnabled":false,"idlePauseMinutes":7,"nudgeEnabled":true,"nudgeMinutes":15,"excludedBundleIDs":["game"],"recordUntracked":true,"retentionDays":9}"#
        let settings = try JSONDecoder().decode(PresenceSettings.self, from: Data(old.utf8))
        #expect(settings == PresenceSettings(idlePauseEnabled: false, idlePauseMinutes: 7, nudgeMinutes: 15, excludedBundleIDs: ["game"]))
        #expect(!settings.judgeScreen && settings.learnFromTimers)
    }
}
