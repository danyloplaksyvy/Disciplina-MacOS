import Foundation
import Observation

struct TimeSample {
    let awake: Double
    let continuous: Double
    let date: Date
}

@MainActor
final class TimeSource {
    private let awakeOrigin = SuspendingClock.now
    private let continuousOrigin = ContinuousClock.now
    func sample() -> TimeSample {
        func seconds(_ duration: Duration) -> Double {
            let parts = duration.components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
        return TimeSample(awake: seconds(awakeOrigin.duration(to: .now)),
                          continuous: seconds(continuousOrigin.duration(to: .now)), date: Date())
    }
}

/// Time removed from the end of a session that `pauseIdle` closed.
struct IdleTrim: Equatable, Sendable {
    let taskID: UUID
    let trimmedMilliseconds: Int64
    let before: WorkSession
    let after: WorkSession
}

extension WorkSession {
    /// Removes measured time from the end of the session, latest day first.
    mutating func trimTrailing(milliseconds: Int64) {
        let trim = min(max(0, milliseconds), accumulatedMilliseconds)
        accumulatedMilliseconds -= trim
        guard allocations != nil else { return }
        var remaining = trim, emptied = Set<UUID>()
        for index in allocations!.indices.reversed() where remaining > 0 {
            let part = min(remaining, allocations![index].milliseconds)
            guard part > 0 else { continue }
            allocations![index].milliseconds -= part
            remaining -= part
            if allocations![index].milliseconds == 0 { emptied.insert(allocations![index].id) }
        }
        allocations!.removeAll { emptied.contains($0.id) }
    }
}

@MainActor @Observable
final class TimerCoordinator {
    private let repository: any TaskRepository
    private let sample: () -> TimeSample
    private let makeID: () -> UUID
    private let calendar: () -> Calendar
    private var trusted: TimeSample?
    private var trustedCalendar: Calendar?
    private(set) var running: WorkSession?
    /// Changes only when timing starts, stops or switches task, unlike `running`, which
    /// is replaced at every checkpoint. Rows read these so a checkpoint does not redraw them.
    private(set) var runningTaskID: UUID?
    private(set) var runningGoalID: UUID?
    private(set) var elapsedMilliseconds: Int64 = 0
    private(set) var failure: String?
    var onCommit: (() -> Void)?

    init(repository: any TaskRepository, sample: (() -> TimeSample)? = nil,
         makeID: @escaping () -> UUID = UUID.init, calendar: @escaping () -> Calendar = { LocalDay.calendar() }) {
        self.repository = repository
        let source = TimeSource()
        self.sample = sample ?? { source.sample() }
        self.makeID = makeID
        self.calendar = calendar
    }

    var pendingActivity: [LocalDay: Int64] {
        guard failure == nil, let running, let trusted, let trustedCalendar else { return [:] }
        let delta = max(0, elapsedMilliseconds - running.accumulatedMilliseconds)
        var overlay = running; overlay.allocations = []
        do { try overlay.allocate(milliseconds: delta, from: trusted.date, calendar: trustedCalendar, makeID: { running.id }) }
        catch { return [:] }
        var days: [LocalDay: Int64] = [:]
        for value in overlay.allocations ?? [] { days[value.day, default: 0] += value.milliseconds }
        return days
    }

    func recover() throws {
        do {
        var state = try repository.snapshot()
        try state.validate()
        let before = state
        for i in state.sessions.indices where state.sessions[i].allocations == nil && state.sessions[i].legacyDay == nil {
            state.sessions[i].legacyDay = LocalDay(state.sessions[i].startedAt, calendar: calendar())
        }
        if state.sessions.contains(where: { $0.endedAt == nil }) {
            state.closeInterrupted()
        }
        if state != before { try repository.commit(state) }
        setRunning(nil, at: nil, calendar: nil)
        failure = nil
        } catch { freeze(error); throw error }
    }

