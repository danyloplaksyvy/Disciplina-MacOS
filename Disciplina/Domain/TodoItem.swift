import Foundation

enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case todo, inProgress, completed
}

enum TaskType: String, Codable, Sendable, CaseIterable {
    case work, leisure

    var title: String { self == .work ? "Work" : "Leisure" }
}

struct TodoItem: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var title: String
    let createdAt: Date
    var updatedAt: Date
    var completedAt: Date?
    var status: TaskStatus
    var deletedAt: Date?
    var seriesID: UUID?
    var scheduledDay: LocalDay?
    var goalID: UUID?
    var appearance: TaskAppearance?
    var plannedDay: LocalDay?
    var planOrder: Int64?
    var taskType: TaskType?
    /// Manual position shared by every list. Nil places the task by recency ahead of ordered tasks.
    var listOrder: Int64?
    /// Added to a number goal when the task is completed.
    var goalAmount: Int?
    var isCompleted: Bool { status == .completed }

    init(id: UUID, title: String, createdAt: Date, updatedAt: Date, completedAt: Date?,
         status: TaskStatus? = nil, deletedAt: Date? = nil, seriesID: UUID? = nil, scheduledDay: LocalDay? = nil, goalID: UUID? = nil, appearance: TaskAppearance? = nil, plannedDay: LocalDay? = nil, planOrder: Int64? = nil, taskType: TaskType? = nil, listOrder: Int64? = nil, goalAmount: Int? = nil) {
        self.id = id; self.title = title; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.completedAt = completedAt
        self.status = status ?? (completedAt == nil ? .todo : .completed)
        self.deletedAt = deletedAt
        self.seriesID = seriesID; self.scheduledDay = scheduledDay; self.goalID = goalID; self.appearance = appearance
        self.plannedDay = plannedDay; self.planOrder = planOrder
        self.taskType = taskType
        self.listOrder = listOrder
        self.goalAmount = goalAmount
    }
}

enum TaskError: LocalizedError, Equatable {
    case emptyTitle, multilineTitle, titleTooLong, notFound, completed
    var errorDescription: String? {
        switch self {
        case .emptyTitle: "Enter a task title."
        case .multilineTitle: "Use a single line for your task."
        case .titleTooLong: "Keep task titles to 200 characters or fewer."
        case .completed: "This task is completed, so only its repeat can change."
        case .notFound: "This task no longer exists. Refresh the list and try again."
        }
    }
}
