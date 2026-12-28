import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct ActivityMemoryTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000), calendar = LocalDay.calendar(timeZone: TimeZone(identifier: "UTC")!)
    var today: LocalDay { LocalDay(now, calendar: calendar) }
    func task(_ title: String, series: UUID? = nil, daysAgo: Double = 0, done: Bool = false, planned: LocalDay? = nil) -> TodoItem {
        let date = now - daysAgo * 86_400
        return TodoItem(id: UUID(), title: title, createdAt: date, updatedAt: date, completedAt: done ? date : nil, seriesID: series, plannedDay: planned)
    }
    func subject(_ kind: ActivityChoice.Kind) -> ActivitySubject { ActivitySubject(ActivityChoice(kind: kind), items: [])! }
    func learn(_ memory: inout ActivityMemory, _ title: String, _ subject: ActivitySubject, day: Int, review: UUID = UUID()) {
        memory.learn(bundleID: "app", title: title, subject: subject, day: today.adding(day, calendar: calendar), review: review, now: now + Double(day) * 86_400)
    }
    func recall(_ memory: ActivityMemory, _ title: String, app: String = "App") -> ActivityMemory.Recall? { memory.recall(bundleID: "app", title: title, appName: app) }

    @Test func sureFromTwoDaysThatAgree() {
        var memory = ActivityMemory()
        #expect(recall(memory, "Lesson 1") == nil)
        learn(&memory, "Lesson 1", subject(.leisure), day: 0)
        learn(&memory, "Lesson 1", subject(.leisure), day: 0)                 // the same day again
        #expect(recall(memory, "Lesson 1") == .init(subject: subject(.leisure), sure: false))
        learn(&memory, "(3) Lesson 2", subject(.leisure), day: 1)             // counters do not matter
        #expect(recall(memory, "Lesson 9")?.sure == true)
        #expect(memory.recall(bundleID: "other", title: "Lesson 1", appName: "App") == nil)
    }

    @Test func differentAnswersLeaveItToTheScreenUntilFiveAgree() {
        var memory = ActivityMemory()
        learn(&memory, "Chat", subject(.leisure), day: 0)
        learn(&memory, "Chat", subject(.newTask), day: 1)
        #expect(recall(memory, "Chat") == nil && memory.isMixed("app|Chat"))
        for day in 2...4 { learn(&memory, "Chat", subject(.newTask), day: day) }
        #expect(memory.isMixed("app|Chat"))
        learn(&memory, "Chat", subject(.newTask), day: 5)
        #expect(recall(memory, "Chat")?.sure == true)
    }

    @Test func titlesThatSayNothingAreNeverSureOrLearned() {
        var memory = ActivityMemory()
        for day in 0..<3 { for title in ["Claude", "New Tab", "", "42"] { learn(&memory, title, subject(.leisure), day: day) } }
        #expect(memory.windows.count == 2)
        #expect(recall(memory, "Claude", app: "Claude")?.sure == false && recall(memory, "New Tab")?.sure == false)
        #expect(recall(memory, "Claude", app: "Safari")?.sure == true)
    }

    @Test func timersHintOnlyWhenClearAndOneAnswerConfirms() {
        let a = ActivitySubject(task("Kotlin")), b = ActivitySubject(task("Chess")), first = UUID(), second = UUID()
        func note(_ memory: inout ActivityMemory, _ subject: ActivitySubject, _ session: UUID, minutes: Double) {
            memory.noteTimer(bundleID: "app", title: "Docs", subject: subject, session: session, seconds: minutes * 60, now: now)
        }
        var memory = ActivityMemory()
        note(&memory, a, first, minutes: 40); #expect(recall(memory, "Docs") == nil)              // one session
        memory = ActivityMemory()
        note(&memory, a, first, minutes: 15); note(&memory, a, second, minutes: 14.9); #expect(recall(memory, "Docs") == nil)
        note(&memory, a, second, minutes: 0.1); #expect(recall(memory, "Docs") == .init(subject: a, sure: false))
        note(&memory, b, first, minutes: 3); #expect(recall(memory, "Docs")?.subject == a)       // 30 of 33 minutes
        note(&memory, b, first, minutes: 1); #expect(recall(memory, "Docs") == nil)              // 30 of 34
        note(&memory, a, second, minutes: 10)
        learn(&memory, "Docs", a, day: 0); #expect(recall(memory, "Docs")?.sure == true)
        // The person's answer wins over timers, but is not sure against them.
        var other = memory; other.unlearn(review: UUID()); #expect(other == memory)
        memory = ActivityMemory(); note(&memory, a, first, minutes: 20); note(&memory, a, second, minutes: 20)
        learn(&memory, "Docs", b, day: 0); learn(&memory, "Docs", b, day: 1)
        #expect(recall(memory, "Docs") == .init(subject: b, sure: false))
    }

    @Test func subjectsFindTheTaskOfTheDay() {
        let series = UUID(), yesterday = today.adding(-1, calendar: calendar)
        let old = task("Chess", series: series, daysAgo: 1, done: true, planned: yesterday), new = task("Chess club", series: series, planned: today)
        let known = ActivitySubject(old)
        #expect(known.task(on: today, items: [old, new], calendar: calendar)?.id == new.id)
        #expect(known.task(on: yesterday, items: [old, new], calendar: calendar)?.id == old.id)
        // Without a series the title connects them, whatever its case.
        let plain = task("App", daysAgo: 1, done: true), again = task("app ", daysAgo: 0)
        #expect(ActivitySubject(plain).task(on: today, items: [plain, again], calendar: calendar)?.id == again.id)
        // A renamed task is still the same one.
        var renamed = again; renamed.title = "Release"
        #expect(ActivitySubject(again).task(on: today, items: [renamed], calendar: calendar)?.id == renamed.id)
        var gone = plain; gone.deletedAt = now
        #expect(ActivitySubject(plain).task(on: today, items: [gone], calendar: calendar) == nil)
        #expect(subject(.leisure).task(on: today, items: [plain], calendar: calendar) == nil)
        #expect(ActivitySubject(ActivityChoice(kind: .unreadable), items: []) == nil)
        #expect(ActivitySubject(ActivityChoice(kind: .newTask, title: "A"), items: [])!.isSame(as: subject(.newTask)))
    }

    @Test func titlesCompareWithoutCaseAccentsAndSpaces() {
        for (a, b) in [("Chess", "chess"), ("Café", "cafe"), ("Cafe\u{301} plan", "CAFÉ PLAN"), (" Chess ", "chess"), ("Їжа", "їжа"), ("Résumé", "resume")] {
            #expect(ActivitySubject.sameTitle(a, b) && ActivitySubject.sameTitle(b, a), "\(a) \(b)")
        }
        for (a, b) in [("Chess", "Chest"), ("Chess", "Chess club"), ("Café", "Cafes"), ("Їжа", "Їзда"), ("Task 1", "Task 12")] {
            #expect(!ActivitySubject.sameTitle(a, b) && !ActivitySubject.sameTitle(b, a), "\(a) \(b)")
        }
    }

    @Test func undoForgetAndExpiryRemoveOnlyWhatTheyShould() throws {
        var memory = ActivityMemory()
        let review = UUID(), a = subject(.leisure)
        learn(&memory, "One", a, day: 0, review: review); learn(&memory, "Two", a, day: 0, review: review); learn(&memory, "Two", a, day: 1)
        memory.unlearn(review: review)
        #expect(memory.windows.keys.sorted() == ["app|Two"] && recall(memory, "Two")?.sure == false)
        learn(&memory, "Old", a, day: -100)
        #expect(try JSONDecoder().decode(ActivityMemory.self, from: JSONEncoder().encode(memory)) == memory)
        memory.prune(now: now); #expect(memory.windows.count == 1)
        memory.forget("app|Two"); #expect(memory.windows.isEmpty)
        for index in 0..<(ActivityMemory.capacity + 5) { learn(&memory, "W" + String(repeating: "x", count: index + 1), a, day: index) }
        #expect(memory.windows.count == ActivityMemory.capacity && memory.windows["app|Wx"] == nil)
    }
}

