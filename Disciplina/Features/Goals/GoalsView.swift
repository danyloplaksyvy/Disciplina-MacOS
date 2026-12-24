import SwiftUI

struct DeletionNoticeView: View {
    let store: TaskStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            if let feedback = store.deletionFeedback {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.uturn.backward.circle").accessibilityHidden(true)
                    Text(feedback.message).font(.callout).lineLimit(2).help(feedback.message)
                    Spacer(minLength: 4)
                    if store.canUndoFeedback { Button("Undo") { store.undoDelete() }.help(store.undoActionName) }
                    Button(action: store.dismissDeletionFeedback) { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss deletion feedback")
                }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("deletion-action-bar")
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.deletionFeedback != nil)
    }
}

private struct GoalEditorRequest: Identifiable { let id = UUID(); var goal: Goal?; var asNumber = false }
private struct MilestoneEditorRequest: Identifiable { let id = UUID(); var milestone: Milestone? }

struct GoalsView: View {
    let store: TaskStore
    let route: MainRoute
    private var selectedGoal: UUID? { get { route.goalID } nonmutating set { route.goalID = newValue } }
    private var selectedTask: UUID? { get { route.goalTaskID } nonmutating set { route.goalTaskID = newValue } }
    @State private var showArchived = false
    @State private var editor: GoalEditorRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if selectedGoal != nil {
                    Button { if selectedTask != nil { selectedTask = nil } else { selectedGoal = nil } } label: {
                        Label(selectedTask == nil ? "Goals" : "Goal details", systemImage: "chevron.left")
                    }.accessibilityIdentifier("goals-back")
                }
                Text(selectedGoal == nil ? "Goals" : "Goal details").font(.largeTitle.bold())
                Spacer()
                Button("New Goal") { editor = GoalEditorRequest() }.disabled(store.unavailable)
            }
            StoreErrorView(store: store)
            if let id = selectedGoal, let goal = store.goals.first(where: { $0.id == id }) {
                if let taskID = selectedTask, let task = store.items.first(where: { $0.id == taskID }) {
                    TaskDetailsView(item: task, store: store, close: { selectedTask = nil }).id(taskID)
                } else {
                    GoalDetailView(goal: goal, store: store, edit: { editor = GoalEditorRequest(goal: goal, asNumber: $0) }, openTask: { selectedTask = $0 }).id(id)
                }
            } else if store.goals.isEmpty {
                ContentUnavailableView {
                    Label("No goals yet", systemImage: "target")
                } description: {
                    Text("Create a goal to connect your tasks with something you want to achieve.")
                } actions: {
                    Button("Create Goal") { editor = GoalEditorRequest() }.disabled(store.unavailable)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    goalSection(.active)
                    goalSection(.achieved)
                    Section {
                        if showArchived { goalRows(.archived) }
                    } header: {
                        Button { showArchived.toggle() } label: {
                            Label("Archived Goals · \(store.goals(in: .archived).count)", systemImage: showArchived ? "chevron.down" : "chevron.right")
                        }.buttonStyle(.plain)
                    }
                }.accessibilityIdentifier("goals-list")
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.structureRevision)
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tint(Theme.accent)
            .sheet(item: $editor) { request in
                GoalEditorView(store: store, goal: request.goal, asNumber: request.asNumber) { selectedGoal = $0; selectedTask = nil }
            }
            #if DEBUG || SEARCH_PROFILING
            .onReceive(NotificationCenter.default.publisher(for: .benchmarkOpenGoal)) { _ in
                let running = store.items.first { $0.id == store.timer.runningTaskID }
                selectedGoal = running?.goalID ?? store.goals.first?.id
                selectedTask = nil
            }
            #endif
    }
    @ViewBuilder private func goalSection(_ status: GoalStatus) -> some View {
        if !store.goals(in: status).isEmpty { Section(status.title) { goalRows(status) } }
    }
    private func goalRows(_ status: GoalStatus) -> some View {
        ForEach(store.goals(in: status)) { goal in
            Button { selectedGoal = goal.id; selectedTask = nil } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(goal.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                        if let day = goal.targetDay { Text("Target: \(day.formatted)").font(.caption).foregroundStyle(.secondary) }
                        GoalProgressView(goal: goal, store: store)
                    }
                    Spacer(minLength: 24)
                    LiveText { [store, goalID = goal.id] in store.unavailable ? "—" : DurationText.concise(store.goalTotal(goalID)) }.monospacedDigit()
                    Image(systemName: "chevron.right")
                }.padding(.vertical, 6).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open goal \(goal.title)").help(goal.title)
        }
    }
}

