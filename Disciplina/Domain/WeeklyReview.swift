import Foundation

/// A week in a few sentences: what moved, what stood still, and where to go next.
struct WeeklyReview: Equatable {
    var total = ""
    var moved: [String] = []
    var stalled: [String] = []
    /// Only for the current week.
    var suggestion: String?

    /// `date` is any moment in the week to review.
    init(_ data: ProgressData, week date: Date) {
        let days = data.week(of: date), inWeek = Set(days)
        let isCurrent = inWeek.contains(data.today)
        let entries = data.entries(on: days), time = entries.milliseconds
        let before = data.entries(on: days.map { $0.adding(-7, calendar: data.calendar) })
        let comparison = isCurrent ? WeekTotals.comparison(time, WeekTotals.previous(data), "than this time last week")
            : WeekTotals.comparison(time, before.milliseconds, "than the week before")
        total = time < 60_000 ? "No time recorded\(isCurrent ? " yet" : "")." : "You recorded \(DurationText.concise(time))\(isCurrent ? " so far" : ""). \(comparison)."

        let progress = data.progressDays()
        var still = Set<UUID>()
        let goals = data.goals.filter { $0.status != .archived }.sorted {
            $0.title == $1.title ? $0.id.uuidString < $1.id.uuidString : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        for goal in goals {
            let done = data.milestones.filter { $0.goalID == goal.id && $0.completedAt.map { inWeek.contains(data.day($0)) } ?? false }.count
            let tasks = data.tasks.filter { $0.goalID == goal.id && $0.deletedAt == nil && $0.completedAt.map { inWeek.contains(data.day($0)) } ?? false }.count
            let spent = entries.filter { $0.goalID == goal.id }.milliseconds
            var parts: [String] = []
            if done > 0 { parts.append("\(GoalPace.counted(done, "milestone")) done") }
            if tasks > 0 { parts.append("\(GoalPace.counted(tasks, "task")) done") }
            if spent >= 60_000 { parts.append("\(DurationText.concise(spent)) recorded") }
            if !parts.isEmpty { moved.append("\(goal.title): \(parts.joined(separator: ", "))") }
            else if goal.status == .active, let first = days.first, data.day(goal.createdAt) < first, first <= data.today,
                    progress[goal.id]?.isDisjoint(with: inWeek) ?? true { stalled.append(goal.title); still.insert(goal.id) }
        }
        guard isCurrent else { return }
        let paces = GoalPace.all(data)
        func missing(_ pace: GoalPace) -> Int { if case .behind(let count) = pace.state { count } else { 0 } }
        func next(_ pace: GoalPace) -> String { pace.nextMilestone.map { " Next milestone: “\($0)”." } ?? "" }
        if let late = paces.filter({ missing($0) > 0 }).max(by: { missing($0) < missing($1) }) {
            suggestion = "Next week, put “\(late.goal.title)” first: it is \(GoalPace.counted(missing(late), "milestone")) behind.\(next(late))"
        } else if let idle = paces.filter({ still.contains($0.id) && $0.state != .finished }).max(by: { $0.daysSinceProgress < $1.daysSinceProgress }) {
            suggestion = "Next week, make time for “\(idle.goal.title)”: it has had no progress for \(GoalPace.counted(idle.daysSinceProgress, "day")).\(next(idle))"
        }
    }
}
