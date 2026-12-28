import Foundation
import Testing
@testable import Disciplina

extension ProgressFixture {
    /// A goal measured by a number or habit. `amounts` maps days ago to amounts.
    @discardableResult mutating func measured(_ title: String, _ kind: GoalMeasure.Kind = .number, target: Int = 0, unit: String = "", period: GoalMeasure.Period = .once,
                                              created: Int = 0, due: Int? = nil, weekdays: [Int]? = nil, amounts: [Int: Int] = [:]) -> UUID {
        let id = goal(title, created: created, target: due), start = today.adding(-created, calendar: calendar), index = goals.count - 1
        goals[index].measure = kind == .habit ? .habit(start: start) : .number(target: target, unit: unit, period: period, start: start)
        if let weekdays { try! goals[index].setWeekdays(weekdays, today: today) }
        let today = today                                                   // building `data` for every entry would be slow
        for (days, amount) in amounts {
            entries.append(GoalEntry(id: UUID(), goalID: id, amount: amount, day: LocalDay(ordinal: today.ordinal - days), createdAt: now, updatedAt: now))
        }
        return id
    }
    func pace(_ index: Int = 0) -> GoalPace { GoalPace.all(data)[index] }
}

private func day(_ y: Int, _ m: Int, _ d: Int) -> LocalDay {
    let calendar = LocalDay.calendar(timeZone: TimeZone(identifier: "UTC")!)
    return LocalDay(calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!, calendar: calendar)
}
private let notWednesday = [1, 2, 3, 5, 6, 7]

@Suite @MainActor struct GoalMeasureTests {
    @Test func dayNumbersAgreeWithTheCalendar() {
        let calendar = LocalDay.calendar(timeZone: TimeZone(identifier: "UTC")!)
        var date = calendar.date(from: DateComponents(year: 1999, month: 12, day: 25, hour: 12))!, number = LocalDay(date, calendar: calendar).ordinal
        for _ in 0..<12_000 {
            let value = LocalDay(date, calendar: calendar)
            guard value.ordinal == number, LocalDay(ordinal: number) == value, value.weekday == calendar.component(.weekday, from: date) else {
                Issue.record("Wrong at \(value)"); return
            }
            date = calendar.date(byAdding: .day, value: 1, to: date)!; number += 1
        }
        #expect(day(1970, 1, 1).ordinal == 0 && day(1, 1, 1).ordinal == -719_162 && LocalDay(ordinal: -719_162) == day(1, 1, 1))
    }

    @Test func periodsFollowWeekStartsMonthEndsAndYears() {
        func bounds(_ period: GoalMeasure.Period, _ day: LocalDay, first: Int = 2) -> [LocalDay] {
            let range = MeasureProgress.period(period, containing: day.ordinal, firstWeekday: first)!
            return [LocalDay(ordinal: range.lowerBound), LocalDay(ordinal: range.upperBound)]
        }
        #expect(bounds(.weekly, day(2026, 12, 31)) == [day(2026, 12, 28), day(2027, 1, 3)])
        #expect(bounds(.weekly, day(2026, 12, 27)) == [day(2026, 12, 21), day(2026, 12, 27)])
        #expect(bounds(.weekly, day(2026, 12, 27), first: 1) == [day(2026, 12, 27), day(2027, 1, 2)])
        #expect(bounds(.monthly, day(2026, 12, 31)) == [day(2026, 12, 1), day(2026, 12, 31)])
        #expect(bounds(.monthly, day(2027, 2, 28)) == [day(2027, 2, 1), day(2027, 2, 28)])
        #expect(bounds(.monthly, day(2028, 2, 1)) == [day(2028, 2, 1), day(2028, 2, 29)])
        #expect(bounds(.monthly, day(2026, 11, 30)) == [day(2026, 11, 1), day(2026, 11, 30)])
        #expect(MeasureProgress.period(.once, containing: 0, firstWeekday: 2) == nil)
    }

