import Foundation

/// How a goal is measured when it is not measured by its milestones.
struct GoalMeasure: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case number, habit }
    /// `once` counts everything until the target date; the others start again from 0 each calendar week or month.
    enum Period: String, Codable, CaseIterable, Sendable { case once, weekly, monthly }
    static let maximum = 1_000_000_000
    static let maximumUnitLength = 30

    var kind: Kind
    /// The first day that counts. Days before it are never "behind" or "missed".
    var start: LocalDay
    /// Only for numbers; 0 for habits.
    var target = 0
    /// What is counted, such as "push-ups". May be empty.
    var unit = ""
    var period = Period.once

    var isRepeating: Bool { kind == .number && period != .once }

    static func number(target: Int, unit: String = "", period: Period = .once, start: LocalDay) -> GoalMeasure {
        GoalMeasure(kind: .number, start: start, target: target, unit: unit, period: period)
    }
    static func habit(start: LocalDay) -> GoalMeasure { GoalMeasure(kind: .habit, start: start) }

    /// "240 push-ups", or "240" without a unit.
    func amount(_ value: Int) -> String { unit.isEmpty ? value.formatted() : "\(value.formatted()) \(unit)" }

    func validated() throws -> GoalMeasure {
        var value = self
        _ = try start.date()
        switch kind {
        case .number:
            value.unit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...Self.maximum).contains(target) else { throw GoalError.invalidTarget }
            guard value.unit.count <= Self.maximumUnitLength, value.unit.rangeOfCharacter(from: .newlines) == nil else { throw GoalError.invalidUnit }
        case .habit:
            value.target = 0; value.unit = ""; value.period = .once
        }
        return value
    }
}

/// The weekdays a goal is worked on, from a day on. Later changes leave earlier days as they were.
struct ActiveDays: Codable, Equatable, Sendable {
    static let everyDay = Array(1...7)
    let from: LocalDay
    /// 1 is Sunday, as in `Calendar`.
    var weekdays: [Int]
}

/// One piece of progress: an amount for a number goal, or a day done for a habit.
struct GoalEntry: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let goalID: UUID
    var amount: Int
    var day: LocalDay
    let createdAt: Date
    var updatedAt: Date
    /// The completed task that added it. Reopening that task takes the entry back.
    var taskID: UUID?
}

extension LocalDay {
    /// Days since 1970-01-01, so ranges of days can be counted without a calendar.
    var ordinal: Int {
        let y = month <= 2 ? year - 1 : year, era = y / 400, yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }
    init(ordinal: Int) {
        let shifted = ordinal + 719_468, era = shifted / 146_097, dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100), part = (5 * dayOfYear + 2) / 153
        month = part < 10 ? part + 3 : part - 9
        year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        day = dayOfYear - (153 * part + 2) / 5 + 1
    }
    static func weekday(ordinal: Int) -> Int { ((ordinal + 4) % 7 + 7) % 7 + 1 }
    var weekday: Int { Self.weekday(ordinal: ordinal) }
}

extension Goal {
    var weekdays: [Int] { activeDays?.last?.weekdays ?? ActiveDays.everyDay }

    /// The first choice covers the whole goal; later ones count from the day they are made.
    mutating func setWeekdays(_ values: [Int], today: LocalDay) throws {
        let values = Set(values).sorted()
        guard !values.isEmpty, values.allSatisfy({ (1...7).contains($0) }) else { throw GoalError.invalidWeekdays }
        guard values != weekdays else { return }
        var rules = activeDays ?? []
        if let last = rules.last, last.from >= today { rules[rules.count - 1].weekdays = values }
        else { rules.append(ActiveDays(from: today, weekdays: values)) }
        activeDays = rules.count == 1 && values == ActiveDays.everyDay ? nil : rules
    }

