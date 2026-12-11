import Foundation

extension TodoItem {
    /// The pre-manual-order sort key: most recent first within each status group.
    var recency: Date {
        switch status {
        case .todo: createdAt
        case .inProgress: updatedAt
        case .completed: completedAt ?? updatedAt
        }
    }

    /// Manual list order. Tasks without a position come first, newest first, so new
    /// tasks and fresh status changes appear at the top of their group as they always have.
    static func listOrdered(_ a: TodoItem, _ b: TodoItem) -> Bool {
        switch (a.listOrder, b.listOrder) {
        case (nil, nil):
            return a.recency == b.recency ? a.id.uuidString < b.id.uuidString : a.recency > b.recency
        case (nil, _): return true
        case (_, nil): return false
        case let (x?, y?): return x == y ? a.id.uuidString < b.id.uuidString : x < y
        }
    }
}

/// One drag-and-drop move, committed atomically.
struct TaskDropAction: Equatable, Sendable {
    enum Plan: Equatable, Sendable {
        case keep
        case unplan
        /// Plan for `day`. Unfinished tasks are placed before `before` in the day's order, or at the end.
        case day(LocalDay, before: UUID?)
    }

    let id: UUID
    var plan: Plan = .keep
    /// The new status, or nil to keep it.
    var status: TaskStatus?
    /// The destination list's complete order, including `id`. Nil leaves list order alone.
    var listOrder: [UUID]?
    /// Exact list positions to restore. Used by undo.
    var restoredListOrders: [UUID: Int64?] = [:]
}

extension TaskSnapshot {
    /// Gives every task without a list position one ahead of all positioned tasks,
    /// keeping today's visible order.
    mutating func materializeListOrder() {
        let unordered = tasks.indices.filter { tasks[$0].listOrder == nil }
        guard !unordered.isEmpty else { return }
        let top = tasks.compactMap(\.listOrder).min() ?? 0
        let sorted = unordered.sorted { TodoItem.listOrdered(tasks[$0], tasks[$1]) }
        for (offset, index) in sorted.enumerated() {
            tasks[index].listOrder = top - Int64(sorted.count - offset)
        }
    }

    /// Reorders `ids` among the list positions they already hold, so lists that
    /// contain other tasks keep their relative order.
    mutating func placeInList(_ ids: [UUID]) {
        materializeListOrder()
        let byID = Dictionary(tasks.indices.map { (tasks[$0].id, $0) }, uniquingKeysWith: { first, _ in first })
        let indices = ids.compactMap { byID[$0] }
        var slots = indices.compactMap { tasks[$0].listOrder }.sorted()
        // Duplicate positions would make the order ambiguous; spread them out.
        for i in slots.indices.dropFirst() where slots[i] <= slots[i - 1] { slots[i] = slots[i - 1] + 1 }
        for (index, slot) in zip(indices, slots) { tasks[index].listOrder = slot }
    }

    /// Plans `id` for `day`. Unfinished tasks go before `anchor` in the day's order, or at the end.
    mutating func movePlan(_ id: UUID, to day: LocalDay, before anchor: UUID?) {
        guard let item = tasks.first(where: { $0.id == id && $0.deletedAt == nil }) else { return }
        if item.plannedDay != day { appendToPlan(id: id, day: day) }
        guard !item.isCompleted else { return }
        let current = tasks.filter { $0.plannedDay == day && !$0.isCompleted && $0.deletedAt == nil }
            .sorted(by: DailyPlan.ordered).map(\.id)
        var ordered = current.filter { $0 != id }
        let position = anchor.flatMap { ordered.firstIndex(of: $0) } ?? ordered.endIndex
        ordered.insert(id, at: position)
        if ordered != current { applyPlanOrder(ordered, day: day) }
    }

    mutating func unplan(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), let old = tasks[index].plannedDay else { return }
        tasks[index].plannedDay = nil
        tasks[index].planOrder = nil
        normalizePlan(old)
    }

    mutating func applyPlanOrder(_ ids: [UUID], day: LocalDay) {
        normalizePlan(day)
        let byID = Dictionary(uniqueKeysWithValues: tasks.indices.map { (tasks[$0].id, $0) })
        let indices = ids.compactMap { byID[$0] }
        let slots = indices.compactMap { tasks[$0].planOrder }.sorted()
        for (index, slot) in zip(indices, slots) { tasks[index].planOrder = slot }
    }

    /// Applies the plan and order parts of a drop. Status is handled by the timer coordinator.
    mutating func applyPlacement(_ action: TaskDropAction) {
        switch action.plan {
        case .keep: break
        case .unplan: unplan(action.id)
        case .day(let day, let before): movePlan(action.id, to: day, before: before)
        }
        if let order = action.listOrder { placeInList(order) }
        for (id, value) in action.restoredListOrders {
            if let index = tasks.firstIndex(where: { $0.id == id }) { tasks[index].listOrder = value }
        }
    }
}
