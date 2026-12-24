import Foundation

struct BackupDocument: Codable {
    let formatVersion: Int
    let exportedAt: Date
    var tasks: [TodoItem]
    var sessions: [WorkSession]
    var goals: [Goal]
    var milestones: [Milestone]
    var series: [RecurrenceSeries]
    var goalEntries: [GoalEntry]
    init(snapshot: TaskSnapshot, date: Date = Date()) {
        formatVersion = 10; goalEntries = snapshot.goalEntries; goals = snapshot.goals; milestones = snapshot.milestones; series = snapshot.series; exportedAt = date; tasks = snapshot.tasks; sessions = snapshot.sessions
    }
    @MainActor func validatedSnapshot() throws -> TaskSnapshot {
        guard (1...10).contains(formatVersion) else { throw DataError.unsupportedVersion }
        var snapshot = TaskSnapshot(tasks: tasks, sessions: sessions, series: formatVersion >= 3 ? series : [], goals: formatVersion >= 4 ? goals : [], milestones: formatVersion >= 4 ? milestones : [],
                                    goalEntries: formatVersion >= 10 ? goalEntries : [])
        if formatVersion < 3 { for i in snapshot.tasks.indices { snapshot.tasks[i].seriesID = nil; snapshot.tasks[i].scheduledDay = nil } }
        if formatVersion < 4 {
            for i in snapshot.tasks.indices { snapshot.tasks[i].goalID = nil }
            for i in snapshot.sessions.indices { snapshot.sessions[i].goalIDAtStart = nil }
            for i in snapshot.series.indices { snapshot.series[i].futureGoalID = nil }
        }
        for i in snapshot.tasks.indices { snapshot.tasks[i].appearance = formatVersion < 5 ? nil : snapshot.tasks[i].appearance?.normalized }
        for i in snapshot.series.indices { snapshot.series[i].futureAppearance = formatVersion < 5 ? nil : snapshot.series[i].futureAppearance?.normalized }
        if formatVersion < 5 { for i in snapshot.sessions.indices { snapshot.sessions[i].allocations = nil; snapshot.sessions[i].legacyDay = nil } }
        if formatVersion < 6 { for i in snapshot.tasks.indices { snapshot.tasks[i].plannedDay = nil; snapshot.tasks[i].planOrder = nil } }
        if formatVersion < 7 {
            for i in snapshot.tasks.indices { snapshot.tasks[i].taskType = nil }
            for i in snapshot.series.indices { snapshot.series[i].futureTaskType = nil }
        }
        // Older formats have no manual order; tasks keep their recency order until moved.
        if formatVersion < 8 { for i in snapshot.tasks.indices { snapshot.tasks[i].listOrder = nil } }
        if formatVersion < 10 {
            for i in snapshot.goals.indices { snapshot.goals[i].measure = nil; snapshot.goals[i].activeDays = nil; snapshot.goals[i].weeklyMinutes = nil }
            for i in snapshot.tasks.indices { snapshot.tasks[i].goalAmount = nil }
            for i in snapshot.series.indices { snapshot.series[i].futureGoalAmount = nil }
        }
        try snapshot.validate()
        return snapshot
    }
    enum CodingKeys: String, CodingKey { case formatVersion, exportedAt, tasks, sessions, series, goals, milestones, goalEntries }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try values.decode(Int.self, forKey: .formatVersion)
        exportedAt = try values.decode(Date.self, forKey: .exportedAt)
        tasks = try values.decode([TodoItem].self, forKey: .tasks)
        sessions = try values.decode([WorkSession].self, forKey: .sessions)
        goals = formatVersion >= 4 ? try values.decode([Goal].self, forKey: .goals) : []
        milestones = formatVersion >= 4 ? try values.decode([Milestone].self, forKey: .milestones) : []
        series = formatVersion >= 3 ? try values.decode([RecurrenceSeries].self, forKey: .series) : []
        goalEntries = formatVersion >= 10 ? try values.decode([GoalEntry].self, forKey: .goalEntries) : []
    }
    static func decode(_ data: Data) throws -> BackupDocument {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(Self.self, from: data)
    }
    func encode() throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
