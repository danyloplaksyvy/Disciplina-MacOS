import Foundation

struct AutomationError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Runs the tools in `Automation.tools` against the app's store. Every change goes through the
/// same validated `TaskStore` methods the windows use. Arguments and results are JSON objects.
@MainActor
struct AutomationTools {
    /// Resolves the store when a call arrives, so a call during launch can wait for it to load.
    let store: @MainActor () throws -> TaskStore
    var calendar = LocalDay.calendar()
    var now: @MainActor () -> Date = { Date() }
    private var today: LocalDay { LocalDay(now(), calendar: calendar) }

    func call(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
        let store = try store()
        let args = Arguments(values: arguments)
        switch name {
        case "get_overview":
            let running = store.timer.runningTaskID.flatMap { id in store.items.first { $0.id == id } }
            return [
                "today": dayString(today),
                "today_tasks": store.dailyPlan.today.map { task($0, store) },
                "today_completed": store.dailyPlan.completed.map { task($0, store) },
                "running_timer": running.map { task($0, store) } ?? NSNull(),
                "active_goals": store.goals(in: .active).map { goal($0, store) },
            ]
        case "list_goals":
            let status = try args.choice("status", ["active", "achieved", "archived", "all"]) ?? "active"
            let goals = GoalStatus(rawValue: status).map { store.goals(in: $0) } ?? store.goals
            return ["goals": goals.map { goal($0, store) }]
        case "get_goal":
            let value = try existingGoal(try args.id("goal_id"), store)
            var result = goal(value, store)
            result["milestones"] = store.milestones(for: value.id).map {
                ["id": $0.id.uuidString, "title": $0.title, "completed": $0.isCompleted] as [String: Any]
            }
            result["tasks"] = ordered(store.items.filter { $0.goalID == value.id }).map { task($0, store) }
            return ["goal": result]
        case "create_goal":
            let titles = GoalService.milestoneLines(try args.strings("milestones") ?? [])
            guard let id = store.createGoal(title: try args.string("title"), criteria: try args.string("success_criterion"),
                                            targetDay: try args.day("target_date", calendar), milestones: titles) else {
                throw failure(store, "Disciplina could not save the goal.")
            }
            return ["goal": goal(try existingGoal(id, store), store)]
        case "update_goal":
            let value = try existingGoal(try args.id("goal_id"), store)
            var edit = GoalService.Edit()
            if args.has("title") { edit.title = try args.string("title") }
            if args.has("success_criterion") { edit.criteria = try args.string("success_criterion") }
            if args.has("target_date") { edit.targetDay = .some(try args.day("target_date", calendar)) }
            if args.has("status") {
                _ = try args.string("status")
                edit.status = try args.choice("status", Automation.goalStatuses).flatMap(GoalStatus.init(rawValue:))
            }
            guard args.hasAny("title", "success_criterion", "target_date", "status") else {
                throw AutomationError("Give at least one of: title, success_criterion, target_date, status.")
            }
            guard store.updateGoal(value.id, edit) else { throw failure(store, "Disciplina could not save the goal.") }
            return ["goal": goal(try existingGoal(value.id, store), store)]
        case "add_milestones":
            let id = try args.id("goal_id")
            _ = try existingGoal(id, store)
            let titles = GoalService.milestoneLines(try args.strings("milestones") ?? [])
            guard !titles.isEmpty else { throw AutomationError("Give at least one milestone.") }
            guard store.addMilestones(goalID: id, titles: titles) else { throw failure(store, "Disciplina could not save the milestones.") }
            return ["goal": goal(try existingGoal(id, store), store)]
        case "add_goal_progress":
            let id = try args.id("goal_id"), day = try args.day("date", calendar)
            guard let measure = try existingGoal(id, store).measure else {
                throw AutomationError("This goal is measured by milestones. Use set_milestone_completed.")
            }
            let amount = try args.int("amount")
            let saved: Bool
            if measure.kind == .habit {
                guard amount == nil || amount == 1 else { throw AutomationError("This goal is a habit, so it takes no amount.") }
                saved = store.setHabit(id, done: true, day: day)
            } else {
                guard let amount else { throw AutomationError("“amount” is required for a goal measured by a number.") }
                saved = store.addGoalEntry(id, amount: amount, day: day)
            }
            guard saved else { throw failure(store, "Disciplina could not save the progress.") }
            return ["goal": goal(try existingGoal(id, store), store)]
        case "set_milestone_completed":
            let id = try args.id("milestone_id")
            guard let milestone = store.milestones.first(where: { $0.id == id }) else {
                throw AutomationError("No milestone has that id. Call get_goal for current ids.")
            }
            let completed = try args.bool("completed") ?? true
            if milestone.isCompleted != completed {
                guard store.completeMilestone(id, completed: completed) else { throw failure(store, "Disciplina could not save the milestone.") }
            }
            return ["goal": goal(try existingGoal(milestone.goalID, store), store)]
        case "list_tasks":
            let filter = try args.choice("filter", ["today", "unfinished", "completed", "all"]) ?? "unfinished"
            var tasks = switch filter {
            case "today": store.dailyPlan.today + store.dailyPlan.completed
            case "completed": ordered(store.items.filter(\.isCompleted))
            case "all": ordered(store.items)
            default: ordered(store.items.filter { !$0.isCompleted })
            }
            if let search = try args.optionalString("search"), !search.isEmpty {
                tasks = tasks.filter { $0.title.localizedStandardContains(search) }
            }
            if let goalID = try args.optionalID("goal_id") { tasks = tasks.filter { $0.goalID == goalID } }
            if let type = try args.choice("type", Automation.taskTypes) {
                tasks = tasks.filter { $0.taskType == TaskType(rawValue: type) }
            }
            let limit = min(max(try args.int("limit") ?? 50, 1), 200)
            return ["tasks": tasks.prefix(limit).map { task($0, store) }, "total": tasks.count]
        case "add_task":
            let goalID = try args.optionalID("goal_id")
            if let goalID { _ = try existingGoal(goalID, store) }
            // "unclassified" has no TaskType, so it maps to nil.
            let type = try args.choice("type", Automation.taskTypes).flatMap(TaskType.init(rawValue:))
            let title = try args.string("title"), day = try plannedDay(args), weekdays = try args.weekdays("repeat")
            guard let id = store.addTask(title: title, goalID: goalID, type: type, day: day, weekdays: weekdays ?? [], calendar: calendar) else {
                throw failure(store, "Disciplina could not save the task.")
            }
            return ["task": task(try existingTask(id, store), store)]
        case "update_task":
            let item = try existingTask(try args.id("task_id"), store)
            guard args.hasAny("title", "goal_id", "planned_date", "repeat") else {
                throw AutomationError("Give at least one of: title, goal_id, planned_date, repeat.")
            }
            var edit = TaskEdit()
            if args.has("title") { edit.title = try args.string("title") }
            if args.has("goal_id") {
                let goalID = try args.optionalID("goal_id")
                if let goalID { _ = try existingGoal(goalID, store) }
                edit.goalID = .some(goalID)
            }
            if args.has("planned_date") {
                guard let day = try plannedDay(args) else { throw AutomationError("“planned_date” must be a date in YYYY-MM-DD form.") }
                edit.plannedDay = day
            }
            if args.has("repeat") { edit.weekdays = try args.weekdays("repeat") ?? [] }
            if item.isCompleted {
                guard !args.hasAny("title", "goal_id", "planned_date") else {
                    throw AutomationError("“\(item.title)” is completed, so only its repeat can change. Reopen it, or add a new task.")
                }
                guard edit.weekdays?.isEmpty != false || store.series.contains(where: { $0.id == item.seriesID && $0.enabled }) else {
                    throw AutomationError("“\(item.title)” is completed and no longer repeats. Use add_task with “repeat” for a new repeating task.")
                }
            }
            guard store.updateTask(item.id, edit) else { throw failure(store, "Disciplina could not save the task.") }
            return ["task": task(try existingTask(item.id, store), store)]
        case "set_task_type":
            let item = try existingTask(try args.id("task_id"), store)
            guard let type = try args.choice("type", Automation.taskTypes) else { throw AutomationError("“type” is required.") }
            guard store.setType(taskID: item.id, type: TaskType(rawValue: type)) else {
                throw failure(store, "Disciplina could not save the task.")
            }
            return ["task": task(try existingTask(item.id, store), store)]
        case "plan_task_for_today":
            let item = try existingTask(try args.id("task_id"), store)
            guard !item.isCompleted else { throw AutomationError("“\(item.title)” is completed. Reopen it to plan it.") }
            guard store.planToday(item.id) else { throw failure(store, "Disciplina could not plan the task.") }
            return ["task": task(try existingTask(item.id, store), store)]
        case "set_task_completed":
            let item = try existingTask(try args.id("task_id"), store)
            let completed = try args.bool("completed") ?? true
            if item.isCompleted != completed {
                guard store.setCompleted(id: item.id, isCompleted: completed) else { throw failure(store, "Disciplina could not save the task.") }
            }
            return ["task": task(try existingTask(item.id, store), store)]
        case "start_timer":
            let item = try existingTask(try args.id("task_id"), store)
            guard !item.isCompleted else { throw AutomationError("“\(item.title)” is completed. Reopen it to track time.") }
            if store.timer.runningTaskID != item.id {
                guard store.start(item.id) else { throw failure(store, "Disciplina could not start the timer.") }
            }
            return ["task": task(try existingTask(item.id, store), store)]
        case "pause_timer":
            guard let id = store.timer.runningTaskID else { return ["paused": NSNull()] }
            guard store.pause() else { throw failure(store, "Disciplina could not pause the timer.") }
            return ["paused": task(try existingTask(id, store), store)]
        default:
            throw AutomationError("Unknown tool “\(name)”.")
        }
    }

