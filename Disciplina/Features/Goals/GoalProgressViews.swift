import SwiftUI

/// Whole numbers as people type them: "1200", "1,200" or "1 200".
enum WholeNumber {
    static func read(_ text: String) -> Int? {
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",'’" + (Locale.current.groupingSeparator ?? "")))
        let digits = String(String.UnicodeScalarView(text.unicodeScalars.filter { !separators.contains($0) }))
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }
}

struct GoalProgressView: View {
    let progress: GoalProgressService.Progress
    /// Set for number goals and habits, which do not use their milestones.
    var measure: MeasureProgress?
    init(goal: Goal, store: TaskStore) {
        progress = store.goalProgress.progress[goal.id] ?? .init(); measure = store.measureProgress(goal)
    }
    private var text: String { measure?.text ?? progress.description }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction = measure == nil ? progress.fraction : measure?.fraction { ProgressView(value: fraction).progressViewStyle(AccentProgressStyle()).accessibilityLabel(text) }
            Text(text).font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// Adds progress without opening the goal: "+" for a number, a tick for today's habit.
struct QuickProgressButton: View {
    let goal: Goal
    let store: TaskStore
    @State private var adding = false
    var body: some View {
        if let progress = store.measureProgress(goal) {
            if progress.measure.kind == .habit {
                Button { store.setHabit(goal.id, done: !progress.doneToday) } label: {
                    Label("Done today", systemImage: progress.doneToday ? "checkmark.circle.fill" : "circle")
                }.disabled(store.unavailable).help(progress.doneToday ? "Clear today" : "Mark today as done")
                    .accessibilityLabel("\(progress.doneToday ? "Clear today for" : "Done today:") \(goal.title)").accessibilityIdentifier("habit-today")
            } else {
                Button { adding = true } label: { Label("Add", systemImage: "plus") }
                    .disabled(store.unavailable).help("Add progress")
                    .accessibilityLabel("Add progress to \(goal.title)").accessibilityIdentifier("add-progress")
                    .popover(isPresented: $adding, arrowEdge: .bottom) { GoalEntryEditorView(store: store, goal: goal, entry: nil).padding(16) }
            }
        }
    }
}

/// Adds an entry, or changes an existing one.
struct GoalEntryEditorView: View {
    let store: TaskStore
    let goal: Goal
    let entry: GoalEntry?
    @Environment(\.dismiss) private var dismiss
    @State private var amount: String
    @State private var date: Date
    @State private var error: String?
    @FocusState private var focused: Bool
    init(store: TaskStore, goal: Goal, entry: GoalEntry?) {
        self.store = store; self.goal = goal; self.entry = entry
        // People often repeat the same amount, so the latest one is offered.
        let latest = (store.goalEntries[goal.id] ?? []).max { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
        _amount = State(initialValue: (entry ?? latest).map { String($0.amount) } ?? "")
        _date = State(initialValue: (try? entry?.day.date()) ?? Date())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry == nil ? "Add Progress" : "Edit Entry").font(.headline)
            HStack {
                TextField("Amount", text: $amount).frame(width: 90).focused($focused).onSubmit(save).accessibilityIdentifier("entry-amount")
                if let unit = goal.measure?.unit, !unit.isEmpty { Text(unit) }
            }
            DatePicker("Day", selection: $date, in: ...Date(), displayedComponents: .date)
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(entry == nil ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction).disabled(store.unavailable).accessibilityIdentifier("entry-save")
            }
        }.frame(width: 260).tint(Theme.accent).onAppear { focused = true }
    }
    private func save() {
        guard let value = WholeNumber.read(amount), (1...GoalMeasure.maximum).contains(value) else {
            error = GoalError.invalidAmount.localizedDescription; return
        }
        let day = LocalDay(date)
        if entry.map({ store.editGoalEntry($0.id, amount: value, day: day) }) ?? store.addGoalEntry(goal.id, amount: value, day: day) { dismiss() }
        else { error = store.errorMessage ?? "The change could not be saved." }
    }
}

