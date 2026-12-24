import Foundation

extension LocalDay {
    /// Whole days from this day to another, negative when the other is earlier. Counts dates, so daylight saving does not matter.
    func days(to other: LocalDay, calendar: Calendar = Self.calendar()) -> Int {
        guard let from = try? date(calendar: calendar), let to = try? other.date(calendar: calendar) else { return 0 }
        return calendar.dateComponents([.day], from: from, to: to).day ?? 0
    }
    func adding(_ days: Int, calendar: Calendar = Self.calendar()) -> LocalDay {
        guard let from = try? date(calendar: calendar), let day = calendar.date(byAdding: .day, value: days, to: from) else { return self }
        return LocalDay(day, calendar: calendar)
    }
}

extension Sequence where Element == ActivitySummary.Entry {
    /// Total time, capped instead of overflowing.
    var milliseconds: Int64 {
        reduce(0) { let sum = $0.addingReportingOverflow($1.milliseconds); return sum.overflow ? .max : sum.partialValue }
    }
}

/// Everything the overview, the recommendations and the weekly review are calculated from.
struct ProgressData {
    var tasks: [TodoItem] = []
    var goals: [Goal] = []
    var milestones: [Milestone] = []
    var goalEntries: [UUID: [GoalEntry]] = [:]
    var activity = ActivitySummary()
    var now: Date
    /// Its first weekday decides where weeks start.
    var calendar = LocalDay.calendar()

    var today: LocalDay { LocalDay(now, calendar: calendar) }
    var activeGoals: [Goal] { goals.filter { $0.status == .active } }
    func day(_ date: Date) -> LocalDay { LocalDay(date, calendar: calendar) }
    func entries(on days: [LocalDay]) -> [ActivitySummary.Entry] { days.flatMap { activity.days[$0] ?? [] } }
    /// The seven days of the week that contains `date`.
    func week(of date: Date) -> [LocalDay] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return [day(date)] }
        let first = day(start)
        return (0..<7).map { first.adding($0, calendar: calendar) }
    }

    /// Days on which something was done for each goal: a milestone or linked task finished, progress added, or time recorded.
    func progressDays() -> [UUID: Set<LocalDay>] {
        var result: [UUID: Set<LocalDay>] = [:]
        for item in milestones { if let date = item.completedAt { result[item.goalID, default: []].insert(day(date)) } }
        for task in tasks where task.deletedAt == nil {
            if let goalID = task.goalID, let date = task.completedAt { result[goalID, default: []].insert(day(date)) }
        }
        for (id, entries) in goalEntries { result[id, default: []].formUnion(entries.map(\.day)) }
        for (day, entries) in activity.days { for entry in entries { if let id = entry.goalID { result[id, default: []].insert(day) } } }
        return result
    }
}

/// How far a goal is compared with the time used between its creation and its target date.
struct GoalPace: Equatable, Identifiable {
    enum State: Equatable {
        case noMilestones, finished, overdue(days: Int), noDate, onPace, behind(milestones: Int)
        /// A number at least one active day's share below the even spread.
        case short(amount: Int, days: Int)
        /// A habit not done on this many active days in a row.
        case missed(days: Int)
        /// A repeating number that reached its target for this week or month.
        case reached
    }
    static let missedDays = 2
    let goal: Goal
    /// Nil for goals measured by milestones.
    let measure: MeasureProgress?
    let completed: Int
    let count: Int
    /// Days to the target date, or to the end of the week or month of a repeating goal.
    /// Negative once the target date has passed; nil without a date.
    let daysLeft: Int?
    let state: State
    /// The last day with progress, or the day the goal was created.
    let lastProgress: LocalDay
    let daysSinceProgress: Int
    /// The same without rest days.
    let activeDaysSinceProgress: Int
    /// Nothing is asked of a goal on its rest days.
    let isRestDay: Bool
    let progressedToday: Bool
    let weekMilliseconds: Int64
    let weekMilestones: Int
    /// What was added to a number goal this week.
    let weekAmount: Int
    /// Recorded time missing from an even spread of the weekly target, once it is an hour or more.
    let weekShort: Int64?
    let nextMilestone: String?
    var id: UUID { goal.id }
    var remaining: Int { count - completed }
    var needsAttention: Bool { weekShort != nil || isBehind || { if case .overdue = state { true } else { false } }() }
    var isBehind: Bool { switch state { case .behind, .short, .missed: true; default: false } }
    /// How late a goal is, in milestones or active days.
    var lag: Int {
        switch state { case .behind(let count): count; case .short(_, let days), .missed(let days): days; default: 0 }
    }

