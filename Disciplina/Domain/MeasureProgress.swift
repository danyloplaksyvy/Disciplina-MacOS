import Foundation

/// Where a number goal or a habit stands on one day. Milestone goals have none.
struct MeasureProgress: Equatable, Sendable {
    let measure: GoalMeasure
    /// The amount in the current period, or the active days done this week for a habit.
    let done: Int
    /// The target amount, or this week's active days for a habit.
    let target: Int
    /// The last day of the current period; the target date for a one-time number; nil without one.
    let lastDay: LocalDay?
    /// Active days before today that count, and all active days of the period.
    let used: Int
    let total: Int
    let doneToday: Bool
    /// Habits: active days done one after another, and active days missed since the last one done.
    let streak: Int
    let missed: Int

    /// `entries` are those of this goal. Nil when the goal is measured by milestones.
    init?(goal: Goal, entries: [GoalEntry], today: LocalDay, firstWeekday: Int) {
        guard let measure = goal.measure else { return nil }
        let now = today.ordinal, start = measure.start.ordinal, schedule = Goal.Schedule(goal)
        self.measure = measure
        doneToday = entries.contains { $0.day == today }
        switch measure.kind {
        case .number:
            let bounds = Self.period(measure.period, containing: now, firstWeekday: firstWeekday)
            let last = bounds?.upperBound ?? goal.targetDay?.ordinal
            done = entries.reduce(0) { bounds?.contains($1.day.ordinal) ?? true ? $0 + $1.amount : $0 }
            target = measure.target
            lastDay = last.map(LocalDay.init(ordinal:))
            used = schedule.count(max(start, bounds?.lowerBound ?? start), until: now)
            total = last.map { schedule.count(bounds?.lowerBound ?? start, until: $0 + 1) } ?? 0
            streak = 0; missed = 0
        case .habit:
            let week = Self.period(.weekly, containing: now, firstWeekday: firstWeekday)!
            let days = Set(entries.map(\.day.ordinal)), first = max(start, week.lowerBound)
            done = (week.lowerBound...now).reduce(0) { $0 + (days.contains($1) && schedule.isActive($1) ? 1 : 0) }
            // Days done before the start still count, so they must be part of the total too.
            total = week.reduce(0) { $0 + (schedule.isActive($1) && ($1 >= first || days.contains($1)) ? 1 : 0) }
            target = total
            used = schedule.count(first, until: now)
            lastDay = LocalDay(ordinal: week.upperBound)
            var row = 0, gaps = 0, day = now
            let earliest = min(start, days.min() ?? start)
            while day >= earliest {
                if schedule.isActive(day) {
                    if days.contains(day) { row += 1 } else if day != now { break }
                }
                day -= 1
            }
            day = now - 1
            while !days.contains(now), day >= start, !days.contains(day) {
                if schedule.isActive(day) { gaps += 1 }
                day -= 1
            }
            streak = row; missed = gaps
        }
    }

    /// The calendar week or month as day ordinals; nil for a one-time number.
    static func period(_ period: GoalMeasure.Period, containing day: Int, firstWeekday: Int) -> ClosedRange<Int>? {
        switch period {
        case .once: return nil
        case .weekly:
            let first = day - (LocalDay.weekday(ordinal: day) - firstWeekday + 7) % 7
            return first...(first + 6)
        case .monthly:
            let first = day - LocalDay(ordinal: day).day + 1, next = LocalDay(ordinal: first + 31)
            return first...(first + 31 - next.day)
        }
    }

    struct Past: Equatable, Identifiable {
        let first: LocalDay
        let last: LocalDay
        let done: Int
        var id: LocalDay { first }
    }
    /// Finished weeks or months of a repeating goal, the latest first.
    static func past(goal: Goal, entries: [GoalEntry], today: LocalDay, firstWeekday: Int, limit: Int = 12) -> [Past] {
        guard let measure = goal.measure, measure.isRepeating,
              var bounds = period(measure.period, containing: today.ordinal, firstWeekday: firstWeekday) else { return [] }
        let earliest = min(measure.start.ordinal, entries.map(\.day.ordinal).min() ?? .max)
        var result: [Past] = []
        while result.count < limit, bounds.lowerBound > earliest,
              let previous = period(measure.period, containing: bounds.lowerBound - 1, firstWeekday: firstWeekday) {
            bounds = previous
            result.append(Past(first: LocalDay(ordinal: bounds.lowerBound), last: LocalDay(ordinal: bounds.upperBound),
                               done: entries.reduce(0) { bounds.contains($1.day.ordinal) ? $0 + $1.amount : $0 }))
        }
        return result
    }

