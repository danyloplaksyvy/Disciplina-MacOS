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

    static var tools: [Tool] {
        [
            Tool(name: "get_overview", title: "Get Overview",
                 description: "Today's plan, the running timer and active goals with their progress. A good first call: it gives the ids other tools need.",
                 input: object([:]), readOnly: true, idempotent: true),
            Tool(name: "list_goals", title: "List Goals",
                 description: "Goals with their success criterion, target date, progress and tracked time. `measured_by` says whether a goal counts milestones, a number (see `progress`) or habit days.",
                 input: object(["status": enumeration(["active", "achieved", "archived", "all"], "Which goals to list. Default: active.")]),
                 readOnly: true, idempotent: true),
            Tool(name: "get_goal", title: "Get Goal",
                 description: "One goal with its milestones (ids, titles, completion) and its linked tasks.",
                 input: object(["goal_id": string("The goal's id.")], required: ["goal_id"]), readOnly: true, idempotent: true),
            Tool(name: "create_goal", title: "Create Goal",
                 description: "Creates a goal and its milestones in one save: if any milestone is invalid, nothing is created. Milestones keep the given order.",
                 input: object([
                    "title": string("Short goal title, up to 200 characters."),
                    "success_criterion": string("How the user will know the goal is achieved."),
                    "target_date": string("Optional target date, YYYY-MM-DD."),
                    "milestones": array(of: string("A milestone title, up to 200 characters."), "Milestones in order. Optional."),
                 ], required: ["title", "success_criterion"])),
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
                 description: "Tasks with status, type (work or leisure), goal, planned date and tracked time. Unfinished tasks come first.",
                 input: object([
                    "filter": enumeration(["today", "unfinished", "completed", "all"], "Which tasks. Default: unfinished."),
                    "search": string("Only tasks whose title contains this text."),
                    "goal_id": string("Only tasks linked to this goal."),
                    "type": enumeration(taskTypes, "Only tasks of this type."),
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200, "description": "Most tasks to return. Default: 50."],
                 ]), readOnly: true, idempotent: true),
            Tool(name: "add_task", title: "Add Task",
                 description: "Adds a task to today's plan, optionally linked to a goal. In a number goal, a number at the start of the title, as in \"120 push-ups\", becomes what completing the task adds.",
                 input: object([
                    "title": string("Task title, up to 200 characters."),
                    "goal_id": string("Optional goal to link the task to."),
                    "type": enumeration(taskTypes, "Work or leisure, when the user says or it is clear. Default: unclassified."),
                 ], required: ["title"])),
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
        measured by ordered milestones, a number or habit days; tasks can link to a goal, are planned for a day and can be work or leisure. Before creating several \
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
    private static func array(of item: [String: Any], _ description: String) -> [String: Any] {
        ["type": "array", "items": item, "description": description]
    }
}
