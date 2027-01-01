import Foundation

@MainActor
final class TaskService {
    let repository: any TaskRepository
    private let now: () -> Date
    private let makeID: () -> UUID

    init(repository: any TaskRepository, now: @escaping () -> Date = Date.init,
         makeID: @escaping () -> UUID = UUID.init) {
        self.repository = repository
        self.now = now
        self.makeID = makeID
    }

    static func validatedTitle(_ raw: String) throws -> String {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw TaskError.emptyTitle }
        guard title.rangeOfCharacter(from: .newlines) == nil else { throw TaskError.multilineTitle }
        guard title.count <= 200 else { throw TaskError.titleTooLong }
        return title
    }

    func fetchAll() throws -> [TodoItem] { try repository.fetchAll() }

    @discardableResult func create(title: String, goalID: UUID? = nil, type: TaskType? = nil, day: LocalDay? = nil, weekdays: [Int] = [],
                                   calendar: Calendar = LocalDay.calendar()) throws -> TodoItem {
        let title = try Self.validatedTitle(title)
        let date = now()
        var state = try repository.snapshot()
        // "120 Push-ups" in a number goal starts with that amount; it can be changed with the task's goal.
        let isNumber = goalID != nil && state.goals.first { $0.id == goalID }?.measure?.kind == .number
        let item = TodoItem(id: makeID(), title: title, createdAt: date, updatedAt: date, completedAt: nil, goalID: goalID, taskType: type,
                            goalAmount: isNumber ? TitleNumber.leading(title)?.value : nil)
        state.tasks.append(item)
        if let day { _ = try day.date() }
        state.appendToPlan(id: item.id, day: day ?? LocalDay(date, calendar: calendar))
        if !weekdays.isEmpty {
            state.setRepeat(taskIndex: state.tasks.count - 1, weekdays: weekdays, now: date, makeID: makeID)
            try state.validate()
        }
        try repository.commit(state)
        return state.tasks[state.tasks.count - 1]
    }

    func setType(taskID: UUID, type: TaskType?) throws {
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == taskID && $0.deletedAt == nil }) else { throw TaskError.notFound }
        guard state.tasks[index].taskType != type else { return }
        state.tasks[index].taskType = type
        state.tasks[index].updatedAt = now()
        if let series = state.series.firstIndex(where: { $0.enabled && $0.currentTaskID == taskID }) {
            state.series[series].futureTaskType = type
            state.series[series].revision = makeID()
        }
        try repository.commit(state)
    }

    func rename(id: UUID, title: String) throws {
        let title = try Self.validatedTitle(title)
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        guard state.tasks[index].title != title else { return }
        state.rename(taskIndex: index, title: title, now: now(), makeID: makeID)
        try repository.commit(state)
    }

    func setCompleted(id: UUID, isCompleted: Bool) throws {
        var item = try find(id)
        guard item.isCompleted != isCompleted else { return }
        let date = now()
        item.status = isCompleted ? .completed : .todo
        item.listOrder = nil
        item.completedAt = isCompleted ? date : nil
        item.updatedAt = date
        try repository.update(item)
    }

    func delete(id: UUID) throws { try repository.delete(id: id) }

    private func find(_ id: UUID) throws -> TodoItem {
        guard let item = try repository.fetchAll().first(where: { $0.id == id }) else {
            throw TaskError.notFound
        }
        return item
    }
}

/// Changes to one task, saved together. Nil fields stay as they are.
struct TaskEdit {
    var title: String?
    /// `.some(nil)` removes the goal.
    var goalID: UUID??
    var plannedDay: LocalDay?
    /// An empty list stops the repeat.
    var weekdays: [Int]?
}

extension TaskSnapshot {
    /// Renames a task and the next tasks of its series.
    mutating func rename(taskIndex: Int, title: String, now: Date, makeID: () -> UUID) {
        guard tasks[taskIndex].title != title else { return }
        tasks[taskIndex].title = title; tasks[taskIndex].updatedAt = now
        if let seriesID = tasks[taskIndex].seriesID, let s = series.firstIndex(where: { $0.id == seriesID }) {
            series[s].title = title; series[s].revision = makeID()
        }
    }

    /// Links a task, and the next tasks of its series, to a goal. Goals that are not numbers take no amount.
    mutating func linkGoal(_ goalID: UUID?, amount: Int?, taskIndex: Int, now: Date, makeID: () -> UUID) throws {
        let goal = goals.first { $0.id == goalID }
        guard goalID == nil || goal != nil else { throw GoalError.missing }
        if let amount { guard (1...GoalMeasure.maximum).contains(amount) else { throw GoalError.invalidAmount } }
        if tasks[taskIndex].goalID != goalID {
            tasks[taskIndex].goalID = goalID; tasks[taskIndex].updatedAt = now
            let task = tasks[taskIndex]
            if let s = series.firstIndex(where: { $0.id == task.seriesID && $0.enabled && $0.currentTaskID == task.id }) {
                series[s].futureGoalID = goalID; series[s].revision = makeID()
            }
        }
        setGoalAmount(goal?.measure?.kind == .number ? amount : nil, taskIndex: taskIndex, now: now, makeID: makeID)
    }
}