    /// Answers for many days at once; working with ordinals keeps long goals cheap.
    struct Schedule {
        private let rules: [(from: Int, weekdays: Set<Int>)]
        init(_ goal: Goal) { rules = (goal.activeDays ?? []).map { ($0.from.ordinal, Set($0.weekdays)) } }
        func isActive(_ ordinal: Int) -> Bool {
            guard let first = rules.first else { return true }
            return (rules.last { $0.from <= ordinal } ?? first).weekdays.contains(LocalDay.weekday(ordinal: ordinal))
        }
        /// Active days from `start` up to, but not including, `end`.
        func count(_ start: Int, until end: Int) -> Int {
            guard start < end else { return 0 }
            return rules.isEmpty ? end - start : (start..<end).reduce(0) { $0 + (isActive($1) ? 1 : 0) }
        }
    }
}

extension TaskSnapshot {
    /// Completing a task adds its amount to its goal, or marks a habit's day as done. Reopening takes that back.
    /// The entry stays with the goal the task had, as recorded time does.
    mutating func recordGoalProgress(taskIndex: Int, completed: Bool, now: Date, calendar: Calendar, makeID: () -> UUID) {
        let task = tasks[taskIndex]
        guard completed else { goalEntries.removeAll { $0.taskID == task.id }; return }
        guard !goalEntries.contains(where: { $0.taskID == task.id }),
              let goal = goals.first(where: { $0.id == task.goalID }), let measure = goal.measure,
              let amount = measure.kind == .habit ? 1 : task.goalAmount else { return }
        goalEntries.append(GoalEntry(id: makeID(), goalID: goal.id, amount: amount, day: LocalDay(now, calendar: calendar),
                                     createdAt: now, updatedAt: now, taskID: task.id))
    }

    /// Sets what completing a task adds, also for the next tasks of its series.
    mutating func setGoalAmount(_ amount: Int?, taskIndex: Int, now: Date, makeID: () -> UUID) {
        guard tasks[taskIndex].goalAmount != amount else { return }
        tasks[taskIndex].goalAmount = amount; tasks[taskIndex].updatedAt = now
        let task = tasks[taskIndex]
        if let s = series.firstIndex(where: { $0.id == task.seriesID && $0.enabled && $0.currentTaskID == task.id }) {
            series[s].futureGoalAmount = amount; series[s].revision = makeID()
        }
    }

    @MainActor func validateGoalProgress(goalIDs: Set<UUID>) throws {
        for goal in goals {
            if let measure = goal.measure { guard try measure.validated() == measure else { throw DataError.invalidSnapshot } }
            if let minutes = goal.weeklyMinutes { guard GoalService.weeklyMinutes.contains(minutes) else { throw DataError.invalidSnapshot } }
            if let rules = goal.activeDays {
                guard !rules.isEmpty, zip(rules, rules.dropFirst()).allSatisfy({ $0.from < $1.from }) else { throw DataError.invalidSnapshot }
                for rule in rules {
                    _ = try rule.from.date()
                    guard !rule.weekdays.isEmpty, Set(rule.weekdays).sorted() == rule.weekdays,
                          rule.weekdays.allSatisfy({ (1...7).contains($0) }) else { throw DataError.invalidSnapshot }
                }
            }
        }
        let fromTasks = goalEntries.compactMap(\.taskID), amounts = 1...GoalMeasure.maximum
        guard Set(goalEntries.map(\.id)).count == goalEntries.count, Set(fromTasks).count == fromTasks.count,
              tasks.allSatisfy({ $0.goalAmount.map(amounts.contains) ?? true }),
              series.allSatisfy({ $0.futureGoalAmount.map(amounts.contains) ?? true }) else { throw DataError.invalidSnapshot }
        // Days repeat a lot, and checking one against the calendar is slow.
        for day in Set(goalEntries.map(\.day)) { _ = try day.date() }
        for entry in goalEntries {
            guard goalIDs.contains(entry.goalID), amounts.contains(entry.amount),
                  entry.createdAt.timeIntervalSince1970.isFinite, entry.updatedAt.timeIntervalSince1970.isFinite else { throw DataError.invalidSnapshot }
        }
    }
}
