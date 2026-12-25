import Foundation
import Testing
@testable import Disciplina

/// The tools AI assistants call through the MCP server.
@Suite @MainActor struct AutomationToolsTests {
    private let store = TaskStore(service: TaskService(repository: MemoryRepository()))
    private var tools: AutomationTools { AutomationTools(store: { [store] in store }) }

    private func call(_ name: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
        // Round-trip through JSON, as the port does, so results must be serializable.
        let result = try tools.call(name, arguments)
        let data = try JSONSerialization.data(withJSONObject: result)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func error(_ name: String, _ arguments: [String: Any] = [:]) -> String? {
        do { _ = try tools.call(name, arguments); return nil } catch let error as AutomationError { return error.message } catch { return "\(error)" }
    }

    @Test func everyCatalogToolIsHandled() {
        for tool in Automation.tools {
            #expect(error(tool.name)?.hasPrefix("Unknown tool") != true, "\(tool.name) has no handler")
        }
        #expect(error("drop_database") == "Unknown tool “drop_database”.")
    }

    @Test func createGoalWithMilestonesThenComplete() throws {
        let created = try call("create_goal", ["title": "Run a half marathon", "success_criterion": "Finish 21.1 km",
                                               "target_date": "2027-04-18", "milestones": ["- Run 5 km", "2. Run 10 km\n3. Run 15 km"]])
        let goal = try #require(created["goal"] as? [String: Any])
        #expect(goal["milestones_total"] as? Int == 3)
        #expect(goal["target_date"] as? String == "2027-04-18")
        #expect(goal["next_milestone"] as? String == "Run 5 km")
        let id = try #require(goal["id"] as? String)

        let detail = try #require(try call("get_goal", ["goal_id": id])["goal"] as? [String: Any])
        let milestones = try #require(detail["milestones"] as? [[String: Any]])
        #expect(milestones.map { $0["title"] as? String } == ["Run 5 km", "Run 10 km", "Run 15 km"])
        let first = try #require(milestones.first?["id"] as? String)

        let after = try #require(try call("set_milestone_completed", ["milestone_id": first])["goal"] as? [String: Any])
        #expect(after["milestones_completed"] as? Int == 1)
        #expect(after["next_milestone"] as? String == "Run 10 km")
        // Repeating it changes nothing.
        #expect((try call("set_milestone_completed", ["milestone_id": first])["goal"] as? [String: Any])?["milestones_completed"] as? Int == 1)

        let added = try #require(try call("add_milestones", ["goal_id": id, "milestones": ["Race day"]])["goal"] as? [String: Any])
        #expect(added["milestones_total"] as? Int == 4)
    }

    @Test func progressOfNumberGoalsAndHabits() throws {
        let today = LocalDay(Date())
        let number = try #require(store.saveGoal(id: nil, title: "Squats", criteria: "Done", targetDay: nil,
            measurement: .init(measure: .number(target: 500, unit: "squats", start: today), weekdays: [2, 3], weeklyMinutes: 90))).uuidString
        let habit = try #require(store.saveGoal(id: nil, title: "Read", criteria: "Done", targetDay: nil, measurement: .init(measure: .habit(start: today)))).uuidString
        var goal = try #require(try call("add_goal_progress", ["goal_id": number, "amount": 40])["goal"] as? [String: Any])
        var progress = try #require(goal["progress"] as? [String: Any])
        #expect(goal["measured_by"] as? String == "number" && goal["weekly_target_minutes"] as? Int == 90 && (goal["active_weekdays"] as? [String])?.count == 2)
        #expect(progress["done"] as? Int == 40 && progress["target"] as? Int == 500 && progress["unit"] as? String == "squats" && progress["period"] as? String == "once")
        let task = try #require(try call("add_task", ["title": "60 squats", "goal_id": number])["task"] as? [String: Any])
        #expect(task["goal_amount"] as? Int == 60)
        _ = try call("set_task_completed", ["task_id": try #require(task["id"] as? String)])
        goal = try #require(try call("get_goal", ["goal_id": number])["goal"] as? [String: Any]); progress = try #require(goal["progress"] as? [String: Any])
        #expect(progress["done"] as? Int == 100)
        goal = try #require(try call("add_goal_progress", ["goal_id": habit])["goal"] as? [String: Any]); progress = try #require(goal["progress"] as? [String: Any])
        #expect(goal["measured_by"] as? String == "habit" && progress["done_today"] as? Bool == true && progress["days_in_a_row"] as? Int == 1)
        let steps = try #require((try call("create_goal", ["title": "Ship", "success_criterion": "Out"])["goal"] as? [String: Any]))
        #expect(steps["measured_by"] as? String == "milestones" && steps["progress"] == nil)
        #expect(error("add_goal_progress", ["goal_id": try #require(steps["id"] as? String), "amount": 1])?.contains("milestones") == true)
        #expect(error("add_goal_progress", ["goal_id": number])?.contains("amount") == true)
        #expect(error("add_goal_progress", ["goal_id": number, "amount": 0])?.contains("whole amount") == true)
        #expect(error("add_goal_progress", ["goal_id": habit, "amount": 5])?.contains("habit") == true)
        #expect(error("add_goal_progress", ["goal_id": number, "amount": 5, "date": "2999-01-01"])?.contains("today or an earlier") == true)
    }

    @Test func tasksTimerAndOverview() throws {
        let goalID = try #require((try call("create_goal", ["title": "Ship", "success_criterion": "Released"])["goal"] as? [String: Any])?["id"] as? String)
        let task = try #require(try call("add_task", ["title": "Write release notes", "goal_id": goalID])["task"] as? [String: Any])
        #expect(task["status"] as? String == "to_do")
        #expect(task["goal"] as? String == "Ship")
        let id = try #require(task["id"] as? String)

        #expect((try call("start_timer", ["task_id": id])["task"] as? [String: Any])?["status"] as? String == "running")
        let overview = try call("get_overview")
        #expect((overview["running_timer"] as? [String: Any])?["id"] as? String == id)
        #expect((overview["today_tasks"] as? [[String: Any]])?.count == 1)
        #expect((overview["active_goals"] as? [[String: Any]])?.count == 1)

        #expect((try call("pause_timer")["paused"] as? [String: Any])?["status"] as? String == "in_progress")
        #expect(try call("pause_timer")["paused"] is NSNull)

        #expect((try call("set_task_completed", ["task_id": id])["task"] as? [String: Any])?["status"] as? String == "completed")
        #expect((try call("list_tasks")["tasks"] as? [Any])?.isEmpty == true)
        let all = try call("list_tasks", ["filter": "all", "search": "release"])
        #expect(all["total"] as? Int == 1)
        #expect(error("plan_task_for_today", ["task_id": id])?.contains("is completed") == true)
        #expect(error("start_timer", ["task_id": id])?.contains("is completed") == true)
    }

    @Test func listTasksFiltersAndLimits() throws {
        for index in 0..<5 { _ = try call("add_task", ["title": "Task \(index)"]) }
        let limited = try call("list_tasks", ["limit": 2])
        #expect((limited["tasks"] as? [Any])?.count == 2)
        #expect(limited["total"] as? Int == 5)
        #expect((try call("list_tasks", ["filter": "today"])["tasks"] as? [Any])?.count == 5)
    }

    @Test func taskTypes() throws {
        func type(_ result: [String: Any]) -> String? { (result["task"] as? [String: Any])?["type"] as? String }
        let chess = try call("add_task", ["title": "Chess", "type": "leisure"])
        #expect(type(chess) == "leisure")
        #expect(store.items.first?.taskType == .leisure)
        let plain = try call("add_task", ["title": "Plain"])
        #expect(type(plain) == "unclassified")
        let id = try #require((plain["task"] as? [String: Any])?["id"] as? String)

        #expect(type(try call("set_task_type", ["task_id": id, "type": "work"])) == "work")
        #expect(type(try call("set_task_type", ["task_id": id, "type": "work"])) == "work")
        let work = try #require(try call("list_tasks", ["type": "work"])["tasks"] as? [[String: Any]])
        #expect(work.map { $0["title"] as? String } == ["Plain"])

        #expect(type(try call("set_task_type", ["task_id": id, "type": "unclassified"])) == "unclassified")
        #expect(try call("list_tasks", ["type": "unclassified"])["total"] as? Int == 1)

        #expect(error("set_task_type", ["task_id": id]) == "“type” is required.")
        #expect(error("add_task", ["title": "X", "type": "hobby"]) == "“type” must be one of: work, leisure, unclassified.")
        #expect(store.items.count == 2)
    }

    @Test func invalidArgumentsExplainThemselves() {
        #expect(error("create_goal", ["title": "Goal"]) == "“success_criterion” is required.")
        #expect(error("create_goal", ["title": "Goal", "success_criterion": "Done", "target_date": "2027-02-30"]) == "“target_date” is not a real date.")
        #expect(error("create_goal", ["title": "Goal", "success_criterion": "Done", "target_date": "next week"]) == "“target_date” must be a date in YYYY-MM-DD form.")
        #expect(error("get_goal", ["goal_id": "nope"]) == "“goal_id” is not a valid id.")
        #expect(error("get_goal", ["goal_id": UUID().uuidString])?.hasPrefix("No goal has that id") == true)
        #expect(error("list_goals", ["status": "done"]) == "“status” must be one of: active, achieved, archived, all.")
        #expect(error("list_tasks", ["limit": 2.5]) == "“limit” must be a whole number.")
        #expect(error("set_task_completed", ["task_id": UUID().uuidString, "completed": "yes"]) != nil)
        #expect(error("add_milestones", ["goal_id": UUID().uuidString, "milestones": ["A"]])?.hasPrefix("No goal") == true)
        #expect(error("add_task", ["title": "  "]) != nil)
        #expect(store.items.isEmpty && store.goals.isEmpty)
    }

    @Test func serverAnswersMalformedRequests() throws {
        let server = AutomationServer(tools: tools)
        func reply(_ text: String) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: server.handle(Data(text.utf8))) as? [String: Any])
        }
        #expect(try reply("not json")["error"] as? String == "Malformed request.")
        #expect(try reply(#"{"arguments":{}}"#)["error"] as? String == "Malformed request.")
        #expect(try reply(#"{"tool":"get_overview"}"#)["result"] is [String: Any])
        #expect(try reply(#"{"tool":"get_goal","arguments":{}}"#)["error"] as? String == "“goal_id” is required.")
    }
}
