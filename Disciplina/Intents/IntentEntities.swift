import AppIntents
import Foundation

struct GoalEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Goal"
    static let defaultQuery = GoalEntityQuery()

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Success Criterion") var successCriterion: String
    @Property(title: "Status") var status: String
    @Property(title: "Target Date") var targetDate: Date?
    @Property(title: "Progress") var progress: String
    @Property(title: "Milestones") var milestones: [String]
    @Property(title: "Completed Milestones") var completedMilestones: [String]
    @Property(title: "Tracked Minutes") var trackedMinutes: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(progress)")
    }

    @MainActor init(_ goal: Goal, store: TaskStore) {
        let milestones = store.milestones(for: goal.id)
        id = goal.id
        title = goal.title
        successCriterion = goal.successCriteria
        status = goal.status.title
        targetDate = goal.targetDay.flatMap { try? $0.date() }
        progress = store.measureProgress(goal)?.text ?? (store.goalProgress.progress[goal.id] ?? .init()).description
        self.milestones = milestones.map(\.title)
        completedMilestones = milestones.filter(\.isCompleted).map(\.title)
        trackedMinutes = Int(store.goalTotal(goal.id) / 60_000)
    }
}

struct GoalEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [GoalEntity] {
        let store = try IntentBridge.store()
        return identifiers.compactMap { id in store.goals.first { $0.id == id }.map { GoalEntity($0, store: store) } }
    }
    @MainActor func entities(matching string: String) async throws -> [GoalEntity] {
        let store = try IntentBridge.store()
        return store.goals.filter { $0.title.localizedStandardContains(string) }.map { GoalEntity($0, store: store) }
    }
    @MainActor func suggestedEntities() async throws -> [GoalEntity] {
        let store = try IntentBridge.store()
        return store.goals(in: .active).map { GoalEntity($0, store: store) }
    }
}

struct TaskEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Task"
    static let defaultQuery = TaskEntityQuery()

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Status") var status: String
    @Property(title: "Goal") var goal: String?
    @Property(title: "Planned Date") var plannedDate: Date?
    @Property(title: "Tracked Minutes") var trackedMinutes: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(goal.map { "\(status) · \($0)" } ?? status)")
    }

    @MainActor init(_ task: TodoItem, store: TaskStore) {
        id = task.id
        title = task.title
        status = switch task.status {
        case .todo: "To Do"
        case .inProgress: store.timer.runningTaskID == task.id ? "Running" : "In Progress"
        case .completed: "Completed"
        }
        goal = task.goalID.flatMap { id in store.goals.first { $0.id == id }?.title }
        plannedDate = task.plannedDay.flatMap { try? $0.date() }
        trackedMinutes = Int(store.total(task.id) / 60_000)
    }
}

struct TaskEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [TaskEntity] {
        let store = try IntentBridge.store()
        return identifiers.compactMap { id in store.items.first { $0.id == id }.map { TaskEntity($0, store: store) } }
    }
    @MainActor func entities(matching string: String) async throws -> [TaskEntity] {
        let store = try IntentBridge.store()
        return store.items.filter { $0.title.localizedStandardContains(string) }
            .sorted { !$0.isCompleted && $1.isCompleted }
            .map { TaskEntity($0, store: store) }
    }
    /// Today's plan first, then the rest of the unfinished work.
    @MainActor func suggestedEntities() async throws -> [TaskEntity] {
        let store = try IntentBridge.store()
        let today = store.dailyPlan.today
        let planned = Set(today.map(\.id))
        return (today + (store.inProgress + store.todo).filter { !planned.contains($0.id) })
            .map { TaskEntity($0, store: store) }
    }
}
