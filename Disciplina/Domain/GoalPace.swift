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

    /// Days on which something was done for each goal: a milestone or linked task finished, or time recorded.
    func progressDays() -> [UUID: Set<LocalDay>] {
        var result: [UUID: Set<LocalDay>] = [:]
        for item in milestones { if let date = item.completedAt { result[item.goalID, default: []].insert(day(date)) } }
        for task in tasks where task.deletedAt == nil {
            if let goalID = task.goalID, let date = task.completedAt { result[goalID, default: []].insert(day(date)) }
        }
        for (day, entries) in activity.days { for entry in entries { if let id = entry.goalID { result[id, default: []].insert(day) } } }
        return result
    }
}

/// How far a goal is compared with the time used between its creation and its target date.
struct GoalPace: Equatable, Identifiable {
    enum State: Equatable {
        case noMilestones, finished, overdue(days: Int), noDate, onPace, behind(milestones: Int)
    }
    let goal: Goal
    let completed: Int
    let count: Int
    /// Negative once the target date has passed; nil without a date.
    let daysLeft: Int?
    let state: State
    /// The last day with progress, or the day the goal was created.
    let lastProgress: LocalDay
    let daysSinceProgress: Int
    let progressedToday: Bool
    let weekMilliseconds: Int64
    let weekMilestones: Int
    let nextMilestone: String?
    var id: UUID { goal.id }
    var remaining: Int { count - completed }
    var needsAttention: Bool { switch state { case .overdue, .behind: true; default: false } }

    /// Active goals: late ones first, then by target date, then those without one.
    static func all(_ data: ProgressData) -> [GoalPace] {
        let progress = data.progressDays(), week = Set(data.week(of: data.now)), today = data.today
        let milestones = Dictionary(grouping: data.milestones, by: \.goalID)
        let weekTime = Dictionary(grouping: data.entries(on: Array(week)).filter { $0.goalID != nil }, by: { $0.goalID! })
        return data.activeGoals.map { goal in
            let items = (milestones[goal.id] ?? []).sorted { $0.sortOrder < $1.sortOrder }
            let done = items.filter(\.isCompleted), created = data.day(goal.createdAt)
            let days = progress[goal.id] ?? [], last = days.filter { $0 <= today }.max().map { max($0, created) } ?? created
            let left = goal.targetDay.map { today.days(to: $0, calendar: data.calendar) }
            return GoalPace(goal: goal, completed: done.count, count: items.count, daysLeft: left,
                            state: state(completed: done.count, count: items.count, daysLeft: left,
                                         elapsed: created.days(to: today, calendar: data.calendar)),
                            lastProgress: last, daysSinceProgress: max(0, last.days(to: today, calendar: data.calendar)),
                            progressedToday: days.contains(today),
                            weekMilliseconds: (weekTime[goal.id] ?? []).milliseconds,
                            weekMilestones: done.filter { week.contains(data.day($0.completedAt!)) }.count,
                            nextMilestone: items.first { !$0.isCompleted }?.title)
        }.sorted { a, b in
            if a.daysLeft != b.daysLeft { return (a.daysLeft ?? .max) < (b.daysLeft ?? .max) }
            return a.goal.title == b.goal.title ? a.id.uuidString < b.id.uuidString : a.goal.title.localizedStandardCompare(b.goal.title) == .orderedAscending
        }
    }

    /// Milestones count as equally large. Today is not over, so it does not count as used yet, and only whole missing milestones count.
    static func state(completed: Int, count: Int, daysLeft: Int?, elapsed: Int) -> State {
        if count > 0 && completed == count { return .finished }
        if let daysLeft, daysLeft < 0 { return .overdue(days: -daysLeft) }
        if count == 0 { return .noMilestones }
        guard let daysLeft else { return .noDate }
        let used = max(0, elapsed), total = used + daysLeft + 1
        let missing = count * used / total - completed
        return missing >= 1 ? .behind(milestones: missing) : .onPace
    }

    var summary: String {
        switch state {
        case .noMilestones: ["No milestones yet, so no pace", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .finished: "All milestones done"
        case .overdue(let days): "Target date passed \(Self.counted(days, "day")) ago"
        case .noDate: "No target date, so no pace"
        case .onPace: ["On pace", "\(Self.counted(remaining, "milestone")) to go", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        case .behind(let missing): ["\(Self.counted(missing, "milestone")) behind", "\(remaining) to go", daysLeftText].compactMap { $0 }.joined(separator: " · ")
        }
    }
    var daysLeftText: String? { daysLeft.map { $0 == 0 ? "due today" : "\(Self.counted($0, "day")) left" } }
    var weekText: String {
        var parts: [String] = []
        if weekMilestones > 0 { parts.append(Self.counted(weekMilestones, "milestone")) }
        if weekMilliseconds >= 60_000 { parts.append(DurationText.concise(weekMilliseconds)) }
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
