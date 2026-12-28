import Foundation
import Testing
@testable import Disciplina

/// Builds small data sets around one fixed "now": Thursday, 24 December 2026, 15:00.
@MainActor struct ProgressFixture {
    var calendar: Calendar = { var c = LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Kyiv")!); c.firstWeekday = 2; return c }()
    var tasks: [TodoItem] = [], goals: [Goal] = [], milestones: [Milestone] = [], sessions: [WorkSession] = [], entries: [GoalEntry] = []
    var now: Date

    init(_ year: Int = 2026, _ month: Int = 12, _ day: Int = 24, hour: Int = 15) {
        now = Date(timeIntervalSince1970: 0)
        now = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }
    var data: ProgressData { ProgressData(tasks: tasks, goals: goals, milestones: milestones, goalEntries: Dictionary(grouping: entries, by: \.goalID), activity: ActivitySummary(sessions: sessions), now: now, calendar: calendar) }
    var today: LocalDay { data.today }
    func ago(_ days: Int, hours: Double = 0) -> Date { calendar.date(byAdding: .day, value: -days, to: now)! - hours * 3600 }

    @discardableResult mutating func goal(_ title: String, created: Int = 0, target: Int? = nil, done: Int = 0, of count: Int = 0, doneAgo: Int = 0) -> UUID {
        let id = UUID()
        goals.append(Goal(id: id, title: title, successCriteria: "Done", targetDay: target.map { today.adding($0, calendar: calendar) }, createdAt: ago(created), updatedAt: ago(created)))
        for index in 0..<count {
            milestones.append(Milestone(id: UUID(), goalID: id, title: "Step \(index + 1)", sortOrder: index, createdAt: ago(created), updatedAt: ago(created),
                                        completedAt: index < done ? ago(doneAgo) : nil))
        }
        return id
    }
    @discardableResult mutating func task(_ title: String, goal: UUID? = nil, created: Int = 0, completed: Int? = nil, planned: Int? = nil, type: TaskType? = .work, status: TaskStatus? = nil) -> UUID {
        let task = TodoItem(id: UUID(), title: title, createdAt: ago(created), updatedAt: ago(created), completedAt: completed.map { ago($0) }, status: status, goalID: goal,
                            plannedDay: planned.map { today.adding($0, calendar: calendar) }, planOrder: planned == nil ? nil : Int64(tasks.count), taskType: type)
        tasks.append(task)
        return task.id
    }
    mutating func time(_ minutes: Int, on task: UUID, goal: UUID? = nil, daysAgo: Int = 0, hoursAgo: Double = 3) {
        let start = ago(daysAgo, hours: hoursAgo), id = UUID(), ms = Int64(minutes) * 60_000
        sessions.append(WorkSession(id: id, taskID: task, startedAt: start, endedAt: start + Double(minutes) * 60, accumulatedMilliseconds: ms, lastCheckpointAt: start, endReason: .paused, goalIDAtStart: goal,
            allocations: [DailyAllocation(id: UUID(), sessionID: id, day: LocalDay(start, calendar: calendar), timeZoneID: calendar.timeZone.identifier, milliseconds: ms, provenance: .measured)]))
    }
    func advice(_ history: AdviceHistory = AdviceHistory(), limit: Int = 100) -> [Recommendation] { Recommendation.make(data, history: history, limit: limit) }
    func kinds() -> [Recommendation.Kind] { advice().map(\.kind) }
}

@Suite @MainActor struct GoalPaceTests {
    @Test func behindOnlyWhenAWholeMilestoneIsMissing() {
        #expect(GoalPace.state(completed: 3, count: 10, daysLeft: 6, elapsed: 3) == .onPace)           // 3 of 10 days used
        #expect(GoalPace.state(completed: 2, count: 10, daysLeft: 6, elapsed: 3) == .behind(milestones: 1))
        #expect(GoalPace.state(completed: 2, count: 10, daysLeft: 5, elapsed: 4) == .behind(milestones: 2))
        #expect(GoalPace.state(completed: 0, count: 3, daysLeft: 7, elapsed: 2) == .onPace)            // 0.6 milestones is not a whole one
        #expect(GoalPace.state(completed: 5, count: 10, daysLeft: 6, elapsed: 3) == .onPace)
        #expect(GoalPace.state(completed: 0, count: 5, daysLeft: 0, elapsed: 0) == .onPace)            // created and due today
        #expect(GoalPace.state(completed: 9, count: 10, daysLeft: 0, elapsed: 30) == .onPace)          // the last day is not over
        #expect(GoalPace.state(completed: 9, count: 10, daysLeft: -1, elapsed: 30) == .overdue(days: 1))
        #expect(GoalPace.state(completed: 10, count: 10, daysLeft: -1, elapsed: 30) == .finished)
        #expect(GoalPace.state(completed: 1, count: 5, daysLeft: nil, elapsed: 90) == .noDate)
        #expect(GoalPace.state(completed: 0, count: 0, daysLeft: 5, elapsed: 90) == .noMilestones)
        #expect(GoalPace.state(completed: 0, count: 0, daysLeft: -2, elapsed: 90) == .overdue(days: 2))
        // A device clock moved back must not divide by zero or go negative.
        #expect(GoalPace.state(completed: 0, count: 5, daysLeft: 0, elapsed: -4) == .onPace)
    }

