import SwiftUI

/// A day's guesses, one line per task, to confirm or correct. Confirming saves the time.
struct DayReviewView: View {
    let presence: PresenceMonitor
    let store: TaskStore
    let day: LocalDay
    @State private var changing: String?
    @State private var opened: Set<String> = []
    /// The last review made here, offered for Undo right away.
    @State private var latest: UUID?

    private var trial: ActivityTrial { presence.trial }

    var body: some View {
        let review = trial.review(of: day)
        if !review.pending.isEmpty || !review.other.isEmpty || !review.done.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Daily review").font(.headline).accessibilityIdentifier("review-heading")
                    Spacer()
                    if review.seconds > 0 { Text("\(time(review.seconds)) to review").font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("review-left") }
                }
                Text(review.pending.isEmpty ? "Nothing left to review for this day." : "What Disciplina thinks you were doing. Confirming saves the time to the task.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let last = review.done.first(where: { $0.id == latest }) { notice(last) }
                ForEach(review.pending) { row($0) }
                if !review.other.isEmpty {
                    section("other", "Other · \(time(DayReview.length(review.other.map(\.interval)))) in short pieces") {
                        ForEach(review.other) { entry in
                            window(DayReview.Window(id: entry.id.uuidString, bundleID: entry.bundleID, title: entry.windowTitle, entries: [entry], seconds: entry.interval.duration), guess: entry.choice)
                        }
                    }
                }
                if !review.done.isEmpty {
                    section("done", "Reviewed · \(review.done.count)") { ForEach(review.done) { done($0) } }
                }
                Text(trial.log.progress).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("review-score")
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("day-review")
        }
    }

    // MARK: Lines

    private func row(_ group: DayReview.Group) -> some View {
        let name = label(group.choice), known = group.choice.kind != .task || store.items.contains { $0.id == group.choice.taskID }
        let left = Double(group.milliseconds) / 1000
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).fontWeight(.medium).lineLimit(2)
                Spacer()
                Text(group.sure ? "Sure" : "Check").font(.caption).foregroundStyle(group.sure ? Color.secondary : Theme.accent)
            }
            Text("\(time(group.seconds)) · \(GoalPace.counted(group.windows.count, "window"))").font(.caption).foregroundStyle(.secondary)
            if group.choice.kind == .task {
                if group.seconds - left >= 60 { note("\(time(group.seconds - left)) of it is recorded already and is left out.") }
                if hasManualTime(group.choice.taskID) { note("Time was added to it by hand on this day. Check that it is not the same time.") }
            }
            HStack(spacing: 8) {
                if group.choice.kind != .unreadable {
                    Button("Confirm") { confirm(group.entries, as: group.choice) }.disabled(!known)
                        .accessibilityLabel("Confirm \(name)").accessibilityIdentifier("review-confirm")
                }
                change(group.id, name, group.entries)
                Button(opened.contains(group.id) ? "Hide Windows" : "Show Windows") { toggle(group.id) }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    .accessibilityLabel("\(opened.contains(group.id) ? "Hide" : "Show") windows of \(name)")
            }.controlSize(.small)
            if opened.contains(group.id) {
                VStack(alignment: .leading, spacing: 6) { ForEach(group.windows) { window($0, guess: group.choice) } }.padding(.leading, 12)
            }
        }.padding(.vertical, 2)
    }

    private func window(_ item: DayReview.Window, guess: ActivityChoice) -> some View {
        let app = trial.name(for: item.bundleID), title = item.title.isEmpty ? app : item.title
        // Titles the model suggested for work that fits no task; the latest is as good as any.
        let suggestion = guess.kind == .newTask ? item.entries.last?.choice.title : nil
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout).lineLimit(1).truncationMode(.tail).help(title)
            HStack(spacing: 8) {
                Text("\(app) · \(time(item.seconds))").font(.caption).foregroundStyle(.secondary)
                change("window-" + item.id, title, item.entries)
                if let suggestion, (try? TaskService.validatedTitle(suggestion)) != nil {
                    Button("Create “\(suggestion)”") { create(suggestion, item.entries) }.lineLimit(1).help("Creates this task and saves the time to it")
                }
            }.controlSize(.small)
        }
    }

    private func done(_ item: DayReview.Done) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(label(item.choice)) · \(time(item.seconds))").font(.callout).lineLimit(1)
            Text(item.sessions.isEmpty ? "Remembered" : "Saved").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Undo") { undo(item) }.controlSize(.small).accessibilityLabel("Undo review of \(label(item.choice))")
        }
    }

    private func notice(_ item: DayReview.Done) -> some View {
        HStack(spacing: 8) {
            Label(item.sessions.isEmpty ? "\(label(item.choice)) remembered" : "Saved to \(label(item.choice))", systemImage: "checkmark")
                .font(.callout).lineLimit(2).accessibilityIdentifier("review-notice")
            Button("Undo") { undo(item) }.controlSize(.small).accessibilityIdentifier("review-undo")
        }
    }

    private func change(_ id: String, _ name: String, _ entries: [TrialEntry]) -> some View {
        Button("Change…") { changing = id }.accessibilityLabel("Change \(name)").accessibilityIdentifier("review-change")
            .popover(isPresented: Binding(get: { changing == id }, set: { if !$0 { changing = nil } })) {
                TaskChooserView(store: store, extras: [("Leisure", .leisure), ("Work without a task", ActivityChoice(kind: .newTask))]) { choice in
                    changing = nil
                    confirm(entries, as: choice)
                }
            }
    }

    private func section(_ id: String, _ title: String, @ViewBuilder content: () -> some View) -> some View {
        let open = opened.contains(id)
        return VStack(alignment: .leading, spacing: 6) {
            Button { toggle(id) } label: { Label(title, systemImage: open ? "chevron.down" : "chevron.right").contentShape(Rectangle()) }
                .buttonStyle(.plain).font(.callout).accessibilityIdentifier("review-section-\(id)")
            if open { VStack(alignment: .leading, spacing: 6, content: content).padding(.leading, 12) }
        }
    }

    // MARK: Actions

    private func confirm(_ entries: [TrialEntry], as choice: ActivityChoice) {
        if trial.confirm(entries, as: choice, on: day) { latest = trial.log.entries.first { $0.id == entries.first?.id }?.review }
    }
    private func create(_ title: String, _ entries: [TrialEntry]) {
        guard let id = store.addTask(title: title) else { return }
        confirm(entries, as: ActivityChoice(kind: .task, taskID: id, title: title))
    }
    private func undo(_ item: DayReview.Done) { if trial.undo(item), latest == item.id { latest = nil } }
    private func toggle(_ id: String) { if opened.remove(id) == nil { opened.insert(id) } }

    // MARK: Texts

    private func label(_ choice: ActivityChoice) -> String {
        switch choice.kind {
        case .task: store.items.first { $0.id == choice.taskID }?.title ?? "Deleted task: \(choice.title ?? "unknown")"
        case .leisure: "Leisure"
        case .newTask: "Work without a task"
        case .unreadable: "Could not tell"
        }
    }
    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func time(_ seconds: TimeInterval) -> String { seconds < 60 ? "<1m" : DurationText.concise(Int64(seconds * 1000)) }
    /// Manual time only has a day, so it cannot be compared with the clock.
    private func hasManualTime(_ id: UUID?) -> Bool { store.activity.days[day]?.contains { $0.taskID == id && $0.provenance == .manual } ?? false }
}