    private func duration(at now: TimeSample) throws -> Int64 {
        guard let running, let trusted else { return 0 }
        let awake = now.awake - trusted.awake
        let continuous = now.continuous - trusted.continuous
        guard awake.isFinite, awake >= 0, continuous.isFinite, continuous >= 0,
              now.date.timeIntervalSince1970.isFinite else { throw DataError.invalidSnapshot }
        let delta = (now.awake * 1000).rounded(.down) - (trusted.awake * 1000).rounded(.down)
        guard delta.isFinite, delta < Double(Int64.max) else { throw DataError.invalidSnapshot }
        let sum = running.accumulatedMilliseconds.addingReportingOverflow(Int64(delta))
        guard !sum.overflow else { throw DataError.invalidSnapshot }
        return sum.partialValue
    }

    /// One presentation tick. Only checkpoint boundaries write to disk.
    func tick() {
        guard let trusted, let trustedCalendar, failure == nil else { return }
        let now = sample()
        let currentCalendar = calendar()
        do {
            elapsedMilliseconds = try duration(at: now)
            let continuous = now.continuous - trusted.continuous
            let awake = now.awake - trusted.awake
            if awake >= 5 || continuous - awake >= 1
                || abs(now.date.timeIntervalSince(trusted.date) - continuous) > 1
                || currentCalendar.timeZone != trustedCalendar.timeZone {
                try checkpoint(at: now, calendar: currentCalendar)
                onCommit?()
            }
        } catch { freeze(error) }
    }

    private func freeze(_ error: Error) {
        elapsedMilliseconds = running?.accumulatedMilliseconds ?? 0
        failure = "Timing stopped. \(error.localizedDescription)"
    }

    private func setRunning(_ session: WorkSession?, at now: TimeSample?, calendar: Calendar?) {
        running = session
        if runningTaskID != session?.taskID { runningTaskID = session?.taskID }
        if runningGoalID != session?.goalIDAtStart { runningGoalID = session?.goalIDAtStart }
        trusted = now
        trustedCalendar = calendar
        elapsedMilliseconds = session?.accumulatedMilliseconds ?? 0
    }

    private func accrue(_ session: inout WorkSession, at now: TimeSample) throws {
        let total = try duration(at: now)
        guard let trusted, let trustedCalendar else { throw DataError.timerUnavailable }
        // Attribute measured work through this boundary using the previous anchor.
        try session.allocate(milliseconds: total - session.accumulatedMilliseconds, from: trusted.date, calendar: trustedCalendar, makeID: makeID)
        session.accumulatedMilliseconds = total
    }
    func timeEnvironmentChanged() {
        guard running != nil, failure == nil else { return }
        do {
            try checkpoint(at: sample(), calendar: calendar())
            onCommit?()
        } catch { freeze(error) }
    }

    private func checkpoint(at now: TimeSample, calendar: Calendar) throws {
        guard let running else { return }
        let stored = try repository.openSession(id: running.id)
        var session = stored
        try accrue(&session, at: now)
        session.lastCheckpointAt = now.date
        if session != stored { try repository.commitCheckpoint(session) }
        setRunning(session, at: now, calendar: calendar)
    }

    /// Includes closure of the current interval in the same transaction as the command.
    private func transition(reason: SessionEndReason, change: (inout TaskSnapshot, TimeSample) throws -> UUID?) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        try transition(&state, reason: reason, change: change)
    }

    private func transition(_ state: inout TaskSnapshot, reason: SessionEndReason,
                            change: (inout TaskSnapshot, TimeSample) throws -> UUID?) throws {
        let now = sample()
        if let running {
            guard let index = state.sessions.firstIndex(where: { $0.id == running.id }) else { throw DataError.invalidSnapshot }
            do {
                try accrue(&state.sessions[index], at: now)
                state.sessions[index].lastCheckpointAt = now.date
                state.sessions[index].endedAt = now.date
                state.sessions[index].endReason = reason
            } catch {
                if reason == .goalChanged { throw error }
                // An untrusted gap contributes no additional duration.
                state.sessions[index] = running
                state.sessions[index].endedAt = state.sessions[index].lastCheckpointAt ?? running.startedAt
                state.sessions[index].endReason = .interrupted
            }
            if let taskIndex = state.tasks.firstIndex(where: { $0.id == running.taskID }) {
                state.tasks[taskIndex].updatedAt = now.date
            }
        }
        let nextID = try change(&state, now)
        try state.validate()
        try repository.commit(state)
        if let nextID, let next = state.sessions.first(where: { $0.id == nextID }) {
            setRunning(next, at: now, calendar: calendar())
        } else { setRunning(nil, at: nil, calendar: nil) }
    }

