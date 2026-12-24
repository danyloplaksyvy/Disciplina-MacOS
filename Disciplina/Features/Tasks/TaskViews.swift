import SwiftUI
import Observation

struct StoreErrorView: View {
    let store: TaskStore
    var body: some View {
        if let message = store.timer.failure ?? store.errorMessage {
            VStack(alignment: .leading) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                if store.unavailable { Button("Retry loading") { store.reload() } }
                else { Button("Dismiss") { store.dismissError() } }
            }.font(.callout).accessibilityIdentifier("store-error")
        }
    }
}

struct TaskInputView: View {
    let store: TaskStore
    let focusToken: Int
    var cancel: () -> Void = {}
    var goalID: UUID? = nil
    var created: (String) -> Void = { _ in }
    @State private var title = ""
    var body: some View {
        HStack {
            CaptureTextField(text: $title, placeholder: "Add a task for today…", focusToken: focusToken, submit: add, cancel: cancel).frame(height: 26)
            Button(action: add) { Image(systemName: "plus") }
                .help("Add task").accessibilityLabel("Add task")
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.unavailable)
        }
    }
    private func add() { if store.create(title: title, goalID: goalID) { let saved = title.trimmingCharacters(in: .whitespacesAndNewlines); title = ""; created(saved) } }
}

/// Text whose value is read in its own body, so a ticking timer redraws only this label.
/// Inside a `List`, a row that redraws makes SwiftUI re-diff every row; this leaf does not.
struct LiveText: View {
    var accessibilityPrefix: String? = nil
    let value: () -> String
    var body: some View {
        let text = value()
        if let accessibilityPrefix { Text(text).accessibilityLabel("\(accessibilityPrefix) \(text)") }
        else { Text(text) }
    }
}

struct TimerControls: View {
    let item: TodoItem
    let store: TaskStore
    var body: some View {
        if !item.isCompleted {
            if store.timer.runningTaskID == item.id {
                Button { store.pause() } label: { Label("Pause", systemImage: "pause.fill") }
                    .accessibilityLabel("Pause \(item.title)")
            } else {
                Button { store.start(item.id) } label: {
                    Label(item.status == .inProgress ? "Resume" : "Start", systemImage: "play.fill")
                }.accessibilityLabel("\(item.status == .inProgress ? "Resume" : "Start") \(item.title)")
            }
        }
    }
}

@MainActor @Observable final class TaskTitleDraft {
    private(set) var editID: UUID?
    var editing: Bool { editID != nil }
    var text = ""
    var error: String?

    func begin(_ title: String) {
        text = title
        error = nil
        editID = UUID()
    }

    func clear() {
        editID = nil
        text = ""
        error = nil
    }
}

private struct TaskTitleEditButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "pencil").padding(4).contentShape(Rectangle()) }
            .buttonStyle(.plain).help("Edit title").accessibilityLabel("Edit title for \(title)")
    }
}

private struct TaskTitleEditor: View {
    let taskID: UUID
    let store: TaskStore
    @Bindable var draft: TaskTitleDraft
    var finish: () -> Void = {}

    var body: some View {
        let editID = draft.editID
        let cancel = {
            guard let editID, draft.editID == editID else { return }
            draft.clear()
            finish()
        }
        let save = {
            guard let editID, draft.editID == editID else { return }
            saveTitle(finish: cancel)
        }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                CaptureTextField(text: $draft.text, placeholder: "Task title", identifier: "edit-task",
                                 accessibilityLabel: "Task title", focusToken: 0, submit: save, cancel: cancel)
                    .frame(minWidth: 100).frame(height: 26)
                Button("Save", action: save).buttonStyle(.borderless).disabled(store.unavailable)
                Button("Cancel", action: cancel).buttonStyle(.borderless)
            }
            if let error = draft.error {
                Text(error).font(.caption).foregroundStyle(.red).accessibilityIdentifier("task-title-error")
            }
        }
        .background(TitleEditorClickMonitor(cancel: cancel))
        .onDisappear(perform: cancel)
    }

    private func saveTitle(finish: () -> Void) {
        do {
            let title = try TaskService.validatedTitle(draft.text)
            draft.error = nil
            if store.rename(id: taskID, title: title) { finish() }
        } catch { draft.error = error.localizedDescription }
    }
}

private struct TitleEditorClickMonitor: NSViewRepresentable {
    let cancel: () -> Void

    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.cancel = cancel }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stopMonitoring() }

    final class Monitor: NSView {
        var cancel: (() -> Void)?
        private var monitor: Any?
        private var outsideButton: Int?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard let window else { return }
            let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                .leftMouseUp, .rightMouseUp, .otherMouseUp]
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                self?.observe(event)
                return event
            }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            outsideButton = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        }

        private func observe(_ event: NSEvent) {
            guard !isHiddenOrHasHiddenAncestor, let window, event.window === window else { return }
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                let inside = bounds.contains(convert(event.locationInWindow, from: nil))
                outsideButton = inside ? nil : event.buttonNumber
            case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                guard outsideButton == event.buttonNumber else { return }
                outsideButton = nil
                cancelAfterClick()
            default: break
            }
        }

        @objc private func windowResignedKey(_ notification: Notification) { cancelAfterClick() }

        private func cancelAfterClick() {
            // Let the clicked control finish its action before a row or editor changes size.
            guard let cancel else { return }
            DispatchQueue.main.async { cancel() }
        }
    }
}

/// A task row's selection background. Lists apply it with `listRowBackground` on the row's
/// outermost view; see `dropZoneListRows`.
struct TaskRowBackground: View {
    let selected: Bool
    let selectionFocused: Bool
    @Environment(\.controlActiveState) private var controlActiveState
    var body: some View {
        if selected {
            Color(nsColor: controlActiveState != .inactive && selectionFocused
                  ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor)
        } else {
            Color.clear
        }
    }
}

