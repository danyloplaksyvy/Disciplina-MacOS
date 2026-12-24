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

    @Test func reviewedEntriesAreNotExtendedAndScoresSplitBySure() {
        var log = TrialLog()
        let a = log.add(entry(0, 60), gap: 300)
        log.review(a, correction: nil)
        let b = log.add(entry(60, 120), gap: 300)
        #expect(a != b)
        log.review(b, correction: ActivityChoice(kind: .newTask))
        let c = log.add(entry(120, 180, title: "Other", sure: false), gap: 300)
        log.review(c, correction: nil)
        let d = log.add(entry(180, 240, title: "X", choice: .unreadable, sure: false), gap: 300)
        log.review(d, correction: .leisure)
        #expect(log.score(sure: true) == .init(right: 1, total: 2))
        #expect(log.score(sure: false) == .init(right: 1, total: 1))
        log.undoReview(b)
        #expect(log.score(sure: true) == .init(right: 1, total: 1))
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
    }

    @Test func trialIsOffForSettingsSavedEarlier() throws {
        // 1.5.0 also saved settings that no longer exist.
        let old = #"{"idlePauseEnabled":false,"idlePauseMinutes":7,"nudgeEnabled":true,"nudgeMinutes":15,"excludedBundleIDs":["game"],"recordUntracked":true,"retentionDays":9}"#
        let settings = try JSONDecoder().decode(PresenceSettings.self, from: Data(old.utf8))
        #expect(settings == PresenceSettings(idlePauseEnabled: false, idlePauseMinutes: 7, nudgeMinutes: 15, excludedBundleIDs: ["game"]))
        #expect(!settings.judgeScreen)
    }
}