struct GoalDetailView: View {
    let goal: Goal
    let store: TaskStore
    /// Opens the editor; `true` starts it on measuring by a number.
    let edit: (Bool) -> Void
    let openTask: (UUID) -> Void
    @State private var milestoneEditor: MilestoneEditorRequest?
    @State private var linking = false
    @State private var confirmAchieve = false
    @State private var drag = ReorderDragController()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var milestones: [Milestone] { store.milestones(for: goal.id) }
    private var milestoneZone: DropZone { .milestones(goal.id) }
    private var draggingTask: Bool { drag.source.map { id in store.items.contains { $0.id == id.id } } ?? false }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                Divider()
                if goal.measure != nil { MeasuredProgressSection(goal: goal, store: store) } else { VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Milestones").font(.title3.bold()); Spacer()
                        Button("Measure by Number…") { edit(true) }.disabled(store.unavailable).help("Count an amount instead of milestones")
                        Button("Add Milestone") { milestoneEditor = MilestoneEditorRequest() }.disabled(store.unavailable)
                    }
                    GoalProgressView(goal: goal, store: store)
                    VStack(spacing: 2) {
                        dropZoneRows(milestones, zone: milestoneZone, controller: drag) { milestone in
                            VStack(spacing: 2) {
                                milestoneRow(milestone)
                                if milestone.id != milestones.last?.id { Divider().accessibilityHidden(true) }
                            }.dropRow(milestone.id, zone: milestoneZone, controller: drag)
                        }
                    }
                } }
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Related Tasks").font(.title3.bold()); Spacer()
                        Button("Link Existing Task…") { linking = true }.disabled(store.unavailable)
                    }
                    TaskInputView(store: store, focusToken: 0, goalID: goal.id)
                    relatedGroup("In Progress", .inProgress, store.inProgress)
                    relatedGroup("To Do", .todo, store.todo)
                    relatedGroup("Completed", .completed, store.completed)
                    emptyGroupTargets
                    if !store.items.contains(where: { $0.goalID == goal.id }) { Text("No linked tasks yet.").foregroundStyle(.secondary) }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recorded Work").font(.title3.bold())
                    LiveText { [store, goalID = goal.id] in store.unavailable ? "—" : DurationText.precise(store.goalTotal(goalID)) }
                        .font(.title.monospacedDigit()).accessibilityIdentifier("goal-total")
                    if !store.unavailable, store.timer.runningGoalID == goal.id { Label("Running", systemImage: "play.fill").foregroundStyle(Theme.accent) }
                    Text("Time from sessions attributed to this goal when recorded. Older unassigned sessions and time recorded for other goals are excluded.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.structureRevision)
        }.accessibilityIdentifier("goal-details")
            .onAppear(perform: configureDrag)
            .onChange(of: goal.id) { _, _ in drag.reset(); configureDrag() }
            .onChange(of: reduceMotion, initial: true) { _, value in drag.reduceMotion = value }
            .onChange(of: store.structureRevision) { _, _ in
                if let id = drag.source?.id, !store.items.contains(where: { $0.id == id }), !store.milestones.contains(where: { $0.id == id }) { drag.reset() }
            }
            .dragOverlay(drag) { id in
                if let task = store.items.first(where: { $0.id == id }) {
                    TaskRowView(item: task, store: store).padding(.horizontal, 8).allowsHitTesting(false)
                } else if let milestone = store.milestones.first(where: { $0.id == id }) {
                    milestonePreview(milestone)
                }
            }
            .sheet(item: $milestoneEditor) { request in MilestoneEditorView(store: store, goalID: goal.id, milestone: request.milestone) }
            .sheet(isPresented: $linking) { LinkTaskView(store: store, goalID: goal.id) }
            .alert("Mark goal achieved?", isPresented: $confirmAchieve) {
                Button("Cancel", role: .cancel) {}
                Button("Mark Achieved") { store.goalTransition(goal.id, .achieve) }
            } message: { Text("Unfinished milestones and tasks will remain unchanged. Any running timer will continue.") }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(goal.title).font(.title).textSelection(.enabled)
            Text(goal.status.title).font(.headline).foregroundStyle(Theme.accent)
            Text(goal.successCriteria).textSelection(.enabled)
            if let day = goal.targetDay { Text("Target: \(day.formatted)").font(.callout) }
            if goal.weekdays != ActiveDays.everyDay {
                Text("Active days: \(WeekdayPicker.order.filter(goal.weekdays.contains).map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", "))").font(.callout)
            }
            if let minutes = goal.weeklyMinutes { Text("Weekly time: \(DurationText.concise(Int64(minutes) * 60_000))").font(.callout) }
            HStack {
                Button("Edit Goal") { edit(false) }
                switch goal.status {
                case .active:
                    Button("Mark Achieved") {
                        if goal.measure == nil, milestones.contains(where: { !$0.isCompleted }) { confirmAchieve = true }
                        else { store.goalTransition(goal.id, .achieve) }
                    }
                case .achieved: Button("Reopen Goal") { store.goalTransition(goal.id, .reopen) }
                case .archived: Button("Restore Goal") { store.goalTransition(goal.id, .restore) }
                }
                if goal.status != .archived { Button("Archive Goal") { store.goalTransition(goal.id, .archive) } }
            }.disabled(store.unavailable)
        }
    }
    private func milestoneRow(_ item: Milestone) -> some View {
        HStack {
            Button { store.completeMilestone(item.id, completed: !item.isCompleted) } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
            }.buttonStyle(.plain).accessibilityLabel("\(item.isCompleted ? "Reopen" : "Complete") milestone \(item.title)")
            Text(item.title).strikethrough(item.isCompleted).foregroundStyle(item.isCompleted ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay { DragSource(id: item.id, zone: milestoneZone, controller: drag, enabled: !store.unavailable).accessibilityHidden(true) }
            Menu {
                Button("Rename") { milestoneEditor = MilestoneEditorRequest(milestone: item) }
                Button("Move Up") { move(item, by: -1) }.disabled(item.sortOrder == 0)
                Button("Move Down") { move(item, by: 1) }.disabled(item.sortOrder == milestones.count - 1)
                Button("Delete Milestone", role: .destructive) {
                    if store.deleteMilestone(item.id) { NSApp.keyWindow?.makeFirstResponder(nil) }
                }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Actions for milestone \(item.title)")
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).help("Drag to reorder")
                .overlay { DragSource(id: item.id, zone: milestoneZone, controller: drag, enabled: !store.unavailable).accessibilityHidden(true) }
        }.padding(.vertical, 6).contentShape(Rectangle()).disabled(store.unavailable)
    }
    private func milestonePreview(_ item: Milestone) -> some View {
        HStack {
            Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
            Text(item.title).strikethrough(item.isCompleted).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
        }.padding(.vertical, 6).padding(.horizontal, 8)
    }
    /// Milestones reorder among themselves; related tasks move between status groups.
    private func configureDrag() {
        let goalID = goal.id
        let context = {
            TaskDropContext(ids: { zone in
                guard case .goalTasks(goalID, let status) = zone else { return [] }
                let source = status == .inProgress ? store.inProgress : status == .todo ? store.todo : store.completed
                return source.filter { $0.goalID == goalID }.map(\.id)
            }, creationDay: { LocalDay($0.createdAt) })
        }
        drag.effectiveSlot = { source, slot in
            if store.milestones.contains(where: { $0.id == source.id }) { return slot.zone == .milestones(goalID) ? slot : nil }
            guard case .goalTasks(goalID, _) = slot.zone, let task = store.items.first(where: { $0.id == source.id }) else { return nil }
            return TaskDropPlanner.plan(task, slot: slot, context: context())?.slot
        }
        drag.perform = { source, slot in
            if store.milestones.contains(where: { $0.id == source.id }) {
                var ids = store.milestones(for: goalID).map(\.id).filter { $0 != source.id }
                ids.insert(source.id, at: slot.before.flatMap { ids.firstIndex(of: $0) } ?? ids.endIndex)
                return store.reorderMilestones(goalID: goalID, ids: ids, undoable: true)
            }
            guard let task = store.items.first(where: { $0.id == source.id }),
                  let plan = TaskDropPlanner.plan(task, slot: slot, context: context()) else { return false }
            return store.drop(plan.action)
        }
    }
    private func move(_ item: Milestone, by delta: Int) {
        var ids = milestones.map(\.id)
        guard let from = ids.firstIndex(of: item.id), ids.indices.contains(from + delta) else { return }
        ids.swapAt(from, from + delta); store.reorderMilestones(goalID: goal.id, ids: ids)
    }
    /// While a task is dragged, empty status groups appear as targets below the list, so nothing
    /// above the pointer moves when the drag starts.
    @ViewBuilder private var emptyGroupTargets: some View {
        if draggingTask {
            let statuses: [(String, TaskStatus, [TodoItem])] = [("In Progress", .inProgress, store.inProgress), ("To Do", .todo, store.todo), ("Completed", .completed, store.completed)]
            let empty = statuses.filter { entry in !entry.2.contains { $0.goalID == goal.id } }
            if !empty.isEmpty {
                HStack(spacing: 8) {
                    ForEach(empty, id: \.1) { title, status, _ in
                        let zone = DropZone.goalTasks(goal.id, status)
                        Text("Mark \(title)").font(.callout)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Theme.accent.opacity(drag.slot?.zone == zone ? 0.18 : 0.06), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            .dropAnchor(zone, controller: drag)
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    @ViewBuilder private func relatedGroup(_ title: String, _ status: TaskStatus, _ values: [TodoItem]) -> some View {
        let tasks = values.filter { $0.goalID == goal.id }
        let zone = DropZone.goalTasks(goal.id, status)
        if !tasks.isEmpty {
            Text(title).font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dropAnchor(zone, before: tasks.first?.id, controller: drag)
            dropZoneRows(tasks, zone: zone, controller: drag) { task in
                TaskRowView(item: task, store: store, details: { openTask(task.id) },
                            supportingText: { [store, goalID = goal.id] in
                                (task.goalAmount.flatMap { amount in goal.measure.map { "Adds \($0.amount(amount)) · " } } ?? "")
                                + "\(DurationText.concise(store.total(task.id))) task total · \(DurationText.concise(store.goalTotal(goalID, taskID: task.id))) to this goal"
                            },
                            drag: drag, dragZone: zone)
                    .dropRow(task.id, zone: zone, controller: drag)
            }
        }
    }
}