    @Test func numberIsBehindFromOneFullDaysShare() {
        // 10 days, 100 a day; 4 are used, so 400 is even.
        func state(_ done: Int) -> GoalPace.State {
            var f = ProgressFixture(); f.measured("N", target: 1000, created: 4, due: 5, amounts: [1: done]); return f.pace().state
        }
        #expect(state(400) == .onPace && state(301) == .onPace)
        #expect(state(300) == .short(amount: 100, days: 1))
        #expect(state(150) == .short(amount: 250, days: 2))
        #expect(state(999) == .onPace && state(1000) == .finished && state(1500) == .finished)
        var f = ProgressFixture()
        f.measured("Late", target: 10, created: 9, due: -2, amounts: [3: 4]); f.measured("Free", target: 10, created: 9)
        #expect(f.pace(0).state == .overdue(days: 2) && f.pace(1).state == .noDate)
        // Created today, and every share is smaller than one.
        f = ProgressFixture(); f.measured("New", target: 3, created: 0, due: 30)
        #expect(f.pace().state == .onPace)
    }

    @Test func restDaysAreNeitherUsedNorMissed() {
        // Created on Wednesday the 23rd, due on Friday the 25th; today is Thursday.
        var f = ProgressFixture()
        f.measured("Push-ups", target: 120 * 2, unit: "push-ups", created: 1, due: 1, weekdays: notWednesday)
        #expect(f.pace().state == .onPace && f.pace().measure?.used == 0 && f.pace().measure?.total == 2)
        f = ProgressFixture()
        f.measured("Push-ups", target: 120 * 3, unit: "push-ups", created: 1, due: 1)
        #expect(f.pace().state == .short(amount: 120, days: 1))
        #expect(f.pace().summary == "120 behind, about 1 day · 360 to go · 1 day left")
        // A month like the one this was built for: 34 days with five Wednesdays.
        f = ProgressFixture()
        f.measured("Month", target: 3600, unit: "push-ups", created: 24, due: 9, weekdays: notWednesday, amounts: [1: 2640])
        #expect(f.pace().measure?.used == 20 && f.pace().measure?.total == 29 && f.pace().state == .onPace)
    }

    @Test func weekdayChangesLeaveEarlierDaysAlone() throws {
        var f = ProgressFixture()
        f.measured("H", .habit, created: 20)
        try f.goals[0].setWeekdays(notWednesday, today: f.today.adding(-10, calendar: f.calendar))
        #expect(f.goals[0].activeDays?.count == 1 && !Goal.Schedule(f.goals[0]).isActive(day(2026, 12, 2).ordinal))  // the first choice covers everything
        try f.goals[0].setWeekdays([1, 2, 3, 4, 5, 6, 7], today: f.today)
        let schedule = Goal.Schedule(f.goals[0])
        #expect(!schedule.isActive(day(2026, 12, 23).ordinal) && schedule.isActive(day(2026, 12, 30).ordinal))
        try f.goals[0].setWeekdays([2], today: f.today)                       // the same day replaces
        #expect(f.goals[0].activeDays?.count == 2 && f.goals[0].weekdays == [2])
        #expect(throws: GoalError.self) { try f.goals[0].setWeekdays([], today: f.today) }
        #expect(throws: GoalError.self) { try f.goals[0].setWeekdays([8], today: f.today) }
        f = ProgressFixture(); f.goal("Plain")
        try f.goals[0].setWeekdays(notWednesday, today: f.today); try f.goals[0].setWeekdays(ActiveDays.everyDay, today: f.today)
        #expect(f.goals[0].activeDays == nil)
    }

    @Test func repeatingNumbersStartAgainAndKeepResults() throws {
        var f = ProgressFixture()
        let id = f.measured("Monthly", target: 3100, unit: "km", period: .monthly, created: 60, amounts: [0: 100, 23: 900, 24: 500, 50: 70])
        let pace = f.pace(), measure = try #require(pace.measure)
        #expect(measure.done == 1000 && measure.lastDay == day(2026, 12, 31) && pace.daysLeft == 7)
        #expect(measure.text == "\(1000.formatted()) of \(3100.formatted()) km this month")
        #expect(pace.state == .short(amount: 1300, days: 13))                 // 23 of 31 days used
        let past = MeasureProgress.past(goal: f.goals[0], entries: f.entries, today: f.today, firstWeekday: 2)
        #expect(past.map(\.done) == [570, 0] && past.map(\.first) == [day(2026, 11, 1), day(2026, 10, 1)])
        f.entries.append(GoalEntry(id: UUID(), goalID: id, amount: 2100, day: f.today, createdAt: f.now, updatedAt: f.now))
        #expect(f.pace().state == .reached && f.pace().summary == "Done for this month")
        #expect(f.advice().isEmpty)                                          // never "mark it achieved"
    }

