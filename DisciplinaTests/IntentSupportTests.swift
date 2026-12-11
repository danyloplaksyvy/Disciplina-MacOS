import Foundation
import Testing
@testable import Disciplina

/// Store behavior the App Intents layer relies on.
@Suite @MainActor struct IntentSupportTests {
    @Test func goalWithMilestonesCommitsOnce() throws {
        let repo = MemoryRepository(), store = TaskStore(service: TaskService(repository: repo))
        let writes = repo.writes
        let id = try #require(store.createGoal(title: "Run a half marathon", criteria: "Finish 21.1 km",
                                               targetDay: LocalDay(Date()), milestones: ["Run 5 km", "Run 10 km", "Run 15 km"]))
        #expect(repo.writes == writes + 1)
        #expect(store.milestones(for: id).map(\.title) == ["Run 5 km", "Run 10 km", "Run 15 km"])
        #expect(store.milestones(for: id).map(\.sortOrder) == [0, 1, 2])
        #expect(store.goalProgress.progress[id]?.description == "0 of 3 milestones completed")
    }

    @Test func invalidMilestoneLeavesNoGoal() throws {
        let repo = MemoryRepository(), store = TaskStore(service: TaskService(repository: repo))
        #expect(store.createGoal(title: "Goal", criteria: "Done", targetDay: nil,
                                 milestones: ["Fine", String(repeating: "a", count: 201)]) == nil)
        #expect(store.goals.isEmpty); #expect(store.milestones.isEmpty)
        #expect(store.errorMessage != nil)
    }

    @Test func addMilestonesAppendsAfterExisting() throws {
        let repo = MemoryRepository(), store = TaskStore(service: TaskService(repository: repo))
        let id = try #require(store.createGoal(title: "Goal", criteria: "Done", targetDay: nil, milestones: ["One"]))
        let writes = repo.writes
        #expect(store.addMilestones(goalID: id, titles: ["Two", "Three"]))
        #expect(repo.writes == writes + 1)
        #expect(store.milestones(for: id).map(\.title) == ["One", "Two", "Three"])
        #expect(store.milestones(for: id).map(\.sortOrder) == [0, 1, 2])
        #expect(!store.addMilestones(goalID: UUID(), titles: ["Orphan"]))
    }

    @Test func addTaskReturnsThePlannedTask() throws {
        let repo = MemoryRepository(), store = TaskStore(service: TaskService(repository: repo))
        let goal = try #require(store.createGoal(title: "Goal", criteria: "Done", targetDay: nil, milestones: []))
        let id = try #require(store.addTask(title: "Write intro", goalID: goal))
        let task = try #require(store.items.first { $0.id == id })
        #expect(task.title == "Write intro"); #expect(task.goalID == goal)
        #expect(store.dailyPlan.today.map(\.id) == [id])
        #expect(store.addTask(title: "  ") == nil)
    }

    @Test func milestoneLinesSplitGeneratedText() {
        let text = """
        1. Outline chapters
        2) Draft chapter one

        - Edit draft
        * Find beta readers
        • Publish
        3.5 km warm-up run
        -5 kg by spring
        """
        #expect(GoalService.milestoneLines([text]) == [
            "Outline chapters", "Draft chapter one", "Edit draft", "Find beta readers", "Publish",
            "3.5 km warm-up run", "-5 kg by spring",
        ])
        #expect(GoalService.milestoneLines(["  Single  ", "", "Another"]) == ["Single", "Another"])
    }
}