struct TaskRowView: View {
    let item: TodoItem
    let store: TaskStore
    var compact = false
    var selected = false
    var selectionFocused = true
    @Environment(\.controlActiveState) private var controlActiveState
    private var emphasized: Bool { controlActiveState != .inactive && selectionFocused }
    private var rowColor: Color {
        selected ? Color(nsColor: emphasized ? .alternateSelectedControlTextColor : .unemphasizedSelectedTextColor) : .primary
    }
    @State private var recurringDelete = false
    var details: () -> Void = {}
    /// Evaluated in the row's own body, so live durations redraw only this row.
    var supportingText: (() -> String)? = nil
    var compactEdit: (() -> Void)? = nil
    var drag: ReorderDragController? = nil
    var dragZone: DropZone? = nil
    var moveDates: [LocalDay] = []
    var moveToDate: ((LocalDay) -> Void)? = nil
    var moveUp: (() -> Void)? = nil
    var moveDown: (() -> Void)? = nil
    @State private var editor = TaskTitleDraft()
    var body: some View {
        HStack(spacing: 10) {
            Button { store.setCompleted(id: item.id, isCompleted: !item.isCompleted) } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle").font(.title3)
            }.buttonStyle(.plain)
                .accessibilityLabel("\(item.isCompleted ? "Reopen" : "Complete") \(item.title)")
                .accessibilityIdentifier("toggle-\(item.id)")
            if editor.editing {
                TaskTitleEditor(taskID: item.id, store: store, draft: editor)
            } else {
                if compact {
                    rowBody.padding(.vertical, 5)
                        .overlay {
                            if let drag, let dragZone {
                                DragSource(id: item.id, zone: dragZone, controller: drag, enabled: !store.unavailable)
                                    .accessibilityHidden(true)
                            }
                        }
                } else if let drag, let dragZone {
                    rowBody.padding(.vertical, 5)
                        .accessibilityAction(named: "Open details", details)
                        .overlay {
                            DragSource(id: item.id, zone: dragZone, controller: drag, enabled: !store.unavailable, click: details)
                                .accessibilityHidden(true)
                        }
                } else {
                    rowBody.padding(.vertical, 5).contentShape(Rectangle())
                        .onTapGesture(perform: details)
                        .accessibilityAction(named: "Open details", details)
                }
                TimerControls(item: item, store: store).fixedSize().tint(selected ? rowColor : Theme.accent)
                TaskTitleEditButton(title: item.title, action: editTitle)
                if !compact {
                    Menu { actions } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).fixedSize().tint(selected ? rowColor : Theme.accent).accessibilityLabel("Actions for \(item.title)")
                }
            }
        }.foregroundStyle(rowColor).disabled(store.unavailable)
            .confirmationDialog("Delete recurring task?", isPresented: $recurringDelete, titleVisibility: .visible) {
                Button("Skip this occurrence", role: .destructive) { delete(.skip) }
                Button("Stop repeating and delete", role: .destructive) { delete(.stop) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Skipping schedules the next occurrence after today. Stopping keeps earlier history and ends the series.") }
            .contextMenu { if !compact { actions } }
    }

    private var rowBody: some View {
        HStack(spacing: 10) {
            if let appearance = item.appearance, let symbol = appearance.symbol {
                Image(systemName: symbol).foregroundStyle(selected ? rowColor : appearance.color)
                    .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                    .accessibilityIdentifier("task-symbol-\(item.id)")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).strikethrough(item.isCompleted)
                    .foregroundStyle(selected ? rowColor : item.isCompleted ? Color.secondary : Color.primary)
                    .lineLimit(2).truncationMode(.tail).help(item.title)
                Group {
                    if compact {
                        LiveText(accessibilityPrefix: "Task total") { [store, id = item.id] in DurationText.precise(store.total(id)) }
                            .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("popover-task-total-\(item.id)")
                    } else {
                        HStack {
                            Label(store.timer.runningTaskID == item.id ? "Running" : item.status == .inProgress ? "Paused" : item.status.title,
                                  systemImage: store.timer.runningTaskID == item.id ? "play.fill" : item.status == .inProgress ? "pause" : "circle")
                            LiveText { [store, id = item.id] in DurationText.concise(store.total(id)) }.monospacedDigit()
                            if item.seriesID != nil { Image(systemName: "repeat").help("Recurring task") }
                        }.font(.caption).foregroundStyle(selected ? rowColor : Color.secondary)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("task-row-summary")
                    }
                }
                if let supportingText {
                    Text(supportingText()).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder private var actions: some View {
        Button("Open details", action: details)
        Button("Edit title", action: editTitle)
        PlanningActions(item: item, store: store)
        if let moveToDate {
            Menu("Move to") {
                ForEach(moveDates.filter { $0 != item.plannedDay }, id: \.self) { day in
                    Button(day == store.today ? "Today" : day == store.yesterday ? "Yesterday" : day.formatted) { moveToDate(day) }
                }
            }
        }
        if let moveUp { Button("Move Up", action: moveUp) }
        if let moveDown { Button("Move Down", action: moveDown) }
        Menu("Change status") {
            ForEach(TaskStatus.allCases, id: \.self) { status in
                Button(status.title) { store.setStatus(item.id, status) }
            }
        }
        Button("Delete", role: .destructive) {
            if !item.isCompleted, store.currentSeries(for: item) != nil { recurringDelete = true }
            else { delete(.stop) }
        }
    }
    private func delete(_ disposition: RecurringDeletion) {
        if store.delete(id: item.id, disposition: disposition) { NSApp.keyWindow?.makeFirstResponder(nil) }
    }
    private func editTitle() {
        if let compactEdit { compactEdit() }
        else { editor.begin(item.title) }
    }
}

struct TaskDetailsView: View {
    let item: TodoItem
    let store: TaskStore
    let close: () -> Void
    @State private var editor: SessionEditorRequest?
    @State private var deleting: UUID?
    @State private var repeatEditor = false
    @State private var goalEditor = false
    @State private var appearanceEditor = false
    @State private var titleDraft = TaskTitleDraft()

    private var isRunning: Bool { store.timer.runningTaskID == item.id }
    private var linkedSeries: RecurrenceSeries? { store.series.first { $0.id == item.seriesID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                timerSummary
                taskInformation
                workSessions
            }.padding(.vertical, 12).padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minWidth: 300).accessibilityIdentifier("task-details")
            .sheet(isPresented: $appearanceEditor) { AppearanceEditorView(item: item, store: store) }
            .sheet(isPresented: $goalEditor) { TaskGoalEditorView(store: store, task: item) }
            .sheet(isPresented: $repeatEditor) {
                RepeatEditorView(weekdays: store.currentSeries(for: item)?.weekdays ?? []) { days in store.setRepeat(item.id, weekdays: days) }
            }
            .sheet(item: $editor) { request in
                SessionEditorView(taskID: item.id, snapshot: request.snapshot, store: store)
            }
            .alert("Delete this work session?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Cancel", role: .cancel) { deleting = nil }
                Button("Delete session", role: .destructive) {
                    if let id = deleting { store.deleteSession(taskID: item.id, sessionID: id) }
                    deleting = nil
                }
            } message: {
                if deleting == store.timer.running?.id {
                    Text("This removes the time recorded in the current session and starts a fresh session for the task. This cannot be undone.")
                } else {
                    Text("Its recorded duration will be removed from the task and its attributed goal total. This cannot be undone.")
                }
            }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                if titleDraft.editing {
                    TaskTitleEditor(taskID: item.id, store: store, draft: titleDraft)
                } else {
                    if let appearance = item.appearance, let symbol = appearance.symbol {
                        Image(systemName: symbol).font(.title3)
                            .foregroundStyle(appearance.color).padding(6)
                            .background(appearance.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityHidden(true)
                    }
                    Text(item.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    TaskTitleEditButton(title: item.title) { titleDraft.begin(item.title) }.disabled(store.unavailable)
                }
                Button(action: close) { Image(systemName: "xmark").padding(4) }
                    .buttonStyle(.borderless).accessibilityLabel("Close details").help("Close details")
            }
            let status = isRunning ? "Running" : item.status == .inProgress ? "Paused" : item.status.title
            Label(status, systemImage: isRunning ? "play.fill" : item.isCompleted ? "checkmark.circle.fill" : item.status == .inProgress ? "pause.fill" : "circle")
                .font(.caption.weight(.medium)).foregroundStyle(isRunning ? Theme.accent : Color.secondary)
        }
    }

    private var timerSummary: some View {
        let total = store.unavailable ? "—" : DurationText.precise(store.total(item.id))
        return HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Total time").font(.caption.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(total).font(.title.monospacedDigit().weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityLabel("Total time \(total)").accessibilityIdentifier("task-details-total")
            }
            Spacer(minLength: 8)
            TimerControls(item: item, store: store).buttonStyle(.borderedProminent)
                .tint(Color(nsColor: Theme.primary)).fixedSize().disabled(store.unavailable)
        }.padding(12)
            .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var taskInformation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Task information").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                informationRow("Plan") {
                    Text(item.plannedDay?.formatted ?? "Unplanned")
                } actions: {
                    if !item.isCompleted, let date = item.plannedDay, date != store.today {
                        Menu {
                            PlanningActions(item: item, store: store)
                        } label: {
                            Image(systemName: "ellipsis").accessibilityLabel("Plan actions")
                        }.menuStyle(.borderlessButton).fixedSize().disabled(store.unavailable)
                    } else {
                        PlanningActions(item: item, store: store)
                    }
                }
                Divider()
                informationRow("Type") {
                    EmptyView()
                } actions: {
                    Picker("Task type", selection: Binding(get: { item.taskType }, set: { store.setType(taskID: item.id, type: $0) })) {
                        Text("Unclassified").tag(nil as TaskType?)
                        ForEach(TaskType.allCases, id: \.self) { type in Text(type.title).tag(Optional(type)) }
                    }.labelsHidden().pickerStyle(.menu).accessibilityLabel("Task type")
                        .accessibilityIdentifier("task-type").disabled(store.unavailable)
                }
                Divider()
                informationRow("Goal") {
                    let goal = goalTitle(item.goalID)
                    Text(goal).accessibilityLabel("Goal: \(goal)")
                } actions: {
                    Button("Change Goal…") { goalEditor = true }.disabled(store.unavailable)
                }
                if linkedSeries != nil || item.scheduledDay != nil || !item.isCompleted {
                    Divider()
                    informationRow("Repeat") {
                        VStack(alignment: .leading, spacing: 5) {
                            if let linked = linkedSeries {
                                Text(linked.scheduleDescription)
                                if !linked.enabled { Text("Repeating stopped").foregroundStyle(.secondary) }
                                else if linked.currentTaskID != item.id { Text("Historical occurrence").foregroundStyle(.secondary) }
                                else { Text("Current occurrence").foregroundStyle(.secondary) }
                                if let next = linked.pendingDay, linked.currentTaskID == item.id {
                                    Text("Next \(next.formatted)").foregroundStyle(.secondary)
                                }
                            } else { Text("Off") }
                            if let day = item.scheduledDay { Text("Scheduled for \(day.formatted)").foregroundStyle(.secondary) }
                        }
                    } actions: {
                        if !item.isCompleted { Button("Repeat…") { repeatEditor = true }.disabled(store.unavailable) }
                    }
                }
                Divider()
                informationRow("Appearance") {
                    if let appearance = item.appearance, let symbol = appearance.symbol {
                        Image(systemName: symbol).foregroundStyle(appearance.color)
                            .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                    } else { Text("Default") }
                } actions: {
                    Button("Appearance…") { appearanceEditor = true }.disabled(store.unavailable)
                }
                Divider()
                informationRow("Created") { Text(item.createdAt.formatted(date: .abbreviated, time: .shortened)) }
                if let date = item.completedAt {
                    Divider()
                    informationRow("Completed") { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                }
            }.padding(.horizontal, 10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func informationRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        informationRow(label, content: content) { EmptyView() }
    }

    private func informationRow<Content: View, Actions: View>(_ label: String, @ViewBuilder content: () -> Content,
                                                            @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
                .padding(.top, 2)
            content().font(.callout).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions().controlSize(.small).fixedSize()
        }.padding(.vertical, 7)
    }

    private var workSessions: some View {
        let sessions = store.sessions.filter { $0.taskID == item.id }.sorted {
            $0.startedAt == $1.startedAt ? $0.id.uuidString < $1.id.uuidString : $0.startedAt < $1.startedAt
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Work sessions").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Add time…") { openEditor(nil) }.disabled(store.unavailable)
            }
            if sessions.isEmpty {
                Text("No work sessions yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sessions) { session in
                        if session.id != sessions.first?.id { Divider() }
                        sessionRow(session)
                    }
                }.padding(.horizontal, 10)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func sessionRow(_ session: WorkSession) -> some View {
        let duration = session.id == store.timer.running?.id ? store.timer.elapsedMilliseconds : session.accumulatedMilliseconds
        let status = session.origin == .manual ? "Manually added" : session.endReason?.title ?? "Running"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.startedAt.formatted(date: .abbreviated, time: .omitted)).fontWeight(.medium)
                Spacer()
                Text(DurationText.precise(duration)).fontWeight(.semibold).monospacedDigit()
            }.font(.callout)
            HStack(alignment: .firstTextBaseline) {
                Text("Goal: \(goalTitle(session.goalIDAtStart))")
                Spacer(minLength: 6)
                Text(status)
            }.foregroundStyle(.secondary)
            HStack(spacing: 6) {
                DisclosureGroup("Session details") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(session.origin == .manual ? "Work date" : "Started") \(session.startedAt.formatted())")
                        if session.origin != .manual, let ended = session.endedAt { Text("Ended \(ended.formatted())") }
                        if let edited = session.durationEditedAt { Text("Duration edited \(edited.formatted())") }
                    }.foregroundStyle(.secondary).padding(.vertical, 4)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button { openEditor(session.id) } label: { Image(systemName: "pencil").padding(4) }
                    .buttonStyle(.borderless).help("Edit duration").accessibilityLabel("Edit duration")
                    .disabled(store.unavailable)
                Button(role: .destructive) { deleting = session.id } label: { Image(systemName: "trash").padding(4) }
                    .buttonStyle(.borderless).help("Delete session…").accessibilityLabel("Delete session…")
                    .disabled(store.unavailable)
            }
        }.font(.caption).padding(.vertical, 8)
    }

    private func goalTitle(_ id: UUID?) -> String {
        store.goals.first { $0.id == id }?.title ?? "Unassigned"
    }

    private func openEditor(_ id: UUID?) {
        if let id {
            guard let snapshot = store.sessionForEditing(taskID: item.id, sessionID: id) else { return }
            editor = SessionEditorRequest(snapshot: snapshot)
        } else { editor = SessionEditorRequest(snapshot: nil) }
    }
}