    // MARK: Results

    private func task(_ item: TodoItem, _ store: TaskStore) -> [String: Any] {
        let status = switch item.status {
        case .todo: "to_do"
        case .inProgress: store.timer.runningTaskID == item.id ? "running" : "in_progress"
        case .completed: "completed"
        }
        var result: [String: Any] = ["id": item.id.uuidString, "title": item.title, "status": status,
                                     "type": item.taskType?.rawValue ?? "unclassified",
                                     "tracked_minutes": Int(store.total(item.id) / 60_000)]
        if let goalID = item.goalID, let goal = store.goals.first(where: { $0.id == goalID }) {
            result["goal_id"] = goalID.uuidString; result["goal"] = goal.title
        }
        if let amount = item.goalAmount { result["goal_amount"] = amount }
        if let day = item.plannedDay { result["planned_date"] = dayString(day) }
        let series = item.seriesID.flatMap { id in store.series.first { $0.id == id } }
        result["repeat"] = series.map { series in Automation.weekdays.filter { series.weekdays.contains($0.number) }.map(\.name) } ?? NSNull()
        result["repeat_active"] = series?.enabled ?? false
        result["next_date"] = series.flatMap { store.nextDay(of: $0, today: today, calendar: calendar) }.map(dayString) ?? NSNull()
        return result
    }