    @Test func milestoneOnlyGoalHasAPaceWithoutRecordedTime() throws {
        var f = ProgressFixture()
        f.goal("Push-ups", created: 22, target: 9, done: 22, of: 30)
        let pace = try #require(GoalPace.all(f.data).first)
        #expect(pace.state == .onPace && pace.daysLeft == 9 && pace.nextMilestone == "Step 23")
        #expect(pace.weekMilliseconds == 0 && pace.weekMilestones == 22 && pace.progressedToday)
        #expect(pace.summary == "On pace · 8 milestones to go · 9 days left")
        #expect(pace.weekText == "This week: 22 milestones")
    }

    @Test func lastProgressIsTheLatestOfMilestoneTaskAndTime() {
        var f = ProgressFixture()
        let a = f.goal("A", created: 40, done: 1, of: 3, doneAgo: 20), b = f.goal("B", created: 40), c = f.goal("C", created: 5)
        f.task("x", goal: a, created: 30, completed: 12)
        f.time(30, on: f.task("y", goal: b, created: 30), goal: b, daysAgo: 9)
        let days = Dictionary(uniqueKeysWithValues: GoalPace.all(f.data).map { ($0.id, $0.daysSinceProgress) })
        #expect(days[a] == 12 && days[b] == 9 && days[c] == 5)
    }

    @Test func daysAreCountedAcrossDaylightSavingAndYears() {
        let calendar = ProgressFixture().calendar
        func day(_ y: Int, _ m: Int, _ d: Int) -> LocalDay { LocalDay(calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!, calendar: calendar) }
        #expect(day(2026, 3, 28).days(to: day(2026, 3, 30), calendar: calendar) == 2)
        #expect(day(2026, 10, 24).days(to: day(2026, 10, 26), calendar: calendar) == 2)
        #expect(day(2026, 12, 31).days(to: day(2027, 1, 1), calendar: calendar) == 1)
        #expect(day(2027, 1, 2).adding(-3, calendar: calendar) == day(2026, 12, 30))
        #expect(day(2028, 2, 28).adding(2, calendar: calendar) == day(2028, 3, 1))
    }