    @Test func aGoalCreatedMidPeriodIsJudgedFromItsFirstDay() {
        var f = ProgressFixture()
        f.measured("Joined late", target: 3100, period: .monthly, created: 2)
        #expect(f.pace().state == .short(amount: 200, days: 2))               // two days, not 23
        f = ProgressFixture(); f.measured("Today", target: 3100, period: .monthly)
        #expect(f.pace().state == .onPace)
    }

    @Test func habitCountsStreaksAndMissesOnActiveDaysOnly() {
        // Monday to Wednesday before Thursday the 24th; Wednesday is a rest day.
        var f = ProgressFixture()
        f.measured("Read", .habit, created: 30, weekdays: notWednesday, amounts: [2: 1, 3: 1, 4: 1, 6: 1])
        var measure = f.pace().measure!
        #expect(measure.done == 2 && measure.target == 6 && measure.streak == 3 && measure.missed == 0)
        #expect(measure.text == "2 of 6 days this week, 3 in a row" && f.pace().state == .onPace)
        f = ProgressFixture(); f.measured("Read", .habit, created: 30, weekdays: notWednesday, amounts: [3: 1])
        #expect(f.pace().measure?.missed == 1 && f.pace().state == .onPace)   // Tuesday only; Wednesday rests, today is not over
        f = ProgressFixture(); f.measured("Read", .habit, created: 30, weekdays: notWednesday, amounts: [4: 1])
        #expect(f.pace().state == .missed(days: 2))
        f.entries.append(GoalEntry(id: UUID(), goalID: f.goals[0].id, amount: 1, day: f.today, createdAt: f.now, updatedAt: f.now))
        measure = f.pace().measure!
        #expect(measure.missed == 0 && measure.streak == 1 && f.pace().state == .onPace)
        // New habits owe nothing for days before they began.
        f = ProgressFixture(); f.measured("New", .habit, created: 1)
        #expect(f.pace().measure?.target == 5 && f.pace().measure?.missed == 1)
        // Two entries on one day are one day.
        f = ProgressFixture(); f.measured("Twice", .habit, created: 5, amounts: [0: 1])
        f.entries.append(f.entries[0]); #expect(f.pace().measure?.done == 1)
    }

    @Test func weeklyHoursAreShortFromOneHour() {
        func short(_ minutes: Int) -> Int64? { GoalPace.shortTime(minutes: 700, recorded: Int64(minutes) * 60_000, used: 3, total: 7) }
        #expect(short(241) == nil && short(240) == 60 * 60_000 && short(0) == 300 * 60_000 && short(900) == nil)
        #expect(GoalPace.shortTime(minutes: 700, recorded: 0, used: 0, total: 0) == nil)
        var f = ProgressFixture()
        let id = f.goal("Course", created: 30); f.goals[0].weeklyMinutes = 700
        f.time(100, on: f.task("Study", goal: id, planned: 1), goal: id, daysAgo: 1)
        #expect(f.pace().weekShort == 200 * 60_000 && f.pace().needsAttention && f.pace().summary == "Behind this week")
        #expect(f.pace().weekText == "This week: 1h 40m of 11h 40m, 3h 20m behind")
        #expect(f.advice().first?.reason.hasPrefix("“Course” has 1h 40m of 11h 40m this week, 3h 20m behind an even week.") == true)
    }

