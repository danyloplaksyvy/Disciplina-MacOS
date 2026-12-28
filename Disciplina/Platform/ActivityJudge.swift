import Foundation
import FoundationModels

/// Whether this Mac can judge activity.
enum JudgeStatus: Equatable, Sendable {
    case ready, unsupported, turnedOff, preparing

    static var current: Self {
        guard #available(macOS 26, *) else { return .unsupported }
        switch SystemLanguageModel.default.availability {
        case .available: return .ready
        case .unavailable(.appleIntelligenceNotEnabled): return .turnedOff
        case .unavailable(.modelNotReady): return .preparing
        case .unavailable: return .unsupported
        }
    }
}

/// Decides which task a window belongs to with Apple's on-device model. Nothing is sent anywhere.
///
/// The model's own confidence is useless and its answer changes with the order of the tasks, so it is asked in
/// two ways. Picking the closest task and then checking it finds the most matches, but accepts too much. Choosing
/// between all tasks, leisure and other work misses matches, but rarely takes leisure for work. The first gives
/// the answer; only when every differently ordered run of the second agrees does it count as sure.
/// Each task is listed with its goal, because short titles say little. Naming earlier answers for similar windows
/// was tried and made it worse. The wording is measured by `ActivityJudgeAccuracyTests`. Small changes to it can cost a lot of accuracy.
@available(macOS 26, *)
actor ActivityJudge {
    static let shared = ActivityJudge()
    private static let leisure = "Leisure", other = "Other work", useful = "Useful", step = "Clearly a step of this task"
    private let options = GenerationOptions(sampling: .greedy)

    func decide(_ screen: ScreenText, candidates: [ActivityCandidate]) async -> ActivityDecision {
        // The model can take bare code or lists of names for an unsupported language, so the text is wrapped in
        // plain English, and the title alone is tried when it still refuses.
        let title = String(screen.title.prefix(160)), text = String(screen.text.prefix(1200))
        let intro = "The person is using the app \(screen.appName). The title of the window is: \(title)."
        let reserved = [Self.leisure, Self.other].map { $0.lowercased() }
        let usable = candidates.filter { !reserved.contains($0.title.lowercased()) }
        if let decision = try? await decide(intro + " The window shows the following text on the screen: \(text)", candidates: usable) { return decision }
        // A title alone says too little to be sure.
        if !Task.isCancelled, var decision = try? await decide(intro, candidates: usable) {
            decision.sure = false
            return decision
        }
        return ActivityDecision(choice: .unreadable, sure: false)
    }

    private func decide(_ prompt: String, candidates: [ActivityCandidate]) async throws -> ActivityDecision {
        let titles = candidates.map(\.title)
        let goals = Dictionary(candidates.compactMap { task in task.goal.map { (task.title, String($0.prefix(80))) } }, uniquingKeysWith: { first, _ in first })
        let answer = try await bestGuess(prompt, titles, goals)
        let sure = await isUnanimous(answer, prompt, titles, goals)
        if let candidate = candidates.first(where: { $0.title == answer }) {
            return ActivityDecision(choice: ActivityChoice(kind: .task, taskID: candidate.id, title: candidate.title), sure: sure)
        }
        if answer == Self.leisure { return ActivityDecision(choice: .leisure, sure: sure) }
        return ActivityDecision(choice: ActivityChoice(kind: .newTask, title: try? await newTitle(prompt)), sure: sure)
    }

    // MARK: The answer: pick the closest task, then check it

    private func bestGuess(_ prompt: String, _ titles: [String], _ goals: [String: String]) async throws -> String {
        let isLeisure = try await choose("""
        You sort computer activity. Leisure is entertainment, hobbies, games, shopping for fun and chats with family or friends. \
        Useful is work, study, paperwork, money, health, housing or official matters. Judge the content, not the app.
        """, prompt, think: "doing", from: [Self.leisure, Self.useful]) == Self.leisure
        guard !titles.isEmpty else { return isLeisure ? Self.leisure : Self.other }

        let first = try await closest(prompt, titles, goals), second = try await closest(prompt, Self.turned(titles).reversed(), goals)
        let firstFits = await isStep(prompt, of: first, goal: goals[first])
        if first == second {
            if firstFits { return first }
        } else if !isLeisure {
            if firstFits { return first }
            if await isStep(prompt, of: second, goal: goals[second]) { return second }
        }
        return isLeisure ? Self.leisure : Self.other
    }

    private func closest(_ prompt: String, _ titles: [String], _ goals: [String: String]) async throws -> String {
        try await choose("""
        You match computer activity to a to-do list:
        \(Self.list(titles, goals))
        First say in a few words what the person is doing and why. Then choose the one task it most likely helps with.
        """, prompt, think: "doing", from: titles)
    }

    /// A refused question is no confirmation, but does not stop the decision.
    private func isStep(_ prompt: String, of title: String, goal: String?) async -> Bool {
        let toward = goal.map { ", which is for their goal: \($0)" } ?? ""
        let answer = try? await choose("""
        Someone has this task on their to-do list: \(title)\(toward). You check whether what they are doing on the computer is a step of \
        that task. Research, messages, files, purchases and practice for the task count. A shared word or a shared app is not enough.
        """, prompt + " Is this a step of the task \"\(title)\"?", think: "reason",
        from: [Self.step, "Only loosely similar", "Something else"])
        return answer == Self.step
    }

    // MARK: Confidence: choose between everything at once, in three orders

    private func isUnanimous(_ answer: String, _ prompt: String, _ titles: [String], _ goals: [String: String]) async -> Bool {
        let orders = [(titles, false), (Array(titles.reversed()), true), (Self.turned(titles), false)]
        for (order, othersFirst) in orders {
            let answers = othersFirst ? [Self.other, Self.leisure] + order : order + [Self.leisure, Self.other]
            let choice = try? await choose("""
            You sort computer activity for a time tracker. The user's tasks:
            \(Self.list(order, goals))
            First say in a few words what the person is doing. Judge the content, not the app: any app can be used for work or leisure.
            Then choose:
            - a task, only if the content is about that task's subject. Sharing one word or the app with it is not enough.
            - Leisure for entertainment, hobbies, shopping, cooking, travel plans and chats with family or friends.
            - Other work for useful work, paperwork, money, health, housing or official matters that fit no task.
            """, prompt, think: "doing", from: answers, format: "Decision")
            guard choice == answer else { return false }
        }
        return true
    }

    // MARK: Asking

    /// The second half first, so tasks from the middle of the list are also seen at its ends.
    private static func turned(_ titles: [String]) -> [String] {
        let half = titles.count / 2
        return Array(titles[half...] + titles[..<half])
    }

    private static func list(_ titles: [String], _ goals: [String: String]) -> String {
        titles.map { title in "- \(title)" + (goals[title].map { " (for the goal: \($0))" } ?? "") }.joined(separator: "\n")
    }

    private func newTitle(_ prompt: String) async throws -> String {
        let content = try await ask("You name tasks for a to-do list. Write a short, specific title that starts with a verb, at most six words, without quotes.",
                                    prompt + " Name the task this person is working on.", [("title", DynamicGenerationSchema(type: String.self))])
        return String(try content.value(String.self, forProperty: "title").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    /// Writing a few words first makes the choice after it better.
    private func choose(_ instructions: String, _ prompt: String, think: String, from answers: [String], format: String = "Answer") async throws -> String {
        try await ask(instructions, prompt, [(think, DynamicGenerationSchema(type: String.self)), ("choice", DynamicGenerationSchema(name: "Choice", anyOf: answers))], format: format)
            .value(String.self, forProperty: "choice")
    }

    /// The model also sees the name of the format, so that is part of the wording too.
    private func ask(_ instructions: String, _ prompt: String, _ properties: [(String, DynamicGenerationSchema)], format: String = "Answer") async throws -> GeneratedContent {
        try Task.checkCancellation()
        let root = DynamicGenerationSchema(name: format, properties: properties.map { .init(name: $0.0, schema: $0.1) })
        return try await LanguageModelSession(instructions: instructions)
            .respond(to: prompt, schema: GenerationSchema(root: root, dependencies: []), options: options).content
    }
}