@Suite @MainActor struct DayReviewTests {
    let calendar = LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Kyiv")!)
    let base: Date, day: LocalDay
    init() {
        base = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 10))!
        day = LocalDay(base, calendar: calendar)
    }
    func at(_ minutes: Double) -> Date { base + minutes * 60 }
    func entry(_ start: Double, _ end: Double, _ choice: ActivityChoice, title: String = "A", sure: Bool = false) -> TrialEntry {
        TrialEntry(id: UUID(), start: at(start), end: at(end), bundleID: "app", windowTitle: title, choice: choice, sure: sure)
    }
    func item(_ title: String, planned: Bool = false) -> TodoItem {
        TodoItem(id: UUID(), title: title, createdAt: base - 86_400, updatedAt: base, completedAt: nil, plannedDay: planned ? day : nil)
    }
    func choice(_ item: TodoItem) -> ActivityChoice { ActivityChoice(kind: .task, taskID: item.id, title: item.title) }
    func session(_ start: Double, _ end: Double?, origin: SessionOrigin = .timer) -> WorkSession {
        WorkSession(id: UUID(), taskID: UUID(), startedAt: at(start), endedAt: end.map(at), origin: origin)
    }
    func review(_ entries: [TrialEntry], _ items: [TodoItem] = [], _ sessions: [WorkSession] = []) -> DayReview {
        DayReview(entries: entries, items: items, sessions: sessions, day: day, now: at(300), calendar: calendar)
    }

    @Test func oneLinePerTaskWithTheLongestFirst() {
        let app = item("App"), later = item("app", planned: true)
        let result = review([entry(0, 10, .leisure, title: "Video"), entry(10, 30, choice(app), title: "Xcode"), entry(30, 31, choice(later), title: "Xcode (2)"),
                             entry(40, 50, choice(later), title: "Docs", sure: true), entry(60, 61, ActivityChoice(kind: .newTask, title: "Call"))], [app, later])
        #expect(result.pending.map(\.choice.kind) == [.task, .leisure])
        let group = result.pending[0]
        #expect(group.choice.taskID == later.id && group.entries.count == 3 && !group.sure && group.seconds == 31 * 60)
        #expect(group.windows.map(\.seconds) == [21 * 60, 10 * 60] && group.windows[0].entries.count == 2)
        #expect(result.other.count == 1 && result.seconds == 41 * 60)
        // Ten minutes apart, so two sessions.
        #expect(group.stretches.map(\.milliseconds) == [21 * 60_000, 10 * 60_000])
    }

    @Test func pausesAreBridgedUnlessSomethingElseHappened() {
        let app = item("App"), c = choice(app)
        #expect(review([entry(0, 10, c), entry(14, 20, c)], [app]).pending[0].stretches == [.init(start: at(0), end: at(20), milliseconds: 16 * 60_000)])
        #expect(review([entry(0, 10, c), entry(16, 20, c)], [app]).pending[0].stretches.count == 2)
        #expect(review([entry(0, 10, c), entry(11, 13, .leisure), entry(14, 20, c)], [app]).pending[0].stretches.count == 2)
        #expect(review([entry(0, 10, c), entry(14, 20, c)], [app], [session(11, 12)]).pending[0].stretches.count == 2)
    }

    @Test func timeOfOtherSessionsIsLeftOut() {
        let app = item("App"), c = choice(app)
        func parts(_ sessions: [WorkSession]) -> [DetectedStretch] { review([entry(0, 60, c)], [app], sessions).pending[0].stretches }
        #expect(parts([session(10, 20)]) == [.init(start: at(0), end: at(10), milliseconds: 600_000), .init(start: at(20), end: at(60), milliseconds: 2_400_000)])
        #expect(parts([session(-10, 5), session(50, nil)]) == [.init(start: at(5), end: at(50), milliseconds: 2_700_000)])
        #expect(parts([session(-10, 90)]).isEmpty)
        #expect(parts([session(0, 0, origin: .manual)]).count == 1)
    }

    @Test func smallPiecesAndReviewedOnesAreApart() {
        var old = entry(0, 10, .leisure); old.reviewed = true
        var a = entry(20, 30, .leisure), b = entry(30, 40, .leisure, title: "B")
        let id = UUID(), app = item("App")
        for i in [0, 1] { var e = i == 0 ? a : b; e.reviewed = true; e.review = id; e.sessions = [id]; e.correction = choice(app); if i == 0 { a = e } else { b = e } }
        let result = review([b, old, a, entry(50, 51.9, choice(app))], [app])
        #expect(result.pending.isEmpty && result.other.count == 1 && result.seconds == 0)
        #expect(result.done.map(\.entries.count) == [1, 2] && result.done[1].sessions == [id] && result.done[1].choice.taskID == app.id && result.done[1].seconds == 1200)
    }

    @Test func intervalsKeepTheirLengthAcrossTheClockChange() {
        // Kyiv, 25 October 2026: 04:00 becomes 03:00.
        let start = calendar.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 2, minute: 30))!
        let e = TrialEntry(id: UUID(), start: start, end: start + 3 * 3600, bundleID: "a", windowTitle: "A", choice: .leisure, sure: true)
        let result = DayReview(entries: [e], items: [], sessions: [], day: LocalDay(start, calendar: calendar), now: start + 9999, calendar: calendar)
        #expect(result.pending[0].stretches[0].milliseconds == 3 * 3_600_000)
    }

    /// The Overview asks for this whenever it is drawn.
    @Test func aBusyDayWithLongHistoryStaysFast() {
        let items = (0..<10_000).map { item("Task \($0)") }
        let sessions: [WorkSession] = (0..<10_000).map { (i: Int) -> WorkSession in
            let start = Double(-30 * (i + 1))
            return session(start, start + 20)
        }
        let entries: [TrialEntry] = (0..<300).map { (i: Int) -> TrialEntry in
            let start = Double(2 * i), title = "W" + String(repeating: "x", count: i % 40)
            return entry(start, start + 2, choice(items[9_000 + i % 12]), title: title)
        }
        var pending = 0
        let time = ContinuousClock().measure { pending = review(entries, items, sessions).pending.count }
        print("[daily review] \(time)")
        #expect(pending == 12 && time < .milliseconds(500))
    }
}
