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
        let recorded = data.entries(on: days), time = recorded.milliseconds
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
            let entries = (data.goalEntries[goal.id] ?? []).filter { inWeek.contains($0.day) }
            let done = goal.measure != nil ? 0 : data.milestones.filter { $0.goalID == goal.id && $0.completedAt.map { inWeek.contains(data.day($0)) } ?? false }.count
            let tasks = data.tasks.filter { $0.goalID == goal.id && $0.deletedAt == nil && $0.completedAt.map { inWeek.contains(data.day($0)) } ?? false }.count
            let spent = recorded.filter { $0.goalID == goal.id }.milliseconds
            var parts: [String] = []
            if done > 0 { parts.append("\(GoalPace.counted(done, "milestone")) done") }
            if let measure = goal.measure, !entries.isEmpty {
                parts.append(measure.kind == .number ? "\(measure.amount(entries.reduce(0) { $0 + $1.amount })) added" : "\(GoalPace.counted(Set(entries.map(\.day)).count, "day")) done")
            }
            if tasks > 0 { parts.append("\(GoalPace.counted(tasks, "task")) done") }
            if spent >= 60_000 { parts.append("\(DurationText.concise(spent)) recorded\(goal.weeklyMinutes.map { " of \(DurationText.concise(Int64($0) * 60_000))" } ?? "")") }
            if !parts.isEmpty { moved.append("\(goal.title): \(parts.joined(separator: ", "))") }
            else if goal.status == .active, let first = days.first, data.day(goal.createdAt) < first, first <= data.today,
                    progress[goal.id]?.isDisjoint(with: inWeek) ?? true { stalled.append(goal.title); still.insert(goal.id) }
        }
        guard isCurrent else { return }
        let paces = GoalPace.all(data)
        func next(_ pace: GoalPace) -> String { pace.nextMilestone.map { " Next milestone: “\($0)”." } ?? "" }
        if let late = paces.filter({ $0.lag > 0 }).max(by: { $0.lag < $1.lag }) {
            let reason = switch late.state {
            case .short(let amount, let days): "it is \(late.measure?.measure.amount(amount) ?? "") behind, about \(GoalPace.counted(days, "day"))"
            case .missed(let days): "it was missed on its last \(GoalPace.counted(days, "day"))"
            default: "it is \(GoalPace.counted(late.lag, "milestone")) behind"
            }
            suggestion = "Next week, put “\(late.goal.title)” first: \(reason).\(next(late))"
        } else if let idle = paces.filter({ still.contains($0.id) && $0.state != .finished && $0.state != .reached }).max(by: { $0.daysSinceProgress < $1.daysSinceProgress }) {
            suggestion = "Next week, make time for “\(idle.goal.title)”: it has had no progress for \(GoalPace.counted(idle.daysSinceProgress, "day")).\(next(idle))"
        }
    }
}
