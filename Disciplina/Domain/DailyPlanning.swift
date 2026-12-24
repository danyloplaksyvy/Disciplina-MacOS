import Foundation

struct DailyPlan: Equatable {
    struct Day: Equatable, Identifiable {
        let id: LocalDay
        var unfinished: [TodoItem] = []
        var completed: [TodoItem] = []
    }

    let currentDay: LocalDay?
    private(set) var days: [LocalDay: Day]
    var today: [TodoItem] { currentDay.flatMap { days[$0]?.unfinished } ?? [] }
    var completed: [TodoItem] { currentDay.flatMap { days[$0]?.completed } ?? [] }

    static func ordered(_ a: TodoItem, _ b: TodoItem) -> Bool {
        a.planOrder == b.planOrder ? a.id.uuidString < b.id.uuidString : (a.planOrder ?? 0) < (b.planOrder ?? 0)
    }

    init(tasks: [TodoItem] = [], day: LocalDay? = nil) {
        currentDay = day
        var groups: [LocalDay: Day] = [:]
        for task in tasks.filter({ $0.deletedAt == nil && $0.plannedDay != nil }).sorted(by: Self.ordered) {
            guard let date = task.plannedDay else { continue }
            if task.isCompleted { groups[date, default: Day(id: date)].completed.append(task) }
            else { groups[date, default: Day(id: date)].unfinished.append(task) }
        }
        for key in groups.keys { groups[key]!.completed.sort(by: TodoItem.listOrdered) }
        days = groups
    }
}

extension TaskSnapshot {
    func validatePlanning() throws {
        for task in tasks {
            guard (task.plannedDay == nil) == (task.planOrder == nil) else { throw DataError.invalidSnapshot }
            if let day = task.plannedDay {
                _ = try day.date()
                guard let order = task.planOrder, order >= 0, order < Int64.max else { throw DataError.invalidSnapshot }
            }
        }
    }
    /// Includes hidden/deleted and completed records so their positions survive restoration.
    mutating func normalizePlan(_ day: LocalDay) {
        let indices = tasks.indices.filter { tasks[$0].plannedDay == day }.sorted { DailyPlan.ordered(tasks[$0], tasks[$1]) }
        for (order, index) in indices.enumerated() { tasks[index].planOrder = Int64(order) }
    }
    mutating func appendToPlan(id: UUID, day: LocalDay) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].plannedDay != day else { return }
        let old = tasks[index].plannedDay
        tasks[index].plannedDay = nil; tasks[index].planOrder = nil
        if let old { normalizePlan(old) }
        normalizePlan(day)
        let order = Int64(tasks.filter { $0.plannedDay == day }.count)
        tasks[index].plannedDay = day; tasks[index].planOrder = order
    }
}

@MainActor
final class PlanningService {
    let repository: any TaskRepository
    init(repository: any TaskRepository) { self.repository = repository }
    func assign(_ id: UUID, day: LocalDay?) throws {
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        guard state.tasks[index].plannedDay != day else { return }
        if let day {
            guard !state.tasks[index].isCompleted else { throw DataError.invalidSnapshot }
            _ = try day.date(); state.appendToPlan(id: id, day: day)
        } else if let old = state.tasks[index].plannedDay {
            state.tasks[index].plannedDay = nil; state.tasks[index].planOrder = nil; state.normalizePlan(old)
        }
        try repository.commit(state)
    }
    func move(_ id: UUID, to day: LocalDay, before anchor: UUID?) throws {
        _ = try day.date()
        var state = try repository.snapshot()
        guard let item = state.tasks.first(where: { $0.id == id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        if let anchor {
            guard !item.isCompleted, state.tasks.contains(where: {
                $0.id == anchor && $0.plannedDay == day && !$0.isCompleted && $0.deletedAt == nil
            }) else { throw DataError.invalidSnapshot }
            if anchor == id { return }
        }

        let before = state
        state.movePlan(id, to: day, before: anchor)
        if state != before { try repository.commit(state) }
    }

    func reorder(day: LocalDay, ids: [UUID]) throws {
        var state = try repository.snapshot()
        let current = unfinishedIDs(in: state, day: day)
        guard ids.count == current.count, Set(ids) == Set(current) else { throw DataError.invalidSnapshot }
        guard ids != current else { return }
        state.applyPlanOrder(ids, day: day)
        try repository.commit(state)
    }

    private func unfinishedIDs(in state: TaskSnapshot, day: LocalDay) -> [UUID] {
        state.tasks.filter { $0.plannedDay == day && !$0.isCompleted && $0.deletedAt == nil }
            .sorted(by: DailyPlan.ordered).map(\.id)
    }
}

struct TaskListResults: Equatable {
    private(set) var plannedDays: [LocalDay: DailyPlan.Day] = [:]
    private(set) var groups: [TaskDayGroup] = []
    private(set) var matchedIDs: Set<UUID> = []
    private(set) var totalCount = 0
    private var reorderableDays: Set<LocalDay> = []
    let unavailable: Bool
    /// The days these results were built for, so a view never pairs them with a newer date.
    let today: LocalDay?
    let yesterday: LocalDay?

    var countLabel: String { unavailable ? "Task results unavailable" : "\(matchedIDs.count) of \(totalCount) tasks" }
    func canReorder(on day: LocalDay) -> Bool { reorderableDays.contains(day) }

    func visibleIDs(today: LocalDay, collapsedDays: Set<LocalDay>, completedTodayExpanded: Bool, filtering: Bool) -> Set<UUID> {
        if filtering { return matchedIDs }
        var visible: Set<UUID> = []
        for (day, group) in plannedDays where day == today || !collapsedDays.contains(day) {
            visible.formUnion(group.unfinished.map(\.id))
            if day != today || completedTodayExpanded { visible.formUnion(group.completed.map(\.id)) }
        }
        for group in groups where !collapsedDays.contains(group.id) {
            visible.formUnion(group.inProgress.map(\.id))
            visible.formUnion(group.todo.map(\.id))
            visible.formUnion(group.completed.map(\.id))
        }
        return visible
    }

    init(groups source: [TaskDayGroup] = [], plan: DailyPlan = DailyPlan(), query: TaskQuery = TaskQuery(), unavailable: Bool = false,
         today: LocalDay? = nil, yesterday: LocalDay? = nil) {
        self.unavailable = unavailable
        self.today = today
        self.yesterday = yesterday
        guard !unavailable else { return }
        let matches = query.project(source)
        totalCount = matches.totalCount
        matchedIDs = matches.visibleIDs

        for (day, group) in plan.days {
            let unfinished = group.unfinished.filter { matchedIDs.contains($0.id) }
            let completed = group.completed.filter { matchedIDs.contains($0.id) }
            if unfinished.count == group.unfinished.count { reorderableDays.insert(day) }
            if !unfinished.isEmpty || !completed.isEmpty {
                plannedDays[day] = DailyPlan.Day(id: day, unfinished: unfinished, completed: completed)
            }
        }

        groups = matches.groups.compactMap { day in
            var day = day
            day.inProgress.removeAll { $0.plannedDay != nil }
            day.todo.removeAll { $0.plannedDay != nil }
            day.completed.removeAll { $0.plannedDay != nil }
            return day.inProgress.isEmpty && day.todo.isEmpty && day.completed.isEmpty ? nil : day
        }
    }
}
