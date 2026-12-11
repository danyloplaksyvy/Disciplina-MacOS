import CoreGraphics
import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct TaskOrderTests {
    let date = Date(timeIntervalSince1970: 1_790_000_000)
    var day: LocalDay { LocalDay(date) }
    func task(_ title: String, age: TimeInterval = 0, status: TaskStatus = .todo) -> TodoItem {
        TodoItem(id: UUID(), title: title, createdAt: date.addingTimeInterval(-age), updatedAt: date.addingTimeInterval(-age),
                 completedAt: status == .completed ? date.addingTimeInterval(-age) : nil, status: status)
    }
    func timer(_ repo: MemoryRepository) -> TimerCoordinator {
        TimerCoordinator(repository: repo, sample: { TimeSample(awake: 0, continuous: 0, date: self.date) })
    }

    @Test func unorderedTasksComeFirstNewestFirst() {
        let a = task("A", age: 30), b = task("B", age: 10)
        var c = task("C", age: 0); c.listOrder = -5
        #expect([a, c, b].sorted(by: TodoItem.listOrdered).map(\.title) == ["B", "A", "C"])
    }

    @Test func placeInListReusesPositionsAndKeepsOthers() {
        var snapshot = TaskSnapshot(tasks: [task("A", age: 1), task("B", age: 2), task("C", age: 3), task("D", age: 4)])
        snapshot.materializeListOrder()
        let byTitle = { (t: String) in snapshot.tasks.first { $0.title == t }!.id }
        let before = snapshot.tasks.sorted(by: TodoItem.listOrdered).map(\.title)
        #expect(before == ["A", "B", "C", "D"])
        snapshot.placeInList([byTitle("C"), byTitle("A")])
        #expect(snapshot.tasks.sorted(by: TodoItem.listOrdered).map(\.title) == ["C", "B", "A", "D"])
    }

    @Test func dropChangesStatusPlanAndOrderInOneCommit() throws {
        let repo = MemoryRepository(); repo.items = [task("A", age: 2), task("B", age: 1)]
        let a = repo.items[0].id, b = repo.items[1].id
        let coordinator = timer(repo)
        try coordinator.applyDrop(TaskDropAction(id: a, plan: .day(day, before: nil), status: .completed, listOrder: [a]))
        let moved = try #require(repo.items.first { $0.id == a })
        #expect(moved.isCompleted && moved.completedAt == date && moved.plannedDay == day)
        try coordinator.applyDrop(TaskDropAction(id: b, plan: .day(day, before: nil), status: .inProgress))
        #expect(repo.items.first { $0.id == b }?.status == .inProgress)
        #expect(coordinator.running == nil)
        try coordinator.applyDrop(TaskDropAction(id: a, plan: .unplan, status: .todo))
        #expect(repo.items.first { $0.id == a }.map { $0.plannedDay == nil && $0.status == .todo && $0.completedAt == nil } == true)
    }

    @Test func droppingRunningTaskOutOfProgressEndsItsSession() throws {
        let repo = MemoryRepository(); repo.items = [task("Run")]
        let id = repo.items[0].id
        let coordinator = timer(repo)
        try coordinator.start(taskID: id)
        #expect(coordinator.running?.taskID == id)
        try coordinator.applyDrop(TaskDropAction(id: id, status: .todo))
        #expect(coordinator.running == nil)
        #expect(repo.sessions.first?.endReason == .movedToTodo)
        #expect(repo.items[0].status == .todo)
    }

    @Test func undoRestoresPreviousPlacement() throws {
        let repo = MemoryRepository()
        let store = TaskStore(service: TaskService(repository: repo, now: { date }), timer: timer(repo))
        store.calendarChanged(now: date)
        #expect(store.create(title: "First")); #expect(store.create(title: "Second"))
        let first = try #require(store.items.first { $0.title == "First" }), second = try #require(store.items.first { $0.title == "Second" })
        #expect(store.dailyPlan.today.map(\.title) == ["First", "Second"])
        #expect(store.drop(TaskDropAction(id: second.id, plan: .day(day, before: first.id))))
        #expect(store.dailyPlan.today.map(\.title) == ["Second", "First"])
        #expect(store.drop(TaskDropAction(id: first.id, plan: .unplan, status: .completed, listOrder: [first.id])))
        #expect(store.undoActionName == "Undo Move")
        store.undoDelete()
        #expect(store.dailyPlan.today.map(\.title) == ["Second", "First"])
        #expect(store.items.first { $0.id == first.id }?.status == .todo)
        store.undoDelete()
        #expect(store.dailyPlan.today.map(\.title) == ["First", "Second"])
        #expect(!store.canUndoDeletion)
    }

    // MARK: Slot resolution

    let zone = DropZone.plan(LocalDay(Date(timeIntervalSince1970: 1_790_000_000)), completed: false)
    func rows(_ ids: [UUID], height: CGFloat = 40) -> [DropElement] {
        ids.enumerated().map { DropElement(zone: zone, kind: .row($0.element), rect: CGRect(x: 0, y: CGFloat($0.offset) * height, width: 300, height: height)) }
    }

    @Test func resolverPicksHalvesAndOrigin() {
        let ids = [UUID(), UUID(), UUID()]
        let elements = rows(ids)
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 5), elements: elements, source: ids[2]) == .slot(DropSlot(zone: zone, before: ids[0])))
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 35), elements: elements, source: ids[2]) == .slot(DropSlot(zone: zone, before: ids[1])))
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 115), elements: elements, source: ids[0]) == .slot(DropSlot(zone: zone, before: nil)))
        // Over the source, or just after it, nothing moves.
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 45), elements: elements, source: ids[1]) == .origin)
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 35), elements: elements, source: ids[1]) == .origin)
    }

    @Test func resolverIgnoresTheGapsOwnDisplacement() {
        let a = UUID(), b = UUID(), c = UUID()
        // The gap is open before B, so B and C are drawn 40 pt lower than their gap-free positions.
        let elements = [
            DropElement(zone: zone, kind: .row(a), rect: CGRect(x: 0, y: 0, width: 300, height: 40)),
            DropElement(zone: zone, kind: .gap, rect: CGRect(x: 0, y: 40, width: 300, height: 40)),
            DropElement(zone: zone, kind: .row(b), rect: CGRect(x: 0, y: 80, width: 300, height: 40)),
            DropElement(zone: zone, kind: .row(c), rect: CGRect(x: 0, y: 120, width: 300, height: 40)),
        ]
        let source = UUID()
        // Over the gap: B's gap-free top half, so the slot stays before B.
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 50), elements: elements, source: source) == .slot(DropSlot(zone: zone, before: b)))
        // B's drawn upper part (y 90) is C's gap-free upper half: the gap moves below B.
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 90), elements: elements, source: source) == .slot(DropSlot(zone: zone, before: c)))
        // C's gap-free lower half: the end of the zone.
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 110), elements: elements, source: source) == .slot(DropSlot(zone: zone, before: nil)))
        // Far below everything: keep the current slot.
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 400), elements: elements, source: source) == .keep)
        // Separators snap to the nearest element.
        let anchor = DropElement(zone: .header(LocalDay(date)), kind: .anchor(before: nil), rect: CGRect(x: 0, y: 200, width: 300, height: 20))
        #expect(SlotResolver.resolve(pointer: CGPoint(x: 10, y: 166), elements: elements + [anchor], source: source) == .slot(DropSlot(zone: .header(LocalDay(date)), before: nil)))
    }

    @Test func autoScrollSpeedsUpTowardEdges() {
        #expect(AutoScrollSpeed.velocity(pointer: 300, visibleMinY: 0, visibleMaxY: 600) == 0)
        #expect(AutoScrollSpeed.velocity(pointer: 590, visibleMinY: 0, visibleMaxY: 600) > AutoScrollSpeed.velocity(pointer: 560, visibleMinY: 0, visibleMaxY: 600))
        #expect(AutoScrollSpeed.velocity(pointer: 2, visibleMinY: 0, visibleMaxY: 600) < 0)
        #expect(AutoScrollSpeed.velocity(pointer: 700, visibleMinY: 0, visibleMaxY: 600) == AutoScrollSpeed.maximum)
    }

    // MARK: Drop planner

    @Test func plannerMapsEveryZone() throws {
        let other = LocalDay(date.addingTimeInterval(-86_400 * 3))
        let a = task("A"), b = task("B"), done = task("Done", status: .completed)
        var planned = task("Planned"); planned.plannedDay = day; planned.planOrder = 0
        let lists: [DropZone: [UUID]] = [.created(day, .todo): [a.id, b.id], .plan(day, completed: true): [done.id], .plan(other, completed: true): []]
        let context = TaskDropContext(ids: { lists[$0] ?? [] }, creationDay: { LocalDay($0.createdAt) })

        // Reorder inside its own creation-date group.
        let own = try #require(TaskDropPlanner.plan(b, slot: DropSlot(zone: .created(day, .todo), before: a.id), context: context))
        #expect(own.action == TaskDropAction(id: b.id, listOrder: [b.id, a.id]))
        // Into another status group of its own day: status changes, and a planned task leaves its plan.
        let progress = try #require(TaskDropPlanner.plan(planned, slot: DropSlot(zone: .created(day, .inProgress), before: nil), context: context))
        #expect(progress.action.plan == .unplan && progress.action.status == .inProgress)
        // Into another day's To Do: planned there instead, and the gap moves to that day's plan.
        let away = try #require(TaskDropPlanner.plan(a, slot: DropSlot(zone: .created(other, .todo), before: nil), context: context))
        #expect(away.slot == DropSlot(zone: .plan(other, completed: false), before: nil))
        #expect(away.action.plan == .day(other, before: nil) && away.action.status == nil)
        // Into another day's Completed: completed and planned there.
        let finished = try #require(TaskDropPlanner.plan(a, slot: DropSlot(zone: .created(other, .completed), before: nil), context: context))
        #expect(finished.slot.zone == .plan(other, completed: true) && finished.action.status == .completed)
        // A completed task dropped among unfinished planned tasks reopens.
        let reopen = try #require(TaskDropPlanner.plan(done, slot: DropSlot(zone: .plan(day, completed: false), before: planned.id), context: context))
        #expect(reopen.action == TaskDropAction(id: done.id, plan: .day(day, before: planned.id), status: .todo))
        // Into a completed planned list: completes.
        let complete = try #require(TaskDropPlanner.plan(a, slot: DropSlot(zone: .plan(day, completed: true), before: done.id), context: context))
        #expect(complete.action.status == .completed && complete.action.listOrder == [a.id, done.id])
        // Header: plan at the end, status unchanged.
        let header = try #require(TaskDropPlanner.plan(done, slot: DropSlot(zone: .header(other), before: nil), context: context))
        #expect(header.slot.zone == .plan(other, completed: true) && header.action.status == nil)
        // Filters allow headers only.
        var filtered = context; filtered.filtering = true
        #expect(TaskDropPlanner.plan(a, slot: DropSlot(zone: .created(day, .todo), before: nil), context: filtered) == nil)
        #expect(TaskDropPlanner.plan(a, slot: DropSlot(zone: .header(day), before: nil), context: filtered) != nil)
        #expect(TaskDropPlanner.plan(a, slot: DropSlot(zone: .plan(day, completed: false), before: planned.id), context: filtered) != nil)
        filtered.canReorder = { _ in false }
        #expect(TaskDropPlanner.plan(a, slot: DropSlot(zone: .plan(day, completed: false), before: planned.id), context: filtered) == nil)
    }
}
