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

    @discardableResult func create(title: String, goalID: UUID? = nil, type: TaskType? = nil, calendar: Calendar = LocalDay.calendar()) throws -> TodoItem {
        let title = try Self.validatedTitle(title)
        let date = now()
        var state = try repository.snapshot()
        // "120 Push-ups" in a number goal starts with that amount; it can be changed with the task's goal.
        let isNumber = goalID != nil && state.goals.first { $0.id == goalID }?.measure?.kind == .number
        let item = TodoItem(id: makeID(), title: title, createdAt: date, updatedAt: date, completedAt: nil, goalID: goalID, taskType: type,
                            goalAmount: isNumber ? TitleNumber.leading(title)?.value : nil)
        state.tasks.append(item)
        state.appendToPlan(id: item.id, day: LocalDay(date, calendar: calendar))
        try repository.commit(state)
        return item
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
        state.tasks[index].title = title; state.tasks[index].updatedAt = now()
        if let seriesID = state.tasks[index].seriesID, let s = state.series.firstIndex(where: { $0.id == seriesID }) {
            state.series[s].title = title; state.series[s].revision = makeID()
        }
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