    @Test func adviceFitsTheMeasureAndRespectsRestDays() throws {
        var f = ProgressFixture()
        let id = f.measured("Push-ups", target: 1000, unit: "push-ups", created: 4, due: 5, amounts: [2: 150]), task = f.task("100 push-ups", goal: id, created: 3)
        var item = try #require(f.advice().first)
        #expect(item.kind == .behind && item.action == .plan(task))
        #expect(item.reason == "“Push-ups” is 250 push-ups behind, about 2 days: 150 of \(1000.formatted()) push-ups, 5 days left.")
        try f.goals[0].setWeekdays([1, 2, 3, 4, 6, 7], today: f.today)        // Thursdays off
        #expect(f.pace().isRestDay && f.advice().isEmpty && f.pace().summary.hasSuffix("rest day"))
        f = ProgressFixture(); f.measured("Read", .habit, created: 9)
        item = try #require(f.advice().first)
        #expect(item.reason == "You missed “Read” on its last 9 days. It has no open task to plan." && item.id.hasPrefix("progress:"))
        f = ProgressFixture(); f.measured("Saved", target: 50, unit: "books", created: 9, due: 3, amounts: [1: 50])
        #expect(f.advice().first?.reason == "You reached 50 books. Mark it achieved.")
        f = ProgressFixture(); f.measured("Late", target: 50, unit: "books", created: 9, due: -1, amounts: [1: 20])
        #expect(f.advice().first?.reason == "It was due 1 day ago, with 30 of 50 books left. Set a new date or mark it achieved.")
        f = ProgressFixture(); f.measured("Open", target: 50, unit: "books", created: 1, amounts: [1: 20])
        #expect(f.advice().first?.reason == "It has 30 books left. With a date, you can see if you’re on pace.")
    }

    @Test func milestoneGoalsUseRestDaysOnlyWhenSet() throws {
        var f = ProgressFixture()
        f.goal("Steps", created: 4, target: 5, done: 3, of: 10)
        #expect(f.pace().state == .behind(milestones: 1))
        try f.goals[0].setWeekdays(notWednesday, today: f.today)              // 3 of 8 active days used
        #expect(f.pace().state == .onPace)
        // Without rest days the result is what 1.7.0 calculated.
        var different = 0
        for used in 0..<40 { for left in 0..<40 { for done in 0..<12 {
            let missing = 12 * used / (used + left + 1) - done
            let before: GoalPace.State = missing >= 1 ? .behind(milestones: missing) : .onPace
            if GoalPace.state(completed: done, count: 12, daysLeft: left, used: used, total: used + left + 1) != before { different += 1 }
        } } }
        #expect(different == 0)
    }

    @Test func weeklyReviewTellsWhatWasAdded() {
        var f = ProgressFixture()
        f.measured("Push-ups", target: 1000, unit: "push-ups", created: 14, due: 5, amounts: [1: 100, 2: 50, 9: 70])
        f.measured("Read", .habit, created: 14, amounts: [1: 1, 2: 1])
        f.measured("Write", .habit, created: 14)
        let review = WeeklyReview(f.data, week: f.now)
        #expect(review.moved == ["Push-ups: 150 push-ups added", "Read: 2 days done"] && review.stalled == ["Write"])
        #expect(review.suggestion == "Next week, put “Write” first: it was missed on its last 14 days.")
    }

    @Test func manyEntriesStayQuick() {
        var f = ProgressFixture()
        for index in 0..<100 {
            f.measured("Goal \(index)", index.isMultiple(of: 2) ? .number : .habit, target: 9999, created: 700, due: 30, weekdays: notWednesday,
                       amounts: Dictionary(uniqueKeysWithValues: (0..<100).map { ($0 * 3, 5) }))
        }
        let data = f.data, clock = ContinuousClock()
        let time = clock.measure { _ = Recommendation.make(data); _ = GoalPace.all(data) }
        #expect(time < .milliseconds(1500))                                  // debug build; about ten times faster in the app
    }
}

@Suite @MainActor struct TitleNumberTests {
    @Test func readsOnlyRealAmounts() {
        #expect(TitleNumber.leading("120 Push-ups")?.value == 120 && TitleNumber.leading("960 - Mon Dec 7")?.value == 960)
        #expect(TitleNumber.leading("1,200")?.value == 1200 && TitleNumber.leading(" 30")?.value == 30 && TitleNumber.leading("3000 (all)")?.value == 3000)
        for title in ["Push-ups 120", "2.5 km run", "10:30 call", "3rd draft", "5% more", "0 bugs", "1,20 x", "", "99999999999999999999 x", ",5"] {
            #expect(TitleNumber.leading(title) == nil, "\(title)")
        }
        #expect(TitleNumber.unit(in: "3600 Push-ups/month") == "Push-ups" && TitleNumber.unit(in: "3000 push-ups this month") == "push-ups")
        #expect(TitleNumber.unit(in: "50 books in 2027") == "books" && TitleNumber.unit(in: "960 - Mon Dec 7") == nil && TitleNumber.unit(in: "Read") == nil)
    }