/// Settings for the trial: the switch, and what is missing for it to work.
struct TrialSettingsView: View {
    let presence: PresenceMonitor
    @State private var confirmingDelete = false
    @State private var confirmingForget = false
    @State private var showsLearned = false

    var body: some View {
        let trial = presence.trial
        Toggle("Guess what I’m doing from the screen (trial)", isOn: Binding(get: { presence.settings.judgeScreen }, set: { on in
            var value = presence.settings
            value.judgeScreen = on
            presence.update(value)
            trial.refreshStatus()
            if on && trial.status != .unsupported && !trial.screenAllowed { ScreenReader.requestAccess() }
        }))
        .disabled(trial.status == .unsupported && !presence.settings.judgeScreen)
        .accessibilityIdentifier("trial-toggle")
        .onAppear { trial.refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in trial.refreshStatus() }
        if trial.status == .unsupported {
            Text("Needs macOS 26 and a Mac that supports Apple Intelligence.").font(.caption)
        } else if presence.settings.judgeScreen {
            if trial.status == .turnedOff { Label("Turn on Apple Intelligence in System Settings.", systemImage: "exclamationmark.triangle") }
            if trial.status == .preparing { Label("macOS is still preparing Apple Intelligence.", systemImage: "hourglass") }
            if !trial.screenAllowed {
                Label("Allow Disciplina under Screen Recording, then reopen it.", systemImage: "exclamationmark.triangle")
                Button("Open Privacy Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
            }
        }
        if presence.settings.judgeScreen {
            Toggle("Also learn from window titles while a timer runs", isOn: Binding(get: { presence.settings.learnFromTimers }, set: { on in
                var value = presence.settings
                value.learnFromTimers = on
                presence.update(value)
            })).accessibilityIdentifier("learn-timers-toggle")
        }
        Text("While no timer runs, Disciplina reads the front window’s title and text and matches them to your tasks on this Mac. Windows you answered for are recognized by their title alone. You confirm the guesses in Activity, and only then is time saved to a task. While a timer runs, only titles are used, never the screen. Pictures and text are not saved, window titles are. Password managers, excluded apps, and windows whose title mentions private browsing, banking or signing in are skipped.")
            .font(.caption)
        if !trial.memory.windows.isEmpty { learned(trial) }
        if !trial.log.entries.isEmpty {
            Button("Delete Guesses…", role: .destructive) { confirmingDelete = true }
                .confirmationDialog("Delete all guesses?", isPresented: $confirmingDelete) {
                    Button("Delete", role: .destructive) { trial.deleteLog() }
                } message: { Text("Your reviews and the accuracy score are deleted too. Time already saved and learned windows stay. This cannot be undone.") }
        }
    }

    private func learned(_ trial: ActivityTrial) -> some View {
        let windows = trial.memory.windows.values.sorted { ($0.lastSeen, $0.id) > ($1.lastSeen, $1.id) }
        return VStack(alignment: .leading, spacing: 8) {
            Button { showsLearned.toggle() } label: {
                Label("Learned windows (\(windows.count))", systemImage: showsLearned ? "chevron.down" : "chevron.right").contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("learned-windows")
            if showsLearned {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(windows) { window in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(window.title).lineLimit(1).help(window.title)
                                    Text("\(trial.name(for: window.bundleID)) · \(meaning(window))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button("Forget") { trial.forget(window.id) }.controlSize(.small).accessibilityLabel("Forget \(window.title)").accessibilityIdentifier("forget-window")
                            }
                        }
                    }
                }.frame(maxHeight: 200)
                Button("Forget All…", role: .destructive) { confirmingForget = true }
                    .confirmationDialog("Forget all learned windows?", isPresented: $confirmingForget) {
                        Button("Forget All", role: .destructive) { trial.forgetAll() }
                    } message: { Text("Guesses start from the screen again. Time already saved stays. This cannot be undone.") }
            }
        }
    }

