import Foundation
import Observation
import Testing
@testable import Disciplina

/// A running timer must not invalidate task lists: only the running task's own values tick.
@Suite @MainActor struct TimerRedrawTests {
    func fixture() throws -> (MemoryRepository, FakeTime, TaskStore, UUID, UUID) {
        let repository = MemoryRepository()
        let clock = FakeTime()
        let service = TaskService(repository: repository, now: { clock.date })
        try service.create(title: "A"); try service.create(title: "B")
        let timer = TimerCoordinator(repository: repository, sample: clock.sample)
        let store = TaskStore(service: service, timer: timer)
        return (repository, clock, store, repository.items[0].id, repository.items[1].id)
    }

    private final class Flag: @unchecked Sendable { var fired = false }

    private func changes(_ read: @escaping () -> Void, during action: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read) { flag.fired = true }
        action()
        return flag.fired
    }

    @Test func checkpointDoesNotInvalidateListsOrOtherRows() throws {
        let (repository, clock, store, a, b) = try fixture()
        #expect(store.start(a))
        clock.advance(2); store.timer.tick()
        let fired = changes({
            _ = store.items; _ = store.todo; _ = store.inProgress; _ = store.goals
            _ = store.goalProgress; _ = store.timer.runningTaskID; _ = store.total(b)
        }) {
            clock.advance(5); store.timer.tick() // crosses a checkpoint boundary
        }
        #expect(!fired)
        #expect(repository.sessions[0].accumulatedMilliseconds == 7000)
        #expect(store.sessions[0].accumulatedMilliseconds == 7000)
        #expect(store.total(a) == 7000)
        #expect(store.total(b) == 0)
    }

    @Test func totalsStayCorrectAcrossStartPauseAndSwitch() throws {
        let (_, clock, store, a, b) = try fixture()
        #expect(store.start(a)); clock.advance(3); store.timer.tick()
        #expect(store.total(a) == 3000)
        #expect(store.pause()); #expect(store.total(a) == 3000)
        #expect(store.start(a)); clock.advance(2); store.timer.tick()
        #expect(store.total(a) == 5000)
        #expect(store.start(b)); clock.advance(4); store.timer.tick()
        #expect(store.total(a) == 5000)
        #expect(store.total(b) == 4000)
    }

    @Test func runningRowValuesTickWithoutRepublishing() throws {
        let (_, clock, store, a, _) = try fixture()
        #expect(store.start(a))
        let fired = changes({ _ = store.total(a) }) { clock.advance(1); store.timer.tick() }
        #expect(fired)
    }
}