    @Test func conversionReadsRisingSteps() {
        func read(_ titles: [String], done: Set<Int> = []) -> GoalConversion {
            let date = Date(timeIntervalSince1970: 1_790_000_000), goal = Goal(id: UUID(), title: "300 Squats/month", successCriteria: "x", createdAt: date, updatedAt: date)
            return GoalConversion(goal: goal, milestones: titles.enumerated().map { index, title in
                Milestone(id: UUID(), goalID: goal.id, title: title, sortOrder: index, createdAt: date, updatedAt: date, completedAt: done.contains(index) ? date : nil)
            }, tasks: [])
        }
        var value = read(["100", "150 - Tue", "300"], done: [0, 1])
        #expect(value.target == 300 && value.unit == "Squats" && value.steps.map(\.amount) == [100, 50] && value.done == 150)
        value = read(["100", "200", "300"], done: [0, 2]); #expect(value.done == 200)      // a skipped step is not counted
        value = read(["Warm up", "200"], done: [0]); #expect(value.target == 300 && value.steps.isEmpty)
        value = read(["200", "200"], done: [0]); #expect(value.steps.isEmpty)
        value = read([]); #expect(value.target == 300 && value.done == 0)
    }
}

/// Amounts that tasks add, checked through the same store calls the app uses.
@Suite @MainActor struct GoalEntryTests {
    struct Setup { let repo: MemoryRepository, clock: FakeTime, store: TaskStore, task: UUID, goal: UUID }
    func setup(_ measure: GoalMeasure = .number(target: 1000, unit: "push-ups", start: day(2000, 1, 1)), weekdays: [Int] = ActiveDays.everyDay) throws -> Setup {
        let (repo, clock, _, store, task, _) = try GoalTests().fixture()
        let goal = try #require(store.saveGoal(id: nil, title: "Push-ups", criteria: "Done", targetDay: nil, measurement: .init(measure: measure, weekdays: weekdays)))
        return Setup(repo: repo, clock: clock, store: store, task: task, goal: goal)
    }
    func total(_ s: Setup) -> Int { (s.store.goalEntries[s.goal] ?? []).reduce(0) { $0 + $1.amount } }

    @Test func completingAddsOnceAndReopeningTakesBack() throws {
        let s = try setup()
        #expect(s.store.setGoal(taskID: s.task, goalID: s.goal, amount: 120))
        let writes = s.repo.writes
        #expect(s.store.setCompleted(id: s.task, isCompleted: true) && total(s) == 120 && s.repo.writes == writes + 1)
        #expect(s.store.setCompleted(id: s.task, isCompleted: true) && total(s) == 120)
        #expect(s.repo.goalEntries[0].taskID == s.task && s.repo.goalEntries[0].day == LocalDay(s.clock.date))
        #expect(s.store.setCompleted(id: s.task, isCompleted: false) && total(s) == 0)
        #expect(s.store.drop(TaskDropAction(id: s.task, status: .completed)) && total(s) == 120)
        s.store.undoDelete(); #expect(total(s) == 0)
        #expect(s.store.start(s.task) && s.store.setStatus(s.task, .completed) && total(s) == 120)
        #expect(s.store.start(s.task) == false && s.store.setStatus(s.task, .todo) && total(s) == 0)
    }

    @Test func progressStaysWithTheGoalAndOutlivesTheTask() throws {
        let s = try setup()
        #expect(s.store.setGoal(taskID: s.task, goalID: s.goal, amount: 120) && s.store.setCompleted(id: s.task, isCompleted: true))
        #expect(s.store.assignGoal(taskID: s.task, goalID: nil) && total(s) == 120 && s.repo.items.first { $0.id == s.task }?.goalAmount == nil)
        #expect(s.store.delete(id: s.task) && total(s) == 120)
        s.store.undoDelete(); #expect(total(s) == 120)
        #expect(s.store.delete(id: s.task) && s.store.permanentlyDelete(s.task) && total(s) == 120)
        #expect(try BackupDocument.decode(BackupDocument(snapshot: s.repo.snapshot()).encode()).validatedSnapshot() == s.repo.snapshot())
    }

