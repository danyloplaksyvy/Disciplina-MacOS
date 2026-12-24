import SwiftUI

/// The trial's decisions for one day, each to confirm or correct.
struct TrialDecisionsView: View {
    let presence: PresenceMonitor
    let store: TaskStore
    let day: LocalDay
    @State private var correcting: UUID?
    @State private var showsAll = false
    private static let limit = 15

    var body: some View {
        let trial = presence.trial
        let entries = store.unavailable ? [] : trial.entries(on: day)
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Trial decisions").font(.headline).accessibilityIdentifier("trial-heading")
                Text("What Disciplina thinks you were doing. Nothing here is recorded on tasks.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(scoreText(trial.log)).font(.caption).accessibilityIdentifier("trial-score")
                ForEach(showsAll ? entries : Array(entries.prefix(Self.limit))) { row($0) }
                if entries.count > Self.limit {
                    Button(showsAll ? "Show Fewer" : "Show All \(entries.count)") { showsAll.toggle() }.controlSize(.small)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trial-section")
        }
    }

    private func scoreText(_ log: TrialLog) -> String {
        let sure = log.score(sure: true), check = log.score(sure: false)
        guard sure.total + check.total > 0 else { return "Mark decisions right or wrong to see how accurate it is." }
        return "Right so far: sure \(sure.right) of \(sure.total), unsure \(check.right) of \(check.total)"
    }

    private func label(_ choice: ActivityChoice) -> String {
        switch choice.kind {
        case .task: store.items.first { $0.id == choice.taskID }?.title ?? choice.title ?? "Deleted task"
        case .leisure: "Leisure"
        case .newTask: choice.title.map { "New task: \($0)" } ?? "Work without a task"
        case .unreadable: "Could not tell"
        }
    }

    private func row(_ entry: TrialEntry) -> some View {
        let trial = presence.trial
        let time = "\(entry.start.formatted(date: .omitted, time: .shortened))–\(entry.end.formatted(date: .omitted, time: .shortened))"
        let app = trial.name(for: entry.bundleID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(label(entry.choice)).fontWeight(.medium).lineLimit(2)
                Spacer()
                if entry.choice.kind != .unreadable {
                    Text(entry.sure ? "Sure" : "Check").font(.caption).foregroundStyle(entry.sure ? Color.secondary : Theme.accent)
                }
            }
            Text("\(time) · \(app)\(entry.windowTitle.isEmpty ? "" : " · \(entry.windowTitle)")")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(entry.windowTitle)
            HStack(spacing: 8) {
                if entry.reviewed {
                    Label(entry.correction.map { "Was: \(label($0))" } ?? "Right", systemImage: entry.correction == nil ? "checkmark" : "arrow.uturn.right")
                        .font(.caption).lineLimit(1)
                    Button("Undo") { presence.trial.undoReview(entry.id) }
                } else {
                    if entry.choice.kind != .unreadable {
                        Button("Right") { presence.trial.review(entry.id) }.accessibilityIdentifier("trial-right")
                    }
                    Button(entry.choice.kind == .unreadable ? "Tell It…" : "Wrong…") { correcting = entry.id }
                        .accessibilityIdentifier("trial-wrong")
                        .popover(isPresented: Binding(get: { correcting == entry.id }, set: { if !$0 { correcting = nil } })) {
                            TaskChooserView(store: store, extras: [("Leisure", .leisure), ("Work without a task", ActivityChoice(kind: .newTask))]) { choice in
                                correcting = nil
                                presence.trial.review(entry.id, correction: choice)
                            }
                        }
                }
            }.controlSize(.small)
        }.padding(.vertical, 2)
    }
}

/// Settings for the trial: the switch, and what is missing for it to work.
struct TrialSettingsView: View {
    let presence: PresenceMonitor
    @State private var confirmingDelete = false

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
        Text("While no timer runs, Disciplina reads the front window’s title and text and matches them to your tasks on this Mac. You review the guesses in Activity; many will be wrong, and nothing is recorded on tasks. Pictures and text are not saved, window titles are. Password managers, excluded apps, and windows whose title mentions private browsing, banking or signing in are skipped.")
            .font(.caption)
        if !trial.log.entries.isEmpty {
            Button("Delete Trial Decisions…", role: .destructive) { confirmingDelete = true }
                .confirmationDialog("Delete all trial decisions?", isPresented: $confirmingDelete) {
                    Button("Delete", role: .destructive) { trial.deleteLog() }
                } message: { Text("Your reviews and the accuracy score are deleted too. This cannot be undone.") }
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
