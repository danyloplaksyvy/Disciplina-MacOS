import Foundation

/// What the list currently shows, for turning a hovered slot into a drop.
struct TaskDropContext {
    /// With search or filters active only date headers, and planned lists that are fully visible, accept drops.
    var filtering = false
    /// Whether a day's unfinished plan is fully visible, so a position in it is unambiguous.
    var canReorder: (LocalDay) -> Bool = { _ in true }
    /// The ordered task ids a zone currently shows.
    var ids: (DropZone) -> [UUID]
    /// The creation date a task is grouped under when unplanned.
    var creationDay: (TodoItem) -> LocalDay
}

struct TaskDropPlan: Equatable {
    /// Where the item will really land; the preview gap is drawn here.
    let slot: DropSlot
    let action: TaskDropAction
}

/// Maps a hovered slot to the move it means. Pure so every rule can be tested.
enum TaskDropPlanner {
    static func plan(_ source: TodoItem, slot: DropSlot, context: TaskDropContext) -> TaskDropPlan? {
        if context.filtering {
            switch slot.zone {
            case .header: break
            case .plan(let day, completed: false) where context.canReorder(day): break
            default: return nil
            }
        }
        let id = source.id
        func order(_ zone: DropZone, before: UUID?) -> [UUID] {
            var ids = context.ids(zone).filter { $0 != id }
            ids.insert(id, at: before.flatMap { ids.firstIndex(of: $0) } ?? ids.endIndex)
            return ids
        }
        func status(_ value: TaskStatus) -> TaskStatus? { value == source.status ? nil : value }

        switch slot.zone {
        case .header(let day):
            let target = DropSlot(zone: .plan(day, completed: source.isCompleted), before: nil)
            var action = TaskDropAction(id: id, plan: .day(day, before: nil))
            if source.isCompleted { action.listOrder = order(target.zone, before: nil) }
            return TaskDropPlan(slot: target, action: action)

        case .plan(let day, completed: false):
            let action = TaskDropAction(id: id, plan: .day(day, before: slot.before), status: source.isCompleted ? .todo : nil)
            return TaskDropPlan(slot: slot, action: action)

        case .plan(let day, completed: true):
            let action = TaskDropAction(id: id, plan: .day(day, before: nil), status: status(.completed),
                                        listOrder: order(slot.zone, before: slot.before))
            return TaskDropPlan(slot: slot, action: action)

        case .created(let day, let value):
            if day == context.creationDay(source) {
                let action = TaskDropAction(id: id, plan: source.plannedDay == nil ? .keep : .unplan, status: status(value),
                                            listOrder: order(slot.zone, before: slot.before))
                return TaskDropPlan(slot: slot, action: action)
            }
            // A task cannot move to another creation date; it is planned there instead.
            let completed = value == .completed
            let target = DropSlot(zone: .plan(day, completed: completed), before: nil)
            let action = TaskDropAction(id: id, plan: .day(day, before: nil), status: status(value),
                                        listOrder: completed ? order(target.zone, before: nil) : nil)
            return TaskDropPlan(slot: target, action: action)

        case .goalTasks(_, let value):
            return TaskDropPlan(slot: slot, action: TaskDropAction(id: id, status: status(value), listOrder: order(slot.zone, before: slot.before)))

        case .popover:
            return TaskDropPlan(slot: slot, action: TaskDropAction(id: id, listOrder: order(slot.zone, before: slot.before)))

        case .milestones:
            return nil
        }
    }
}