    @Test func amountsNeedANumberGoalAndPassToTheNextTask() throws {
        let s = try setup()
        let plain = s.repo.goals[0].id
        #expect(s.store.setGoal(taskID: s.task, goalID: plain, amount: 50) && s.repo.items.first { $0.id == s.task }?.goalAmount == nil)
        #expect(!s.store.setGoal(taskID: s.task, goalID: s.goal, amount: 0) && !s.store.setGoal(taskID: s.task, goalID: s.goal, amount: GoalMeasure.maximum + 1))
        #expect(s.store.setRepeat(s.task, weekdays: ActiveDays.everyDay) && s.store.setGoal(taskID: s.task, goalID: s.goal, amount: 120))
        #expect(s.repo.series[0].futureGoalAmount == 120 && s.repo.series[0].futureGoalID == s.goal)
        #expect(s.store.setCompleted(id: s.task, isCompleted: true))
        s.clock.advance(86_400)
        s.store.calendarChanged(now: s.clock.date)
        let next = try #require(s.store.items.first { $0.seriesID != nil && !$0.isCompleted })
        #expect(next.goalAmount == 120 && next.goalID == s.goal && s.store.setCompleted(id: next.id, isCompleted: true) && total(s) == 240)
        // A running task can change its amount without its session being cut.
        let other = try #require(s.store.addTask(title: "50 push-ups", goalID: s.goal))
        #expect(s.store.start(other)); let session = s.store.timer.running?.id
        #expect(s.store.setGoal(taskID: other, goalID: s.goal, amount: 50) && s.store.timer.running?.id == session)
    }

    @Test func habitsTakeAnyLinkedTaskAndTheTick() throws {
        let s = try setup(.habit(start: day(2000, 1, 1)))
        #expect(s.store.assignGoal(taskID: s.task, goalID: s.goal) && s.store.setCompleted(id: s.task, isCompleted: true) && total(s) == 1)
        #expect(s.store.setHabit(s.goal, done: true) && total(s) == 1)
        #expect(s.store.setHabit(s.goal, done: false) && total(s) == 0)
        #expect(s.store.setHabit(s.goal, done: true) && s.store.setHabit(s.goal, done: true) && total(s) == 1)
        #expect(!s.store.addGoalEntry(s.goal, amount: 5))
    }

    @Test func entriesCanBeAddedEditedDeletedAndUndone() throws {
        let s = try setup(), today = LocalDay(s.clock.date)
        #expect(s.store.addGoalEntry(s.goal, amount: 30) && s.store.addGoalEntry(s.goal, amount: 20, day: today.adding(-3)))
        #expect(!s.store.addGoalEntry(s.goal, amount: 0) && !s.store.addGoalEntry(s.goal, amount: 5, day: today.adding(1)))
        let entry = try #require(s.repo.goalEntries.first)
        #expect(s.store.editGoalEntry(entry.id, amount: 45, day: today.adding(-1)) && total(s) == 65)
        #expect(!s.store.editGoalEntry(entry.id, amount: -1, day: today))
        #expect(s.store.deleteGoalEntry(entry.id) && total(s) == 20 && s.store.undoActionName == "Undo Delete Entry")
        s.store.undoDelete(); #expect(total(s) == 65)
        let before = try s.repo.snapshot()
        s.repo.failWrite = true
        #expect(!s.store.addGoalEntry(s.goal, amount: 1) && !s.store.deleteGoalEntry(entry.id))
        s.repo.failWrite = false
        #expect(try s.repo.snapshot() == before)
    }

