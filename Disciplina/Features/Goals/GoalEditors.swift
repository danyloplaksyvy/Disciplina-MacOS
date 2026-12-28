import SwiftUI

struct GoalPicker: View {
    let goals: [Goal]
    @Binding var selection: UUID?
    var body: some View {
        Picker("Goal", selection: $selection) {
            Text("Unassigned").tag(UUID?.none)
            ForEach(GoalStatus.allCases, id: \.self) { status in
                Section(status.title) {
                    ForEach(goals.filter { $0.status == status }.sorted {
                        $0.title == $1.title ? $0.id.uuidString < $1.id.uuidString : $0.title.localizedStandardCompare($1.title) == .orderedAscending
                    }) { goal in Text(goal.title).tag(Optional(goal.id)) }
                }
            }
        }.accessibilityIdentifier("goal-picker")
    }
}

/// Creates and edits goals. Choosing Number for a milestone goal also takes over its progress.
struct GoalEditorView: View {
    private enum Measure: String, CaseIterable { case milestones = "Milestones", number = "Number", habit = "Habit" }
    let store: TaskStore
    let goal: Goal?
    var saved: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var criteria: String
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var measure: Measure
    @State private var target: String
    @State private var unit: String
    @State private var period: GoalMeasure.Period
    @State private var weekdays: Set<Int>
    @State private var hasWeekly: Bool
    @State private var weekly: String
    @State private var done: String
    @State private var givesAmounts: Bool
    @State private var error: String?
    @FocusState private var titleFocused: Bool
    /// What the milestones say, for a goal that is not a number yet.
    private let conversion: GoalConversion?
    /// Open linked tasks whose titles start with a number.
    private let taskAmounts: [UUID: Int]
    private let earlier: Int

    init(store: TaskStore, goal: Goal?, asNumber: Bool = false, saved: @escaping (UUID) -> Void) {
        self.store = store; self.goal = goal; self.saved = saved
        let tasks = goal.map { goal in store.items.filter { $0.goalID == goal.id && !$0.isCompleted && $0.goalAmount == nil } } ?? []
        taskAmounts = Dictionary(uniqueKeysWithValues: tasks.compactMap { task in TitleNumber.leading(task.title).map { (task.id, $0.value) } })
        earlier = goal.map { (store.goalEntries[$0.id] ?? []).reduce(0) { $0 + $1.amount } } ?? 0
        let conversion = goal.flatMap { $0.measure == nil ? GoalConversion(goal: $0, milestones: store.milestones, tasks: store.items) : nil }
        self.conversion = conversion
        let current = goal?.measure
        _title = State(initialValue: goal?.title ?? "")
        _criteria = State(initialValue: goal?.successCriteria ?? "")
        _hasDate = State(initialValue: goal?.targetDay != nil)
        _date = State(initialValue: (try? goal?.targetDay?.date()) ?? Date())
        _measure = State(initialValue: asNumber ? .number : current.map { $0.kind == .number ? .number : .habit } ?? .milestones)
        _target = State(initialValue: (current?.kind == .number ? current?.target : conversion?.target).map(String.init) ?? "")
        _unit = State(initialValue: current?.unit ?? conversion?.unit ?? "")
        _period = State(initialValue: current?.period ?? .once)
        _weekdays = State(initialValue: Set(goal?.weekdays ?? ActiveDays.everyDay))
        _hasWeekly = State(initialValue: goal?.weeklyMinutes != nil)
        _weekly = State(initialValue: goal?.weeklyMinutes.map { $0.isMultiple(of: 60) ? String($0 / 60) : (Double($0) / 60).formatted(.number.precision(.fractionLength(0...2))) } ?? "5")
        // On a goal that is a number already, a task without an amount may have been left so on purpose.
        _givesAmounts = State(initialValue: current?.kind != .number)
        _done = State(initialValue: conversion.map { String($0.done) } ?? "0")
    }