    private func newSession(for task: TodoItem, at date: Date) -> WorkSession {
        WorkSession(id: makeID(), taskID: task.id, startedAt: date, lastCheckpointAt: date,
                    goalIDAtStart: task.goalID, allocations: [])
    }

    func start(taskID: UUID) throws {
        guard running?.taskID != taskID else { return }
        try transition(reason: .switchedTask) { state, now in
            guard let index = state.tasks.firstIndex(where: { $0.id == taskID && $0.deletedAt == nil }),
                  state.tasks[index].status != .completed else { throw TaskError.notFound }
            if state.tasks[index].status != .inProgress { state.tasks[index].listOrder = nil }
            state.tasks[index].status = .inProgress
            state.tasks[index].updatedAt = now.date
            let session = newSession(for: state.tasks[index], at: now.date)
            state.sessions.append(session)
            return session.id
        }
    }

    func pause(reason: SessionEndReason = .paused) throws {
        guard running != nil else { return }
        do { try transition(reason: reason) { _, _ in nil } }
        catch {
            if reason == .systemSleep || reason == .appQuit { freeze(error) }
            throw error
        }
    }

    /// Pauses because the person stopped using the Mac, ending the session at their last input.
    /// Returns a receipt, possibly with nothing trimmed, so the time can be given back with `restoreIdle`.
    @discardableResult func pauseIdle(lastInputAt: Date) throws -> IdleTrim? {
        guard let running else { return nil }
        let id = running.id
        var receipt: IdleTrim?
        try transition(reason: .idle) { state, now in
            // An untrusted interval already ended as interrupted; there is nothing to trim.
            guard let i = state.sessions.firstIndex(where: { $0.id == id }), state.sessions[i].endReason == .idle,
                  let ended = state.sessions[i].endedAt else { return nil }
            let before = state.sessions[i]
            let idle = now.date.timeIntervalSince(lastInputAt) * 1000
            guard idle.isFinite else { return nil }
            let trim = min(max(0, Int64(idle.rounded(.down))), before.accumulatedMilliseconds)
            if trim > 0 {
                state.sessions[i].trimTrailing(milliseconds: trim)
                let end = max(before.startedAt, ended.addingTimeInterval(-Double(trim) / 1000))
                state.sessions[i].endedAt = end
                state.sessions[i].lastCheckpointAt = end
            }
            receipt = IdleTrim(taskID: before.taskID, trimmedMilliseconds: trim, before: before, after: state.sessions[i])
            return nil
        }
        return receipt
    }

