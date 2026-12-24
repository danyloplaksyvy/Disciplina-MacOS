import SwiftUI

/// Popover banner for an idle pause or a "no timer running" reminder.
struct PresenceBannerView: View {
    let presence: PresenceMonitor
    let store: TaskStore

    var body: some View {
        if let idle = presence.idle {
            banner(symbol: "moon.zzz", title: "Paused while you were away",
                   detail: "“\(title(idle.taskID))” stopped at your last activity. \(minutes(idle.trimmedMilliseconds)) idle not counted.") {
                Button("Resume") { presence.resumeIdle() }.keyboardShortcut(.defaultAction)
                if idle.trimmedMilliseconds > 0 { Button("Keep Idle Time") { presence.keepIdleTime() } }
                Spacer()
                Button("Dismiss") { presence.dismissIdle() }
            }.accessibilityIdentifier("presence-idle-banner")
        } else if let nudge = presence.nudge, store.timer.runningTaskID == nil {
            if let id = nudge.taskID {
                banner(symbol: "clock.badge.exclamationmark", title: "Working without a timer?",
                       detail: "Start timing “\(title(id))”, or pick another task below.") {
                    Button("Start Timer") { presence.startSuggested() }.keyboardShortcut(.defaultAction)
                    Spacer()
                    Button("Not Now") { presence.notNow() }
                }.accessibilityIdentifier("presence-nudge-banner")
            } else {
                banner(symbol: "clock.badge.exclamationmark", title: "Working without a timer?",
                       detail: "Start a timer on a task below to keep your time accurate.") {
                    Spacer()
                    Button("Not Now") { presence.notNow() }
                }.accessibilityIdentifier("presence-nudge-banner")
            }
        }
    }

    private func title(_ id: UUID) -> String { store.items.first { $0.id == id }?.title ?? "your task" }

    private func minutes(_ milliseconds: Int64) -> String {
        let value = Int((Double(milliseconds) / 60_000).rounded())
        return value < 1 ? "Under a minute" : "\(value) min"
    }

    private func banner<Actions: View>(symbol: String, title: String, detail: String,
                                       @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { actions() }.controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .contain)
    }
}

/// Popover line with today's untracked total; opens the list in Activity.
struct UntrackedTodayButton: View {
    let presence: PresenceMonitor
    let store: TaskStore
    let openMain: () -> Void

    var body: some View {
        let total = presence.untrackedBlocks(on: store.today).reduce(Int64(0)) { $0 + $1.milliseconds }
        if total > 0 {
            Button { presence.untracked.requestShow(); openMain() } label: {
                HStack {
                    Label("\(total < 60_000 ? "<1m" : DurationText.concise(total)) untracked today", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityIdentifier("untracked-today")
        }
    }
}

/// Settings for idle auto-pause, reminders and excluded apps.
struct PresenceSettingsSection: View {
    let presence: PresenceMonitor
    @State private var confirmingDelete = false

    private func binding<Value>(_ keyPath: WritableKeyPath<PresenceSettings, Value>) -> Binding<Value> {
        Binding(get: { presence.settings[keyPath: keyPath] },
                set: { var value = presence.settings; value[keyPath: keyPath] = $0; presence.update(value) })
    }

    private var candidates: [NSRunningApplication] {
        let excluded = Set(presence.settings.excludedBundleIDs)
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .filter { app in app.bundleIdentifier.map { !excluded.contains($0) && seen.insert($0).inserted } ?? false }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    var body: some View {
        Section("Activity") {
            Toggle("Pause the timer when I’m away", isOn: binding(\.idlePauseEnabled))
                .accessibilityIdentifier("presence-idle-toggle")
            if presence.settings.idlePauseEnabled {
                Stepper("After \(presence.settings.idlePauseMinutes) \(presence.unitName) without keyboard or mouse",
                        value: binding(\.idlePauseMinutes), in: PresenceSettings.idleRange)
            }
            Toggle("Remind me when no timer is running", isOn: binding(\.nudgeEnabled))
                .accessibilityIdentifier("presence-nudge-toggle")
            if presence.settings.nudgeEnabled {
                Stepper("After \(presence.settings.nudgeMinutes) \(presence.unitName) of activity",
                        value: binding(\.nudgeMinutes), in: PresenceSettings.nudgeRange, step: 5)
            }
            Toggle("Log apps used without a timer", isOn: binding(\.recordUntracked))
                .accessibilityIdentifier("untracked-toggle")
            Text("Review the log in Activity and assign the time to tasks. It holds app names and times only, never window titles, websites or typing. It stays on this Mac and out of backups.")
                .font(.caption)
            Stepper("Keep the log for \(presence.settings.retentionDays) \(presence.settings.retentionDays == 1 ? "day" : "days")",
                    value: binding(\.retentionDays), in: PresenceSettings.retentionRange)
            Button("Delete Log…", role: .destructive) { confirmingDelete = true }
                .disabled(presence.untracked.log.spans.isEmpty)
                .confirmationDialog("Delete the log of untracked time?", isPresented: $confirmingDelete) {
                    Button("Delete Log", role: .destructive) { presence.untracked.deleteLog() }
                } message: { Text("Time you already assigned to tasks is kept. This cannot be undone.") }
            LabeledContent("Excluded apps") {
                Menu("Add App") {
                    ForEach(candidates, id: \.processIdentifier) { app in
                        Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                            guard let id = app.bundleIdentifier else { return }
                            var value = presence.settings
                            value.excludedBundleIDs.append(id)
                            presence.update(value)
                        }
                    }
                }.fixedSize()
            }
            ForEach(presence.settings.excludedBundleIDs, id: \.self) { id in
                HStack {
                    Text(Self.name(for: id))
                    Spacer()
                    Button("Remove") {
                        var value = presence.settings
                        value.excludedBundleIDs.removeAll { $0 == id }
                        presence.update(value)
                    }.accessibilityLabel("Remove \(Self.name(for: id))")
                }
            }
            Text("In excluded apps, such as a video player or a game, Disciplina won’t remind you, pause the timer or log untracked time. It only checks whether you’re using the keyboard or mouse and which app is in front. Nothing leaves this Mac.")
                .font(.caption)
        }
    }

    static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