struct MainTaskWindowView: View {
    let store: TaskStore
    @State private var query = TaskQuery()
    @State private var searchExpanded = false
    @State private var searchFocusToken = 0
    @State private var focusToken = 0
    @State private var resultRevision = 0
    @State private var results = TaskListResults()
    @State private var hiddenCreationTitle: String?
    @State private var selection: UUID?
    @State private var detailID: UUID?
    @State private var collapsedDays: Set<LocalDay> = []
    @State private var completedExpanded = false
    @State private var picker = false
    @State private var revealPlannedID: UUID?
    @State private var pendingPlannedID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var listHasFocus = false
    @State private var listFocusToken = 0
    @State private var drag = ReorderDragController()
    /// The day the list was built for. `store.today` moves on at midnight before `results` is rebuilt,
    /// and a list mixing the two breaks SwiftUI's diff, after which the window ignores every click.
    private var today: LocalDay { results.today ?? store.today }
    private var yesterday: LocalDay { results.yesterday ?? store.yesterday }
    private var visibleIDs: Set<UUID> {
        if store.unavailable { return [] }
        return results.visibleIDs(today: today, collapsedDays: collapsedDays, completedTodayExpanded: completedExpanded,
                                  filtering: query.isActive)
    }
    private var listSelection: Binding<UUID?> {
        Binding(get: { selection.flatMap { visibleIDs.contains($0) ? $0 : nil } }, set: { id in
            if let id { selection = id }
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("My Tasks").font(.largeTitle.bold())
                Spacer()
                searchControls
                filterMenu
            }
            TaskInputView(store: store, focusToken: focusToken, created: { title in
                hiddenCreationTitle = query.matches(title: title, status: .todo, goalID: nil) ? nil : title
            })
            if let title = hiddenCreationTitle, query.isActive {
                HStack {
                    Text("Created “\(title)”. It is hidden by the current filters.").font(.callout)
                    Button("Clear filters", action: clearFilters)
                    Button { hiddenCreationTitle = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss creation message")
                }.accessibilityIdentifier("filtered-creation-notice")
            }
            StoreErrorView(store: store)
            TaskDetailSplit(showsDetails: store.items.contains { $0.id == detailID }) {
                RetainedTaskList(focusToken: listFocusToken, focusChanged: { listHasFocus = $0 }) { taskList }
            } details: {
                if let item = store.items.first(where: { $0.id == detailID }) {
                    VStack(alignment: .leading, spacing: 8) {
                        if !store.unavailable && !results.matchedIDs.contains(item.id) {
                            Text("This task is hidden by the current filters.").font(.callout).foregroundStyle(.secondary)
                                .accessibilityIdentifier("filtered-details-notice")
                        }
                        TaskDetailsView(item: item, store: store, close: { detailID = nil }).id(item.id)
                    }
                }
            }
            Text(results.countLabel + " · Local storage")
                .accessibilityIdentifier("task-result-count").font(.caption).foregroundStyle(.secondary)
                #if DEBUG || SEARCH_PROFILING
                .background(SearchResultDrawProbe(revision: resultRevision).allowsHitTesting(false).accessibilityHidden(true))
                #endif
        }.padding(24).frame(minWidth: 760, minHeight: 400).tint(Theme.accent)
            .sheet(isPresented: $picker, onDismiss: {
                // The committed row must be in the list before scrolling to it.
                revealPlannedID = pendingPlannedID; pendingPlannedID = nil
            }) {
                PlanTaskPicker(store: store) { id in
                    // Clear restrictions only for an explicit add so its result can be seen.
                    clearFilters(); pendingPlannedID = id
                }
            }
            .onChange(of: reduceMotion, initial: true) { _, value in drag.reduceMotion = value }
            .onChange(of: store.structureRevision) { _, _ in
                // The dragged task vanished (deleted elsewhere, restored backup): end the drag.
                if let id = drag.source?.id, !store.items.contains(where: { $0.id == id }) { drag.reset() }
            }
            .onChange(of: store.unavailable) { _, unavailable in if unavailable { drag.reset() } }
            .dragOverlay(drag) { id in
                if let item = store.items.first(where: { $0.id == id }) {
                    TaskRowView(item: item, store: store).padding(.horizontal, 8).allowsHitTesting(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusNewTask)) { _ in focusToken += 1 }
            .onReceive(NotificationCenter.default.publisher(for: .focusTaskSearch)) { _ in openSearch() }
            .onChange(of: ObjectIdentifier(store)) { _, _ in
                selection = nil; detailID = nil; collapsedDays = []
                completedExpanded = false; picker = false; revealPlannedID = nil; pendingPlannedID = nil
                searchExpanded = false; clearFilters(); rebuildResults()
            }
            .onChange(of: query) { _, _ in rebuildResults() }
            .onChange(of: store.dayGroups, initial: true) { _, _ in rebuildResults() }
            .onChange(of: store.dailyPlan) { _, _ in rebuildResults() }
            .onChange(of: store.today) { _, _ in rebuildResults() }
            .onChange(of: store.unavailable) { _, _ in rebuildResults() }
            .onChange(of: store.goals.map(\.id)) { _, ids in
                if case .goal(let id) = query.goal, !ids.contains(id) { query.goal = .all }
            }
    }
    private var dateSections: [LocalDay] {
        guard !store.unavailable else { return [] }
        var days = Set(results.groups.map(\.id))
        days.formUnion(results.plannedDays.keys.filter { $0 != today })
        days.insert(yesterday)
        return days.sorted(by: >)
    }

    private var taskList: some View {
        let dates = dateSections
        let destinations = [today] + dates.filter { $0 != today }
        let createdByDay = Dictionary(uniqueKeysWithValues: results.groups.map { ($0.id, $0) })
        configureDrag()
        return ScrollViewReader { proxy in
            List(selection: listSelection) {
                todaySection(destinations: destinations)
                ForEach(dates, id: \.self) { day in
                    datedSection(day, created: createdByDay[day], destinations: destinations)
                }
            }
            .listStyle(.inset).accessibilityIdentifier("main-task-list")
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.structureRevision)
            .onKeyPress(.space) {
                guard NSApp.keyWindow?.firstResponder is NSOutlineView, !store.unavailable,
                      let selection, visibleIDs.contains(selection),
                      let item = store.items.first(where: { $0.id == selection }) else { return .ignored }
                store.setCompleted(id: item.id, isCompleted: !item.isCompleted)
                return .handled
            }
            .onKeyPress(.return) {
                guard NSApp.keyWindow?.firstResponder is NSOutlineView, !store.unavailable,
                      let selection, visibleIDs.contains(selection) else { return .ignored }
                detailID = selection
                return .handled
            }
            .overlay {
                if store.unavailable {
                    Text("Task results are unavailable until recovery succeeds.").foregroundStyle(.secondary)
                } else if query.isActive && results.matchedIDs.isEmpty {
                    VStack(spacing: 8) {
                        Text("No tasks match these filters.").foregroundStyle(.secondary)
                        Button("Clear filters", action: clearFilters)
                    }
                }
            }
            .onChange(of: revealPlannedID) { _, id in
                if let id { proxy.scrollTo(id); revealPlannedID = nil }
            }
            // A new day regroups every section at once. Build a new list instead of animating the old one into it.
            .id(today)
            .transition(.identity)
        }
    }

    @ViewBuilder private func todaySection(destinations: [LocalDay]) -> some View {
        if !store.unavailable {
            let plan = results.plannedDays[today]
            let unfinishedZone = DropZone.plan(today, completed: false)
            let completedZone = DropZone.plan(today, completed: true)
            Section {
                dropZoneListRows(plan?.unfinished ?? [], zone: unfinishedZone, controller: drag, background: rowBackground) { item in
                    taskRow(item, zone: unfinishedZone, destinations: destinations)
                }
                if let plan, !plan.completed.isEmpty {
                    Section {
                        if completedExpanded || query.isActive {
                            dropZoneListRows(plan.completed, zone: completedZone, controller: drag, background: rowBackground) { item in
                                taskRow(item, zone: completedZone, destinations: destinations)
                            }
                        }
                    } header: {
                        let expanded = completedExpanded || query.isActive
                        Button { completedExpanded.toggle() } label: {
                            Label("Completed today · \(plan.completed.count)", systemImage: expanded ? "chevron.down" : "chevron.right")
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(query.isActive)
                            .accessibilityLabel(expanded ? "Collapse planned completed" : "Expand planned completed")
                            .dropAnchor(completedZone, before: expanded ? plan.completed.first?.id : nil, controller: drag)
                    }
                } else if plan?.unfinished.isEmpty != false && !query.isActive && drag.slot?.zone != unfinishedZone {
                    Text("No tasks planned for today.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dropAnchor(unfinishedZone, controller: drag)
                }
            } header: {
                Button { picker = true } label: {
                    HStack(spacing: 8) {
                        Label("Today", systemImage: "calendar").font(.headline)
                        Text("\(plan?.unfinished.count ?? 0) unfinished").font(.caption).monospacedDigit()
                            .accessibilityIdentifier("today-summary")
                        Spacer(minLength: 0)
                        Image(systemName: "plus").padding(5)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(Theme.accent).textCase(nil)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .dropAnchor(.header(today), controller: drag)
                }
                .buttonStyle(.plain).help("Add existing task…")
                .accessibilityLabel("Add existing task…")
                .accessibilityValue("Today, \(plan?.unfinished.count ?? 0) unfinished")
                .accessibilityIdentifier("today-section")
            }
        }
    }

    private func datedSection(_ day: LocalDay, created: TaskDayGroup?, destinations: [LocalDay]) -> some View {
        let plan = day == today ? nil : results.plannedDays[day]
        let title = day == today ? "Created today" : day == yesterday ? "Yesterday" : day.formatted
        let collapsed = !query.isActive && collapsedDays.contains(day)
        return Section {
            if !collapsed {
                if day != today {
                    group("Planned", plan?.unfinished ?? [], zone: .plan(day, completed: false), destinations: destinations)
                    group("Completed planned", plan?.completed ?? [], zone: .plan(day, completed: true), destinations: destinations)
                }
                group("In Progress", created?.inProgress ?? [], zone: .created(day, .inProgress), destinations: destinations)
                group("To Do", created?.todo ?? [], zone: .created(day, .todo), destinations: destinations)
                group("Completed", created?.completed ?? [], zone: .created(day, .completed), destinations: destinations)
                if created == nil && plan == nil && !query.isActive && drag.slot.map({ $0.zone == .plan(day, completed: false) || $0.zone == .plan(day, completed: true) }) != true {
                    Text("Drop tasks here to plan for \(day == yesterday ? "yesterday" : day.formatted).").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dropAnchor(.header(day), controller: drag)
                }
            }
        } header: {
            Button {
                guard !query.isActive else { return }
                if collapsed { collapsedDays.remove(day) } else { collapsedDays.insert(day) }
            } label: {
                Label(title, systemImage: collapsed ? "chevron.right" : "chevron.down")
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(title)")
                .dropAnchor(.header(day), controller: drag)
        }
    }

    /// The ordered ids a zone currently shows, for the drop planner.
    private func zoneIDs(_ zone: DropZone) -> [UUID] {
        switch zone {
        case .plan(let day, let completed):
            let plan = results.plannedDays[day]
            return (completed ? plan?.completed : plan?.unfinished)?.map(\.id) ?? []
        case .created(let day, let status):
            guard let group = results.groups.first(where: { $0.id == day }) else { return [] }
            switch status {
            case .inProgress: return group.inProgress.map(\.id)
            case .todo: return group.todo.map(\.id)
            case .completed: return group.completed.map(\.id)
            }
        default: return []
        }
    }

    private var dropContext: TaskDropContext {
        TaskDropContext(filtering: query.isActive, canReorder: results.canReorder, ids: zoneIDs, creationDay: { LocalDay($0.createdAt) })
    }

    private func dropPlan(_ source: ReorderDragController.Source, _ slot: DropSlot) -> TaskDropPlan? {
        guard !store.unavailable, let item = store.items.first(where: { $0.id == source.id }) else { return nil }
        return TaskDropPlanner.plan(item, slot: slot, context: dropContext)
    }

    /// Wires the drag controller to this list's current state. Called on every render.
    private func configureDrag() {
        drag.effectiveSlot = { source, slot in dropPlan(source, slot)?.slot }
        drag.perform = { source, slot in
            guard let plan = dropPlan(source, slot), store.drop(plan.action) else { return false }
            if case .plan(let day, let completed) = plan.slot.zone {
                collapsedDays.remove(day)
                if completed && day == today { completedExpanded = true }
            }
            return true
        }
        drag.springLoad = { zone in
            guard case .header(let day) = zone, collapsedDays.contains(day) else { return false }
            collapsedDays.remove(day)
            return true
        }
    }

    private func rebuildResults() {
        results = TaskListResults(groups: store.dayGroups, plan: store.dailyPlan, query: query, unavailable: store.unavailable,
                                  today: store.today, yesterday: store.yesterday)
        resultRevision += 1
        if let title = hiddenCreationTitle, query.matches(title: title, status: .todo, goalID: nil) { hiddenCreationTitle = nil }
    }

    private func clearFilters() { query = TaskQuery(); hiddenCreationTitle = nil }
    private func focusList() { listFocusToken += 1 }

    private func openSearch() {
        searchExpanded = true
        searchFocusToken += 1
    }

    private func closeSearch() {
        query.text = ""
        searchExpanded = false
        focusList()
    }

    @ViewBuilder private var searchControls: some View {
        if searchExpanded {
            TaskSearchField(text: $query.text, focusToken: searchFocusToken, isMainSearch: true, escape: {
                if query.text.isEmpty { closeSearch() } else { query.text = "" }
            }, enter: focusList).frame(minWidth: 140, maxWidth: 280).frame(height: 26)
            Button(action: closeSearch) { Image(systemName: "xmark") }
                .help("Close search").accessibilityLabel("Close search")
        } else {
            Button(action: openSearch) { Image(systemName: "magnifyingglass") }
                .help("Search tasks").accessibilityLabel("Search tasks").accessibilityIdentifier("show-task-search")
        }
    }

    private var filterMenu: some View {
        let hasFilters = query.status != .all || query.goal != .all
        return Menu {
            Menu("Status") {
                ForEach(TaskQuery.Status.allCases) { status in
                    filterChoice(status.rawValue, selected: query.status == status) { query.status = status }
                }
            }
            Menu("Goal") {
                filterChoice("All goals", selected: query.goal == .all) { query.goal = .all }
                filterChoice("Unassigned", selected: query.goal == .unassigned) { query.goal = .unassigned }
                ForEach(GoalStatus.allCases, id: \.self) { status in
                    let goals = store.goals(in: status)
                    if !goals.isEmpty {
                        Section(status.title) {
                            ForEach(goals) { goal in
                                filterChoice(goal.title, selected: query.goal == .goal(goal.id)) { query.goal = .goal(goal.id) }
                            }
                        }
                    }
                }
            }
            if query.isActive { Button("Clear filters", action: clearFilters) }
        } label: {
            Image(systemName: hasFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .foregroundStyle(hasFilters ? Theme.accent : Color.primary)
        }.menuStyle(.borderlessButton).fixedSize()
            .help("Filter tasks").accessibilityLabel("Filter tasks")
            .accessibilityValue(hasFilters ? "Filters active" : "No status or goal filters")
            .accessibilityIdentifier("task-filters")
    }

    private func filterChoice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    /// A titled group. Empty groups stay hidden unless the preview gap opens in them.
    @ViewBuilder private func group(_ title: String, _ items: [TodoItem], zone: DropZone, destinations: [LocalDay]) -> some View {
        if !items.isEmpty || drag.slot?.zone == zone {
            Section {
                dropZoneListRows(items, zone: zone, controller: drag, background: rowBackground) { item in
                    taskRow(item, zone: zone, destinations: destinations)
                }
            } header: {
                Text("\(title) · \(items.count)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dropAnchor(zone, before: items.first?.id, controller: drag)
            }
        }
    }

    /// One row. `dropZoneListRows` supplies its identity and selection tag on the outermost
    /// view; an extra `.id` here is unnecessary for `scrollTo` and costs List performance.
    private func rowBackground(_ item: TodoItem) -> TaskRowBackground {
        TaskRowBackground(selected: selection == item.id, selectionFocused: listHasFocus)
    }

    @ViewBuilder private func taskRow(_ item: TodoItem, zone: DropZone, destinations: [LocalDay]) -> some View {
        let ordered = item.plannedDay.flatMap { results.canReorder(on: $0) ? results.plannedDays[$0]?.unfinished : nil }
        let index = ordered?.firstIndex { $0.id == item.id }
        TaskRowView(item: item, store: store, selected: selection == item.id, selectionFocused: listHasFocus,
            details: { selection = item.id; detailID = item.id }, drag: drag, dragZone: zone, moveDates: destinations,
            moveToDate: { _ = move(item.id, to: $0) },
            moveUp: index.map { $0 > 0 } == true ? { step(item, by: -1) } : nil,
            moveDown: index.map { $0 + 1 < (ordered?.count ?? 0) } == true ? { step(item, by: 1) } : nil)
            .dropRow(item.id, zone: zone, controller: drag)
    }

    private func move(_ id: UUID, to day: LocalDay, before anchor: UUID? = nil) -> Bool {
        guard anchor == nil || results.canReorder(on: day), store.moveInPlan(id, to: day, before: anchor) else { return false }
        if !store.unavailable {
            collapsedDays.remove(day)
            if day == today, store.completed.contains(where: { $0.id == id }) { completedExpanded = true }
        }
        return true
    }

    private func step(_ item: TodoItem, by offset: Int) {
        guard let day = item.plannedDay, results.canReorder(on: day),
              let group = store.dailyPlan.days[day] else { return }
        var order = group.unfinished.map(\.id)
        guard let index = order.firstIndex(of: item.id), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        store.reorderPlan(on: day, ids: order)
    }
}

struct MenuBarTaskView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: TaskStore
    var presence: PresenceMonitor? = nil
    let metrics: PopoverMetrics
    let openMain: () -> Void
    let openSettings: () -> Void
    let close: () -> Void
    @State private var titleDraft: TaskTitleDraft?
    @State private var drag = ReorderDragController()
    private var maximumHeight: CGFloat { metrics.maximumHeight }
    private var taskBeingEdited: TodoItem? {
        guard let id = metrics.editingTaskID else { return nil }
        return store.items.first { $0.id == id }
    }
    /// Reorders the popover's list; its order is the tasks' shared manual order.
    private func configureDrag() {
        let context = { TaskDropContext(ids: { $0 == .popover ? store.relevant.map(\.id) : [] }, creationDay: { LocalDay($0.createdAt) }) }
        let plan = { (source: ReorderDragController.Source, slot: DropSlot) -> TaskDropPlan? in
            guard slot.zone == .popover, let item = store.items.first(where: { $0.id == source.id }) else { return nil }
            return TaskDropPlanner.plan(item, slot: slot, context: context())
        }
        drag.effectiveSlot = { plan($0, $1)?.slot }
        drag.perform = { source, slot in plan(source, slot).map { store.drop($0.action) } ?? false }
    }

    var body: some View {
        QuickActionsLayout(maximumHeight: maximumHeight - 32,
                           desiredListHeight: store.unavailable ? 0 : min(CGFloat(store.relevant.count) * 70, 260)) {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    TaskInputView(store: store, focusToken: metrics.focusToken, cancel: cancelOrClose)
                        .opacity(taskBeingEdited == nil ? 1 : 0)
                        .allowsHitTesting(taskBeingEdited == nil)
                        .accessibilityHidden(taskBeingEdited != nil)
                        .disabled(taskBeingEdited != nil)
                    if let item = taskBeingEdited, let draft = titleDraft {
                        TaskTitleEditor(taskID: item.id, store: store, draft: draft) {
                            guard titleDraft === draft else { return }
                            titleDraft = nil
                            metrics.editingTaskID = nil
                        }.id(ObjectIdentifier(draft))
                    }
                }
                StoreErrorView(store: store)
                if !store.unavailable, let presence { PresenceBannerView(presence: presence, store: store) }
                if !store.unavailable, let presence { UntrackedTodayButton(presence: presence, store: store, openMain: openMain) }
                if !store.unavailable, let item = store.featured { featuredTask(item) }
            }.fixedSize(horizontal: false, vertical: true)
            ScrollView {
                if !store.unavailable {
                    VStack(spacing: 4) {
                        dropZoneRows(store.relevant, zone: .popover, controller: drag) { item in
                            TaskRowView(item: item, store: store, compact: true, compactEdit: { edit(item) }, drag: drag, dragZone: .popover)
                                .dropRow(item.id, zone: .popover, controller: drag)
                                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                        }
                    }.animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.structureRevision)
                }
            }.accessibilityIdentifier("popover-task-list")
            VStack(alignment: .leading, spacing: 8) {
                DeletionNoticeView(store: store)
                Divider()
                HStack {
                    Button("Open Disciplina", action: openMain)
                    Spacer()
                    Button(action: openSettings) { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                    Button("Quit") { NSApp.terminate(nil) }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(width: 380).tint(Theme.accent)
            .onAppear(perform: configureDrag)
            .onChange(of: reduceMotion, initial: true) { _, value in drag.reduceMotion = value }
            .onChange(of: store.structureRevision) { _, _ in
                if let id = drag.source?.id, !store.items.contains(where: { $0.id == id }) { drag.reset() }
            }
            .dragOverlay(drag) { id in
                if let item = store.items.first(where: { $0.id == id }) {
                    TaskRowView(item: item, store: store, compact: true).padding(.horizontal, 6).allowsHitTesting(false)
                }
            }
            .onExitCommand(perform: cancelOrClose)
            .onChange(of: taskBeingEdited?.id) { _, id in
                if id == nil { titleDraft = nil; metrics.editingTaskID = nil }
            }
    }

    private func featuredTask(_ item: TodoItem) -> some View {
        let running = store.timer.runningTaskID == item.id
        let showsCurrentSession = store.showsCurrentSession(for: item.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(item.title).font(.headline).lineLimit(2).help(item.title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Label(running ? "Running" : "Paused", systemImage: running ? "play.fill" : "pause.fill")
                    .font(.caption).foregroundStyle(running ? Theme.accent : Color.secondary).fixedSize()
            }
            HStack(alignment: .top, spacing: 16) {
                timeMetric("Task total") { [store, id = item.id] in store.total(id) }
                if showsCurrentSession {
                    timeMetric("Current session") { [timer = store.timer] in timer.elapsedMilliseconds }
                        .accessibilityIdentifier("popover-current-session")
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(x: 8)))
                }
                Spacer(minLength: 0)
            }.animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsCurrentSession)
            HStack(spacing: 8) {
                TimerControls(item: item, store: store)
                Button("Complete") { store.setCompleted(id: item.id, isCompleted: true) }
                    .accessibilityLabel("Complete \(item.title)")
                Spacer()
                TaskTitleEditButton(title: item.title) { edit(item) }
            }
        }
        .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("popover-featured-task")
    }

    /// The ticking value is read inside `LiveText`, so a timer tick redraws only this label, not the popover.
    private func timeMetric(_ label: String, milliseconds: @escaping () -> Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            LiveText { DurationText.precise(milliseconds()) }.font(.title3.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }.accessibilityElement(children: .combine)
    }

    private func edit(_ item: TodoItem) {
        let draft = TaskTitleDraft()
        draft.begin(item.title)
        titleDraft = draft
        metrics.editingTaskID = item.id
    }

    private func cancelOrClose() {
        if metrics.editingTaskID != nil { metrics.editingTaskID = nil }
        else { close() }
    }
}

/// Reserve measured chrome first; only the task region receives the remaining height.
private struct QuickActionsLayout: Layout {
    let maximumHeight: CGFloat
    let desiredListHeight: CGFloat
    private let spacing: CGFloat = 12
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 348
        let fixed = subviews[0].sizeThatFits(.init(width: width, height: nil)).height
            + subviews[2].sizeThatFits(.init(width: width, height: nil)).height
        let gaps = desiredListHeight == 0 ? spacing : spacing * 2
        return CGSize(width: width, height: min(maximumHeight, fixed + gaps + desiredListHeight))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width
        let top = subviews[0].sizeThatFits(.init(width: width, height: nil)).height
        let bottom = subviews[2].sizeThatFits(.init(width: width, height: nil)).height
        let gaps = desiredListHeight == 0 ? spacing : spacing * 2
        let list = max(0, bounds.height - top - bottom - gaps)
        subviews[0].place(at: bounds.origin, proposal: .init(width: width, height: top))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + top + spacing), proposal: .init(width: width, height: list))
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - bottom), proposal: .init(width: width, height: bottom))
    }
}

