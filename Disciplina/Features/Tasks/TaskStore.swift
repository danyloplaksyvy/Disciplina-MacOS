import Foundation
import Observation

@MainActor @Observable
final class TaskStore {
    private(set) var structureRevision = 0
    private(set) var calendarRevision = 0
    private var structure: [[UUID]] { [inProgress.map(\.id), todo.map(\.id), completed.map(\.id)] }
    let service: TaskService
    let timer: TimerCoordinator
    let goalService: GoalService
    let planningService: PlanningService
    private(set) var dailyPlan = DailyPlan()
    var today: LocalDay { LocalDay(groupingDate, calendar: groupingCalendar) }
    var yesterday: LocalDay {
        LocalDay(groupingCalendar.date(byAdding: .day, value: -1, to: groupingDate) ?? groupingDate, calendar: groupingCalendar)
    }
    private var planStructure: [LocalDay: [[UUID]]] {
        dailyPlan.days.mapValues { [$0.unfinished.map(\.id), $0.completed.map(\.id)] }
    }
    private(set) var goals: [Goal] = []
    private(set) var milestones: [Milestone] = []
    private(set) var goalEntries: [UUID: [GoalEntry]] = [:]
    private(set) var goalProgress = GoalProgressService()
    private enum DeletedEntry: Equatable { case task(UUID), milestone(Milestone), goalEntry(GoalEntry), move(TaskDropAction), milestoneOrder(UUID, [UUID]) }
    struct DeletionFeedback: Identifiable {
        let id = UUID()
        let message: String
    }
    private var deletionUndo: [DeletedEntry] = []
    var canUndoDeletion: Bool { !deletionUndo.isEmpty && !unavailable }
    private var goalStructure: [[UUID]] {
        GoalStatus.allCases.map { status in goals.filter { $0.status == status }.map(\.id) }
        + [milestones.filter { !$0.isCompleted }.map(\.id), milestones.filter(\.isCompleted).map(\.id)]
    }
    func goals(in status: GoalStatus) -> [Goal] {
        goals.filter { $0.status == status }.sorted {
            let a = status == .active ? $0.updatedAt : (status == .achieved ? $0.achievedAt! : $0.archivedAt!)
            let b = status == .active ? $1.updatedAt : (status == .achieved ? $1.achievedAt! : $1.archivedAt!)
            return a == b ? $0.id.uuidString < $1.id.uuidString : a > b
        }
    }
    func milestones(for id: UUID) -> [Milestone] {
        milestones.filter { $0.goalID == id }.sorted {
            $0.sortOrder == $1.sortOrder ? $0.id.uuidString < $1.id.uuidString : $0.sortOrder < $1.sortOrder
        }
    }
    /// Settled time plus the open session. Only views of the running task or goal read the
    /// ticking values, so a timer tick redraws those alone.
    func goalTotal(_ id: UUID, taskID: UUID? = nil) -> Int64 {
        let saved = taskID.map { goalProgress.taskContributions[id]?[$0] ?? 0 } ?? (goalProgress.durations[id] ?? 0)
        guard timer.runningGoalID == id, taskID == nil || taskID == timer.runningTaskID,
              let running = timer.running else { return saved }
        let live = unavailable ? running.accumulatedMilliseconds : max(running.accumulatedMilliseconds, timer.elapsedMilliseconds)
        let sum = saved.addingReportingOverflow(live)
        return sum.overflow ? saved : sum.partialValue
    }
    private(set) var series: [RecurrenceSeries] = []
    private var deletionSeries: [UUID: (before: RecurrenceSeries, after: UUID)] = [:]
    private(set) var dayGroups: [TaskDayGroup] = []
    private var groupingDate = Date()
    private var groupingCalendar = LocalDay.calendar()
    private(set) var sessions: [WorkSession] = []
    private(set) var activity = ActivitySummary()
    private(set) var activityTypes: [UUID: TaskType] = [:]
    private(set) var deleted: [TodoItem] = []
    private(set) var deletedIDs: [UUID] = []
    private(set) var deletionFeedback: DeletionFeedback?
    private var feedbackEntry: DeletedEntry?
    @ObservationIgnored private var feedbackExpiry: Task<Void, Never>?
    @ObservationIgnored private let deletionFeedbackDuration: Duration
    var canUndoFeedback: Bool {
        canUndoDeletion && feedbackEntry != nil && feedbackEntry == deletionUndo.last
    }
    var undoActionName: String {
        guard let entry = deletionUndo.last else { return "Undo" }
        switch entry {
        case .task: return "Undo Delete Task"
        case .milestone: return "Undo Delete Milestone"
        case .goalEntry: return "Undo Delete Entry"
        case .move, .milestoneOrder: return "Undo Move"
        }
    }
    var unavailable: Bool { needsRefresh || timer.failure != nil }
    var featured: TodoItem? {
        if let id = timer.runningTaskID { return items.first { $0.id == id } }
        return inProgress.first
    }
    private(set) var inProgress: [TodoItem] = []
    private(set) var todo: [TodoItem] = []
    private(set) var active: [TodoItem] = []
    private(set) var completed: [TodoItem] = []
    private var relevantCandidates: [TodoItem] = []
    private var totals: [UUID: Int64] = [:]
    @ObservationIgnored private var settledSessions: [WorkSession] = []
    private var tasksWithFinishedSessions: Set<UUID> = []
    var relevant: [TodoItem] {
        let featuredID = featured?.id
        return Array(relevantCandidates.lazy.filter { $0.id != featuredID }.prefix(5))
    }
    func total(_ id: UUID) -> Int64 {
        let saved = totals[id] ?? 0
        guard timer.runningTaskID == id, let running = timer.running else { return saved }
        let sum = saved.addingReportingOverflow(max(running.accumulatedMilliseconds, timer.elapsedMilliseconds))
        return sum.overflow ? Int64.max : sum.partialValue
    }
    func showsCurrentSession(for id: UUID) -> Bool {
        timer.runningTaskID == id && tasksWithFinishedSessions.contains(id)
    }
    private(set) var items: [TodoItem] = []
    private(set) var errorMessage: String?
    private(set) var needsRefresh = false

