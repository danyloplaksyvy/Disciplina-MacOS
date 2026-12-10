import Foundation

@MainActor
protocol TaskRepository {
    func fetchAll() throws -> [TodoItem]
    func insert(_ item: TodoItem) throws
    func update(_ item: TodoItem) throws
    func delete(id: UUID) throws
    func snapshot() throws -> TaskSnapshot
    /// One transaction across tasks and sessions; rollback every staged change on failure.
    func commit(_ snapshot: TaskSnapshot) throws
    /// The stored open session. Timer checkpoints read only this, not the whole store.
    func openSession(id: UUID) throws -> WorkSession
    /// Saves a checkpoint of the open session without rewriting the rest of the store.
    func commitCheckpoint(_ session: WorkSession) throws
}

extension TaskRepository {
    func openSession(id: UUID) throws -> WorkSession {
        guard let session = try snapshot().sessions.first(where: { $0.id == id }) else { throw DataError.invalidSnapshot }
        return session
    }
    func commitCheckpoint(_ session: WorkSession) throws {
        var state = try snapshot()
        guard let index = state.sessions.firstIndex(where: { $0.id == session.id }) else { throw DataError.invalidSnapshot }
        state.sessions[index] = session
        try commit(state)
    }
}

extension WorkSession {
    /// The invariants a checkpoint can affect; the rest of the snapshot is unchanged.
    func validateCheckpoint() throws {
        try validateAllocation()
        guard endedAt == nil, endReason == nil, accumulatedMilliseconds >= 0,
              let lastCheckpointAt, lastCheckpointAt.timeIntervalSince1970.isFinite else { throw DataError.invalidSnapshot }
    }
}
