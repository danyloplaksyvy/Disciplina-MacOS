import Foundation
import SwiftData
import Testing
@testable import Disciplina

@Suite @MainActor
struct PersistenceTests {
    /// These tests run inside the host app, which `AppDependencies.load()` must keep
    /// on an in-memory store rather than the user's real sandbox store.
    @Test func hostedUnitTestsRunTheHostAppInTestingMode() {
        #expect(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
        #expect(AppDependencies.isTestEnvironment)
    }

    @Test func crudMapping() throws {
        let persistence = try PersistenceController(inMemory: true)
        let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
        let service = TaskService(repository: repo)
        try service.create(title: "Persistent")
        let item = try #require(repo.fetchAll().first)
        try service.rename(id: item.id, title: "Renamed")
        try service.setCompleted(id: item.id, isCompleted: true)
        let saved = try #require(repo.fetchAll().first)
        #expect(saved.title == "Renamed")
        #expect(saved.completedAt != nil)
        #expect(saved.createdAt == item.createdAt)
        try service.delete(id: item.id)
        #expect(try repo.fetchAll().isEmpty)
        #expect(throws: TaskError.notFound) { try repo.delete(id: item.id) }
    }
    @Test func rollbackFailedInsertUpdateAndDelete() throws {
        let persistence = try PersistenceController(inMemory: true)
        var fail = false
        let repo = SwiftDataTaskRepository(context: persistence.container.mainContext) { context in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        }
        let service = TaskService(repository: repo)
        try service.create(title: "Original")
        let original = try #require(repo.fetchAll().first)
        fail = true
        #expect(throws: (any Error).self) { try service.create(title: "Fail") }
        #expect(throws: (any Error).self) { try service.rename(id: original.id, title: "Fail") }
        #expect(throws: (any Error).self) { try service.delete(id: original.id) }
        #expect(try repo.fetchAll() == [original])
    }
    @Test func diskReloadAndSchemaCompatibility() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.store")
        let id = UUID()
        func write() throws {
            let persistence = try PersistenceController(url: url)
            let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
            try TaskService(repository: repo, makeID: { id }).create(title: "Across launches")
        }
        try write()
        let persistence = try PersistenceController(url: url)
        let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
        #expect(try repo.fetchAll().first?.id == id)
        try repo.delete(id: id)
        let reopened = try PersistenceController(url: url)
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).fetchAll().isEmpty)
        #expect(TaskMigrationPlan.schemas.count == 10)
    }
    @Test(arguments: [0, 2, 1000]) func migratesRealV1StoreAndKeepsOriginal(count: Int) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("default.store")
        let date = Date(timeIntervalSince1970: 123)
        let items = (0..<count).map { index in
            TodoItem(id: UUID(), title: "Legacy \(index)", createdAt: date, updatedAt: date,
                     completedAt: index % 2 == 0 ? nil : date)
        }
        let schema = Schema(versionedSchema: TaskSchemaV1.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.autosaveEnabled = false
        for item in items { old.mainContext.insert(TaskSchemaV1.TaskRecord(item)) }
        try old.mainContext.save()
        // Keep the original container open to exercise committed WAL data.
        let location = try StoreLocation(root: root)
        let migrated = try location.open()
        let state = try SwiftDataTaskRepository(context: migrated.container.mainContext).snapshot()
        #expect(Set(state.tasks.map(\.id)) == Set(items.map(\.id)))
        if count > 1 { #expect(state.tasks.first { $0.completedAt != nil }?.status == .completed) }
        #expect(state.sessions.isEmpty)
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV1.TaskRecord>()).count == count)
        #expect(try location.open().url == migrated.url)
    }

    @Test func migratesManifestedV2WithoutChangingOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let original = try location.newURL()
        let date = Date(timeIntervalSince1970: 123)
        let item = TodoItem(id: UUID(), title: "V2 task", createdAt: date, updatedAt: date, completedAt: nil, status: .inProgress)
        let session = WorkSession(id: UUID(), taskID: item.id, startedAt: date, endedAt: date + 10,
            accumulatedMilliseconds: 9345, lastCheckpointAt: date + 10, endReason: .paused)
        let schema = Schema(versionedSchema: TaskSchemaV2.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.autosaveEnabled = false
        old.mainContext.insert(TaskSchemaV2.TaskRecord(item))
        old.mainContext.insert(TaskSchemaV2.SessionRecord(session))
        try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let manifestData = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent])
        try manifestData.write(to: manifest)
        #expect(throws: (any Error).self) {
            _ = try location.open { throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(try Data(contentsOf: manifest) == manifestData)
        let migrated = try location.open()
        #expect(migrated.url != original)
        let state = try SwiftDataTaskRepository(context: migrated.container.mainContext).snapshot()
        #expect(state == TaskSnapshot(tasks: [item], sessions: [session]))
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV2.SessionRecord>()).first?.item == session)
        #expect(try location.open().url == migrated.url)
        let repo = SwiftDataTaskRepository(context: migrated.container.mainContext)
        let timer = TimerCoordinator(repository: repo)
        try timer.editSession(taskID: item.id, sessionID: session.id, milliseconds: 12345)
        try timer.addSession(taskID: item.id, date: date, milliseconds: 1000)
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == repo.snapshot())
    }

    @Test func migratesManifestedV3WithoutChangingOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let original = try location.newURL()
        let date = Date(timeIntervalSince1970: 123)
        let item = TodoItem(id: UUID(), title: "V3 task", createdAt: date, updatedAt: date, completedAt: nil, status: .inProgress)
        let session = WorkSession(id: UUID(), taskID: item.id, startedAt: date, endedAt: date + 10,
            accumulatedMilliseconds: 9345, lastCheckpointAt: date + 10, endReason: .paused, durationEditedAt: date + 20)
        let schema = Schema(versionedSchema: TaskSchemaV3.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.autosaveEnabled = false
        old.mainContext.insert(TaskSchemaV3.TaskRecord(item))
        old.mainContext.insert(TaskSchemaV3.SessionRecord(session))
        try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let manifestData = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 3])
        try manifestData.write(to: manifest)
        #expect(throws: (any Error).self) {
            _ = try location.open { throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(try Data(contentsOf: manifest) == manifestData)
        let migrated = try location.open()
        #expect(migrated.url != original)
        let state = try SwiftDataTaskRepository(context: migrated.container.mainContext).snapshot()
        #expect(state == TaskSnapshot(tasks: [item], sessions: [session]))
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV3.SessionRecord>()).first?.item == session)
        #expect(try location.open().url == migrated.url)
        let repo = SwiftDataTaskRepository(context: migrated.container.mainContext)
        let timer = TimerCoordinator(repository: repo)
        try timer.editSession(taskID: item.id, sessionID: session.id, milliseconds: 12345)
        try timer.addSession(taskID: item.id, date: date, milliseconds: 1000)
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == repo.snapshot())
    }

    @Test func migratesManifestedV4AndPreservesRecurrence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root), original = try location.newURL()
        let date = Date(timeIntervalSince1970: 123)
        let seriesID = UUID()
        let task = TodoItem(id: UUID(), title: "V4 recurring", createdAt: date, updatedAt: date, completedAt: nil,
                            seriesID: seriesID, scheduledDay: LocalDay(date))
        let session = WorkSession(id: UUID(), taskID: task.id, startedAt: date, endedAt: date,
            accumulatedMilliseconds: 12345, lastCheckpointAt: date, endReason: .manuallyAdded, origin: .manual, durationEditedAt: date)
        let series = RecurrenceSeries(id: seriesID, title: task.title, weekdays: [2,4,6], currentTaskID: task.id)
        let schema = Schema(versionedSchema: TaskSchemaV4.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.autosaveEnabled = false
        old.mainContext.insert(TaskSchemaV4.TaskRecord(task)); old.mainContext.insert(TaskSchemaV4.SessionRecord(session))
        old.mainContext.insert(try TaskSchemaV4.SeriesRecord(series)); try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let data = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 4])
        try data.write(to: manifest)
        #expect(throws: (any Error).self) { _ = try location.open { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try Data(contentsOf: manifest) == data)
        let migrated = try location.open()
        #expect(migrated.url != original)
        let state = try SwiftDataTaskRepository(context: migrated.container.mainContext).snapshot()
        #expect(state == TaskSnapshot(tasks: [task], sessions: [session], series: [series]))
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV4.TaskRecord>()).first?.item == task)
        #expect(try location.open().url == migrated.url)
    }

    @Test func migratesV5GoalsAndKeepsLegacySessionsUnallocated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root), original = try location.newURL()
        let date = Date(timeIntervalSince1970: 1234)
        let goal = Goal(id: UUID(), title: "Goal", successCriteria: "Done", createdAt: date, updatedAt: date)
        let task = TodoItem(id: UUID(), title: "Legacy", createdAt: date, updatedAt: date, completedAt: nil, goalID: goal.id)
        let session = WorkSession(id: UUID(), taskID: task.id, startedAt: date, endedAt: date, accumulatedMilliseconds: 1234, lastCheckpointAt: date, endReason: .paused, goalIDAtStart: goal.id)
        let schema = Schema(versionedSchema: TaskSchemaV5.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.autosaveEnabled = false
        old.mainContext.insert(TaskSchemaV5.TaskRecord(task)); old.mainContext.insert(TaskSchemaV5.SessionRecord(session))
        old.mainContext.insert(try TaskSchemaV5.GoalRecord(goal)); try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let bytes = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 5])
        try bytes.write(to: manifest)
        #expect(throws: (any Error).self) { _ = try location.open { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try Data(contentsOf: manifest) == bytes)
        let migrated = try location.open(), repo = SwiftDataTaskRepository(context: migrated.container.mainContext)
        #expect(try repo.snapshot() == TaskSnapshot(tasks: [task], sessions: [session], goals: [goal]))
        let timer = TimerCoordinator(repository: repo, sample: { TimeSample(awake: 0, continuous: 0, date: date) })
        try timer.recover()
        #expect(try repo.snapshot().sessions[0].legacyDay != nil)
        #expect(try repo.snapshot().sessions[0].allocations == nil)
        try timer.setAppearance(taskID: task.id, appearance: TaskAppearance(symbol: "book", tint: "Blue"))
        try timer.addSession(taskID: task.id, date: date, milliseconds: 5678)
        let current = try repo.snapshot()
        let restored = try location.restore(current, currentURL: migrated.url)
        let saved = try SwiftDataTaskRepository(context: restored.container.mainContext).snapshot()
        #expect(saved.tasks == current.tasks && saved.goals == current.goals)
        #expect(saved.sessions.sorted { $0.id.uuidString < $1.id.uuidString } == current.sessions.sorted { $0.id.uuidString < $1.id.uuidString })
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV5.SessionRecord>()).first?.item == session)
    }

    @Test func migratesV6WithPlanningDefaultsAndPersistsPlanAtomically() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root), original = try location.newURL()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let goal = Goal(id: UUID(), title: "V6 goal", successCriteria: "Preserve effort", createdAt: date, updatedAt: date)
        let seriesID = UUID()
        let task = TodoItem(id: UUID(), title: "Preserve V6", createdAt: date, updatedAt: date, completedAt: nil, seriesID: seriesID, goalID: goal.id,
                            appearance: TaskAppearance(symbol: "book", tint: "Blue"))
        let sessionID = UUID()
        let allocation = DailyAllocation(id: UUID(), sessionID: sessionID, day: LocalDay(date), timeZoneID: "Europe/Berlin", milliseconds: 1234, provenance: .measured)
        let session = WorkSession(id: sessionID, taskID: task.id, startedAt: date, endedAt: date, accumulatedMilliseconds: 1234,
                                  lastCheckpointAt: date, endReason: .paused, goalIDAtStart: goal.id, allocations: [allocation])
        let series = RecurrenceSeries(id: seriesID, title: task.title, weekdays: [2,4], currentTaskID: task.id, futureGoalID: goal.id)
        let expected = TaskSnapshot(tasks: [task], sessions: [session], series: [series], goals: [goal])
        let schema = Schema(versionedSchema: TaskSchemaV6.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.autosaveEnabled = false
        old.mainContext.insert(TaskSchemaV6.TaskRecord(task)); old.mainContext.insert(TaskSchemaV6.SessionRecord(session))
        old.mainContext.insert(try TaskSchemaV6.GoalRecord(goal)); old.mainContext.insert(try TaskSchemaV6.SeriesRecord(series))
        try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let bytes = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 6])
        try bytes.write(to: manifest)
        #expect(throws: (any Error).self) { _ = try location.open { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try Data(contentsOf: manifest) == bytes)
        let migrated = try location.open()
        var fail = false
        let repo = SwiftDataTaskRepository(context: migrated.container.mainContext) { context in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        }
        #expect(try repo.snapshot() == expected)
        let planner = PlanningService(repository: repo)
        fail = true
        #expect(throws: (any Error).self) { try planner.assign(task.id, day: LocalDay(date)) }
        #expect(try repo.snapshot() == expected)
        fail = false; try planner.assign(task.id, day: LocalDay(date))
        let current = try repo.snapshot()
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == current)
        let restored = try location.restore(current, currentURL: migrated.url)
        #expect(try SwiftDataTaskRepository(context: restored.container.mainContext).snapshot() == current)
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV6.TaskRecord>()).first?.item == task)
    }

    @Test func migratesV7AndReopensSavedTaskTypes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let original = try location.newURL()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let seriesID = UUID()
        let task = TodoItem(id: UUID(), title: "V7 plan", createdAt: date, updatedAt: date, completedAt: nil,
                            seriesID: seriesID, plannedDay: LocalDay(date), planOrder: 0)
        let series = RecurrenceSeries(id: seriesID, title: task.title, weekdays: [2, 4], currentTaskID: task.id)
        let session = WorkSession(id: UUID(), taskID: task.id, startedAt: date, endedAt: date,
                                  accumulatedMilliseconds: 1234, lastCheckpointAt: date, endReason: .paused)
        let schema = Schema(versionedSchema: TaskSchemaV7.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.insert(TaskSchemaV7.TaskRecord(task))
        old.mainContext.insert(TaskSchemaV7.SessionRecord(session))
        old.mainContext.insert(try TaskSchemaV7.SeriesRecord(series))
        try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let bytes = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 7])
        try bytes.write(to: manifest)
        #expect(throws: (any Error).self) { _ = try location.open { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try Data(contentsOf: manifest) == bytes)
        let migrated = try location.open()
        #expect(migrated.url != original)
        let repo = SwiftDataTaskRepository(context: migrated.container.mainContext)
        #expect(try repo.snapshot() == TaskSnapshot(tasks: [task], sessions: [session], series: [series]))
        try TaskService(repository: repo, now: { date }).setType(taskID: task.id, type: .work)
        let saved = try repo.snapshot()
        #expect(saved.tasks[0].taskType == .work && saved.series[0].futureTaskType == .work)
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == saved)
        #expect(try old.mainContext.fetch(FetchDescriptor<TaskSchemaV7.TaskRecord>()).first?.item == task)
    }

    @Test func migratesV8AndPersistsManualListOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let original = try location.newURL()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let older = TodoItem(id: UUID(), title: "Older", createdAt: date, updatedAt: date, completedAt: nil, taskType: .work)
        let newer = TodoItem(id: UUID(), title: "Newer", createdAt: date.addingTimeInterval(60), updatedAt: date, completedAt: nil)
        let schema = Schema(versionedSchema: TaskSchemaV8.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.insert(TaskSchemaV8.TaskRecord(older))
        old.mainContext.insert(TaskSchemaV8.TaskRecord(newer))
        try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 8]).write(to: manifest)
        let migrated = try location.open()
        #expect(migrated.url != original)
        let repo = SwiftDataTaskRepository(context: migrated.container.mainContext)
        // Unmoved tasks keep their recency order: newest first.
        #expect(try repo.snapshot().tasks.sorted(by: TodoItem.listOrdered).map(\.id) == [newer.id, older.id])
        let timer = TimerCoordinator(repository: repo, sample: { TimeSample(awake: 0, continuous: 0, date: date) })
        try timer.applyDrop(TaskDropAction(id: older.id, listOrder: [older.id, newer.id]))
        let saved = try repo.snapshot()
        #expect(saved.tasks.sorted(by: TodoItem.listOrdered).map(\.id) == [older.id, newer.id])
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == saved)
        let restored = try BackupDocument.decode(BackupDocument(snapshot: saved).encode()).validatedSnapshot()
        #expect(restored == saved)
    }

    @Test func migratesV9AndPersistsGoalProgress() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root), original = try location.newURL()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let goal = Goal(id: UUID(), title: "300 Squats", successCriteria: "Done", targetDay: LocalDay(date).adding(20), createdAt: date, updatedAt: date)
        let step = Milestone(id: UUID(), goalID: goal.id, title: "100", sortOrder: 0, createdAt: date, updatedAt: date, completedAt: date)
        let last = Milestone(id: UUID(), goalID: goal.id, title: "300", sortOrder: 1, createdAt: date, updatedAt: date)
        let task = TodoItem(id: UUID(), title: "50 squats", createdAt: date, updatedAt: date, completedAt: nil, status: .inProgress, goalID: goal.id, taskType: .work, listOrder: 4)
        let session = WorkSession(id: UUID(), taskID: task.id, startedAt: date, accumulatedMilliseconds: 5_000, lastCheckpointAt: date, goalIDAtStart: goal.id)
        let schema = Schema(versionedSchema: TaskSchemaV9.self)
        let old = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: original, cloudKitDatabase: .none)])
        old.mainContext.insert(TaskSchemaV9.TaskRecord(task)); old.mainContext.insert(TaskSchemaV9.SessionRecord(session))
        old.mainContext.insert(try TaskSchemaV9.GoalRecord(goal))
        for item in [step, last] { old.mainContext.insert(try TaskSchemaV9.MilestoneRecord(item)) }
        try old.mainContext.save()
        let manifest = root.appendingPathComponent("Disciplina-store.json")
        let bytes = try JSONSerialization.data(withJSONObject: ["directory": original.deletingLastPathComponent().lastPathComponent, "schemaVersion": 9])
        try bytes.write(to: manifest)

        // A failure just before the switch leaves the old database in use.
        #expect(throws: (any Error).self) { try location.open { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try Data(contentsOf: manifest) == bytes)

        let migrated = try location.open()
        #expect(migrated.url != original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Disciplina Backups").path).contains { $0.hasSuffix(".store") })
        let repo = SwiftDataTaskRepository(context: migrated.container.mainContext)
        let before = try repo.snapshot()
        #expect(before.goals == [goal] && before.tasks == [task] && before.sessions == [session] && before.goalEntries.isEmpty)
        #expect(Set(before.milestones.map(\.id)) == [step.id, last.id])

        let service = GoalService(repository: repo, now: { date.addingTimeInterval(60) })
        try service.convert(goalID: goal.id, target: 300, unit: "squats", period: .once, weekdays: [1, 2, 3, 5, 6, 7], done: 100, taskAmounts: [task.id: 50])
        try service.addEntry(goalID: goal.id, amount: 25)
        let saved = try repo.snapshot()
        #expect(saved.goalEntries.map(\.amount).sorted() == [25, 100] && saved.tasks[0].goalAmount == 50 && saved.goals[0].measure?.unit == "squats")
        let reopened = try location.open()
        let again = try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot()
        #expect(again.goals == saved.goals && again.tasks == saved.tasks && Set(again.goalEntries.map(\.id)) == Set(saved.goalEntries.map(\.id)))
        let restored = try location.restore(BackupDocument.decode(BackupDocument(snapshot: saved).encode()).validatedSnapshot(), currentURL: reopened.url)
        #expect(try SwiftDataTaskRepository(context: restored.container.mainContext).snapshot().goalEntries.count == 2)
        // Deleting an entry removes its record.
        try service.deleteEntry(saved.goalEntries[0].id)
        #expect(try repo.snapshot().goalEntries.count == 1)
    }

    @Test func goalsPersistRollbackAndRestoreTogether() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root), persistence = try location.open()
        var fail = false
        let repo = SwiftDataTaskRepository(context: persistence.container.mainContext) { context in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        }
        let date = Date(timeIntervalSince1970: 1234.125)
        let service = GoalService(repository: repo, now: { date })
        let goal = try service.save(id: nil, title: "Outcome", criteria: "Verified", targetDay: LocalDay(date))
        try service.saveMilestone(goalID: goal, id: nil, title: "First")
        try TaskService(repository: repo, now: { date }).create(title: "Work", goalID: goal)
        let task = try #require(repo.snapshot().tasks.first?.id)
        let timer = TimerCoordinator(repository: repo, sample: { TimeSample(awake: 0, continuous: 0, date: date) })
        try timer.setRepeat(taskID: task, weekdays: [2,4,6])
        try timer.addSession(taskID: task, date: date, milliseconds: 1234)
        let before = try repo.snapshot()
        fail = true
        #expect(throws: (any Error).self) { try service.transition(goal, .archive) }
        #expect(throws: (any Error).self) { try service.deleteMilestone(before.milestones[0].id) }
        #expect(throws: (any Error).self) { try timer.assignGoal(taskID: task, goalID: nil) }
        #expect(try repo.snapshot() == before)
        fail = false
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == before)
        let decoded = try BackupDocument.decode(BackupDocument(snapshot: before).encode()).validatedSnapshot()
        #expect(decoded == before)
        #expect(throws: (any Error).self) { _ = try location.restore(decoded, currentURL: persistence.url) { throw CocoaError(.fileWriteOutOfSpace) } }
        #expect(try location.open().url == persistence.url)
        let restored = try location.restore(decoded, currentURL: persistence.url)
        #expect(try SwiftDataTaskRepository(context: restored.container.mainContext).snapshot() == before)
        #expect(try location.open().url == restored.url)
    }

    @Test func runningTaskEditsPersistAcrossStoreReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let initialGoal: UUID, newGoal: UUID, taskID: UUID
        do {
            let persistence = try location.open()
            let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
            let clock = FakeTime()
            let timer = TimerCoordinator(repository: repo, sample: clock.sample)
            let store = TaskStore(service: TaskService(repository: repo, now: { clock.date }), timer: timer)
            initialGoal = try #require(store.saveGoal(id: nil, title: "Initial", criteria: "Result", targetDay: nil))
            newGoal = try #require(store.saveGoal(id: nil, title: "New", criteria: "Result", targetDay: nil))
            #expect(store.create(title: "Work", goalID: initialGoal))
            taskID = try #require(store.items.first?.id)
            #expect(store.start(taskID)); clock.advance(2)
            #expect(store.rename(id: taskID, title: "Renamed work"))
            #expect(store.assignGoal(taskID: taskID, goalID: newGoal)); clock.advance(3)
            let session = try #require(timer.running?.id)
            let snapshot = try #require(store.sessionForEditing(taskID: taskID, sessionID: session))
            clock.advance(2)
            #expect(store.editSession(snapshot, correction: .total(1000)))
            #expect(store.pause(.appQuit))
        }
        let reopened = try location.open()
        let repo = SwiftDataTaskRepository(context: reopened.container.mainContext)
        let store = TaskStore(service: TaskService(repository: repo))
        #expect(store.items.first?.title == "Renamed work" && store.items.first?.goalID == newGoal)
        #expect(store.total(taskID) == 5000)
        #expect(store.goalTotal(initialGoal) == 2000 && store.goalTotal(newGoal) == 3000)
        #expect(store.sessions.first { $0.goalIDAtStart == initialGoal }?.endReason == .goalChanged)
        #expect(store.sessions.first { $0.goalIDAtStart == newGoal }?.allocations?.first?.provenance == .corrected)
    }

    @Test func idlePausedSessionsPersistAndBackUp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let taskID: UUID
        do {
            let persistence = try location.open()
            let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
            let clock = FakeTime()
            let timer = TimerCoordinator(repository: repo, sample: clock.sample)
            let store = TaskStore(service: TaskService(repository: repo, now: { clock.date }), timer: timer)
            #expect(store.create(title: "Focus"))
            taskID = try #require(store.items.first?.id)
            #expect(store.start(taskID)); clock.advance(400)
            let trim = try #require(store.pauseIdle(lastInputAt: clock.date.addingTimeInterval(-300)))
            #expect(trim.trimmedMilliseconds == 300_000)
        }
        let reopened = try location.open()
        let repo = SwiftDataTaskRepository(context: reopened.container.mainContext)
        let state = try repo.snapshot()
        try state.validate()
        #expect(state.sessions.first?.endReason == .idle)
        #expect(state.sessions.first?.accumulatedMilliseconds == 100_000)
        let restored = try BackupDocument.decode(BackupDocument(snapshot: state).encode()).validatedSnapshot()
        #expect(restored.sessions.first?.endReason == .idle)
        #expect(restored.sessions.first?.taskID == taskID)
    }

    @Test func detectedSessionsPersistAcrossReopening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let saved: [WorkSession]
        do {
            let persistence = try location.open()
            let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
            let store = TaskStore(service: TaskService(repository: repo))
            #expect(store.create(title: "Focus"))
            try store.timer.addDetected(taskID: try #require(store.items.first?.id), stretches: [.init(start: start, end: start + 1800, milliseconds: 1_500_000)])
            store.reload()
            saved = store.sessions
        }
        let reopened = try location.open()
        let state = try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot()
        try state.validate()
        #expect(state.sessions == saved)
        #expect(state.sessions.first?.origin == .detected)
    }

    @Test func keepIdleTimeWorksAgainstTheRealStore() throws {
        let persistence = try PersistenceController(inMemory: true)
        let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let clock = FakeTime()
        clock.date = Date(timeIntervalSince1970: 86_400 * 20 - 30)
        let timer = TimerCoordinator(repository: repo, sample: clock.sample, calendar: { utc })
        let store = TaskStore(service: TaskService(repository: repo, now: { clock.date }), timer: timer)
        #expect(store.create(title: "Across midnight"))
        let taskID = try #require(store.items.first?.id)
        #expect(store.start(taskID))
        // Checkpoints on both sides of midnight give the session two daily allocations.
        for _ in 0..<12 { clock.advance(5); timer.tick() }
        let trim = try #require(store.pauseIdle(lastInputAt: clock.date.addingTimeInterval(-10)))
        #expect(trim.before.allocations?.count == 2)
        #expect(store.restoreIdle(trim))
        let session = try #require(try repo.snapshot().sessions.first)
        #expect(session.accumulatedMilliseconds == 60_000)
    }

    @Test func movedDatesAndOrderPersistAcrossStoreReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let calendar = LocalDay.calendar(timeZone: TimeZone(secondsFromGMT: 0)!)
        let yesterday: LocalDay
        let ids: [UUID]
        do {
            let persistence = try location.open()
            let repo = SwiftDataTaskRepository(context: persistence.container.mainContext)
            let store = TaskStore(service: TaskService(repository: repo, now: { now }))
            store.calendarChanged(now: now, calendar: calendar)
            for title in ["First", "Second", "Done"] { #expect(store.create(title: title, calendar: calendar)) }
            ids = store.dailyPlan.today.map(\.id)
            yesterday = store.yesterday
            #expect(store.moveInPlan(ids[1], to: yesterday))
            #expect(store.moveInPlan(ids[0], to: yesterday, before: ids[1]))
            #expect(store.setCompleted(id: ids[2], isCompleted: true))
            #expect(store.moveInPlan(ids[2], to: yesterday))
        }
        let reopened = try location.open()
        let repo = SwiftDataTaskRepository(context: reopened.container.mainContext)
        let store = TaskStore(service: TaskService(repository: repo))
        store.calendarChanged(now: now, calendar: calendar)
        #expect(store.dailyPlan.days[yesterday]?.unfinished.map(\.id) == [ids[0], ids[1]])
        #expect(store.dailyPlan.days[yesterday]?.completed.map(\.id) == [ids[2]])
        #expect(store.items.allSatisfy { $0.createdAt == now })
    }

    @Test func stagedRestoreFailurePreservesCurrentStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let current = try location.open()
        let repo = SwiftDataTaskRepository(context: current.container.mainContext)
        try TaskService(repository: repo).create(title: "Keep me")
        let original = try repo.snapshot()
        #expect(throws: (any Error).self) {
            _ = try location.restore(TaskSnapshot(), currentURL: current.url) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let reopened = try location.open()
        #expect(reopened.url == current.url)
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == original)
        let replacement = try location.restore(TaskSnapshot(), currentURL: current.url)
        #expect(replacement.url != current.url)
        #expect(try location.open().url == replacement.url)
        #expect(try repo.snapshot() == original)
    }

    @Test func corruptMigrationNeverPublishesEmptyStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("default.store")
        let bytes = Data("Not a database".utf8)
        try bytes.write(to: original)
        let location = try StoreLocation(root: root)
        #expect(throws: (any Error).self) { _ = try location.open() }
        #expect(try Data(contentsOf: original) == bytes)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Disciplina-store.json").path))
    }

    @Test func recurrenceRoundTripAndRollback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try StoreLocation(root: root)
        let persistence = try location.open()
        var fail = false
        let repo = SwiftDataTaskRepository(context: persistence.container.mainContext) { context in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        }
        try TaskService(repository: repo).create(title: "Repeat")
        let id = try #require(repo.snapshot().tasks.first?.id)
        let timer = TimerCoordinator(repository: repo)
        try timer.setRepeat(taskID: id, weekdays: [2, 4, 6])
        let original = try repo.snapshot()
        fail = true
        #expect(throws: (any Error).self) { try timer.setStatus(id: id, status: .completed) }
        #expect(try repo.snapshot() == original)
        fail = false
        try timer.setStatus(id: id, status: .completed)
        let pending = try repo.snapshot()
        let reopened = try location.open()
        #expect(try SwiftDataTaskRepository(context: reopened.container.mainContext).snapshot() == pending)
        let restored = try location.restore(pending, currentURL: persistence.url)
        #expect(try SwiftDataTaskRepository(context: restored.container.mainContext).snapshot() == pending)
    }

    @Test func thousandTasks() throws {
        let repo = MemoryRepository()
        let date = Date()
        repo.items = (0..<1000).map {
            TodoItem(id: UUID(), title: "Task \($0)", createdAt: date.addingTimeInterval(Double($0)),
                     updatedAt: date, completedAt: $0 % 2 == 0 ? date : nil)
        }
        let store = TaskStore(service: TaskService(repository: repo))
        #expect(store.active.count == 500)
        #expect(store.completed.count == 500)
        #expect(store.active.first?.title == "Task 999")
    }
}