    @Test func weekComparesWithTheSamePointLastWeek() {
        var f = ProgressFixture()   // Thursday 15:00, weeks start on Monday
        let work = f.task("Work"), rest = f.task("Chess", type: .leisure), other = f.task("Other", type: nil)
        f.time(60, on: work, daysAgo: 1); f.time(30, on: rest); f.time(10, on: other)
        f.time(500, on: work, daysAgo: 4)                       // Sunday belongs to last week, but after this weekday
        f.time(40, on: work, daysAgo: 9)                        // last Tuesday
        f.time(120, on: work, daysAgo: 7, hoursAgo: 1)          // last Thursday 14:00–16:00: one hour before this time
        f.time(90, on: work, daysAgo: 7, hoursAgo: -2)          // last Thursday 17:00: later than now
        let week = WeekTotals(f.data)
        #expect(week.work == 60 * 60_000 && week.leisure == 30 * 60_000 && week.unclassified == 10 * 60_000)
        #expect(week.total == 100 * 60_000 && week.previous == 100 * 60_000)
        #expect(week.comparison == "About the same as this time last week")
        #expect(WeekTotals.comparison(7_200_000, 3_600_000, "than x") == "1h 0m more than x")
        #expect(WeekTotals(ProgressFixture().data).comparison == "Nothing recorded yet")
    }
}

@Suite @MainActor struct RecommendationTests {
    @Test func emptyDataAndHealthyGoalsNeedNothing() {
        #expect(ProgressFixture().advice().isEmpty)
        var f = ProgressFixture()
        f.goal("Fine", created: 5, target: 5, done: 5, of: 10)
        f.goal("New without steps")
        #expect(f.advice().isEmpty)
    }

    @Test func lateAndFinishedGoalsAskForADecision() throws {
        var f = ProgressFixture()
        let late = f.goal("Late", created: 30, target: -3, done: 1, of: 4), done = f.goal("Done", created: 30, target: 3, done: 2, of: 2)
        let advice = f.advice()
        #expect(advice.map(\.kind) == [.overdue, .finished])
        #expect(advice.map(\.action) == [.openGoal(late), .openGoal(done)])
        #expect(advice[0].reason == "It was due 3 days ago, with 3 of 4 milestones left. Set a new date or mark it achieved.")
        f.goals[0].status = .archived; f.goals[1].status = .achieved
        #expect(f.advice().isEmpty)
    }

    @Test func behindPlansTheTaskInProgressElseTheFirstOpenOne() throws {
        var f = ProgressFixture()
        let goal = f.goal("Kotlin", created: 20, target: 9, done: 2, of: 10, doneAgo: 3)
        #expect(f.advice().first?.action == .openGoal(goal))
        f.task("Later", goal: goal, planned: 2)
        #expect(f.advice().first?.action == .openGoal(goal), "a task planned for later stays there")
        let open = f.task("Read chapter", goal: goal)
        #expect(f.advice().first?.action == .plan(open))
        let started = f.task("Exercises", goal: goal, created: 3, status: .inProgress)
        let advice = try #require(f.advice().first)
        #expect(advice.kind == .behind && advice.action == .plan(started) && advice.title == "Plan “Exercises” for today")
        #expect(advice.reason == "“Kotlin” is 4 milestones behind: 2 of 10 done, 9 days left.")
        f.task("Planned", goal: goal, planned: 0)
        #expect(f.advice().isEmpty, "a planned task is enough")
    }

    @Test func workOnTheGoalTodaySilencesIt() {
        var f = ProgressFixture()
        let goal = f.goal("Kotlin", created: 20, target: 9, done: 2, of: 10, doneAgo: 3)
        f.time(5, on: f.task("Read", goal: goal), goal: goal)
        #expect(!f.kinds().contains(.behind))
    }

    @Test func stalledStartsAtSevenDays() {
        var f = ProgressFixture()
        f.goal("Six", created: 6)
        #expect(f.advice().isEmpty)
        f.goal("Seven", created: 7)
        #expect(f.kinds() == [.stalled])
        #expect(f.advice()[0].reason == "“Seven” has had no progress for 7 days. It has no open task to plan.")
    }

