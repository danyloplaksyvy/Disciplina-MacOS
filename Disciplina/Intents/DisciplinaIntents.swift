import AppIntents
import Foundation

// MARK: Goals

struct CreateGoalIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Goal"
    static let description = IntentDescription(
        "Creates a goal with its success criterion, an optional target date and milestones, saved together. Milestones can be a list or text with one milestone per line.",
        categoryName: "Goals")

    @Parameter(title: "Title") var name: String
    @Parameter(title: "Success Criterion") var criterion: String
    @Parameter(title: "Target Date") var targetDate: Date?
    @Parameter(title: "Milestones", default: []) var milestones: [String]

    static var parameterSummary: some ParameterSummary {
        Summary("Create goal \(\.$name)") { \.$criterion; \.$targetDate; \.$milestones }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<GoalEntity> & ProvidesDialog {
        let store = try IntentBridge.store()
        let titles = GoalService.milestoneLines(milestones)
        guard let id = store.createGoal(title: name, criteria: criterion,
                                        targetDay: targetDate.map { LocalDay($0) }, milestones: titles) else {
            try IntentBridge.require(false, store); throw IntentFailure("Disciplina could not save the goal.")
        }
        let goal = GoalEntity(try IntentBridge.goal(id, in: store), store: store)
        let count = titles.count == 1 ? "1 milestone" : "\(titles.count) milestones"
        return .result(value: goal, dialog: "Created “\(goal.title)” with \(count).")
    }
}

struct AddMilestonesIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Milestones"
    static let description = IntentDescription(
        "Adds milestones after a goal's existing ones. Text with one milestone per line is split into separate milestones.",
        categoryName: "Goals")

    @Parameter(title: "Goal") var goal: GoalEntity
    @Parameter(title: "Milestones") var milestones: [String]

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$milestones) to \(\.$goal)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<GoalEntity> & ProvidesDialog {
        let store = try IntentBridge.store()
        let titles = GoalService.milestoneLines(milestones)
        guard !titles.isEmpty else { throw IntentFailure("Enter at least one milestone.") }
        try IntentBridge.require(store.addMilestones(goalID: goal.id, titles: titles), store)
        let updated = GoalEntity(try IntentBridge.goal(goal.id, in: store), store: store)
        return .result(value: updated, dialog: "Added \(titles.count) to “\(updated.title)”. \(updated.progress).")
    }
}

struct GetActiveGoalsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Active Goals"
    static let description = IntentDescription(
        "Returns your active goals with their milestones, progress and tracked time.", categoryName: "Goals")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[GoalEntity]> {
        let store = try IntentBridge.store()
        return .result(value: store.goals(in: .active).map { GoalEntity($0, store: store) })
    }
}

// MARK: Tasks

struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Task"
    static let description = IntentDescription(
        "Adds a task to Today, optionally linked to a goal.", categoryName: "Tasks")

    @Parameter(title: "Title") var name: String
    @Parameter(title: "Goal") var goal: GoalEntity?

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$name) to Today") { \.$goal } }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TaskEntity> & ProvidesDialog {
        let store = try IntentBridge.store()
        if let goal { _ = try IntentBridge.goal(goal.id, in: store) }
        guard let id = store.addTask(title: name, goalID: goal?.id) else {
            try IntentBridge.require(false, store); throw IntentFailure("Disciplina could not save the task.")
        }
        let task = TaskEntity(try IntentBridge.task(id, in: store), store: store)
        return .result(value: task, dialog: "Added “\(task.title)” to Today.")
    }
}

struct PlanTaskForTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "Plan Task for Today"
    static let description = IntentDescription("Moves an unfinished task into Today.", categoryName: "Tasks")

    @Parameter(title: "Task") var task: TaskEntity

    static var parameterSummary: some ParameterSummary { Summary("Plan \(\.$task) for Today") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<TaskEntity> & ProvidesDialog {
        let store = try IntentBridge.store()
        let item = try IntentBridge.task(task.id, in: store)
        guard !item.isCompleted else { throw IntentFailure("“\(item.title)” is completed. Reopen it to plan it.") }
        try IntentBridge.require(store.planToday(item.id), store)
        return .result(value: TaskEntity(try IntentBridge.task(item.id, in: store), store: store),
                       dialog: "Planned “\(item.title)” for Today.")
    }
}

struct GetTodayTasksIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Today's Tasks"
    static let description = IntentDescription("Returns the tasks planned for today, in their list order.", categoryName: "Tasks")

    @Parameter(title: "Include Completed", default: false) var includeCompleted: Bool

    static var parameterSummary: some ParameterSummary { Summary("Get today's tasks") { \.$includeCompleted } }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[TaskEntity]> {
        let store = try IntentBridge.store()
        let tasks = store.dailyPlan.today + (includeCompleted ? store.dailyPlan.completed : [])
        return .result(value: tasks.map { TaskEntity($0, store: store) })
    }
}

struct CompleteTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete Task"
    static let description = IntentDescription("Marks a task as completed and stops its timer if it is running.", categoryName: "Tasks")

    @Parameter(title: "Task") var task: TaskEntity

    static var parameterSummary: some ParameterSummary { Summary("Complete \(\.$task)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = try IntentBridge.store()
        let item = try IntentBridge.task(task.id, in: store)
        try IntentBridge.require(store.setCompleted(id: item.id, isCompleted: true), store)
        return .result(dialog: "Completed “\(item.title)”.")
    }
}

// MARK: Timer

struct StartTaskTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Task Timer"
    static let description = IntentDescription(
        "Starts tracking time on a task. Only one timer runs at a time, so any running timer pauses first.", categoryName: "Timer")

    @Parameter(title: "Task") var task: TaskEntity

    static var parameterSummary: some ParameterSummary { Summary("Start timer for \(\.$task)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = try IntentBridge.store()
        let item = try IntentBridge.task(task.id, in: store)
        guard !item.isCompleted else { throw IntentFailure("“\(item.title)” is completed. Reopen it to track time.") }
        try IntentBridge.require(store.start(item.id), store)
        return .result(dialog: "Started “\(item.title)”.")
    }
}

struct PauseTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Timer"
    static let description = IntentDescription("Pauses the running task timer.", categoryName: "Timer")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = try IntentBridge.store()
        guard let id = store.timer.runningTaskID else { return .result(dialog: "No timer is running.") }
        let title = store.items.first { $0.id == id }?.title ?? "the task"
        try IntentBridge.require(store.pause(), store)
        return .result(dialog: "Paused “\(title)”.")
    }
}