    /// Active goals: late ones first, then by target date, then those without one.
    static func all(_ data: ProgressData) -> [GoalPace] {
        let progress = data.progressDays(), week = Set(data.week(of: data.now)), today = data.today
        let milestones = Dictionary(grouping: data.milestones, by: \.goalID)
        let firstWeekday = data.calendar.firstWeekday, now = today.ordinal
        let weekBounds = MeasureProgress.period(.weekly, containing: now, firstWeekday: firstWeekday)!
        let weekTime = Dictionary(grouping: data.entries(on: Array(week)).filter { $0.goalID != nil }, by: { $0.goalID! })
        return data.activeGoals.map { goal in
            let items = (milestones[goal.id] ?? []).sorted { $0.sortOrder < $1.sortOrder }
            let done = items.filter(\.isCompleted), created = data.day(goal.createdAt)
            let days = progress[goal.id] ?? [], last = days.filter { $0 <= today }.max().map { max($0, created) } ?? created
            let entries = data.goalEntries[goal.id] ?? [], schedule = Goal.Schedule(goal)
            let measure = MeasureProgress(goal: goal, entries: entries, today: today, firstWeekday: firstWeekday)
            let end = measure?.measure.isRepeating == true ? measure?.lastDay : goal.targetDay
            let left = end.map { $0.ordinal - now }
            let time = (weekTime[goal.id] ?? []).milliseconds
            let state: State = if let measure { Self.state(measure, daysLeft: left) } else {
                Self.state(completed: done.count, count: items.count, daysLeft: left, used: schedule.count(created.ordinal, until: now),
                           total: goal.targetDay.map { schedule.count(min(created.ordinal, now), until: $0.ordinal + 1) } ?? 0)
            }
            return GoalPace(goal: goal, measure: measure, completed: measure?.done ?? done.count, count: measure?.target ?? items.count,
                            daysLeft: left, state: state,
                            lastProgress: last, daysSinceProgress: max(0, now - last.ordinal),
                            activeDaysSinceProgress: schedule.count(last.ordinal + 1, until: now + 1),
                            isRestDay: !schedule.isActive(now), progressedToday: days.contains(today),
                            weekMilliseconds: time,
                            weekMilestones: measure == nil ? done.filter { week.contains(data.day($0.completedAt!)) }.count : 0,
                            weekAmount: measure?.measure.kind == .number ? entries.reduce(0) { week.contains($1.day) ? $0 + $1.amount : $0 } : 0,
                            weekShort: goal.weeklyMinutes.flatMap { minutes in
                                shortTime(minutes: minutes, recorded: time, used: schedule.count(max(created.ordinal, weekBounds.lowerBound), until: now),
                                          total: schedule.count(weekBounds.lowerBound, until: weekBounds.upperBound + 1))
                            },
                            nextMilestone: measure == nil ? items.first { !$0.isCompleted }?.title : nil)
        }.sorted { a, b in
            if a.daysLeft != b.daysLeft { return (a.daysLeft ?? .max) < (b.daysLeft ?? .max) }
            return a.goal.title == b.goal.title ? a.id.uuidString < b.id.uuidString : a.goal.title.localizedStandardCompare(b.goal.title) == .orderedAscending
        }
    }

    /// Milestones count as equally large. Today is not over, so it does not count as used yet, and only whole missing milestones count.
    static func state(completed: Int, count: Int, daysLeft: Int?, elapsed: Int) -> State {
        let used = max(0, elapsed)
        return state(completed: completed, count: count, daysLeft: daysLeft, used: used, total: used + (daysLeft ?? 0) + 1)
    }
    /// The same with active days only: those used before today, and all of them up to the target date.
    static func state(completed: Int, count: Int, daysLeft: Int?, used: Int, total: Int) -> State {
        if count > 0 && completed == count { return .finished }
        if let daysLeft, daysLeft < 0 { return .overdue(days: -daysLeft) }
        if count == 0 { return .noMilestones }
        guard daysLeft != nil else { return .noDate }
        guard total > 0 else { return .onPace }
        let missing = count * used / total - completed
        return missing >= 1 ? .behind(milestones: missing) : .onPace
    }
    static func state(_ measure: MeasureProgress, daysLeft: Int?) -> State {
        if measure.reached { return measure.measure.isRepeating ? .reached : .finished }
        if let daysLeft, daysLeft < 0 { return .overdue(days: -daysLeft) }
        switch measure.measure.kind {
        case .habit: return measure.missed >= missedDays ? .missed(days: measure.missed) : .onPace
        case .number:
            guard daysLeft != nil else { return .noDate }
            return measure.shortfall.map { .short(amount: $0.amount, days: $0.days) } ?? .onPace
        }
    }
    /// Time missing from an even spread over the week's active days. Today does not count as used.
    static func shortTime(minutes: Int, recorded: Int64, used: Int, total: Int) -> Int64? {
        guard total > 0 else { return nil }
        let missing = Int64(minutes) * 60_000 * Int64(used) / Int64(total) - recorded
        return missing >= 60 * 60_000 ? missing : nil
    }