    @Test func leftoversOnlyWhenNothingIsPlannedToday() {
        var f = ProgressFixture()
        f.task("Older", planned: -3)
        let recent = f.task("Recent", planned: -1)
        f.task("Tomorrow", planned: 1)
        #expect(f.advice().map(\.action) == [.plan(recent)])
        #expect(f.advice()[0].reason == "2 tasks are unfinished from earlier days, and nothing is planned for today.")
        f.task("Finished today", completed: 0, planned: 0)
        #expect(f.advice().isEmpty, "a finished plan is a plan")
    }

    @Test func sameWorkAcrossDaysIsAddedUpAndLinked() throws {
        var f = ProgressFixture()
        f.goal("Release")
        let first = f.task("App", created: 1, completed: 1, type: nil), second = f.task("app ", type: nil)
        f.time(60, on: first, daysAgo: 1); f.time(59, on: second)
        #expect(f.advice().isEmpty)
        f.time(1, on: second)
        let link = try #require(f.advice().first)
        #expect(link.kind == .unlinked && link.action == .linkGoal([second]), "only the open task can still collect time")
        // Hiding it brings up the other question about the same task.
        var history = AdviceHistory(); history.record(link, used: false, at: f.now)
        let type = try #require(f.advice(history).first)
        #expect(type.kind == .untyped && type.action == .setType([first, second]))
    }

    @Test func leisureFinishedOrOldWorkIsNotLinked() {
        var f = ProgressFixture()
        f.time(200, on: f.task("Chess", type: .leisure))
        f.time(200, on: f.task("Finished", completed: 0))
        f.time(200, on: f.task("Old"), daysAgo: 7)
        f.goal("Goal")
        #expect(f.advice().isEmpty)
        f.goals = []
        f.time(200, on: f.task("Work"))
        #expect(f.advice().isEmpty, "without goals there is nothing to link to")
    }

    @Test func undatedGoalAsksForADateAndOnlyOncePerGoal() {
        var f = ProgressFixture()
        f.goal("Job", created: 5, done: 2, of: 5)
        #expect(f.kinds() == [.undated])
        f = ProgressFixture()
        f.goal("Job", created: 50, done: 2, of: 5, doneAgo: 20)
        #expect(f.kinds() == [.stalled])
    }

    @Test func mostImportantThreeInAStableOrder() {
        var f = ProgressFixture()
        for index in 1...3 { f.goal("Undated \(index)", of: index) }
        f.goal("A little behind", created: 10, target: 9, done: 4, of: 10, doneAgo: 1)
        f.goal("Far behind", created: 10, target: 9, done: 0, of: 10)
        f.goal("Late", created: 10, target: -1, of: 1)
        let advice = f.advice(limit: 3)
        #expect(advice.map(\.kind) == [.overdue, .behind, .behind])
        #expect(advice[1].title.contains("Far behind"))
        f.goals.reverse(); f.milestones.reverse()
        #expect(f.advice(limit: 3) == advice)
        #expect(Set(f.advice().map(\.id)).count == f.advice().count)
    }

    @Test func oneTaskIsOfferedOnce() {
        var f = ProgressFixture()
        let goal = f.goal("Stalled", created: 30)
        f.task("Left", goal: goal, created: 10, planned: -8)
        #expect(f.kinds() == [.stalled])
    }

    @Test func notNowHidesForSevenDays() throws {
        var f = ProgressFixture()
        f.goal("Stalled", created: 30)
        let item = try #require(f.advice().first)
        var history = AdviceHistory()
        history.record(item, used: false, at: f.now)
        #expect(f.advice(history).isEmpty)
        f.now = f.now + 7 * AdviceHistory.day - 1
        #expect(f.advice(history).isEmpty)
        f.now += 1
        #expect(f.advice(history).count == 1)
        history.showAll()
        #expect(history.entries.isEmpty)
    }