    private func goal(_ value: Goal, _ store: TaskStore) -> [String: Any] {
        let milestones = store.milestones(for: value.id)
        var result: [String: Any] = [
            "id": value.id.uuidString, "title": value.title, "success_criterion": value.successCriteria,
            "status": value.status.rawValue, "milestones_total": milestones.count,
            "milestones_completed": milestones.filter(\.isCompleted).count,
            "next_milestone": milestones.first { !$0.isCompleted }?.title ?? NSNull(),
            "tracked_minutes": Int(store.goalTotal(value.id) / 60_000),
        ]
        if let day = value.targetDay { result["target_date"] = dayString(day) }
        result["measured_by"] = value.measure?.kind.rawValue ?? "milestones"
        if let progress = store.measureProgress(value) {
            var details: [String: Any] = ["done": progress.done, "target": progress.target, "done_today": progress.doneToday]
            if progress.measure.kind == .habit { details["period"] = "week"; details["days_in_a_row"] = progress.streak }
            else { details["unit"] = progress.measure.unit; details["period"] = ["once": "once", "weekly": "week", "monthly": "month"][progress.measure.period.rawValue] }
            result["progress"] = details
        }
        if value.weekdays != ActiveDays.everyDay { result["active_weekdays"] = value.weekdays.map { calendar.weekdaySymbols[$0 - 1] } }
        if let minutes = value.weeklyMinutes { result["weekly_target_minutes"] = minutes }
        return result
    }