    var menuBarStatus: MenuBarStatus {
        MenuBarStatus(activeCount: unavailable ? nil : items.reduce(0) { $0 + ($1.isCompleted ? 0 : 1) })
    }

    /// Observation notifies on every assignment, so unchanged values are left alone:
    /// otherwise each refresh would redraw every list that reads them.
    private func assign<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<TaskStore, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    private func publish(_ snapshot: TaskSnapshot) {
        let previousGroups = [inProgress, todo, completed]
        assign(\.items, snapshot.tasks.filter { $0.deletedAt == nil })
        assign(\.deleted, snapshot.tasks.filter { $0.deletedAt != nil })
        // Cached totals leave out the open session; `total` and `goalTotal` add it live.
        let openID = timer.running?.id
        let settled = snapshot.sessions.filter { $0.id != openID }
        if settled != settledSessions || milestones != snapshot.milestones {
            assign(\.goalProgress, GoalProgressService(milestones: snapshot.milestones, sessions: settled))
        }
        settledSessions = settled
        if sessions != snapshot.sessions { activity = ActivitySummary(sessions: snapshot.sessions) }
        let types = Dictionary(uniqueKeysWithValues: snapshot.tasks.compactMap { task in task.taskType.map { (task.id, $0) } })
        if types != activityTypes { activityTypes = types }
        assign(\.goals, snapshot.goals)
        assign(\.milestones, snapshot.milestones)
        assign(\.goalEntries, Dictionary(grouping: snapshot.goalEntries, by: \.goalID))
        assign(\.sessions, snapshot.sessions)
        assign(\.series, snapshot.series)
        let active = items.filter { !$0.isCompleted }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }
        assign(\.active, active)
        assign(\.completed, items.filter(\.isCompleted).sorted(by: TodoItem.listOrdered))
        assign(\.inProgress, items.filter { $0.status == .inProgress }.sorted(by: TodoItem.listOrdered))
        assign(\.todo, active.filter { $0.status == .todo }.sorted(by: TodoItem.listOrdered))
        assign(\.relevantCandidates, (inProgress + todo).sorted(by: TodoItem.listOrdered))
        if previousGroups != [inProgress, todo, completed] { rebuildDays() }
        var totals: [UUID: Int64] = [:]
        for session in settled { totals[session.taskID, default: 0] += session.accumulatedMilliseconds }
        assign(\.totals, totals)
        let finished = Set(snapshot.sessions.filter { $0.endedAt != nil }.map(\.taskID))
        assign(\.tasksWithFinishedSessions, finished)
    }

    /// A timer checkpoint changes only the open session, so it skips the full reload.
    private func checkpointed() {
        guard !needsRefresh, let running = timer.running,
              let index = sessions.firstIndex(where: { $0.id == running.id }) else {
            refresh(preserveSaveError: true); return
        }
        var updated = sessions
        updated[index] = running
        sessions = updated
        activity = ActivitySummary(sessions: updated)
    }

    init(service: TaskService, timer: TimerCoordinator? = nil, goalService: GoalService? = nil,
         deletionFeedbackDuration: Duration = .seconds(8)) {
        self.service = service
        self.planningService = PlanningService(repository: service.repository)
        self.goalService = goalService ?? GoalService(repository: service.repository)
        self.timer = timer ?? TimerCoordinator(repository: service.repository)
        self.deletionFeedbackDuration = deletionFeedbackDuration
        self.timer.onCommit = { [weak self] in self?.checkpointed() }
        do { try self.timer.recover() } catch { errorMessage = error.localizedDescription; needsRefresh = true; return }
        refresh()
    }

    private func refresh(preserveSaveError: Bool = false) {
        do {
            let snapshot = try service.repository.snapshot()
            try snapshot.validate()
            publish(snapshot)
            if needsRefresh || !preserveSaveError { errorMessage = nil }
            needsRefresh = false
        } catch {
            needsRefresh = true
            errorMessage = "Could not load tasks. \(error.localizedDescription)"
        }
    }

    func reload() {
        do {
            if timer.failure != nil { try timer.recover() }
            refresh()
            if !unavailable { calendarChanged() }
        } catch { errorMessage = error.localizedDescription; needsRefresh = true }
    }

    @discardableResult func create(title: String, goalID: UUID? = nil, calendar: Calendar = LocalDay.calendar()) -> Bool {
        addTask(title: title, goalID: goalID, calendar: calendar) != nil
    }
    /// Creates a task planned for `day`, or its creation day, and returns its identifier once committed.
    @discardableResult func addTask(title: String, goalID: UUID? = nil, type: TaskType? = nil, day: LocalDay? = nil, weekdays: [Int] = [],
                                    calendar: Calendar = LocalDay.calendar()) -> UUID? {
        var id: UUID?
        let saved = mutate {
            let created = try service.create(title: title, goalID: goalID, type: type, day: day, weekdays: weekdays, calendar: calendar)
            id = created.id
            if LocalDay(created.createdAt, calendar: calendar) != today || groupingCalendar.timeZone != calendar.timeZone {
                groupingDate = created.createdAt
                groupingCalendar = calendar
                calendarRevision += 1
            }
        }
        return saved ? id : nil
    }
    @discardableResult func setType(taskID: UUID, type: TaskType?) -> Bool {
        mutate { try service.setType(taskID: taskID, type: type) }
    }
    @discardableResult func planToday(_ id: UUID) -> Bool {
        mutate { try planningService.assign(id, day: today) }
    }
    @discardableResult func removeFromPlan(_ id: UUID) -> Bool {
        mutate { try planningService.assign(id, day: nil) }
    }
    @discardableResult func moveInPlan(_ id: UUID, to day: LocalDay, before anchor: UUID? = nil) -> Bool {
        mutate { try planningService.move(id, to: day, before: anchor) }
    }
    @discardableResult func reorderPlan(on day: LocalDay, ids: [UUID]) -> Bool {
        mutate { try planningService.reorder(day: day, ids: ids) }
    }
    /// Commits a drag-and-drop move and records its inverse for Undo.
    @discardableResult func drop(_ action: TaskDropAction) -> Bool {
        guard !unavailable, let before = items.first(where: { $0.id == action.id }) else { return false }
        let orders = Dictionary(items.map { ($0.id, $0.listOrder) }, uniquingKeysWith: { first, _ in first })
        let planAnchor: UUID? = before.plannedDay.flatMap { day in
            let ids = dailyPlan.days[day]?.unfinished.map(\.id) ?? []
            return ids.firstIndex(of: before.id).flatMap { ids.indices.contains($0 + 1) ? ids[$0 + 1] : nil }
        }
        guard mutate({ try timer.applyDrop(action) }) else { return false }
        guard !unavailable, let after = items.first(where: { $0.id == action.id }) else { return true }
        var inverse = TaskDropAction(id: action.id)
        if before.plannedDay != after.plannedDay || before.planOrder != after.planOrder {
            inverse.plan = before.plannedDay.map { .day($0, before: planAnchor) } ?? .unplan
        }
        if before.status != after.status { inverse.status = before.status }
        for item in items {
            if let old = orders[item.id], old != item.listOrder { inverse.restoredListOrders[item.id] = old }
        }
        if inverse != TaskDropAction(id: action.id) { deletionUndo.append(.move(inverse)) }
        return true
    }
    @discardableResult func rename(id: UUID, title: String) -> Bool { mutate { try service.rename(id: id, title: title) } }
    @discardableResult func setCompleted(id: UUID, isCompleted: Bool) -> Bool {
        mutate { try timer.setStatus(id: id, status: isCompleted ? .completed : .todo) }
    }
    @discardableResult func delete(id: UUID, disposition: RecurringDeletion = .stop) -> Bool {
        let title = items.first { $0.id == id }?.title ?? "Task"
        var ticket: (RecurrenceSeries, UUID)?
        let saved = mutate {
            ticket = try timer.delete(id: id, disposition: disposition)
        }
        if let ticket { deletionSeries[id] = ticket }
        if saved {
            let entry = DeletedEntry.task(id)
            deletedIDs.append(id); deletionUndo.append(entry)
            showDeletionFeedback("Deleted “\(title)”", entry: entry)
        }
        return saved
    }
    @discardableResult func start(_ id: UUID) -> Bool {
        mutate { try timer.start(taskID: id) }
    }
    @discardableResult func pause(_ reason: SessionEndReason = .paused) -> Bool {
        mutate { try timer.pause(reason: reason) }
    }
    /// Nil when nothing was running or the pause could not be saved.
    func pauseIdle(lastInputAt: Date) -> IdleTrim? {
        var trim: IdleTrim?
        return mutate { trim = try timer.pauseIdle(lastInputAt: lastInputAt) } ? trim : nil
    }
    @discardableResult func restoreIdle(_ trim: IdleTrim) -> Bool { mutate { try timer.restoreIdle(trim) } }
    @discardableResult func setStatus(_ id: UUID, _ status: TaskStatus) -> Bool { mutate { try timer.setStatus(id: id, status: status) } }
    @discardableResult func restore(_ id: UUID, undo: Bool = false) -> Bool {
        var independent = false
        var restoredTitle: String?
        let result = mutate {
            var snapshot = try service.repository.snapshot()
            guard let index = snapshot.tasks.firstIndex(where: { $0.id == id }) else { throw TaskError.notFound }
            guard snapshot.tasks[index].deletedAt != nil else { return }
            if undo, let ticket = deletionSeries[id],
               let s = snapshot.series.firstIndex(where: { $0.id == ticket.before.id && $0.revision == ticket.after }) {
                snapshot.series[s] = ticket.before
            } else {
                independent = snapshot.tasks[index].seriesID != nil
                snapshot.detachTask(at: index)
            }
            snapshot.tasks[index].deletedAt = nil
            snapshot.tasks[index].updatedAt = Date()
            try service.repository.commit(snapshot)
            restoredTitle = snapshot.tasks[index].title
        }
        if result {
            removeTaskUndo(id); deletionSeries[id] = nil
            if let restoredTitle {
                if independent { showDeletionFeedback("Restored “\(restoredTitle)” independently of its recurring series.") }
                else if undo { showDeletionFeedback("Restored “\(restoredTitle)”") }
            }
        }
        return result
    }
    private func removeTaskUndo(_ id: UUID) {
        deletedIDs.removeAll { $0 == id }
        deletionUndo.removeAll { if case .task(let value) = $0 { return value == id }; return false }
        if feedbackEntry == .task(id) { dismissDeletionFeedback() }
    }
    func undoDelete() {
        guard let entry = deletionUndo.last else { return }
        switch entry {
        case .task(let id):
            restore(id, undo: true)
        case .milestone(let value):
            if mutate({ try goalService.restoreMilestone(value) }) {
                deletionUndo.removeLast()
                showDeletionFeedback("Restored “\(value.title)”")
            }
        case .goalEntry(let value):
            if mutate({ try goalService.restoreEntry(value) }) {
                deletionUndo.removeLast()
                showDeletionFeedback("Restored the entry of \(value.day.formatted)")
            }
        case .move(let inverse):
            deletionUndo.removeLast()
            _ = mutate { try timer.applyDrop(inverse) }
        case .milestoneOrder(let goalID, let ids):
            deletionUndo.removeLast()
            _ = mutate { try goalService.reorder(goalID: goalID, ids: ids) }
        }
    }

    func dismissDeletionFeedback() {
        feedbackExpiry?.cancel()
        feedbackExpiry = nil
        feedbackEntry = nil
        deletionFeedback = nil
    }

    private func showDeletionFeedback(_ message: String, entry: DeletedEntry? = nil) {
        feedbackExpiry?.cancel()
        let feedback = DeletionFeedback(message: message)
        feedbackEntry = entry
        deletionFeedback = feedback
        feedbackExpiry = Task { [weak self, deletionFeedbackDuration] in
            do { try await Task.sleep(for: deletionFeedbackDuration) }
            catch { return }
            guard self?.deletionFeedback?.id == feedback.id else { return }
            self?.dismissDeletionFeedback()
        }
    }
    @discardableResult func permanentlyDelete(_ id: UUID) -> Bool {
        guard deleted.contains(where: { $0.id == id }) else { return false }
        let result = mutate { try service.repository.delete(id: id) }
        if result { removeTaskUndo(id); deletionSeries[id] = nil }
        return result
    }
    func sessionForEditing(taskID: UUID, sessionID: UUID) -> SessionEditingSnapshot? {
        guard !unavailable else { return nil }
        do {
            let snapshot = try timer.sessionForEditing(taskID: taskID, sessionID: sessionID)
            return unavailable ? nil : snapshot
        } catch {
            errorMessage = "Could not open the time editor. \(error.localizedDescription)"
            return nil
        }
    }
    @discardableResult func addSession(taskID: UUID, date: Date, milliseconds: Int64) -> Bool {
        mutate { try timer.addSession(taskID: taskID, date: date, milliseconds: milliseconds) }
    }
    @discardableResult func editSession(_ snapshot: SessionEditingSnapshot, correction: SessionCorrection) -> Bool {
        mutate {
            try timer.correctSession(taskID: snapshot.session.taskID, sessionID: snapshot.session.id,
                                     correction: correction, baseline: snapshot)
        }
    }
    @discardableResult func deleteSession(taskID: UUID, sessionID: UUID) -> Bool {
        mutate { try timer.deleteSession(taskID: taskID, sessionID: sessionID) }
    }

    /// Saves time the person confirmed. Nil when nothing was saved.
    func saveDetected(taskID: UUID, stretches: [DetectedStretch]) -> [UUID]? {
        var ids: [UUID] = []
        return mutate { ids = try timer.addDetected(taskID: taskID, stretches: stretches) } ? ids : nil
    }
    @discardableResult func removeDetected(_ ids: [UUID]) -> Bool { ids.isEmpty || mutate { try timer.removeDetected(ids) } }

    func currentSeries(for item: TodoItem) -> RecurrenceSeries? {
        series.first { $0.id == item.seriesID && $0.enabled && $0.currentTaskID == item.id }
    }
    /// The day of a series' next task: already scheduled once its current task is done,
    /// otherwise the day that follows if that task is done on time.
    func nextDay(of series: RecurrenceSeries, today: LocalDay, calendar: Calendar) -> LocalDay? {
        guard series.enabled else { return nil }
        if let day = series.pendingDay { return day }
        guard let current = items.first(where: { $0.id == series.currentTaskID }) else { return nil }
        return try? current.occurrenceDay(today: today).next(weekdays: series.weekdays, calendar: calendar)
    }
    /// Applies an edit in one save.
    @discardableResult func updateTask(_ id: UUID, _ edit: TaskEdit) -> Bool { mutate { try timer.updateTask(id: id, edit: edit) } }
    @discardableResult func updateGoal(_ id: UUID, _ edit: GoalService.Edit) -> Bool { mutate { try goalService.update(id, edit) } }
    @discardableResult func setRepeat(_ id: UUID, weekdays: [Int]) -> Bool {
        mutate { try timer.setRepeat(taskID: id, weekdays: weekdays) }
    }
    @discardableResult func changeSeries(_ id: UUID, weekdays: [Int]?) -> Bool {
        mutate { try timer.changeSeries(id: id, weekdays: weekdays) }
    }
    func calendarChanged(now: Date = Date(), calendar: Calendar = LocalDay.calendar()) {
        calendarRevision += 1
        groupingDate = now; groupingCalendar = calendar; rebuildDays()
        if !unavailable { _ = mutate { try timer.reconcileRecurrence() } }
    }
    private func rebuildDays() {
        dailyPlan = DailyPlan(tasks: items, day: today)
        dayGroups = TaskDayGroup.make(inProgress: inProgress, todo: todo, completed: completed,
                                     now: groupingDate, calendar: groupingCalendar)
    }

    @discardableResult func saveGoal(id: UUID?, title: String, criteria: String, targetDay: LocalDay?, measurement: GoalService.Measurement? = nil, taskAmounts: [UUID: Int] = [:]) -> UUID? {
        var result: UUID?
        let saved = mutate { result = try goalService.save(id: id, title: title, criteria: criteria, targetDay: targetDay, measurement: measurement, taskAmounts: taskAmounts) }
        return saved ? result : nil
    }
    /// Creates a goal and its milestones in one commit, so a failure leaves nothing behind.
    @discardableResult func createGoal(title: String, criteria: String, targetDay: LocalDay?, milestones: [String]) -> UUID? {
        var result: UUID?
        let saved = mutate { result = try goalService.create(title: title, criteria: criteria, targetDay: targetDay, milestones: milestones) }
        return saved ? result : nil
    }
    /// Appends milestones to a goal in one commit.
    @discardableResult func addMilestones(goalID: UUID, titles: [String]) -> Bool {
        mutate { try goalService.addMilestones(goalID: goalID, titles: titles) }
    }
    @discardableResult func goalTransition(_ id: UUID, _ action: GoalService.Lifecycle) -> Bool {
        mutate { try goalService.transition(id, action) }
    }
    @discardableResult func saveMilestone(goalID: UUID, id: UUID?, title: String) -> Bool {
        mutate { try goalService.saveMilestone(goalID: goalID, id: id, title: title) }
    }
    @discardableResult func completeMilestone(_ id: UUID, completed: Bool) -> Bool {
        mutate { try goalService.completeMilestone(id, completed: completed) }
    }
    @discardableResult func reorderMilestones(goalID: UUID, ids: [UUID], undoable: Bool = false) -> Bool {
        let previous = milestones(for: goalID).map(\.id)
        let saved = mutate { try goalService.reorder(goalID: goalID, ids: ids) }
        if saved, undoable, previous != ids { deletionUndo.append(.milestoneOrder(goalID, previous)) }
        return saved
    }
    @discardableResult func deleteMilestone(_ id: UUID) -> Bool {
        var deleted: Milestone?
        let saved = mutate { deleted = try goalService.deleteMilestone(id) }
        if saved, let deleted {
            let entry = DeletedEntry.milestone(deleted)
            deletionUndo.append(entry)
            showDeletionFeedback("Deleted “\(deleted.title)”", entry: entry)
        }
        return saved
    }
    /// The current state of a number goal or habit; nil for a milestone goal.
    func measureProgress(_ goal: Goal) -> MeasureProgress? {
        MeasureProgress(goal: goal, entries: goalEntries[goal.id] ?? [], today: today, firstWeekday: Calendar.current.firstWeekday)
    }
    @discardableResult func addGoalEntry(_ goalID: UUID, amount: Int, day: LocalDay? = nil) -> Bool {
        mutate { try goalService.addEntry(goalID: goalID, amount: amount, day: day) }
    }
    @discardableResult func editGoalEntry(_ id: UUID, amount: Int, day: LocalDay) -> Bool {
        mutate { try goalService.editEntry(id, amount: amount, day: day) }
    }
    @discardableResult func deleteGoalEntry(_ id: UUID) -> Bool {
        var deleted: GoalEntry?
        let saved = mutate { deleted = try goalService.deleteEntry(id) }
        if saved, let deleted {
            let entry = DeletedEntry.goalEntry(deleted)
            deletionUndo.append(entry)
            showDeletionFeedback("Deleted the entry of \(deleted.day.formatted)", entry: entry)
        }
        return saved
    }
    @discardableResult func setHabit(_ goalID: UUID, done: Bool, day: LocalDay? = nil) -> Bool {
        mutate { try goalService.setHabit(goalID: goalID, done: done, day: day) }
    }
    @discardableResult func convertGoal(_ goalID: UUID, details: GoalService.Details? = nil, target: Int, unit: String, period: GoalMeasure.Period, weekdays: [Int], done: Int, taskAmounts: [UUID: Int] = [:]) -> Bool {
        mutate {
            try goalService.convert(goalID: goalID, details: details, target: target, unit: unit, period: period, weekdays: weekdays, done: done, taskAmounts: taskAmounts)
        }
    }
    /// Links a task to a goal together with what completing it adds.
    @discardableResult func setGoal(taskID: UUID, goalID: UUID?, amount: Int?) -> Bool {
        mutate { try timer.setGoal(taskID: taskID, goalID: goalID, amount: amount) }
    }
    @discardableResult func assignGoal(taskID: UUID, goalID: UUID?) -> Bool {
        mutate { try timer.assignGoal(taskID: taskID, goalID: goalID) }
    }
    @discardableResult func setAppearance(taskID: UUID, appearance: TaskAppearance?) -> Bool {
        mutate { try timer.setAppearance(taskID: taskID, appearance: appearance) }
    }
    func dismissError() { if !needsRefresh { errorMessage = nil } }

    private func mutate(_ action: () throws -> Void) -> Bool {
        guard !unavailable else { return false }
        let previousStructure = structure
        let previousPlan = planStructure
        let previousGoals = goalStructure
        do { try action() } catch {
            errorMessage = "Could not save the change. \(error.localizedDescription)"
            return false
        }
        do {
            let snapshot = try service.repository.snapshot()
            try snapshot.validate()
            publish(snapshot)
            if structure != previousStructure || goalStructure != previousGoals || planStructure != previousPlan { structureRevision += 1 }
            errorMessage = nil
        } catch {
            needsRefresh = true
            errorMessage = "Your change was saved, but the list could not refresh. Retry loading; do not submit it again. \(error.localizedDescription)"
        }
        // True means committed, even when a subsequent refresh failed.
        return true
    }
}