    private func meaning(_ window: ActivityMemory.Window) -> String {
        if ActivityMemory.isMixed(window) { return "Used for different things" }
        guard let known = ActivityMemory.recall(window) else { return "Still learning" }
        return switch known.subject.kind {
        case .task: known.subject.title ?? "Task"
        case .leisure: "Leisure"
        case .newTask, .unreadable: "Work without a task"
        }
    }
}

/// Searchable task list, latest changed first. Open tasks come before completed ones; those are included because work is often noticed late.
struct TaskChooserView: View {
    let store: TaskStore
    /// Answers other than a task, listed first while nothing is searched.
    var extras: [(String, ActivityChoice)] = []
    let choose: (ActivityChoice) -> Void
    @State private var search = ""
    @FocusState private var focused: Bool

    private var matches: [TodoItem] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = (text.isEmpty ? store.items : store.items.filter { $0.title.localizedStandardContains(text) })
            .sorted { $0.updatedAt > $1.updatedAt }
        return Array((found.filter { !$0.isCompleted } + found.filter(\.isCompleted)).prefix(50))
    }

    private func answer(_ task: TodoItem) -> ActivityChoice { ActivityChoice(kind: .task, taskID: task.id, title: task.title) }

    var body: some View {
        let matches = matches
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search tasks", text: $search).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if !search.isEmpty, let first = matches.first { choose(answer(first)) } }
                .accessibilityIdentifier("task-chooser-search")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if search.isEmpty && !extras.isEmpty {
                        ForEach(extras, id: \.0) { extra in
                            Button { choose(extra.1) } label: {
                                Text(extra.0).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        Divider()
                    }
                    ForEach(matches) { task in
                        Button { choose(answer(task)) } label: {
                            HStack {
                                Text(task.title).lineLimit(1)
                                Spacer(minLength: 8)
                                if task.isCompleted { Text("Completed").font(.caption).foregroundStyle(.secondary) }
                            }.padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if matches.isEmpty { Text("No matching tasks").foregroundStyle(.secondary).padding(6) }
                }
            }.frame(height: 220)
        }.padding(12).frame(width: 320).onAppear { focused = true }
    }
}