    private var converts: Bool { goal != nil && conversion != nil && measure == .number }
    private var repeats: Bool { measure == .number && period != .once }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(goal == nil ? "New Goal" : "Edit Goal").font(.title2.bold())
            TextField("Goal title", text: $title).focused($titleFocused).accessibilityIdentifier("goal-title")
            VStack(alignment: .leading, spacing: 4) {
                Text("Success criterion").font(.headline)
                Text("What will be true when this goal is achieved?").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $criteria).frame(height: 64).border(Color.secondary.opacity(0.3))
                    .accessibilityLabel("Success criterion").accessibilityIdentifier("goal-criteria")
            }
            Picker("Measure by", selection: $measure) { ForEach(Measure.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).accessibilityIdentifier("goal-measure")
            if measure == .number { number }
            if measure == .habit { note("Tick each active day, or complete any task linked to this goal.") }
            if !repeats {
                HStack {
                    Toggle("Target date", isOn: $hasDate)
                    if hasDate { DatePicker("Target date", selection: $date, displayedComponents: .date).labelsHidden().fixedSize() }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Active days").font(.headline)
                WeekdayPicker(selection: $weekdays)
                note(goal?.activeDays == nil ? "Rest days never count as missed." : "Rest days never count as missed. Changes apply from today.")
            }
            HStack {
                Toggle("Weekly time", isOn: $hasWeekly).accessibilityIdentifier("goal-weekly")
                if hasWeekly { TextField("Hours", text: $weekly).frame(width: 60).accessibilityIdentifier("goal-weekly-hours"); Text("hours a week") }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("goal-editor-error") }
            StoreErrorView(store: store)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(store.unavailable)
            }
        }.padding(24).frame(width: 470).tint(Theme.accent).onAppear { titleFocused = true }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var number: some View {
        HStack {
            TextField("Target", text: $target).frame(width: 110).accessibilityIdentifier("goal-target")
            TextField("Unit, such as push-ups", text: $unit).accessibilityIdentifier("goal-unit")
        }
        Picker("Counts", selection: $period) {
            Text("Once").tag(GoalMeasure.Period.once); Text("Every week").tag(GoalMeasure.Period.weekly); Text("Every month").tag(GoalMeasure.Period.monthly)
        }.accessibilityIdentifier("goal-period")
        if repeats { note("Starts again from 0 each \(period == .weekly ? "week" : "calendar month"). Earlier results stay visible.") }
        if converts {
            if earlier > 0 { note("The \(earlier.formatted()) added earlier count again.") }
            else {
                HStack { Text("Already done"); TextField("0", text: $done).frame(width: 110).accessibilityIdentifier("goal-done") }
                let steps = conversion?.steps ?? []
                note(steps.isEmpty ? "This is added as one entry for today."
                     : WholeNumber.read(done) == conversion?.done ? "Read from \(GoalPace.counted(steps.count, "finished milestone")), each on the day you finished it."
                     : "This differs from your milestones, so it is added as one entry for today.")
            }
            note("Your milestones are hidden, not deleted.")
        }
        if goal != nil, !taskAmounts.isEmpty {
            Toggle(taskAmounts.count == 1 ? "Let the open task add \(taskAmounts.first!.value.formatted()) when completed"
                   : "Let \(taskAmounts.count) open tasks add the number in their titles", isOn: $givesAmounts).accessibilityIdentifier("goal-task-amounts")
        }
    }

    private func save() {
        do {
            _ = try GoalService.title(title); _ = try GoalService.criteria(criteria)
            guard !weekdays.isEmpty else { throw GoalError.invalidWeekdays }
            var minutes: Int?
            if hasWeekly {
                guard let hours = (try? Double(weekly, format: .number)) ?? Double(weekly), (1...168).contains(hours) else { throw GoalError.invalidWeeklyTime }
                minutes = Int((hours * 60).rounded())
            }
            let targetDay = hasDate && !repeats ? LocalDay(date) : nil, today = LocalDay(Date())
            var value: GoalMeasure?
            if measure == .number {
                guard let amount = WholeNumber.read(target) else { throw GoalError.invalidTarget }
                value = try GoalMeasure.number(target: amount, unit: unit, period: period, start: today).validated()
            } else if measure == .habit { value = .habit(start: today) }
            let amounts = givesAmounts && measure == .number ? taskAmounts : [:]
            if converts, let goal, let value {
                guard let already = WholeNumber.read(done.isEmpty ? "0" : done), already <= GoalMeasure.maximum else { throw GoalError.invalidAmount }
                let details = try GoalService.Details(title: title, criteria: criteria, targetDay: targetDay, weeklyMinutes: minutes)
                if store.convertGoal(goal.id, details: details, target: value.target, unit: value.unit, period: period, weekdays: weekdays.sorted(), done: already, taskAmounts: amounts) {
                    saved(goal.id); dismiss()
                }
            } else if let id = store.saveGoal(id: goal?.id, title: title, criteria: criteria, targetDay: targetDay,
                                              measurement: .init(measure: value, weekdays: weekdays.sorted(), weeklyMinutes: minutes), taskAmounts: amounts) {
                saved(id); dismiss()
            }
        } catch { self.error = error.localizedDescription }
    }
}