/// The progress of a number goal or habit on the goal's page, with its entries.
struct MeasuredProgressSection: View {
    let goal: Goal
    let store: TaskStore
    @State private var showAll = false
    @State private var editing: GoalEntry?
    private static let shown = 7
    private var entries: [GoalEntry] {
        (store.goalEntries[goal.id] ?? []).sorted { $0.day == $1.day ? ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) : $0.day > $1.day }
    }
    var body: some View {
        if let progress = store.measureProgress(goal) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Progress").font(.title3.bold()); Spacer()
                    if progress.measure.kind == .number { QuickProgressButton(goal: goal, store: store) }
                }
                GoalProgressView(goal: goal, store: store)
                if progress.measure.kind == .habit { days(entries) }
                past
                entryList(entries, measure: progress.measure)
                let hidden = store.milestones(for: goal.id).count
                if hidden > 0 {
                    Text("\(GoalPace.counted(hidden, "milestone")) hidden. To see them again, choose Edit Goal and measure by milestones.").font(.caption).foregroundStyle(.secondary)
                }
            }.sheet(item: $editing) { GoalEntryEditorView(store: store, goal: goal, entry: $0).padding(24) }
        }
    }

    /// The last seven days, so a forgotten day can still be ticked.
    private func days(_ entries: [GoalEntry]) -> some View {
        let done = Set(entries.map(\.day)), schedule = Goal.Schedule(goal), today = store.today
        return HStack(spacing: 6) {
            ForEach((0..<7).reversed(), id: \.self) { ago in
                let day = LocalDay(ordinal: today.ordinal - ago), isDone = done.contains(day), rests = !schedule.isActive(day.ordinal)
                Button { store.setHabit(goal.id, done: !isDone, day: day) } label: {
                    VStack(spacing: 4) {
                        Text(ago == 0 ? "Today" : Calendar.current.shortWeekdaySymbols[day.weekday - 1]).font(.caption)
                        Image(systemName: isDone ? "checkmark.circle.fill" : rests ? "moon.zzz" : "circle").font(.title3)
                            .foregroundStyle(isDone ? Theme.accent : .secondary)
                    }.frame(minWidth: 44).padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(store.unavailable)
                    .help(rests ? "Rest day" : isDone ? "Clear this day" : "Mark this day as done")
                    .accessibilityLabel("\(day.formatted), \(isDone ? "done" : rests ? "rest day" : "not done")")
                    .accessibilityIdentifier(ago == 0 ? "habit-day-today" : "habit-day")
            }
        }
    }

    @ViewBuilder private var past: some View {
        let periods = MeasureProgress.past(goal: goal, entries: store.goalEntries[goal.id] ?? [], today: store.today,
                                           firstWeekday: Calendar.current.firstWeekday)
        if !periods.isEmpty, let measure = goal.measure {
            VStack(alignment: .leading, spacing: 4) {
                Text(measure.period == .monthly ? "Earlier Months" : "Earlier Weeks").font(.headline)
                ForEach(periods) { period in
                    HStack {
                        Text(name(period, measure.period)); Spacer(); Text(measure.amount(period.done)).monospacedDigit()
                    }.font(.callout).accessibilityElement(children: .combine)
                }
            }
        }
    }
    private func name(_ period: MeasureProgress.Past, _ kind: GoalMeasure.Period) -> String {
        guard kind == .monthly, let date = try? period.first.date() else { return "\(period.first.formatted) – \(period.last.formatted)" }
        return date.formatted(.dateTime.month(.wide).year())
    }

    @ViewBuilder private func entryList(_ entries: [GoalEntry], measure: GoalMeasure) -> some View {
        if entries.isEmpty {
            Text(measure.kind == .number ? "Nothing added yet. Use Add, or give a linked task an amount." : "No days done yet. Tick a day, or complete a linked task.")
                .foregroundStyle(.secondary)
        } else {
            let titles = Dictionary((store.items + store.deleted).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            VStack(alignment: .leading, spacing: 2) {
                Text("Entries").font(.headline)
                ForEach(showAll ? entries : Array(entries.prefix(Self.shown))) { entry in
                    HStack(spacing: 12) {
                        Text(entry.day.formatted).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                        Text(measure.kind == .number ? "+\(measure.amount(entry.amount))" : "Done").monospacedDigit()
                        Text(entry.taskID.map { titles[$0] ?? "Deleted task" } ?? "").foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 8)
                        Menu {
                            if measure.kind == .number { Button("Edit…") { editing = entry } }
                            Button("Delete Entry", role: .destructive) { store.deleteGoalEntry(entry.id) }
                        } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).fixedSize().disabled(store.unavailable)
                            .accessibilityLabel("Actions for the entry of \(entry.day.formatted)")
                    }.font(.callout).padding(.vertical, 3)
                }
                if entries.count > Self.shown {
                    Button(showAll ? "Show Fewer" : "Show All \(entries.count)") { showAll.toggle() }.buttonStyle(.link).foregroundStyle(Theme.accent)
                }
            }
        }
    }
}

/// The system's button toggles hardly differ between on and off, so a chosen day is filled.
private struct DayToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label.frame(minWidth: 40).padding(.vertical, 4)
                .foregroundStyle(configuration.isOn ? Color(nsColor: .windowBackgroundColor) : .secondary)
                .background(configuration.isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// Seven toggles in the order of the person's week.
struct WeekdayPicker: View {
    @Binding var selection: Set<Int>
    static var order: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.order, id: \.self) { day in
                Toggle(Calendar.current.shortWeekdaySymbols[day - 1], isOn: Binding(get: { selection.contains(day) }, set: {
                    if $0 { selection.insert(day) } else { selection.remove(day) }
                })).toggleStyle(DayToggleStyle()).accessibilityLabel(Calendar.current.weekdaySymbols[day - 1]).accessibilityIdentifier("active-day-\(day)")
            }
        }
    }
}