extension Notification.Name {
    static let focusTaskSearch = Notification.Name("Disciplina.focusTaskSearch")
    static let focusNewTask = Notification.Name("Disciplina.focusNewTask")
}

/// Gives keyboard commands a native outline focus target inside the retained Tasks destination.
private struct RetainedTaskList<Content: View>: NSViewRepresentable {
    let focusToken: Int
    var focusChanged: (Bool) -> Void
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> Host {
        let host = Host(rootView: content())
        host.sizingOptions = []
        return host
    }
    func updateNSView(_ host: Host, context: Context) {
        host.focusChanged = focusChanged
        host.rootView = content()
        if host.focusToken != focusToken {
            host.focusToken = focusToken
            DispatchQueue.main.async { [weak host] in host?.focusList() }
        }
    }
    static func dismantleNSView(_ host: Host, coordinator: ()) {
        host.stopMonitoring()
    }

    final class Host: NSHostingView<Content> {
        var focusToken = 0
        var focusChanged: ((Bool) -> Void)?
        private var reportedFocus = false
        private weak var taskOutline: NSOutlineView?

        override func layout() {
            super.layout()
            if taskOutline?.isDescendant(of: self) != true { taskOutline = outline(in: self) }
            if let taskOutline, taskOutline.selectionHighlightStyle != .none {
                // The SwiftUI row draws its highlight and text from the same selection state.
                taskOutline.selectionHighlightStyle = .none
            }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(windowUpdated), name: NSWindow.didUpdateNotification, object: window)
            }
        }

        func stopMonitoring() {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didUpdateNotification, object: nil)
        }

        private func outline(in view: NSView) -> NSOutlineView? {
            if let outline = view as? NSOutlineView { return outline }
            return view.subviews.lazy.compactMap { self.outline(in: $0) }.first
        }
        func focusList() {
            guard !isHiddenOrHasHiddenAncestor, let window, window.isKeyWindow else { return }
            layoutSubtreeIfNeeded()
            if let list = taskOutline { window.makeFirstResponder(list) }
        }
        @objc private func windowUpdated(_ notification: Notification) {
            let focused = !isHiddenOrHasHiddenAncestor && window?.isKeyWindow == true &&
                (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
            guard focused != reportedFocus else { return }
            reportedFocus = focused
            DispatchQueue.main.async { [weak self] in self?.focusChanged?(focused) }
        }
    }
}