    var summary: String {
        let main = switch state {
        case .noMilestones where goal.weeklyMinutes != nil: [weekShort == nil ? "On pace this week" : "Behind this week", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .noMilestones: ["No milestones yet, so no pace", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .finished: measure == nil ? "All milestones done" : "Target reached"
        case .overdue(let days): "Target date passed \(Self.counted(days, "day")) ago"
        case .noDate: "No target date, so no pace"
        case .onPace: ["On pace", toGo, daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .behind(let missing): ["\(Self.counted(missing, "milestone")) behind", "\(remaining) to go", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .short(let amount, let days): ["\(amount.formatted()) behind, about \(Self.counted(days, "day"))", toGo, daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .missed(let days): ["Missed the last \(Self.counted(days, "day"))", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .reached: "Done for \(measure?.periodName ?? "now")"
        }
        return isRestDay && goal.status == .active ? "\(main) · rest day" : main
    }
    /// What is left, for goals that have an amount to reach.
    private var toGo: String? {
        guard let measure else { return "\(Self.counted(remaining, "milestone")) to go" }
        return measure.measure.kind == .number ? "\(measure.remaining.formatted()) to go" : nil
    }
    var daysLeftText: String? { daysLeft.map { $0 == 0 ? "due today" : "\(Self.counted($0, "day")) left" } }
    var weekText: String {
        var parts: [String] = []
        if weekMilestones > 0 { parts.append(Self.counted(weekMilestones, "milestone")) }
        if weekAmount > 0, let measure { parts.append(measure.measure.amount(weekAmount)) }
        if let minutes = goal.weeklyMinutes {
            parts.append("\(DurationText.concise(weekMilliseconds)) of \(DurationText.concise(Int64(minutes) * 60_000))")
            if let weekShort { parts.append("\(DurationText.concise(weekShort)) behind") }
        } else if weekMilliseconds >= 60_000 { parts.append(DurationText.concise(weekMilliseconds)) }
        if parts.isEmpty, let measure, measure.measure.kind == .habit { return "" }
        return parts.isEmpty ? "Nothing yet this week" : "This week: " + parts.joined(separator: ", ")
    }
    static func counted(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }
}

/// Recorded time this week, next to the same point of the week before.
struct WeekTotals: Equatable {
    var work: Int64 = 0
    var leisure: Int64 = 0
    var unclassified: Int64 = 0
    var total: Int64 = 0
    var previous: Int64 = 0

    init(_ data: ProgressData) {
        let days = data.week(of: data.now), entries = data.entries(on: days)
        let types = Dictionary(data.tasks.compactMap { task in task.taskType.map { (task.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let byType = ActivitySummary.byTaskType(entries, types: types)
        work = (byType[.work] ?? []).milliseconds
        leisure = (byType[.leisure] ?? []).milliseconds
        unclassified = (byType[nil] ?? []).milliseconds
        total = entries.milliseconds
        previous = Self.previous(data)
    }

    /// Last week up to this weekday and time. Of a session that was running then, only the part before counts.
    static func previous(_ data: ProgressData) -> Int64 {
        let sameDay = data.today.adding(-7, calendar: data.calendar)
        guard let cutoff = data.calendar.date(byAdding: .day, value: -7, to: data.now) else { return 0 }
        let days = data.week(of: cutoff).filter { $0 <= sameDay }
        var total = data.entries(on: days.filter { $0 < sameDay }).milliseconds
        for entry in data.entries(on: [sameDay]) {
            let before = max(0, cutoff.timeIntervalSince(entry.startedAt) * 1000)
            let part = before >= Double(entry.milliseconds) ? entry.milliseconds : Int64(before)
            let sum = total.addingReportingOverflow(part)
            total = sum.overflow ? .max : sum.partialValue
        }
        return total
    }

    var comparison: String { Self.comparison(total, previous, "than this time last week") }
    static func comparison(_ total: Int64, _ previous: Int64, _ than: String) -> String {
        let difference = total - previous
        if previous < 60_000 { return total < 60_000 ? "Nothing recorded yet" : "Nothing to compare with yet" }
        if abs(difference) < 60_000 { return "About the same as \(than.replacingOccurrences(of: "than ", with: ""))" }
        return "\(DurationText.concise(abs(difference))) \(difference > 0 ? "more" : "less") \(than)"
    }
}
