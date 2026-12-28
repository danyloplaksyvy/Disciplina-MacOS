import SwiftUI

/// The first page: today, what to do next, and how the goals are going.
struct OverviewView: View {
    let store: TaskStore
    let advice: AdviceMonitor
    let trial: ActivityTrial
    let route: MainRoute
    let isVisible: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Overview").font(.largeTitle.bold()).accessibilityIdentifier("overview-heading")
            StoreErrorView(store: store)
            // The other pages change the same data, so nothing is worked out while this one is hidden.
            if isVisible {
                let _ = store.calendarRevision
                if let data = advice.data() { content(data) }
                else { Text("Progress is unavailable until recovery succeeds.").foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func content(_ data: ProgressData) -> some View {
        let paces = GoalPace.all(data)
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) { today(data).frame(minWidth: 260); week(data).frame(minWidth: 320) }.fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 16) { today(data); week(data) }
                }
                recommendations(data)
                goals(paces)
            }.frame(maxWidth: 860, alignment: .leading).padding(.trailing, 8).padding(.bottom, 8)
        }.accessibilityIdentifier("overview")
    }

    // MARK: Today and this week

    private func today(_ data: ProgressData) -> some View {
        let day = data.today, left = store.dailyPlan.today.count, done = store.dailyPlan.completed.count
        let saved = data.entries(on: [day]).milliseconds
        let unreviewed = trial.review(of: day).seconds
        return card("Today") {
            LiveText { [store] in DurationText.concise(saved + (store.timer.pendingActivity[day] ?? 0)) }.font(.title.monospacedDigit())
            Text(left + done == 0 ? "Nothing planned" : "\(done) of \(GoalPace.counted(left + done, "planned task")) done")
                .foregroundStyle(.secondary).accessibilityIdentifier("overview-today")
            if unreviewed >= 60 {
                Button("\(DurationText.concise(Int64(unreviewed * 1000))) to review") { route.openDailyReview() }.buttonStyle(.link).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("overview-daily-review")
            }
            Button("Open Tasks") { route.destination = .tasks }.buttonStyle(.link).foregroundStyle(Theme.accent)
        }
    }

    private func week(_ data: ProgressData) -> some View {
        let week = WeekTotals(data)
        let parts = [("Work", week.work), ("Leisure", week.leisure), ("Unclassified", week.unclassified)].filter { $0.1 >= 60_000 }
        return card("This week") {
            Text(DurationText.concise(week.total)).font(.title.monospacedDigit())
            Text(week.comparison).foregroundStyle(.secondary)
            if !parts.isEmpty { Text(parts.map { "\($0.0) \(DurationText.concise($0.1))" }.joined(separator: " · ")).font(.callout) }
            Button("Open Weekly Review") { route.openWeeklyReview() }.buttonStyle(.link).foregroundStyle(Theme.accent).accessibilityIdentifier("overview-weekly-review")
        }
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }

    // MARK: Recommendations

    private func recommendations(_ data: ProgressData) -> some View {
        let items = advice.current(data)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Recommendations").font(.title3.bold())
            if items.isEmpty {
                Text(data.activeGoals.isEmpty ? "Create a goal, and advice based on your progress will appear here." : "Nothing needs your attention.")
                    .foregroundStyle(.secondary).accessibilityIdentifier("advice-empty")
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                    Text(item.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        actions(item, goals: store.goals(in: .active))
                        Button("Not Now") { advice.dismiss(item) }.accessibilityLabel("Not now: \(item.title)").accessibilityIdentifier("advice-dismiss")
                            .help("Hide this for 7 days")
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityElement(children: .contain).accessibilityIdentifier("advice-\(item.kind.rawValue)")
            }
        }
    }

    @ViewBuilder private func actions(_ item: Recommendation, goals: [Goal]) -> some View {
        switch item.action {
        case .openGoal:
            Button("Open Goal") { advice.perform(item) }.buttonStyle(.borderedProminent).accessibilityIdentifier("advice-open-goal")
        case .plan:
            Button(item.kind == .leftover ? "Move to Today" : "Plan for Today") { advice.perform(item) }
                .buttonStyle(.borderedProminent).accessibilityIdentifier("advice-plan")
        case .linkGoal:
            Menu("Choose Goal") {
                ForEach(goals) { goal in Button(goal.title) { advice.perform(item, goalID: goal.id) } }
            }.fixedSize().accessibilityIdentifier("advice-link")
        case .setType:
            ForEach(TaskType.allCases, id: \.self) { type in
                Button(type.title) { advice.perform(item, type: type) }.accessibilityIdentifier("advice-type-\(type.rawValue)")
            }
        }
    }

    // MARK: Goals

    private func goals(_ paces: [GoalPace]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Goals").font(.title3.bold())
            if paces.isEmpty {
                Text("No active goals.").foregroundStyle(.secondary)
                Button("Open Goals") { route.destination = .goals }
            }
            ForEach(paces) { pace in
                HStack(spacing: 12) {
                    Button { route.openGoal(pace.id) } label: { row(pace) }.buttonStyle(.plain)
                        .accessibilityLabel(["\(pace.goal.title). \(pace.summary).", pace.measure.map { "\($0.text)." }, pace.weekText].compactMap { $0 }.joined(separator: " "))
                        .accessibilityHint("Opens the goal").accessibilityIdentifier("overview-goal")
                    QuickProgressButton(goal: pace.goal, store: store)
                }
                if pace.id != paces.last?.id { Divider() }
            }
            if paces.contains(where: { $0.daysLeft != nil && $0.count > 0 }) {
                Text("Pace compares progress with the active days used so far. Today is not counted, and all milestones count as equally large.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ pace: GoalPace) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(pace.goal.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 12)
                    if pace.count > 0 { Text("\(pace.completed.formatted()) of \(pace.count.formatted())").font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
                }
                // Otherwise its role replaces the row's, and VoiceOver does not say that the row is a button.
                if pace.count > 0 { ProgressView(value: Double(min(pace.completed, pace.count)), total: Double(pace.count))
                    .progressViewStyle(AccentProgressStyle()).accessibilityHidden(true) }
                Label(pace.summary, systemImage: pace.needsAttention ? "exclamationmark.circle" : [.onPace, .finished, .reached].contains(pace.state) ? "checkmark.circle" : "circle.dashed")
                    .font(.callout).foregroundStyle(pace.needsAttention ? Theme.accent : .primary)
                Text([pace.weekText.isEmpty ? pace.measure?.text : pace.weekText, pace.nextMilestone.map { "Next: \($0)" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
        }.padding(.vertical, 6).contentShape(Rectangle())
    }
}
