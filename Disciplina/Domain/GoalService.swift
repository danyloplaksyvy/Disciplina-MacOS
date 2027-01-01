import Foundation

@MainActor
final class GoalService {
    private let repository: any TaskRepository
    private let now: () -> Date
    private let makeID: () -> UUID
    private let calendar: () -> Calendar
    static let weeklyMinutes = 1...(7 * 24 * 60)
    init(repository: any TaskRepository, now: @escaping () -> Date = Date.init, makeID: @escaping () -> UUID = UUID.init,
         calendar: @escaping () -> Calendar = { LocalDay.calendar() }) {
        self.repository = repository; self.now = now; self.makeID = makeID; self.calendar = calendar
    }
    private var today: LocalDay { LocalDay(now(), calendar: calendar()) }
    static func title(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 120, value.rangeOfCharacter(from: .newlines) == nil else { throw GoalError.invalidTitle }
        return value
    }
    static func criteria(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 500 else { throw GoalError.invalidCriteria }
        return value
    }
    static func milestoneTitle(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 200, value.rangeOfCharacter(from: .newlines) == nil else { throw GoalError.invalidMilestone }
        return value
    }
    /// Splits pasted or generated text into milestone titles: one per line, list markers
    /// ("-", "*", "•", "1." or "1)") and blank lines dropped.
    static func milestoneLines(_ values: [String]) -> [String] {
        values.flatMap { $0.components(separatedBy: .newlines) }.compactMap { line in
            var text = Substring(line.trimmingCharacters(in: .whitespaces))
            if let first = text.first, "-*•".contains(first), text.dropFirst().first?.isWhitespace != false { text = text.dropFirst() }
            else if let marker = text.firstIndex(where: { $0 == "." || $0 == ")" }), marker > text.startIndex,
                    text[..<marker].allSatisfy(\.isNumber), text[text.index(after: marker)...].first?.isWhitespace != false {
                text = text[text.index(after: marker)...]
            }
            let title = text.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : title
        }
    }
    /// How a goal is measured. The service sets the measure's start day itself.
    struct Measurement: Equatable {
        var measure: GoalMeasure?
        var weekdays = ActiveDays.everyDay
        var weeklyMinutes: Int?
        init(measure: GoalMeasure? = nil, weekdays: [Int] = ActiveDays.everyDay, weeklyMinutes: Int? = nil) {
            self.measure = measure; self.weekdays = weekdays; self.weeklyMinutes = weeklyMinutes
        }
        init(_ goal: Goal) { self.init(measure: goal.measure, weekdays: goal.weekdays, weeklyMinutes: goal.weeklyMinutes) }
    }
    private func apply(_ value: Measurement, to goal: inout Goal, start: LocalDay) throws {
        if let minutes = value.weeklyMinutes { guard Self.weeklyMinutes.contains(minutes) else { throw GoalError.invalidWeeklyTime } }
        var measure = value.measure
        measure?.start = goal.measure?.start ?? start
        goal.measure = try measure?.validated()
        goal.weeklyMinutes = value.weeklyMinutes
        try goal.setWeekdays(value.weekdays, today: today)
        // Each period of a repeating goal has its own end.
        if goal.measure?.isRepeating == true { goal.targetDay = nil }
    }
    /// Leaves the way the goal is measured alone when `measurement` is nil.
    @discardableResult func save(id: UUID?, title: String, criteria: String, targetDay: LocalDay?, measurement: Measurement? = nil, taskAmounts: [UUID: Int] = [:]) throws -> UUID {
        let title = try Self.title(title), criteria = try Self.criteria(criteria)
        if let targetDay { _ = try targetDay.date() }
        var state = try repository.snapshot()
        let date = now()
        if let id {
            guard let i = state.goals.firstIndex(where: { $0.id == id }) else { throw GoalError.missing }
            var goal = state.goals[i]
            goal.title = title; goal.successCriteria = criteria; goal.targetDay = targetDay
            if let measurement {
                // Progress from an earlier time as a number or habit keeps counting.
                let first = state.goalEntries.filter { $0.goalID == id }.map(\.day).min()
                try apply(measurement, to: &goal, start: min(first ?? today, today))
            }
            let before = state
            if goal != state.goals[i] { goal.updatedAt = date; state.goals[i] = goal }
            if goal.measure?.kind == .number { try setAmounts(taskAmounts, goalID: id, in: &state, date: date) }
            guard state != before else { return id }
            try repository.commit(state); return id
        }
        var goal = Goal(id: makeID(), title: title, successCriteria: criteria, targetDay: targetDay, createdAt: date, updatedAt: date)
        if let measurement { try apply(measurement, to: &goal, start: today) }
        state.goals.append(goal)
        try repository.commit(state); return goal.id
    }

