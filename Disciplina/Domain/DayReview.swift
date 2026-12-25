import Foundation

/// A stretch of time found by the app, ready to be saved on a task.
struct DetectedStretch: Equatable, Sendable {
    let start: Date
    let end: Date
    let milliseconds: Int64
}

/// One day's guesses, gathered by what they were for, so that a day takes a few clicks to review.
struct DayReview: Equatable {
    static let smallest: TimeInterval = 2 * 60
    /// Short pauses inside one activity do not split it into several sessions.
    static let gap: TimeInterval = 5 * 60

    struct Window: Equatable, Identifiable {
        let id: String
        let bundleID: String
        let title: String
        let entries: [TrialEntry]
        let seconds: TimeInterval
    }
    struct Group: Equatable, Identifiable {
        let id: String
        /// What it is taken for, with that day's task.
        let choice: ActivityChoice
        let entries: [TrialEntry]
        /// The longest first.
        let windows: [Window]
        /// Time not yet covered by a session.
        let stretches: [DetectedStretch]
        let seconds: TimeInterval
        var sure: Bool { entries.allSatisfy(\.sure) }
        var milliseconds: Int64 { stretches.reduce(0) { $0 + $1.milliseconds } }
    }
    /// Reviewed together, and undone together.
    struct Done: Equatable, Identifiable {
        let id: UUID
        let choice: ActivityChoice
        let entries: [TrialEntry]
        let seconds: TimeInterval
        var sessions: [UUID] { entries.first?.sessions ?? [] }
    }

    var pending: [Group] = []
    /// Pieces too short to ask about.
    var other: [TrialEntry] = []
    var done: [Done] = []

    /// Time still to review.
    var seconds: TimeInterval { pending.reduce(0) { $0 + $1.seconds } }

    init(entries: [TrialEntry], items: [TodoItem], sessions: [WorkSession], day: LocalDay, now: Date, calendar: Calendar) {
        guard let first = entries.map(\.start).min(), let last = entries.map(\.interval.end).max() else { return }
        let open = entries.filter { !$0.reviewed }.sorted { $0.start < $1.start }
        let taken = Self.taken(sessions.filter { $0.startedAt < last && ($0.endedAt ?? now) > first }, now: now)
        // Many guesses share few choices, and finding a choice's task looks through all tasks.
        var known: [ActivityChoice: ActivityChoice] = [:]
        func resolve(_ choice: ActivityChoice) -> ActivityChoice {
            if let found = known[choice] { return found }
            let found = Self.resolve(choice, items: items, day: day, calendar: calendar)
            known[choice] = found
            return found
        }
        var order: [String] = [], groups: [String: (ActivityChoice, [TrialEntry])] = [:]
        for entry in open {
            let choice = resolve(entry.choice), id = Self.id(choice)
            if groups[id] == nil { order.append(id); groups[id] = (choice, []) }
            groups[id]!.1.append(entry)
        }
        for id in order {
            let (choice, mine) = groups[id]!, seconds = Self.length(Self.union(mine.map(\.interval)))
            guard seconds >= Self.smallest else { other += mine; continue }
            pending.append(Group(id: id, choice: choice, entries: mine, windows: Self.windows(mine),
                                 stretches: Self.stretches(mine, others: open.filter { entry in !mine.contains { $0.id == entry.id } }.map(\.interval), taken: taken), seconds: seconds))
        }
        pending.sort { ($0.seconds, $1.id) > ($1.seconds, $0.id) }
        other.sort { $0.start < $1.start }
        // Reviews from before 1.9.0 have no id of their own; each stands alone.
        done = Dictionary(grouping: entries.filter(\.reviewed)) { $0.review ?? $0.id }.map { id, values in
            let values = values.sorted { $0.start < $1.start }
            return Done(id: id, choice: resolve(values[0].correction ?? values[0].choice),
                        entries: values, seconds: Self.length(Self.union(values.map(\.interval))))
        }.sorted { ($0.entries[0].start, $0.id.uuidString) < ($1.entries[0].start, $1.id.uuidString) }
    }