    @Test func threeDismissalsHideTheKindUnlessItWasUsed() {
        let start = ProgressFixture().now, day = AdviceHistory.day
        func item(_ subject: String, _ kind: Recommendation.Kind = .undated) -> Recommendation {
            Recommendation(kind: kind, subject: subject, title: "", reason: "", action: .openGoal(UUID()))
        }
        var history = AdviceHistory()
        history.record(item("a"), used: false, at: start); history.record(item("b"), used: false, at: start + 10 * day)
        #expect(!history.hides(item("d"), at: start + 20 * day))
        history.record(item("c"), used: false, at: start + 20 * day)
        #expect(history.hides(item("d"), at: start + 20 * day) && history.hides(item("d"), at: start + 49 * day))
        #expect(!history.hides(item("d", .stalled), at: start + 20 * day))
        #expect(!history.hides(item("d"), at: start + 50 * day))

        var used = AdviceHistory()
        used.record(item("a"), used: false, at: start); used.record(item("b"), used: false, at: start)
        used.record(item("b"), used: true, at: start); used.record(item("c"), used: false, at: start)
        #expect(!used.hides(item("d"), at: start))

        var slow = AdviceHistory()
        for index in 0..<3 { slow.record(item("\(index)"), used: false, at: start + Double(index) * 16 * day) }
        #expect(!slow.hides(item("d"), at: start + 32 * day))
        slow.record(item("z"), used: false, at: start + 90 * day)
        #expect(slow.entries.count == 2, "entries older than 60 days are dropped")
    }

    @Test func historySurvivesSaving() throws {
        var history = AdviceHistory()
        history.record(Recommendation(kind: .behind, subject: "g", title: "", reason: "", action: .openGoal(UUID())), used: false, at: ProgressFixture().now)
        history.notifiedOn = ProgressFixture().today
        #expect(try JSONDecoder().decode(AdviceHistory.self, from: JSONEncoder().encode(history)) == history)
    }
}

@Suite @MainActor struct WeeklyReviewTests {
    @Test func tellsWhatMovedWhatStoppedAndWhatIsNext() {
        var f = ProgressFixture()
        let moving = f.goal("App", created: 30, done: 1, of: 4)
        f.goal("Job", created: 30, of: 3)
        f.goal("Created this week", created: 1)
        f.task("Fix", goal: moving, completed: 1)
        f.time(90, on: f.task("Code", goal: moving), goal: moving)
        let review = WeeklyReview(f.data, week: f.now)
        #expect(review.moved == ["App: 1 milestone done, 1 task done, 1h 30m recorded"])
        #expect(review.stalled == ["Job"])
        #expect(review.total == "You recorded 1h 30m so far. Nothing to compare with yet.")
        #expect(review.suggestion == "Next week, make time for “Job”: it has had no progress for 30 days. Next milestone: “Step 1”.")
    }

    @Test func behindComesFirstAndPastWeeksHaveNoSuggestion() {
        var f = ProgressFixture()
        f.goal("Still", created: 60, of: 1)
        f.goal("Behind", created: 20, target: 9, done: 2, of: 10, doneAgo: 8)
        #expect(WeeklyReview(f.data, week: f.now).suggestion == "Next week, put “Behind” first: it is 4 milestones behind. Next milestone: “Step 3”.")
        let past = WeeklyReview(f.data, week: f.ago(8))
        #expect(past.suggestion == nil && past.moved == ["Behind: 2 milestones done"] && past.stalled == ["Still"])
        #expect(past.total == "No time recorded.")
    }

    @Test func emptyAndFutureWeeks() {
        var f = ProgressFixture()
        #expect(WeeklyReview(f.data, week: f.now) .moved.isEmpty)
        f.goal("Goal", created: 30)
        #expect(WeeklyReview(f.data, week: f.ago(-14)).stalled.isEmpty, "a week that has not happened is not a standstill")
    }
}
