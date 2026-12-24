import SwiftUI

/// Blocks of use without a timer on one day, each to assign to a task or dismiss.
struct UntrackedTimeView: View {
    let presence: PresenceMonitor
    let store: TaskStore
    let day: LocalDay
    @State private var choosing: Date?

    var body: some View {
        let blocks = store.unavailable ? [] : presence.untrackedBlocks(on: day)
        if !blocks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Untracked").font(.headline)
                    Spacer()
                    Text(DurationText.concise(blocks.reduce(0) { $0 + $1.milliseconds })).monospacedDigit()
                }.accessibilityElement(children: .combine).accessibilityIdentifier("untracked-heading")
                Text("Time at your Mac without a timer. It counts only after you assign it.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(blocks) { row($0) }
            }
            .padding(12)
            .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("untracked-section")
        }
    }

    private func row(_ block: UntrackedBlock) -> some View {
        let apps = block.apps.prefix(3).map { presence.untracked.name(for: $0.bundleID) }.joined(separator: ", ")
        let range = "\(block.start.formatted(date: .omitted, time: .shortened))–\(block.end.formatted(date: .omitted, time: .shortened))"
        let suggestion = presence.suggestion(for: block)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(range) · \(apps)").lineLimit(2)
                Spacer()
                Text(block.milliseconds < 60_000 ? "<1m" : DurationText.concise(block.milliseconds)).monospacedDigit()
            }.accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                if let suggestion {
                    Button { presence.assign(block, to: suggestion.id) } label: {
                        Text("Assign to “\(suggestion.title)”").lineLimit(1).truncationMode(.middle)
                    }.help("Assign to “\(suggestion.title)”").accessibilityIdentifier("untracked-assign")
                }
                Button("Choose Task…") { choosing = block.id }
                    .accessibilityIdentifier("untracked-choose")
                    .popover(isPresented: Binding(get: { choosing == block.id }, set: { if !$0 { choosing = nil } })) {
                        TaskChooserView(store: store) { id in
                            choosing = nil
                            presence.assign(block, to: id)
                        }
                    }
                Spacer(minLength: 0)
                Button("Dismiss") { presence.untracked.dismiss(block) }
                    .help("Remove this time from the log without counting it")
                    .accessibilityIdentifier("untracked-dismiss")
            }.controlSize(.small)
        }.padding(.vertical, 2)
    }
}

/// Searchable task list, latest changed first. Open tasks come before completed ones; those are included because work is often noticed late.
private struct TaskChooserView: View {
    let store: TaskStore
    let choose: (UUID) -> Void
    @State private var search = ""
    @FocusState private var focused: Bool

    private var matches: [TodoItem] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = (text.isEmpty ? store.items : store.items.filter { $0.title.localizedStandardContains(text) })
            .sorted { $0.updatedAt > $1.updatedAt }
        return Array((found.filter { !$0.isCompleted } + found.filter(\.isCompleted)).prefix(50))
    }

    var body: some View {
        let matches = matches
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search tasks", text: $search).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let first = matches.first { choose(first.id) } }
                .accessibilityIdentifier("untracked-search")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matches) { task in
                        Button { choose(task.id) } label: {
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