    @Test func conversionKeepsDatesAndMilestones() throws {
        let (repo, clock, _, store, task, goal) = try GoalTests().fixture()
        #expect(store.addMilestones(goalID: goal, titles: ["120", "240 - Tue", "360"]))
        for item in store.milestones(for: goal).prefix(2) { clock.advance(86_400); #expect(store.completeMilestone(item.id, completed: true)) }
        #expect(store.assignGoal(taskID: task, goalID: goal))
        store.calendarChanged(now: clock.date)
        #expect(store.convertGoal(goal, target: 360, unit: " push-ups ", period: .once, weekdays: notWednesday, done: 240, taskAmounts: [task: 120]))
        let value = try #require(store.goals.first { $0.id == goal }), today = LocalDay(clock.date)
        #expect(value.measure == .number(target: 360, unit: "push-ups", start: LocalDay(value.createdAt)) && value.weekdays == notWednesday)
        #expect(repo.goalEntries.map(\.amount) == [120, 120] && repo.goalEntries.map(\.day) == [today.adding(-1), today])
        #expect(repo.milestones.count == 3 && repo.items.first { $0.id == task }?.goalAmount == 120)
        #expect(store.measureProgress(value)?.done == 240)
        // Back to milestones and to a number again: nothing is counted twice.
        #expect(store.saveGoal(id: goal, title: "Goal", criteria: "x", targetDay: nil, measurement: .init()) == goal)
        #expect(store.goals.first { $0.id == goal }?.measure == nil && repo.goalEntries.count == 2)
        #expect(store.convertGoal(goal, target: 360, unit: "", period: .monthly, weekdays: ActiveDays.everyDay, done: 240))
        #expect(repo.goalEntries.count == 2 && store.goals.first { $0.id == goal }?.targetDay == nil)
        #expect(!store.convertGoal(goal, target: 360, unit: "", period: .once, weekdays: ActiveDays.everyDay, done: 0))
    }

    @Test func savingWithoutAMeasurementKeepsIt() throws {
        let s = try setup(weekdays: notWednesday)
        let goal = try #require(s.store.goals.first { $0.id == s.goal })
        #expect(goal.measure?.start == LocalDay(s.clock.date))                // the service sets the start, not the caller
        #expect(s.store.saveGoal(id: s.goal, title: "Renamed", criteria: "x", targetDay: nil) == s.goal)
        let renamed = try #require(s.store.goals.first { $0.id == s.goal })
        #expect(renamed.measure == goal.measure && renamed.weekdays == notWednesday)
        for bad in [GoalMeasure.number(target: 0, start: day(2026, 1, 1)), .number(target: 5, unit: String(repeating: "x", count: 31), start: day(2026, 1, 1))] {
            #expect(s.store.saveGoal(id: nil, title: "Bad", criteria: "x", targetDay: nil, measurement: .init(measure: bad)) == nil)
        }
        #expect(s.store.saveGoal(id: nil, title: "Bad", criteria: "x", targetDay: nil, measurement: .init(weeklyMinutes: 0)) == nil)
    }

    @Test func olderBackupsAndBrokenOnesAreHandled() throws {
        let s = try setup()
        #expect(s.store.setGoal(taskID: s.task, goalID: s.goal, amount: 120) && s.store.setCompleted(id: s.task, isCompleted: true))
        let good = try s.repo.snapshot()
        var json = try #require(JSONSerialization.jsonObject(with: BackupDocument(snapshot: good).encode()) as? [String: Any])
        json["formatVersion"] = 9; json.removeValue(forKey: "goalEntries")
        let old = try BackupDocument.decode(JSONSerialization.data(withJSONObject: json)).validatedSnapshot()
        #expect(old.goalEntries.isEmpty && old.goals.allSatisfy { $0.measure == nil } && old.tasks.allSatisfy { $0.goalAmount == nil })
        json["formatVersion"] = 10
        #expect(throws: (any Error).self) { try BackupDocument.decode(JSONSerialization.data(withJSONObject: json)) }
        func broken(_ change: (inout TaskSnapshot) -> Void) { var bad = good; change(&bad); #expect(throws: (any Error).self) { try bad.validate() } }
        broken { $0.goalEntries[0].amount = 0 }
        broken { $0.goalEntries.append(GoalEntry(id: UUID(), goalID: s.goal, amount: 1, day: $0.goalEntries[0].day, createdAt: Date(), updatedAt: Date(), taskID: s.task)) }
        broken { $0.goalEntries.append(GoalEntry(id: UUID(), goalID: UUID(), amount: 1, day: $0.goalEntries[0].day, createdAt: Date(), updatedAt: Date())) }
        broken { $0.goals[1].measure?.target = 0 }
        broken { $0.goals[1].activeDays = [] }
        broken { $0.goals[1].activeDays = [ActiveDays(from: LocalDay(Date()), weekdays: [3, 2])] }
        broken { $0.goals[1].weeklyMinutes = 0 }
        broken { $0.tasks[0].goalAmount = -5 }
    }
}
