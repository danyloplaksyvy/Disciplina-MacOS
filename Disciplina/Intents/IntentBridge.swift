import AppIntents
import Foundation

/// Gives App Intents the app's single `TaskStore`. Intents never open the database themselves:
/// every change goes through the same validated store the windows use.
@MainActor
enum IntentBridge {
    static weak var dependencies: AppDependencies?

    static func store() throws -> TaskStore {
        guard let dependencies else { throw IntentFailure("Disciplina is still starting. Try again in a moment.") }
        // An intent can arrive before launch finishes; loading is idempotent.
        if dependencies.store == nil { dependencies.load() }
        guard let store = dependencies.store else {
            throw IntentFailure(dependencies.startupError ?? "Disciplina could not open your tasks.")
        }
        if store.unavailable { store.reload() }
        guard !store.unavailable else {
            throw IntentFailure(store.timer.failure ?? store.errorMessage ?? "Disciplina could not load your tasks.")
        }
        return store
    }

    /// Turns a store mutation's result into an error carrying the store's own message.
    static func require(_ saved: Bool, _ store: TaskStore) throws {
        guard saved else { throw IntentFailure(store.errorMessage ?? "Disciplina could not save the change.") }
    }

    static func task(_ id: UUID, in store: TaskStore) throws -> TodoItem {
        guard let task = store.items.first(where: { $0.id == id }) else {
            throw IntentFailure("That task is no longer available.")
        }
        return task
    }

    static func goal(_ id: UUID, in store: TaskStore) throws -> Goal {
        guard let goal = store.goals.first(where: { $0.id == id }) else {
            throw IntentFailure("That goal is no longer available.")
        }
        return goal
    }
}

struct IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}