    /// Part of a group, for correcting single windows.
    static func stretches(of entries: [TrialEntry], all: [TrialEntry], sessions: [WorkSession], now: Date) -> [DetectedStretch] {
        stretches(entries, others: all.filter { entry in !entry.reviewed && !entries.contains { $0.id == entry.id } }.map(\.interval), taken: taken(sessions, now: now))
    }

    /// The same task under that day's id. A guess for a task that is gone keeps its old id and title.
    static func resolve(_ choice: ActivityChoice, items: [TodoItem], day: LocalDay, calendar: Calendar) -> ActivityChoice {
        guard choice.kind == .task, let task = ActivitySubject(choice, items: items)?.task(on: day, items: items, calendar: calendar) else { return choice }
        return ActivityChoice(kind: .task, taskID: task.id, title: task.title)
    }

    // MARK: Time

    private static func id(_ choice: ActivityChoice) -> String { choice.kind == .task ? "task-" + (choice.taskID?.uuidString ?? choice.title ?? "") : choice.kind.rawValue }

    private static func windows(_ entries: [TrialEntry]) -> [Window] {
        Dictionary(grouping: entries) { ActivityMemory.key(bundleID: $0.bundleID, title: $0.windowTitle) ?? $0.bundleID }.map { key, values in
            Window(id: key, bundleID: values[0].bundleID, title: values.last!.windowTitle, entries: values, seconds: length(union(values.map(\.interval))))
        }.sorted { ($0.seconds, $1.id) > ($1.seconds, $0.id) }
    }

    /// Clock time that sessions already cover. Manual entries only have a day.
    private static func taken(_ sessions: [WorkSession], now: Date) -> [DateInterval] {
        union(sessions.compactMap { session in
            let end = session.endedAt ?? now
            return session.origin == .manual || end <= session.startedAt ? nil : DateInterval(start: session.startedAt, end: end)
        })
    }

    private static func stretches(_ entries: [TrialEntry], others: [DateInterval], taken: [DateInterval]) -> [DetectedStretch] {
        let free = subtract(taken, from: union(entries.map(\.interval)))
        // Something else in between belongs to that, so it is not bridged.
        let blocked = union(others + taken)
        var result: [(start: Date, end: Date, seconds: TimeInterval)] = []
        for part in free {
            if let last = result.last, part.start.timeIntervalSince(last.end) <= gap,
               !blocked.contains(where: { $0.start < part.start && $0.end > last.end }) {
                result[result.count - 1] = (last.start, part.end, last.seconds + part.duration)
            } else { result.append((part.start, part.end, part.duration)) }
        }
        return result.compactMap { let ms = Int64($0.seconds * 1000); return ms >= 1000 ? DetectedStretch(start: $0.start, end: $0.end, milliseconds: ms) : nil }
    }

    static func length(_ parts: [DateInterval]) -> TimeInterval { parts.reduce(0) { $0 + $1.duration } }

    static func union(_ parts: [DateInterval]) -> [DateInterval] {
        parts.sorted { $0.start < $1.start }.reduce(into: []) { result, part in
            if let last = result.last, part.start <= last.end { result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, part.end)) }
            else { result.append(part) }
        }
    }

    /// Both lists are sorted and free of overlaps.
    static func subtract(_ taken: [DateInterval], from parts: [DateInterval]) -> [DateInterval] {
        parts.flatMap { part -> [DateInterval] in
            var start = part.start, result: [DateInterval] = []
            for block in taken where block.end > part.start && block.start < part.end {
                if block.start > start { result.append(DateInterval(start: start, end: block.start)) }
                start = max(start, block.end)
            }
            if start < part.end { result.append(DateInterval(start: start, end: part.end)) }
            return result
        }
    }
}