struct MilestoneEditorView: View {
    let store: TaskStore
    let goalID: UUID
    let milestone: Milestone?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var error: String?
    @FocusState private var focused: Bool
    init(store: TaskStore, goalID: UUID, milestone: Milestone?) {
        self.store = store; self.goalID = goalID; self.milestone = milestone
        _title = State(initialValue: milestone?.title ?? "")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(milestone == nil ? "Add Milestone" : "Rename Milestone").font(.title2)
            TextField("Milestone title", text: $title).focused($focused).accessibilityIdentifier("milestone-title")
            if let error { Text(error).foregroundStyle(.red) }
            StoreErrorView(store: store)
            HStack {
                Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        _ = try GoalService.milestoneTitle(title)
                        if store.saveMilestone(goalID: goalID, id: milestone?.id, title: title) { dismiss() }
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(store.unavailable)
            }
        }.padding(24).frame(width: 380).onAppear { focused = true }
    }
}

struct TaskGoalEditorView: View {
    let store: TaskStore
    let taskID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var amount: String
    @State private var error: String?
    private let isCompleted: Bool
    init(store: TaskStore, task: TodoItem) {
        self.store = store; taskID = task.id; _selection = State(initialValue: task.goalID); isCompleted = task.isCompleted
        let linked = store.goals.first { $0.id == task.goalID }?.measure?.kind == .number
        // A number in the title is only a suggestion for a new link; an empty amount on a linked task was a choice.
        _amount = State(initialValue: (task.goalAmount ?? (linked ? nil : TitleNumber.leading(task.title)?.value)).map(String.init) ?? "")
    }
    private var number: GoalMeasure? { store.goals.first { $0.id == selection }?.measure.flatMap { $0.kind == .number ? $0 : nil } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Task Goal").font(.title2)
            GoalPicker(goals: store.goals, selection: $selection)
            if let number, !isCompleted {
                HStack {
                    Text("Completing it adds")
                    TextField("Nothing", text: $amount).frame(width: 90).accessibilityIdentifier("task-goal-amount")
                    Text(number.unit)
                }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Text("Recorded time keeps its original goal. Time tracked after saving uses this assignment.").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let item = store.items.first(where: { $0.id == taskID }), store.currentSeries(for: item) != nil {
                Text("This also sets the goal for future recurring occurrences.").font(.callout)
            }
            StoreErrorView(store: store)
            HStack {
                Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(store.unavailable)
            }
        }.padding(24).frame(width: 420)
    }
    private func save() {
        guard number != nil, !isCompleted else {
            if store.assignGoal(taskID: taskID, goalID: selection) { dismiss() }
            return
        }
        let text = amount.trimmingCharacters(in: .whitespaces), value = WholeNumber.read(text)
        guard text.isEmpty || value.map((1...GoalMeasure.maximum).contains) == true else { error = GoalError.invalidAmount.localizedDescription; return }
        if store.setGoal(taskID: taskID, goalID: selection, amount: value) { dismiss() }
    }
}

struct LinkTaskView: View {
    let store: TaskStore
    let goalID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    private var measure: GoalMeasure? { store.goals.first { $0.id == goalID }?.measure }
    private func amount(_ task: TodoItem) -> Int? {
        measure?.kind == .number && !task.isCompleted ? TitleNumber.leading(task.title)?.value : nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Link Existing Task").font(.title2)
            TextField("Search tasks", text: $query).accessibilityIdentifier("link-task-search")
            List {
                ForEach(store.items.filter { $0.goalID != goalID && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
                    .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt }) { task in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(task.title).lineLimit(2)
                            Text(task.status.title + " · " + (store.goals.first { $0.id == task.goalID }?.title ?? "Unassigned")).font(.caption).foregroundStyle(.secondary)
                            if let amount = amount(task), let measure { Text("Completing it will add \(measure.amount(amount))").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button("Link") { store.setGoal(taskID: task.id, goalID: goalID, amount: amount(task)) }
                            .accessibilityLabel("Link \(task.title)").disabled(store.unavailable)
                    }
                }
            }.frame(height: 260)
            StoreErrorView(store: store)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 480)
    }
}
