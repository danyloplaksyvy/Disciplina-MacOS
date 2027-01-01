import Foundation
import Testing
@testable import Disciplina

/// Repeating tasks, future days and editing through the MCP tools, on a fixed calendar that starts on Friday 1 January 2027.
@Suite @MainActor struct AutomationEditingTests {
    @MainActor final class World {
        let calendar = LocalDay.calendar(timeZone: TimeZone(identifier: "Europe/Berlin")!)
        let repo = MemoryRepository()
        var now = ISO8601DateFormatter().date(from: "2027-01-01T10:00:00Z")!
        private(set) var store: TaskStore!

        init() {
            let timer = TimerCoordinator(repository: repo, sample: { [unowned self] in
                TimeSample(awake: now.timeIntervalSince1970, continuous: now.timeIntervalSince1970, date: now)
            }, calendar: { [calendar] in calendar })
            store = TaskStore(service: TaskService(repository: repo, now: { [unowned self] in now }), timer: timer,
                              goalService: GoalService(repository: repo, now: { [unowned self] in now }, calendar: { [calendar] in calendar }))
            store.calendarChanged(now: now, calendar: calendar)
        }
        /// Moves the clock to 11:00 on a day of January 2027, as the app's day timer does.
        func go(to day: Int) throws {
            now = try LocalDay(#require(ISO8601DateFormatter().date(from: String(format: "2027-01-%02dT10:00:00Z", day))), calendar: calendar).date(calendar: calendar)
            store.calendarChanged(now: now, calendar: calendar)
        }
        func call(_ name: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
            // Arguments and results round-trip through JSON, as the port does.
            let tools = AutomationTools(store: { [store] in store! }, calendar: calendar, now: { [unowned self] in now })
            func json(_ value: [String: Any]) throws -> [String: Any] {
                try #require(JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: value)) as? [String: Any])
            }
            return try json(tools.call(name, json(arguments)))
        }
        func task(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] { try #require(try call(name, arguments)["task"] as? [String: Any]) }
        func goal(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] { try #require(try call(name, arguments)["goal"] as? [String: Any]) }
        func list(_ filter: String) throws -> [[String: Any]] { try #require(try call("list_tasks", ["filter": filter])["tasks"] as? [[String: Any]]) }
        /// The error of a call that must fail and leave everything as it was.
        func refusal(_ name: String, _ arguments: [String: Any]) throws -> String {
            let before = try repo.snapshot(), writes = repo.writes
            defer { #expect((try? repo.snapshot()) == before && repo.writes == writes, "\(name) saved something") }
            do { _ = try call(name, arguments); Issue.record("\(name) succeeded with \(arguments)"); return "" }
            catch let error as AutomationError { return error.message }
        }
    }
    private let world = World()
    private let everyDay = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    private let notWednesday = ["mon", "tue", "thu", "fri", "sat", "sun"]
    private func id(_ value: [String: Any]) throws -> String { try #require(value["id"] as? String) }

    // MARK: The five cases the feature was asked for

    @Test func stoppingTheRepeatOfACompletedTaskLeavesItCompleted() throws {
        let task = try id(world.task("add_task", ["title": "120 Push-ups", "repeat": everyDay]))
        let done = try world.task("set_task_completed", ["task_id": task])
        #expect(done["next_date"] as? String == "2027-01-02" && done["repeat_active"] as? Bool == true)
        let record = world.repo.items[0]
        world.now.addTimeInterval(3600)
        for stop in [[] as [String], NSNull()] as [Any] {                    // stopping twice is fine
            let stopped = try world.task("update_task", ["task_id": task, "repeat": stop])
            #expect(stopped["status"] as? String == "completed" && stopped["repeat_active"] as? Bool == false)
            #expect(stopped["repeat"] as? [String] == everyDay && stopped["next_date"] is NSNull)
        }
        #expect(world.repo.items == [record])
        try world.go(to: 2)
        #expect(world.repo.items == [record])
        #expect(try world.list("unfinished").isEmpty)
    }

    @Test func aRepeatingTaskStartsTomorrowAndSkipsItsDayOff() throws {
        let goal = try id(world.goal("create_goal", ["title": "4500 Push-ups", "success_criterion": "Done"]))
        let task = try world.task("add_task", ["title": "150 Push-ups", "goal_id": goal, "planned_date": "2027-01-02", "repeat": notWednesday])
        #expect(task["planned_date"] as? String == "2027-01-02" && task["repeat"] as? [String] == notWednesday)
        #expect(task["repeat_active"] as? Bool == true && task["next_date"] as? String == "2027-01-03" && task["goal_id"] as? String == goal)
        #expect(try world.list("today").isEmpty)
        #expect((try world.call("get_overview")["today_tasks"] as? [Any])?.isEmpty == true)
        try world.go(to: 2)
        #expect(try world.list("today").count == 1)

        // Done each day until Tuesday the 5th; then Wednesday is skipped.
        for day in 2...5 {
            try world.go(to: day)
            let open = try world.list("today").filter { $0["status"] as? String != "completed" }
            #expect(open.count == 1)
            let done = try world.task("set_task_completed", ["task_id": id(#require(open.first))])
            #expect(done["next_date"] as? String == (day == 5 ? "2027-01-07" : "2027-01-0\(day + 1)"))
        }
        try world.go(to: 6)
        #expect(try world.list("unfinished").isEmpty)
        try world.go(to: 7)
        let next = try #require(try world.list("unfinished").first)
        #expect(next["planned_date"] as? String == "2027-01-07" && next["title"] as? String == "150 Push-ups" && next["goal_id"] as? String == goal)
    }

    @Test func anAchievedGoalLeavesTheActiveOnes() throws {
        let goal = try id(world.goal("create_goal", ["title": "Ship", "success_criterion": "Out"]))
        #expect(try world.goal("update_goal", ["goal_id": goal, "status": "achieved"])["status"] as? String == "achieved")
        #expect((try world.call("list_goals")["goals"] as? [Any])?.isEmpty == true)
        #expect((try world.call("get_overview")["active_goals"] as? [Any])?.isEmpty == true)
        #expect((try world.call("list_goals", ["status": "achieved"])["goals"] as? [Any])?.count == 1)
    }

    @Test func everyToolShowsRepeatData() throws {
        let goal = try id(world.goal("create_goal", ["title": "Fit", "success_criterion": "Done"]))
        let once = try world.task("add_task", ["title": "Once", "goal_id": goal])
        let weekly = try world.task("add_task", ["title": "Weekly", "goal_id": goal, "repeat": ["fri", "mon", "fri"]])
        let detail = try world.goal("get_goal", ["goal_id": goal])
        for tasks in [[once, weekly], try world.list("today"), try world.list("all"), try #require(detail["tasks"] as? [[String: Any]]),
                      try #require(try world.call("get_overview")["today_tasks"] as? [[String: Any]])] {
            let plain = try #require(tasks.first { $0["title"] as? String == "Once" }), repeating = try #require(tasks.first { $0["title"] as? String == "Weekly" })
            #expect(plain["repeat"] is NSNull && plain["repeat_active"] as? Bool == false && plain["next_date"] is NSNull)
            #expect(repeating["repeat"] as? [String] == ["mon", "fri"] && repeating["repeat_active"] as? Bool == true)
            #expect(repeating["next_date"] as? String == "2027-01-04")
        }
    }

    // MARK: Editing

    @Test func updateChangesOnlyTheFieldsSent() throws {
        let goal = try id(world.goal("create_goal", ["title": "Fit", "success_criterion": "Done"]))
        let task = try id(world.task("add_task", ["title": "Run", "goal_id": goal, "type": "leisure", "repeat": ["fri"]]))
        var value = try world.task("update_task", ["task_id": task, "title": "Run 5 km"])
        #expect(value["title"] as? String == "Run 5 km" && value["goal_id"] as? String == goal && value["repeat"] as? [String] == ["fri"])
        value = try world.task("update_task", ["task_id": task, "planned_date": "2027-01-08"])
        #expect(value["planned_date"] as? String == "2027-01-08" && value["next_date"] as? String == "2027-01-15")
        value = try world.task("update_task", ["task_id": task, "goal_id": NSNull(), "repeat": ["sat", "sun"]])
        #expect(value["goal_id"] == nil && value["repeat"] as? [String] == ["sat", "sun"] && value["planned_date"] as? String == "2027-01-08")
        // The next occurrence takes the edits.
        #expect(world.repo.series.count == 1 && world.repo.series[0].title == "Run 5 km" && world.repo.series[0].futureGoalID == nil)
        value = try world.task("update_task", ["task_id": task, "repeat": [String]()])
        #expect(value["repeat_active"] as? Bool == false && value["status"] as? String == "to_do" && value["type"] as? String == "leisure")
        // It can repeat again, and sending what is already there writes nothing.
        value = try world.task("update_task", ["task_id": task, "repeat": ["mon"]])
        #expect(value["repeat_active"] as? Bool == true && value["repeat"] as? [String] == ["mon"])
        let writes = world.repo.writes
        _ = try world.task("update_task", ["task_id": task, "title": "Run 5 km", "goal_id": NSNull(), "planned_date": "2027-01-08", "repeat": ["mon"]])
        #expect(world.repo.writes == writes)
    }

    @Test func aCompletedTaskCanChangeItsScheduleOnly() throws {
        let task = try id(world.task("add_task", ["title": "Read", "repeat": everyDay]))
        _ = try world.task("set_task_completed", ["task_id": task])
        let record = world.repo.items[0]
        #expect(try world.task("update_task", ["task_id": task, "repeat": ["mon"]])["next_date"] as? String == "2027-01-04")
        for change in [["title": "Write"], ["goal_id": NSNull()], ["planned_date": "2027-01-03"], ["title": "Write", "repeat": [String]()]] as [[String: Any]] {
            #expect(try world.refusal("update_task", change.merging(["task_id": task]) { $1 }).contains("only its repeat can change"))
        }
        #expect(throws: TaskError.completed) { try world.store.timer.updateTask(id: record.id, edit: TaskEdit(title: "Write")) }
        _ = try world.task("update_task", ["task_id": task, "repeat": [String]()])
        #expect(try world.refusal("update_task", ["task_id": task, "repeat": ["tue"]]).contains("no longer repeats"))
        #expect(world.repo.items == [record])
        // An earlier occurrence can stop the repeat as well; the open one stays as a normal task.
        let other = try id(world.task("add_task", ["title": "Walk", "repeat": everyDay]))
        _ = try world.task("set_task_completed", ["task_id": other])
        try world.go(to: 2)
        #expect(try world.task("update_task", ["task_id": other, "repeat": NSNull()])["repeat_active"] as? Bool == false)
        let open = try world.list("unfinished")
        #expect(open.count == 1 && open.first?["repeat_active"] as? Bool == false)
    }

    @Test func amountsOfANumberGoalFollowTheTitle() throws {
        let number = GoalMeasure.number(target: 4500, unit: "push-ups", start: LocalDay(world.now, calendar: world.calendar))
        let goal = try #require(world.store.saveGoal(id: nil, title: "Push-ups", criteria: "Done", targetDay: nil, measurement: .init(measure: number))).uuidString
        let task = try id(world.task("add_task", ["title": "120 Push-ups", "repeat": everyDay]))
        #expect(try world.task("update_task", ["task_id": task, "goal_id": goal])["goal_amount"] as? Int == 120)
        #expect(try world.task("update_task", ["task_id": task, "title": "150 Push-ups"])["goal_amount"] as? Int == 150)
        #expect(world.repo.series[0].futureGoalAmount == 150 && world.repo.series[0].futureGoalID?.uuidString == goal)
        // An amount set by hand stays.
        #expect(world.store.setGoal(taskID: try #require(UUID(uuidString: task)), goalID: UUID(uuidString: goal), amount: 75))
        #expect(try world.task("update_task", ["task_id": task, "title": "200 Push-ups"])["goal_amount"] as? Int == 75)
        #expect(try world.task("update_task", ["task_id": task, "goal_id": ""])["goal_amount"] == nil)
    }

    @Test func aNewGoalSplitsTheRunningSession() throws {
        let goal = try id(world.goal("create_goal", ["title": "Ship", "success_criterion": "Out"]))
        let task = try id(world.task("add_task", ["title": "Write"]))
        _ = try world.call("start_timer", ["task_id": task])
        world.now.addTimeInterval(60)
        let value = try world.task("update_task", ["task_id": task, "goal_id": goal, "title": "Write notes", "repeat": ["mon"]])
        #expect(value["status"] as? String == "running" && value["title"] as? String == "Write notes" && value["repeat"] as? [String] == ["mon"])
        #expect(world.repo.sessions.count == 2 && world.repo.sessions[0].goalIDAtStart == nil && world.repo.sessions[0].endReason == .goalChanged)
        #expect(world.repo.sessions[1].goalIDAtStart?.uuidString == goal && world.repo.sessions[1].endedAt == nil)
        // Without a new goal the session goes on.
        _ = try world.task("update_task", ["task_id": task, "title": "Write more"])
        #expect(world.repo.sessions.count == 2)
    }

    @Test func goalsMoveBetweenEveryStatus() throws {
        let goal = try id(world.goal("create_goal", ["title": "Ship", "success_criterion": "Out", "target_date": "2027-02-01"]))
        for status in ["achieved", "archived", "active", "archived", "achieved", "active", "active"] {
            #expect(try world.goal("update_goal", ["goal_id": goal, "status": status])["status"] as? String == status)
        }
        var value = try world.goal("update_goal", ["goal_id": goal, "title": "Release", "success_criterion": "In the store"])
        #expect(value["title"] as? String == "Release" && value["success_criterion"] as? String == "In the store" && value["target_date"] as? String == "2027-02-01")
        value = try world.goal("update_goal", ["goal_id": goal, "target_date": NSNull(), "status": "achieved"])
        #expect(value["target_date"] == nil && value["status"] as? String == "achieved" && value["title"] as? String == "Release")

        let monthly = GoalMeasure.number(target: 100, unit: "pages", period: .monthly, start: LocalDay(world.now, calendar: world.calendar))
        let repeating = try #require(world.store.saveGoal(id: nil, title: "Read", criteria: "Done", targetDay: nil, measurement: .init(measure: monthly))).uuidString
        #expect(try world.refusal("update_goal", ["goal_id": repeating, "target_date": "2027-02-01", "title": "X"]).contains("no target date"))
    }

    // MARK: Refusals and failures

    @Test func invalidCallsSaveNothing() throws {
        let goal = try id(world.goal("create_goal", ["title": "Ship", "success_criterion": "Out"]))
        let task = try id(world.task("add_task", ["title": "Write"])), missing = UUID().uuidString
        func check(_ name: String, _ arguments: [String: Any], _ message: String) throws {
            let text = try world.refusal(name, arguments)
            #expect(text.contains(message), "\(name) \(arguments): \(text)")
        }
        try check("add_task", ["title": "A", "planned_date": "2026-12-31"], "must be today (2027-01-01) or later")
        try check("add_task", ["title": "A", "planned_date": "tomorrow"], "YYYY-MM-DD")
        try check("add_task", ["title": "A", "repeat": ["mon", "someday"]], "“someday” is not a weekday")
        try check("add_task", ["title": "A", "repeat": [2]], "list of strings")
        try check("add_task", ["title": "A", "goal_id": missing, "repeat": ["mon"]], "No goal has that id")
        try check("update_task", ["task_id": missing, "title": "A"], "No task has that id")
        try check("update_task", ["task_id": task], "at least one of")
        try check("update_task", ["task_id": task, "title": "New", "goal_id": missing], "No goal has that id")
        try check("update_task", ["task_id": task, "title": "New", "goal_id": "nope"], "not a valid id")
        try check("update_task", ["task_id": task, "title": "New", "planned_date": "2027-02-30"], "not a real date")
        try check("update_task", ["task_id": task, "title": "New", "planned_date": "2026-12-31"], "or later")
        try check("update_task", ["task_id": task, "title": "New", "planned_date": NSNull()], "YYYY-MM-DD")
        try check("update_task", ["task_id": task, "title": "New", "repeat": ["funday"]], "“funday” is not a weekday")
        try check("update_task", ["task_id": task, "title": " ", "repeat": ["mon"]], "Enter a task title")
        try check("update_task", ["task_id": task, "title": NSNull()], "“title” is required")
        try check("update_goal", ["goal_id": missing, "title": "A"], "No goal has that id")
        try check("update_goal", ["goal_id": goal], "at least one of")
        try check("update_goal", ["goal_id": goal, "title": "New", "status": "done"], "must be one of: active, achieved, archived")
        try check("update_goal", ["goal_id": goal, "title": "New", "target_date": "soon"], "YYYY-MM-DD")
        try check("update_goal", ["goal_id": goal, "title": String(repeating: "a", count: 121), "status": "achieved"], "1–120")
    }

    @Test func aFailedSaveKeepsEveryField() throws {
        let goal = try id(world.goal("create_goal", ["title": "Ship", "success_criterion": "Out"]))
        let task = try id(world.task("add_task", ["title": "Write"]))
        world.repo.failWrite = true
        _ = try world.refusal("update_task", ["task_id": task, "title": "New", "goal_id": goal, "planned_date": "2027-01-04", "repeat": ["mon"]])
        _ = try world.refusal("update_goal", ["goal_id": goal, "title": "New", "status": "achieved"])
        _ = try world.refusal("add_task", ["title": "New", "repeat": ["mon"]])
        #expect(world.store.items.map(\.title) == ["Write"] && world.store.goals.map(\.title) == ["Ship"] && world.store.series.isEmpty)
        world.repo.failWrite = false
        // One edit is one save.
        let writes = world.repo.writes
        _ = try world.task("update_task", ["task_id": task, "title": "New", "goal_id": goal, "planned_date": "2027-01-04", "repeat": ["mon"]])
        #expect(world.repo.writes == writes + 1)
    }

    // MARK: Early completion

    @Test func finishingEarlyDoesNotScheduleTheSameDayAgain() throws {
        let task = try id(world.task("add_task", ["title": "150 Push-ups", "planned_date": "2027-01-02", "repeat": everyDay]))
        let done = try world.task("set_task_completed", ["task_id": task])
        #expect(done["next_date"] as? String == "2027-01-03")
        try world.go(to: 2)
        #expect(try world.list("unfinished").isEmpty)
        try world.go(to: 3)
        let next = try #require(try world.list("unfinished").first)
        // Skipping a task moved to tomorrow does not bring tomorrow back either.
        _ = try world.task("update_task", ["task_id": id(next), "planned_date": "2027-01-04"])
        #expect(world.store.delete(id: try #require(UUID(uuidString: id(next))), disposition: .skip))
        #expect(world.repo.series[0].pendingDay == LocalDay(world.now.addingTimeInterval(2 * 86400), calendar: world.calendar))
        // A late one still counts from the day it was done.
        let late = try id(world.task("add_task", ["title": "Late", "repeat": everyDay]))
        try world.go(to: 9)
        #expect(try world.task("set_task_completed", ["task_id": late])["next_date"] as? String == "2027-01-10")
        try world.repo.snapshot().validate()
    }

    @Test func catalogSchemasAreValidJSON() throws {
        for tool in Automation.tools { #expect(JSONSerialization.isValidJSONObject(tool.input), "\(tool.name)") }
        #expect(!Automation.tools.contains { $0.name.contains("delete") })
    }
}