    var reached: Bool { measure.kind == .number && done >= target }
    var remaining: Int { max(0, target - done) }
    var fraction: Double? { target == 0 ? nil : min(1, Double(done) / Double(target)) }
    var periodName: String? {
        switch measure.period { case .once: nil; case .weekly: "this week"; case .monthly: "this month" }
    }
    /// "2,640 of 3,600 push-ups this month" or "4 of 6 days this week, 12 in a row".
    var text: String {
        switch measure.kind {
        case .number: return ["\(done.formatted()) of \(measure.amount(target))", periodName].compactMap { $0 }.joined(separator: " ")
        case .habit:
            let week = target == 0 ? "No active days left this week" : "\(done) of \(GoalPace.counted(target, "day")) this week"
            return streak > 1 ? "\(week), \(streak) in a row" : week
        }
    }
    /// How far a number is below the even spread, once that is a full active day's share or more.
    var shortfall: (amount: Int, days: Int)? {
        guard measure.kind == .number, !reached, total > 0 else { return nil }
        let missing = target * min(used, total) / total - done, share = (target + total - 1) / total
        return missing >= share ? (missing, max(1, missing * total / target)) : nil
    }
}

/// Reads the numbers people put into milestone and task titles.
enum TitleNumber {
    /// "120 Push-ups" gives 120 and "Push-ups". Digits may be grouped with commas, as in "1,200".
    static func leading(_ title: String) -> (value: Int, rest: String)? {
        let text = title.trimmingCharacters(in: .whitespaces)
        let head = text.prefix { $0.isASCII && ($0.isNumber || $0 == ",") }
        guard !head.isEmpty else { return nil }
        let groups = head.split(separator: ",", omittingEmptySubsequences: false)
        guard groups.count == 1 || ((1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 }),
              let value = Int(groups.joined()), (1...GoalMeasure.maximum).contains(value) else { return nil }
        let rest = text.dropFirst(head.count)
        // "2.5 km", "10:30 call", "3rd draft" and "5% more" do not start with an amount.
        guard rest.first.map({ $0.isWhitespace || "-–—/(".contains($0) }) ?? true else { return nil }
        return (value, rest.trimmingCharacters(in: .whitespaces))
    }
    /// The unit in "3600 Push-ups/month" or "120 Push-ups": what follows the number, without the period.
    static func unit(in title: String) -> String? {
        guard var rest = leading(title)?.rest else { return nil }
        for separator in ["/", " per ", " this ", " each ", " every ", " a ", " in ", " by ", " - ", "("] {
            if let range = rest.range(of: separator, options: .caseInsensitive) { rest = String(rest[..<range.lowerBound]) }
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        return rest.first?.isLetter == true && rest.count <= GoalMeasure.maximumUnitLength ? rest : nil
    }
}

/// Turns counting milestones, such as 120, 240, 360, into a number goal.
struct GoalConversion: Equatable {
    struct Step: Equatable { let amount: Int; let date: Date }
    var target: Int?
    var unit = ""
    /// What each completed milestone added, with the date it was completed.
    var steps: [Step] = []
    var done: Int { steps.reduce(0) { $0 + $1.amount } }

    /// Without rising numbers in every title, only the unit is suggested and the person enters the rest.
    init(goal: Goal, milestones: [Milestone], tasks: [TodoItem]) {
        let titles = [goal.title] + tasks.filter { $0.goalID == goal.id && $0.deletedAt == nil }.map(\.title)
        unit = titles.lazy.compactMap(TitleNumber.unit).first ?? ""
        let items = milestones.filter { $0.goalID == goal.id }.sorted { $0.sortOrder < $1.sortOrder }
        let values = items.compactMap { TitleNumber.leading($0.title)?.value }
        guard !items.isEmpty, values.count == items.count, zip(values, values.dropFirst()).allSatisfy({ $0 < $1 }) else {
            target = TitleNumber.leading(goal.title)?.value
            return
        }
        target = values.last
        for (index, item) in items.enumerated() {
            if let date = item.completedAt { steps.append(Step(amount: values[index] - (index == 0 ? 0 : values[index - 1]), date: date)) }
        }
    }
}