    // MARK: Progress

    private static func amount(_ value: Int) throws -> Int {
        guard (1...GoalMeasure.maximum).contains(value) else { throw GoalError.invalidAmount }
        return value
    }
    private func pastDay(_ day: LocalDay?) throws -> LocalDay {
        let day = day ?? today
        _ = try day.date()
        guard day <= today else { throw GoalError.futureDay }
        return day
    }
    /// Adds an amount to a number goal, today unless another day is given.
    @discardableResult func addEntry(goalID: UUID, amount: Int, day: LocalDay? = nil) throws -> UUID {
        let amount = try Self.amount(amount), day = try pastDay(day), id = makeID()
        try change(goalID) { state, index, date in
            guard state.goals[index].measure?.kind == .number else { throw GoalError.missing }
            state.goalEntries.append(GoalEntry(id: id, goalID: goalID, amount: amount, day: day, createdAt: date, updatedAt: date))
        }
        return id
    }
    func editEntry(_ id: UUID, amount: Int, day: LocalDay) throws {
        let amount = try Self.amount(amount), day = try pastDay(day)
        try change(try entry(id).goalID) { state, _, date in
            guard let i = state.goalEntries.firstIndex(where: { $0.id == id }) else { throw GoalError.missing }
            guard state.goalEntries[i].amount != amount || state.goalEntries[i].day != day else { return }
            state.goalEntries[i].amount = amount; state.goalEntries[i].day = day; state.goalEntries[i].updatedAt = date
        }
    }
    @discardableResult func deleteEntry(_ id: UUID) throws -> GoalEntry {
        let existing = try entry(id)
        try change(existing.goalID) { state, _, _ in state.goalEntries.removeAll { $0.id == id } }
        return existing
    }
    func restoreEntry(_ item: GoalEntry) throws {
        try change(item.goalID) { state, _, _ in
            // Its task may have been reopened and completed again since, which already added a new one.
            guard !state.goalEntries.contains(where: { $0.id == item.id || ($0.taskID != nil && $0.taskID == item.taskID) }) else { return }
            state.goalEntries.append(item)
        }
    }
    /// Marks a habit's day as done, or clears everything that marked it.
    func setHabit(goalID: UUID, done: Bool, day: LocalDay? = nil) throws {
        let day = try pastDay(day)
        try change(goalID) { state, index, date in
            guard state.goals[index].measure?.kind == .habit else { throw GoalError.missing }
            if !done { state.goalEntries.removeAll { $0.goalID == goalID && $0.day == day } }
            else if !state.goalEntries.contains(where: { $0.goalID == goalID && $0.day == day }) {
                state.goalEntries.append(GoalEntry(id: makeID(), goalID: goalID, amount: 1, day: day, createdAt: date, updatedAt: date))
            }
        }
    }
    /// Measures a milestone goal by a number from the day it was created. The milestones stay stored.
    /// `done` equal to what the milestones add up to keeps their dates; any other amount is added today.
    /// `details` are saved in the same step, so an edited title is never left without its conversion.
    func convert(goalID: UUID, details: Details? = nil, target: Int, unit: String, period: GoalMeasure.Period, weekdays: [Int], done: Int, taskAmounts: [UUID: Int] = [:]) throws {
        let calendar = calendar()
        guard (0...GoalMeasure.maximum).contains(done) else { throw GoalError.invalidAmount }
        try change(goalID) { state, index, date in
            let goal = state.goals[index], start = min(LocalDay(goal.createdAt, calendar: calendar), today)
            guard goal.measure == nil else { throw GoalError.missing }
            if let details {
                state.goals[index].title = details.title; state.goals[index].successCriteria = details.criteria
                state.goals[index].targetDay = details.targetDay; state.goals[index].weeklyMinutes = details.weeklyMinutes
            }
            let measure = GoalMeasure.number(target: target, unit: unit, period: period, start: start)
            try apply(Measurement(measure: measure, weekdays: weekdays, weeklyMinutes: state.goals[index].weeklyMinutes), to: &state.goals[index], start: start)
            // A goal that was a number before still has its progress.
            if !state.goalEntries.contains(where: { $0.goalID == goalID }) {
                let read = GoalConversion(goal: goal, milestones: state.milestones, tasks: state.tasks)
                if read.done == done {
                    for step in read.steps {
                        state.goalEntries.append(GoalEntry(id: makeID(), goalID: goalID, amount: step.amount, day: min(LocalDay(step.date, calendar: calendar), today),
                                                           createdAt: step.date, updatedAt: date))
                    }
                } else if done > 0 {
                    state.goalEntries.append(GoalEntry(id: makeID(), goalID: goalID, amount: done, day: today, createdAt: date, updatedAt: date))
                }
            }
            try setAmounts(taskAmounts, goalID: goalID, in: &state, date: date)
        }
    }
    /// Open tasks only: a completed one has already added what it adds.
    private func setAmounts(_ amounts: [UUID: Int], goalID: UUID, in state: inout TaskSnapshot, date: Date) throws {
        let amounts = try amounts.mapValues(Self.amount)
        for i in state.tasks.indices where state.tasks[i].goalID == goalID && !state.tasks[i].isCompleted && state.tasks[i].deletedAt == nil {
            if let amount = amounts[state.tasks[i].id] { state.setGoalAmount(amount, taskIndex: i, now: date, makeID: makeID) }
        }
    }
    struct Details {
        let title: String, criteria: String, targetDay: LocalDay?, weeklyMinutes: Int?
        @MainActor init(title: String, criteria: String, targetDay: LocalDay?, weeklyMinutes: Int?) throws {
            self.title = try GoalService.title(title); self.criteria = try GoalService.criteria(criteria)
            if let targetDay { _ = try targetDay.date() }
            self.targetDay = targetDay; self.weeklyMinutes = weeklyMinutes
        }
    }
    private func entry(_ id: UUID) throws -> GoalEntry {
        guard let item = try repository.snapshot().goalEntries.first(where: { $0.id == id }) else { throw GoalError.missing }
        return item
    }
    enum Lifecycle { case achieve, reopen, archive, restore }
    func transition(_ id: UUID, _ action: Lifecycle) throws {
        try change(id) { state, index, date in Self.apply(action, to: &state.goals[index], date: date) }
    }
    private static func apply(_ action: Lifecycle, to goal: inout Goal, date: Date) {
        switch action {
        case .achieve:
            guard goal.status == .active else { return }
            goal.status = .achieved; goal.achievedAt = date
        case .reopen:
            guard goal.status == .achieved else { return }
            goal.status = .active; goal.achievedAt = nil
        case .archive:
            guard goal.status != .archived else { return }
            goal.statusBeforeArchive = goal.status
            goal.status = .archived; goal.archivedAt = date
        case .restore:
            guard goal.status == .archived, let prior = goal.statusBeforeArchive else { return }
            goal.status = prior; goal.statusBeforeArchive = nil; goal.archivedAt = nil
        }
    }
    /// Changes to one goal, saved together. Nil fields stay as they are.
    struct Edit {
        var title: String?
        var criteria: String?
        /// `.some(nil)` removes the date.
        var targetDay: LocalDay??
        var status: GoalStatus?
    }
    func update(_ id: UUID, _ edit: Edit) throws {
        let title = try edit.title.map(Self.title), criteria = try edit.criteria.map(Self.criteria)
        if let day = edit.targetDay ?? nil { _ = try day.date() }
        try change(id) { state, index, date in
            var goal = state.goals[index]
            if let title { goal.title = title }
            if let criteria { goal.successCriteria = criteria }
            if let day = edit.targetDay {
                guard day == nil || goal.measure?.isRepeating != true else { throw GoalError.repeatingTarget }
                goal.targetDay = day
            }
            let actions: [Lifecycle] = switch edit.status {
            case .active: [.restore, .reopen]
            case .achieved: [.restore, .achieve]
            case .archived: [.archive]
            case nil: []
            }
            // Restoring a goal that is not archived, or reopening an active one, does nothing.
            for action in actions where goal.status != edit.status { Self.apply(action, to: &goal, date: date) }
            state.goals[index] = goal
        }
    }
    private func change(_ id: UUID, action: (inout TaskSnapshot, Int, Date) throws -> Void) throws {
        var state = try repository.snapshot()
        guard let index = state.goals.firstIndex(where: { $0.id == id }) else { throw GoalError.missing }
        let original = state, date = now()
        try action(&state, index, date)
        guard state != original else { return }
        state.goals[index].updatedAt = date
        try repository.commit(state)
    }
    func saveMilestone(goalID: UUID, id: UUID?, title: String) throws {
        let title = try Self.milestoneTitle(title)
        try change(goalID) { state, _, date in
            if let id {
                guard let i = state.milestones.firstIndex(where: { $0.id == id && $0.goalID == goalID }) else { throw GoalError.missing }
                guard state.milestones[i].title != title else { return }
                state.milestones[i].title = title; state.milestones[i].updatedAt = date
            } else {
                state.milestones.append(Milestone(id: makeID(), goalID: goalID, title: title,
                    sortOrder: state.milestones.filter { $0.goalID == goalID }.count, createdAt: date, updatedAt: date))
            }
        }
    }
    /// A new goal with its milestones, committed together.
    @discardableResult func create(title: String, criteria: String, targetDay: LocalDay?, milestones: [String]) throws -> UUID {
        let title = try Self.title(title), criteria = try Self.criteria(criteria)
        let milestones = try milestones.map(Self.milestoneTitle)
        if let targetDay { _ = try targetDay.date() }
        var state = try repository.snapshot()
        let date = now(), id = makeID()
        state.goals.append(Goal(id: id, title: title, successCriteria: criteria, targetDay: targetDay, createdAt: date, updatedAt: date))
        for (index, milestone) in milestones.enumerated() {
            state.milestones.append(Milestone(id: makeID(), goalID: id, title: milestone, sortOrder: index, createdAt: date, updatedAt: date))
        }
        try repository.commit(state); return id
    }
    /// Appends milestones after the goal's existing ones, committed together.
    func addMilestones(goalID: UUID, titles: [String]) throws {
        let titles = try titles.map(Self.milestoneTitle)
        guard !titles.isEmpty else { return }
        try change(goalID) { state, _, date in
            let start = state.milestones.filter { $0.goalID == goalID }.count
            for (offset, title) in titles.enumerated() {
                state.milestones.append(Milestone(id: makeID(), goalID: goalID, title: title,
                    sortOrder: start + offset, createdAt: date, updatedAt: date))
            }
        }
    }
    func completeMilestone(_ id: UUID, completed: Bool) throws {
        let existing = try milestone(id)
        try change(existing.goalID) { state, _, date in
            guard let i = state.milestones.firstIndex(where: { $0.id == id }) else { throw GoalError.missing }
            guard state.milestones[i].isCompleted != completed else { return }
            state.milestones[i].completedAt = completed ? date : nil; state.milestones[i].updatedAt = date
        }
    }
    func reorder(goalID: UUID, ids: [UUID]) throws {
        try change(goalID) { state, _, date in
            let existing = state.milestones.filter { $0.goalID == goalID }
            guard Set(ids).count == ids.count, Set(ids) == Set(existing.map(\.id)) else { throw DataError.invalidSnapshot }
            let positions = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
            for i in state.milestones.indices where state.milestones[i].goalID == goalID {
                let order = positions[state.milestones[i].id]!
                if state.milestones[i].sortOrder != order { state.milestones[i].sortOrder = order; state.milestones[i].updatedAt = date }
            }
        }
    }
    @discardableResult func deleteMilestone(_ id: UUID) throws -> Milestone {
        let existing = try milestone(id)
        try change(existing.goalID) { state, _, _ in
            state.milestones.removeAll { $0.id == id }
            for i in state.milestones.indices where state.milestones[i].goalID == existing.goalID && state.milestones[i].sortOrder > existing.sortOrder {
                state.milestones[i].sortOrder -= 1
            }
        }
        return existing
    }
    func restoreMilestone(_ item: Milestone) throws {
        try change(item.goalID) { state, _, _ in
            guard !state.milestones.contains(where: { $0.id == item.id }) else { return }
            var restored = item
            restored.sortOrder = min(item.sortOrder, state.milestones.filter { $0.goalID == item.goalID }.count)
            for i in state.milestones.indices where state.milestones[i].goalID == item.goalID && state.milestones[i].sortOrder >= restored.sortOrder {
                state.milestones[i].sortOrder += 1
            }
            state.milestones.append(restored)
        }
    }
    private func milestone(_ id: UUID) throws -> Milestone {
        guard let item = try repository.snapshot().milestones.first(where: { $0.id == id }) else { throw GoalError.missing }
        return item
    }
}