    /// Unfinished first, then most recently completed.
    private func ordered(_ items: [TodoItem]) -> [TodoItem] {
        items.filter { !$0.isCompleted } + items.filter(\.isCompleted).sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    private func dayString(_ day: LocalDay) -> String { String(format: "%04d-%02d-%02d", day.year, day.month, day.day) }

    private func plannedDay(_ args: Arguments) throws -> LocalDay? {
        guard let day = try args.day("planned_date", calendar) else { return nil }
        guard day >= today else { throw AutomationError("“planned_date” must be today (\(dayString(today))) or later.") }
        return day
    }

    private func existingTask(_ id: UUID, _ store: TaskStore) throws -> TodoItem {
        guard let item = store.items.first(where: { $0.id == id }) else {
            throw AutomationError("No task has that id. Call list_tasks for current ids.")
        }
        return item
    }

    private func existingGoal(_ id: UUID, _ store: TaskStore) throws -> Goal {
        guard let goal = store.goals.first(where: { $0.id == id }) else {
            throw AutomationError("No goal has that id. Call list_goals for current ids.")
        }
        return goal
    }

    private func failure(_ store: TaskStore, _ fallback: String) -> AutomationError {
        AutomationError(store.errorMessage ?? fallback)
    }
}

/// Typed access to a call's JSON arguments, with messages an assistant can act on.
private struct Arguments {
    let values: [String: Any]

    /// Whether the call names the argument at all. A null counts: updates use it to clear a field.
    func has(_ key: String) -> Bool { values[key] != nil }
    func hasAny(_ keys: String...) -> Bool { keys.contains(where: has) }

    func optionalString(_ key: String) throws -> String? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        guard let string = value as? String else { throw AutomationError("“\(key)” must be a string.") }
        return string
    }
    func string(_ key: String) throws -> String {
        guard let value = try optionalString(key) else { throw AutomationError("“\(key)” is required.") }
        return value
    }
    func optionalID(_ key: String) throws -> UUID? {
        guard let text = try optionalString(key), !text.isEmpty else { return nil }
        guard let id = UUID(uuidString: text) else { throw AutomationError("“\(key)” is not a valid id.") }
        return id
    }
    func id(_ key: String) throws -> UUID {
        guard let id = try optionalID(key) else { throw AutomationError("“\(key)” is required.") }
        return id
    }
    func bool(_ key: String) throws -> Bool? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw AutomationError("“\(key)” must be true or false.")
        }
        return number.boolValue
    }
    func int(_ key: String) throws -> Int? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded() else { throw AutomationError("“\(key)” must be a whole number.") }
        return number.intValue
    }
    func strings(_ key: String) throws -> [String]? {
        guard let value = values[key], !(value is NSNull) else { return nil }
        if let single = value as? String { return [single] }
        guard let list = value as? [Any], let strings = list as? [String] else {
            throw AutomationError("“\(key)” must be a list of strings.")
        }
        return strings
    }
    func choice(_ key: String, _ allowed: [String]) throws -> String? {
        guard let value = try optionalString(key) else { return nil }
        guard allowed.contains(value) else { throw AutomationError("“\(key)” must be one of: \(allowed.joined(separator: ", ")).") }
        return value
    }
    /// Calendar weekday numbers, each once. An empty list means no repeat.
    func weekdays(_ key: String) throws -> [Int]? {
        try strings(key).map { names in
            let numbers = try names.map { name in
                guard let day = Automation.weekdays.first(where: { $0.name == name.lowercased() }) else {
                    throw AutomationError("“\(name)” is not a weekday. “\(key)” takes: \(Automation.weekdays.map(\.name).joined(separator: ", ")).")
                }
                return day.number
            }
            return Set(numbers).sorted()
        }
    }
    func day(_ key: String, _ calendar: Calendar) throws -> LocalDay? {
        guard let text = try optionalString(key), !text.isEmpty else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, text.count == 10,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else {
            throw AutomationError("“\(key)” must be a date in YYYY-MM-DD form.")
        }
        let day = LocalDay(date, calendar: calendar)
        guard day.year == parts[0], day.month == parts[1], day.day == parts[2] else {
            throw AutomationError("“\(key)” is not a real date.")
        }
        return day
    }
}
