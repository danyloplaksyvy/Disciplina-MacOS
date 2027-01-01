import Foundation

/// What Disciplina offers AI assistants. The running app executes these tools against its own
/// store; the bundled `disciplina-mcp` server lists them and relays calls to the app. Both
/// compile this file, so the two always agree.
enum Automation {
    /// Info.plist key holding the app group, which prefixes the port name. Sandboxed apps may
    /// only register Mach names that begin with one of their app groups.
    static let appGroupKey = "DisciplinaAppGroup"
    static let callMessage: Int32 = 1

    static func portName(appGroup: String, testing: Bool = false) -> String {
        appGroup + (testing ? ".automation-testing" : ".automation")
    }

    struct Tool {
        let name: String
        let title: String
        let description: String
        let input: [String: Any]
        var readOnly = false
        var idempotent = false
    }

    static let taskTypes = ["work", "leisure", "unclassified"]
    static let goalStatuses = ["active", "achieved", "archived"]
    /// Weekday names in calls and results, with their calendar numbers.
    static let weekdays: [(name: String, number: Int)] = [("mon", 2), ("tue", 3), ("wed", 4), ("thu", 5), ("fri", 6), ("sat", 7), ("sun", 1)]

    static var tools: [Tool] {
        [
            Tool(name: "get_overview", title: "Get Overview",
                 description: "Today's plan, the running timer and active goals with their progress. A good first call: it gives the ids other tools need.",
                 input: object([:]), readOnly: true, idempotent: true),
            Tool(name: "list_goals", title: "List Goals",
                 description: "Goals with their success criterion, target date, progress and tracked time. `measured_by` says whether a goal counts milestones, a number (see `progress`) or habit days.",
                 input: object(["status": enumeration(goalStatuses + ["all"], "Which goals to list. Default: active.")]),
                 readOnly: true, idempotent: true),
            Tool(name: "get_goal", title: "Get Goal",
                 description: "One goal with its milestones (ids, titles, completion) and its linked tasks.",
                 input: object(["goal_id": string("The goal's id.")], required: ["goal_id"]), readOnly: true, idempotent: true),
            Tool(name: "create_goal", title: "Create Goal",
                 description: "Creates a goal and its milestones in one save: if any milestone is invalid, nothing is created. Milestones keep the given order.",
                 input: object([
                    "title": string("Short goal title, up to 120 characters."),
                    "success_criterion": string("How the user will know the goal is achieved."),
                    "target_date": string("Optional target date, YYYY-MM-DD."),
                    "milestones": array(of: string("A milestone title, up to 200 characters."), "Milestones in order. Optional."),
                 ], required: ["title", "success_criterion"])),
            Tool(name: "update_goal", title: "Update Goal",
                 description: "Edits a goal, or marks it achieved, archived or active again. Only the fields you send change, in one save. Tasks linked to the goal stay as they are, so a repeating task keeps repeating: stop it with update_task if the user wants that.",
                 input: object([
                    "goal_id": string("The goal's id."),
                    "title": string("New title, up to 120 characters."),
                    "success_criterion": string("New success criterion, up to 500 characters."),
                    "target_date": nullable(string("New target date, YYYY-MM-DD, or null to remove it. Not for number goals that start again each week or month.")),
                    "status": enumeration(goalStatuses, "achieved when the user reached it, archived to put it away, active to bring it back."),
                 ], required: ["goal_id"]), idempotent: true),
            Tool(name: "add_milestones", title: "Add Milestones",
                 description: "Adds milestones after a goal's existing ones, in one save.",
                 input: object([
                    "goal_id": string("The goal's id."),
                    "milestones": array(of: string("A milestone title."), "Milestones to append, in order."),
                 ], required: ["goal_id", "milestones"])),
            Tool(name: "set_milestone_completed", title: "Complete Milestone",
                 description: "Marks a milestone completed, or reopens it.",
                 input: object([
                    "milestone_id": string("The milestone's id, from get_goal."),
                    "completed": boolean("True to complete, false to reopen. Default: true."),
                 ], required: ["milestone_id"]), idempotent: true),
            Tool(name: "add_goal_progress", title: "Add Goal Progress",
                 description: "Adds an amount to a goal measured by a number, or marks a habit's day as done. Not for goals measured by milestones. Completing a task that has a `goal_amount` adds it already, so do not add that again.",
                 input: object([
                    "goal_id": string("The goal's id."),
                    "amount": ["type": "integer", "minimum": 1, "maximum": 1_000_000_000, "description": "What to add to a number goal, in its unit. Leave out for habits."],
                    "date": string("The day it was done, YYYY-MM-DD, today or earlier. Default: today."),
                 ], required: ["goal_id"])),
            Tool(name: "list_tasks", title: "List Tasks",
                 description: "Tasks with status, type (work or leisure), goal, planned date, repeat and tracked time. Unfinished tasks come first. `repeat` lists the weekdays a task repeats on, or is null; `repeat_active` is false once the repeat was stopped. `next_date` is the day of the occurrence after this one: it appears as a task of its own on that day, once the current one is completed.",
                 input: object([
                    "filter": enumeration(["today", "unfinished", "completed", "all"], "Which tasks. Default: unfinished."),
                    "search": string("Only tasks whose title contains this text."),
                    "goal_id": string("Only tasks linked to this goal."),
                    "type": enumeration(taskTypes, "Only tasks of this type."),
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200, "description": "Most tasks to return. Default: 50."],
                 ]), readOnly: true, idempotent: true),
            Tool(name: "add_task", title: "Add Task",
                 description: "Adds a task planned for today or a later day, optionally repeating and linked to a goal. A repeating task starts on `planned_date`, and completing it schedules the next one on the next repeat day. In a number goal, a number at the start of the title, as in \"120 push-ups\", becomes what completing the task adds.",
                 input: object([
                    "title": string("Task title, up to 200 characters."),
                    "goal_id": string("Optional goal to link the task to."),
                    "type": enumeration(taskTypes, "Work or leisure, when the user says or it is clear. Default: unclassified."),
                    "planned_date": string("The day to do it, or the first day of a repeating task, YYYY-MM-DD, today or later. Default: today."),
                    "repeat": weekdayList("Weekdays to repeat on, as in [\"mon\", \"thu\"]. All seven means every day. Leave out for a one-time task."),
                 ], required: ["title"])),
            Tool(name: "update_task", title: "Update Task",
                 description: "Edits a task: its title, goal, planned day or repeat. Only the fields you send change, in one save. On a completed task only `repeat` can change, and it stays completed. To replace a repeating task, stop its repeat here, then use add_task for the new one. Changes to a repeating task also apply to its next occurrences.",
                 input: object([
                    "task_id": string("The task's id."),
                    "title": string("New title, up to 200 characters. In a number goal, a `goal_amount` that came from the title follows it."),
                    "goal_id": nullable(string("Goal to link the task to, or null to remove its goal.")),
                    "planned_date": string("New planned day, YYYY-MM-DD, today or later."),
                    "repeat": nullable(weekdayList("Weekdays to repeat on, replacing the current ones. An empty list or null stops the repeat.")),
                 ], required: ["task_id"]), idempotent: true),
            Tool(name: "set_task_type", title: "Set Task Type",
                 description: "Classifies a task as work or leisure, or clears its type. The Activity summary splits tracked time by type. For a repeating task, future occurrences get the type too.",
                 input: object([
                    "task_id": string("The task's id."),
                    "type": enumeration(taskTypes, "The new type."),
                 ], required: ["task_id", "type"]), idempotent: true),
            Tool(name: "plan_task_for_today", title: "Plan Task for Today",
                 description: "Moves an unfinished task into today's plan.",
                 input: object(["task_id": string("The task's id.")], required: ["task_id"]), idempotent: true),
            Tool(name: "set_task_completed", title: "Complete Task",
                 description: "Marks a task completed (stopping its timer if it runs), or reopens it.",
                 input: object([
                    "task_id": string("The task's id."),
                    "completed": boolean("True to complete, false to reopen. Default: true."),
                 ], required: ["task_id"]), idempotent: true),
            Tool(name: "start_timer", title: "Start Timer",
                 description: "Starts tracking time on a task. Only one timer runs at a time, so a running timer pauses first.",
                 input: object(["task_id": string("The task's id.")], required: ["task_id"])),
            Tool(name: "pause_timer", title: "Pause Timer",
                 description: "Pauses the running timer, if any.",
                 input: object([:]), idempotent: true),
        ]
    }

    static let instructions = """
        Disciplina is the user's local task, goal and time tracker. Everything stays on this Mac.
        Call get_overview first: it returns today's plan, the running timer and active goals with ids. \
        Dates are YYYY-MM-DD in the user's time zone. Goals have a success criterion and are \
        measured by ordered milestones, a number or habit days; tasks can link to a goal, are planned for a day, can repeat on weekdays and can be work or leisure. Before creating several \
        goals or many tasks at once, show the user what you will add and ask.
        """

    private static func object(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
    private static func string(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private static func boolean(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
    private static func enumeration(_ values: [String], _ description: String) -> [String: Any] {
        ["type": "string", "enum": values, "description": description]
    }
    private static func nullable(_ schema: [String: Any]) -> [String: Any] {
        schema.merging(["type": [schema["type"] as? String ?? "string", "null"]]) { $1 }
    }
    private static func weekdayList(_ description: String) -> [String: Any] {
        array(of: ["type": "string", "enum": weekdays.map(\.name)], description)
    }
    private static func array(of item: [String: Any], _ description: String) -> [String: Any] {
        ["type": "array", "items": item, "description": description]
    }
}