    /// Gives back time removed by `pauseIdle`, unless the session changed since.
    func restoreIdle(_ trim: IdleTrim) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let i = state.sessions.firstIndex(where: { $0.id == trim.after.id }),
              let task = state.tasks.firstIndex(where: { $0.id == trim.taskID && $0.deletedAt == nil }) else { throw SessionEditError.missing }
        guard state.sessions[i] == trim.after else { throw SessionEditError.changed }
        state.sessions[i] = trim.before
        state.tasks[task].updatedAt = sample().date
        try state.validate()
        try repository.commit(state)
    }

    func setStatus(id: UUID, status: TaskStatus) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        guard state.tasks[index].status != status else { return }
        let change: (inout TaskSnapshot, TimeSample) throws -> UUID? = { state, now in
            try state.recurrenceStatusChanged(taskIndex: index, status: status, now: now.date, calendar: self.calendar(), makeID: self.makeID)
            state.recordGoalProgress(taskIndex: index, completed: status == .completed, now: now.date, calendar: self.calendar(), makeID: self.makeID)
            state.tasks[index].status = status
            // A status change from a button lands at the top of its new group, as before manual order.
            state.tasks[index].listOrder = nil
            state.tasks[index].completedAt = status == .completed ? now.date : nil
            state.tasks[index].updatedAt = now.date
            return nil
        }
        if running?.taskID == id {
            try transition(&state, reason: status == .completed ? .completed : .movedToTodo, change: change)
        } else {
            _ = try change(&state, sample()); try repository.commit(state)
        }
    }

    /// Commits a drag-and-drop move: status, plan and list position together.
    /// Dropping into In Progress never starts the timer; leaving it ends a running session.
    func applyDrop(_ action: TaskDropAction) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == action.id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        if case .day(let day, _) = action.plan { _ = try day.date() }
        let newStatus = action.status.flatMap { $0 == state.tasks[index].status ? nil : $0 }
        let change: (inout TaskSnapshot, TimeSample) throws -> UUID? = { state, now in
            if let status = newStatus {
                try state.recurrenceStatusChanged(taskIndex: index, status: status, now: now.date, calendar: self.calendar(), makeID: self.makeID)
                state.recordGoalProgress(taskIndex: index, completed: status == .completed, now: now.date, calendar: self.calendar(), makeID: self.makeID)
                state.tasks[index].status = status
                state.tasks[index].listOrder = nil
                state.tasks[index].completedAt = status == .completed ? now.date : nil
                state.tasks[index].updatedAt = now.date
            }
            state.applyPlacement(action)
            return nil
        }
        if let newStatus, newStatus != .inProgress, running?.taskID == action.id {
            try transition(&state, reason: newStatus == .completed ? .completed : .movedToTodo, change: change)
        } else {
            let before = state
            _ = try change(&state, sample())
            guard state != before else { return }
            try state.validate()
            try repository.commit(state)
        }
    }

    @discardableResult func delete(id: UUID, disposition: RecurringDeletion = .stop) throws -> (before: RecurrenceSeries, after: UUID)? {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        var receipt: (before: RecurrenceSeries, after: UUID)?
        let change: (inout TaskSnapshot, TimeSample) throws -> UUID? = { state, now in
            let previous = state.series.first { $0.currentTaskID == id }
            if let seriesID = state.tasks[index].seriesID,
               let s = state.series.firstIndex(where: { $0.id == seriesID && $0.enabled && $0.currentTaskID == id }),
               !state.tasks[index].isCompleted {
                if disposition == .skip {
                    try state.schedule(seriesIndex: s, after: state.tasks[index].occurrenceDay(today: LocalDay(now.date, calendar: self.calendar())), calendar: self.calendar(), makeID: self.makeID)
                } else { state.stopSeries(at: s, revision: self.makeID()) }
            }
            state.tasks[index].deletedAt = now.date; state.tasks[index].updatedAt = now.date
            if let previous, let after = state.series.first(where: { $0.id == previous.id }) {
                receipt = (previous, after.revision)
            }
            return nil
        }
        if running?.taskID == id { try transition(&state, reason: .deleted, change: change) }
        else { _ = try change(&state, sample()); try repository.commit(state) }
        return receipt
    }

    /// A task keeps its amount only while it stays with the same goal.
    func assignGoal(taskID: UUID, goalID: UUID?) throws {
        guard let task = try repository.snapshot().tasks.first(where: { $0.id == taskID && $0.deletedAt == nil }) else { throw TaskError.notFound }
        try setGoal(taskID: taskID, goalID: goalID, amount: task.goalID == goalID ? task.goalAmount : nil)
    }

    /// Links a task and sets what completing it adds. Goals that are not numbers take no amount.
    func setGoal(taskID: UUID, goalID: UUID?, amount: Int?) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == taskID && $0.deletedAt == nil }) else { throw TaskError.notFound }
        try commit(&state, goalChange: state.tasks[index].goalID != goalID, taskIndex: index) { state, now in
            try state.linkGoal(goalID, amount: amount, taskIndex: index, now: now.date, makeID: self.makeID)
        }
    }

    /// Saves a change to one task. A new goal splits the task's running session, so time keeps the goal it was tracked for.
    private func commit(_ state: inout TaskSnapshot, goalChange: Bool, taskIndex index: Int,
                        change: (inout TaskSnapshot, TimeSample) throws -> Void) throws {
        let taskID = state.tasks[index].id
        if goalChange, running?.taskID == taskID {
            try transition(&state, reason: .goalChanged) { state, now in
                try change(&state, now)
                let session = self.newSession(for: state.tasks[index], at: now.date)
                state.sessions.append(session)
                return session.id
            }
        } else {
            let before = state
            try change(&state, sample())
            guard state != before else { return }
            try state.validate(); try repository.commit(state)
        }
    }

    /// Applies every change of an edit in one save, so a failure leaves the task as it was.
    /// A completed task keeps its record: only its repeat can change.
    func updateTask(id: UUID, edit: TaskEdit) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        let title = try edit.title.map(TaskService.validatedTitle)
        if let day = edit.plannedDay { _ = try day.date() }
        var state = try repository.snapshot()
        guard let index = state.tasks.firstIndex(where: { $0.id == id && $0.deletedAt == nil }) else { throw TaskError.notFound }
        let item = state.tasks[index]
        guard !item.isCompleted || (title == nil && edit.goalID == nil && edit.plannedDay == nil) else { throw TaskError.completed }
        let goalID = edit.goalID ?? item.goalID
        try commit(&state, goalChange: goalID != item.goalID, taskIndex: index) { state, now in
            if let title { state.rename(taskIndex: index, title: title, now: now.date, makeID: self.makeID) }
            if title != nil || edit.goalID != nil {
                // An amount taken from the title, as in "120 push-ups", follows the title.
                let fromTitle = TitleNumber.leading(state.tasks[index].title)?.value
                let follows = goalID != item.goalID || (item.goalAmount != nil && item.goalAmount == TitleNumber.leading(item.title)?.value)
                try state.linkGoal(goalID, amount: follows ? fromTitle : item.goalAmount, taskIndex: index, now: now.date, makeID: self.makeID)
            }
            if let day = edit.plannedDay { state.appendToPlan(id: id, day: day) }
            if let weekdays = edit.weekdays {
                let series = state.series.firstIndex { $0.id == item.seriesID && $0.enabled }
                guard weekdays.sorted() != series.map({ state.series[$0].weekdays.sorted() }) ?? [] else { return }
                if !item.isCompleted { state.setRepeat(taskIndex: index, weekdays: weekdays, now: now.date, makeID: self.makeID) }
                else if let series {
                    try state.changeSeries(at: series, weekdays: weekdays.isEmpty ? nil : weekdays, now: now.date, calendar: self.calendar(), makeID: self.makeID)
                } else { throw TaskError.completed }
            }
        }
    }

    func setRepeat(taskID: UUID, weekdays: [Int]) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let t = state.tasks.firstIndex(where: { $0.id == taskID && !$0.isCompleted && $0.deletedAt == nil }) else { throw TaskError.notFound }
        state.setRepeat(taskIndex: t, weekdays: weekdays, now: sample().date, makeID: makeID)
        try state.validate(); try repository.commit(state)
    }

    func changeSeries(id: UUID, weekdays: [Int]?) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let s = state.series.firstIndex(where: { $0.id == id && $0.enabled }) else { throw TaskError.notFound }
        try state.changeSeries(at: s, weekdays: weekdays, now: sample().date, calendar: calendar(), makeID: makeID)
        try state.validate(); try repository.commit(state)
    }

    func reconcileRecurrence() throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        if state.materializeDue(now: sample().date, calendar: calendar(), makeID: makeID) {
            try state.validate(); try repository.commit(state)
        }
    }

    private func changeSessions(taskID: UUID, change: (inout TaskSnapshot, Date) throws -> Void) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let task = state.tasks.firstIndex(where: { $0.id == taskID && $0.deletedAt == nil }) else { throw SessionEditError.missing }
        let date = sample().date
        try change(&state, date)
        state.tasks[task].updatedAt = date
        try state.validate()
        try repository.commit(state)
    }

    func addSession(taskID: UUID, date: Date, milliseconds: Int64) throws {
        guard milliseconds > 0, date.timeIntervalSince1970.isFinite else { throw SessionEditError.invalidDuration }
        try changeSessions(taskID: taskID) { state, _ in
            let id = makeID(), cal = calendar()
            let allocation = DailyAllocation(id: makeID(), sessionID: id, day: LocalDay(date, calendar: cal), timeZoneID: cal.timeZone.identifier, milliseconds: milliseconds, provenance: .manual)
            state.sessions.append(WorkSession(id: id, taskID: taskID, startedAt: date, endedAt: date,
                accumulatedMilliseconds: milliseconds, lastCheckpointAt: date, endReason: .manuallyAdded, origin: .manual, goalIDAtStart: state.tasks.first { $0.id == taskID }?.goalID, allocations: [allocation]))
        }
    }

    /// Records time found by the app rather than the timer, with its real start and end. All of it is saved, or nothing.
    /// Time that another session already covers is refused.
    @discardableResult func addDetected(taskID: UUID, stretches: [DetectedStretch]) throws -> [UUID] {
        guard !stretches.isEmpty else { return [] }
        for part in stretches {
            guard part.milliseconds > 0, part.start.timeIntervalSince1970.isFinite, part.end > part.start,
                  Double(part.milliseconds) <= part.end.timeIntervalSince(part.start) * 1000 + 1 else { throw SessionEditError.invalidDuration }
        }
        var ids: [UUID] = []
        try changeSessions(taskID: taskID) { state, now in
            for part in stretches {
                // Half a second of slack: dates lose precision when stored.
                guard !state.sessions.contains(where: { $0.origin != .manual && $0.startedAt < part.end - 0.5 && ($0.endedAt ?? now) > part.start + 0.5 }) else { throw SessionEditError.invalidDuration }
                var session = WorkSession(id: makeID(), taskID: taskID, startedAt: part.start, endedAt: part.end,
                    accumulatedMilliseconds: part.milliseconds, lastCheckpointAt: part.end, endReason: .detected, origin: .detected,
                    goalIDAtStart: state.tasks.first { $0.id == taskID }?.goalID, allocations: [])
                try session.allocate(milliseconds: part.milliseconds, from: part.start, calendar: calendar(), makeID: makeID)
                for index in session.allocations!.indices { session.allocations![index].provenance = .detected }
                state.sessions.append(session)
                ids.append(session.id)
            }
        }
        return ids
    }

    /// Takes back detected time. Sessions that are gone already are fine.
    func removeDetected(_ ids: [UUID]) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        let before = state.sessions.count
        state.sessions.removeAll { $0.origin == .detected && ids.contains($0.id) }
        guard state.sessions.count != before else { return }
        try state.validate(); try repository.commit(state)
    }

    func sessionForEditing(taskID: UUID, sessionID: UUID) throws -> SessionEditingSnapshot {
        guard failure == nil else { throw DataError.timerUnavailable }
        let currentCalendar = calendar()
        if let running, running.id == sessionID, running.taskID == taskID {
            let originalCalendar = trustedCalendar ?? currentCalendar
            try checkpoint(at: sample(), calendar: currentCalendar)
            onCommit?()
            if let captured = self.running {
                return SessionEditingSnapshot(session: captured, calendar: originalCalendar)
            }
        }
        let state = try repository.snapshot()
        guard state.tasks.contains(where: { $0.id == taskID && $0.deletedAt == nil }),
              let session = state.sessions.first(where: { $0.id == sessionID && $0.taskID == taskID }) else {
            throw SessionEditError.missing
        }
        return SessionEditingSnapshot(session: session, calendar: currentCalendar)
    }

    func editSession(taskID: UUID, sessionID: UUID, milliseconds: Int64) throws {
        try correctSession(taskID: taskID, sessionID: sessionID, correction: .total(milliseconds))
    }

    func editDailySession(taskID: UUID, sessionID: UUID, amounts: [UUID: Int64]) throws {
        try correctSession(taskID: taskID, sessionID: sessionID, correction: .daily(amounts))
    }

    func correctSession(taskID: UUID, sessionID: UUID, correction: SessionCorrection,
                        baseline: SessionEditingSnapshot? = nil) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let task = state.tasks.firstIndex(where: { $0.id == taskID && $0.deletedAt == nil }),
              let index = state.sessions.firstIndex(where: { $0.id == sessionID && $0.taskID == taskID }) else {
            throw SessionEditError.missing
        }
        let now = sample()
        let currentCalendar = calendar()
        let isRunning = running?.id == sessionID
        var session = state.sessions[index]
        if isRunning {
            try accrue(&session, at: now)
            session.lastCheckpointAt = now.date
        }
        let original = baseline?.session ?? session
        guard original.id == sessionID, original.durationEditedAt == session.durationEditedAt else { throw SessionEditError.changed }

        let amounts: [UUID: Int64]
        switch correction {
        case .total(let value):
            guard value >= 0, (original.allocations?.count ?? 0) <= 1 else { throw SessionEditError.invalidDuration }
            guard value != original.accumulatedMilliseconds else { return }
            if let allocation = original.allocations?.first {
                amounts = [allocation.id: value]
            } else {
                try correctUnallocated(&session, original: original, to: value, calendar: baseline?.calendar ?? currentCalendar)
                amounts = [:]
            }
        case .daily(let values):
            guard let allocations = original.allocations, Set(values.keys) == Set(allocations.map(\.id)) else { throw SessionEditError.missing }
            guard values.values.allSatisfy({ $0 >= 0 }) else { throw SessionEditError.invalidDuration }
            guard allocations.contains(where: { values[$0.id] != $0.milliseconds }) else { return }
            amounts = values
        }
        for allocation in original.allocations ?? [] {
            guard let corrected = amounts[allocation.id], corrected != allocation.milliseconds else { continue }
            guard let position = session.allocations?.firstIndex(where: { $0.id == allocation.id }) else { throw SessionEditError.changed }
            let measured = session.allocations![position].milliseconds
            session.allocations![position].milliseconds = try correctedDuration(measured, replacing: allocation.milliseconds, with: corrected)
            session.allocations![position].provenance = .corrected
        }
        if let allocations = session.allocations {
            session.accumulatedMilliseconds = try allocations.reduce(0) { total, allocation in
                try correctedDuration(total, replacing: 0, with: allocation.milliseconds)
            }
        }
        session.durationEditedAt = now.date
        state.sessions[index] = session
        state.tasks[task].updatedAt = now.date
        try state.validate()
        try repository.commit(state)
        if isRunning { setRunning(session, at: now, calendar: currentCalendar) }
    }

    private func correctedDuration(_ current: Int64, replacing original: Int64, with corrected: Int64) throws -> Int64 {
        guard current >= original else { throw SessionEditError.changed }
        let sum = (current - original).addingReportingOverflow(corrected)
        guard !sum.overflow else { throw SessionEditError.invalidDuration }
        return sum.partialValue
    }

    private func correctUnallocated(_ session: inout WorkSession, original: WorkSession, to value: Int64, calendar: Calendar) throws {
        guard session.allocations != nil else {
            session.accumulatedMilliseconds = try correctedDuration(session.accumulatedMilliseconds, replacing: original.accumulatedMilliseconds, with: value)
            return
        }
        let day = LocalDay(original.startedAt, calendar: calendar)
        let zone = calendar.timeZone.identifier
        if let position = session.allocations!.firstIndex(where: { $0.day == day && $0.timeZoneID == zone }) {
            let measured = session.allocations![position].milliseconds
            session.allocations![position].milliseconds = try correctedDuration(measured, replacing: 0, with: value)
            session.allocations![position].provenance = .corrected
        } else {
            session.allocations!.append(DailyAllocation(id: makeID(), sessionID: session.id, day: day,
                                                        timeZoneID: zone, milliseconds: value, provenance: .corrected))
        }
    }
    func setAppearance(taskID: UUID, appearance: TaskAppearance?) throws {
        guard failure == nil else { throw DataError.timerUnavailable }
        var state = try repository.snapshot()
        guard let i = state.tasks.firstIndex(where: { $0.id == taskID && $0.deletedAt == nil }) else { throw TaskError.notFound }
        let value = appearance?.normalized
        guard state.tasks[i].appearance != value else { return }
        state.tasks[i].appearance = value; state.tasks[i].updatedAt = sample().date
        if let s = state.series.firstIndex(where: { $0.currentTaskID == taskID && $0.enabled }) {
            state.series[s].futureAppearance = value; state.series[s].revision = makeID()
        }
        try repository.commit(state)
    }

    func deleteSession(taskID: UUID, sessionID: UUID) throws {
        if let running, running.id == sessionID, running.taskID == taskID {
            try transition(reason: .deleted) { state, now in
                guard let task = state.tasks.first(where: { $0.id == taskID && $0.deletedAt == nil }) else { throw SessionEditError.missing }
                let replacement = newSession(for: task, at: now.date)
                state.sessions.removeAll { $0.id == sessionID }
                state.sessions.append(replacement)
                return replacement.id
            }
            return
        }
        try changeSessions(taskID: taskID) { state, _ in
            guard state.sessions.contains(where: { $0.id == sessionID && $0.taskID == taskID && $0.endedAt != nil }) else { throw SessionEditError.missing }
            state.sessions.removeAll { $0.id == sessionID }
        }
    }

}
