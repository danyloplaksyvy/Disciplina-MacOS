import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct ActivityTrialMonitorTests {
    @MainActor final class World {
        var title = "Kotlin tutorial", answer = ActivityDecision(choice: .leisure, sure: true), asked = 0, looked = 0
        var status = JudgeStatus.ready, allowed = true, date = Date(timeIntervalSince1970: 1_700_000_000)
        let store: TaskStore
        var trial: ActivityTrial!
        init(file: URL? = nil) {
            store = TaskStore(service: TaskService(repository: MemoryRepository()))
            trial = ActivityTrial(store: store, file: file, unit: 60,
                front: { [unowned self] in looked += 1; return .init(windowID: 1, bundleID: "chrome", appName: "Chrome", title: title) },
                judge: { [unowned self] _, _ in asked += 1; return answer },
                readiness: { [unowned self] in (status, allowed) })
        }
        /// One sample every 5 s.
        func run(_ seconds: Int, idle: Double = 0, app: String = "chrome", task: UUID? = nil, settings: PresenceSettings = .init(judgeScreen: true)) async {
            for _ in 0..<(seconds / 5) {
                date += 5
                trial.observe(PresenceSample(date: date, idleSeconds: idle, frontmostBundleID: app, runningTaskID: task), settings: settings)
                await trial.settle()
            }
        }
    }

    @Test func judgesAfterThirtySecondsAndAgainEveryThreeMinutes() async {
        let world = World()
        await world.run(30); #expect(world.asked == 0)
        await world.run(10); #expect(world.asked == 1)
        await world.run(170); #expect(world.asked == 1)
        world.answer = ActivityDecision(choice: ActivityChoice(kind: .newTask, title: "Write"), sure: false)
        await world.run(20); #expect(world.asked == 2)
        #expect(world.trial.log.entries.map(\.choice.kind) == [.leisure, .newTask])
        // Leaving the window closes the entry at the last moment it was seen.
        let left = world.date
        world.title = "Something else"; await world.run(5)
        #expect(world.trial.log.entries.last?.end == left)
    }

    @Test func countersInTitlesDoNotRestartTheWait() async {
        let world = World()
        for count in 1...8 { world.title = "(\(count)) Kotlin tutorial"; await world.run(5) }
        #expect(world.asked == 1)
    }

    @Test func neverLooksWhenItShouldNot() async {
        let world = World()
        await world.run(60, settings: PresenceSettings())
        await world.run(60, task: UUID())
        await world.run(60, idle: 90)
        await world.run(60, settings: PresenceSettings(excludedBundleIDs: ["chrome"], judgeScreen: true))
        world.title = "ING Bank - Overview"; await world.run(60)
        world.title = "Tutorial"; world.allowed = false; await world.run(60)
        world.allowed = true; world.status = .turnedOff; await world.run(60)
        #expect(world.asked == 0 && world.trial.log.entries.isEmpty)
        world.status = .ready; await world.run(60)
        #expect(world.asked == 1)
        #expect(world.store.sessions.isEmpty)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trial-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func decisionsReviewsAndMemorySurviveRelaunchAndDelete() async throws {
        let root = try folder(), file = root.appendingPathComponent(ActivityTrial.fileName)
        defer { try? FileManager.default.removeItem(at: root) }
        let world = World(file: file)
        await world.run(60)
        #expect(world.trial.confirm(world.trial.log.entries, as: .leisure, on: LocalDay(world.date)))
        let reopened = World(file: file)
        #expect(reopened.trial.log.score(sure: true) == .init(right: 1, total: 1) && reopened.trial.memory == world.trial.memory)
        // Without a memory file, as after an update from 1.8.0, earlier answers teach it.
        try FileManager.default.removeItem(at: root.appendingPathComponent(ActivityTrial.memoryName))
        #expect(World(file: file).trial.memory == world.trial.memory)
        reopened.trial.deleteLog()
        #expect(World(file: file).trial.log.entries.isEmpty)
        reopened.trial.forgetAll()
        #expect(World(file: file).trial.memory.windows.isEmpty)
    }

    @Test func confirmingSavesTheTimeAndUndoTakesItBack() async throws {
        let world = World(), store = world.store, trial = world.trial!
        let id = try #require(store.addTask(title: "Kotlin"))
        let answer = ActivityChoice(kind: .task, taskID: id, title: "Kotlin")
        world.answer = ActivityDecision(choice: answer, sure: false)
        await world.run(600)
        let day = LocalDay(world.date), group = try #require(trial.review(of: day).pending.first)
        #expect(group.milliseconds >= 9 * 60_000 && store.total(id) == 0)
        #expect(trial.confirm(group.entries, as: group.choice, on: day))
        #expect(store.total(id) == group.milliseconds && store.sessions.map(\.origin) == [.detected])
        #expect(!trial.confirm(group.entries, as: group.choice, on: day) && store.sessions.count == 1)   // twice changes nothing
        // Leaving the window afterwards does not lengthen what was saved.
        let end = trial.log.entries[0].end
        world.title = "Else"; await world.run(5)
        #expect(trial.log.entries[0].end == end)
        let done = try #require(trial.review(of: day).done.first)
        #expect(trial.review(of: day).pending.isEmpty && done.sessions == store.sessions.map(\.id))
        #expect(trial.undo(done))
        #expect(store.sessions.isEmpty && trial.memory.windows.isEmpty && trial.review(of: day).pending.count == 1)
        // Something else in the end: nothing to save, but remembered and counted as wrong.
        #expect(trial.confirm(group.entries, as: .leisure, on: day))
        #expect(store.sessions.isEmpty && trial.log.score(sure: false) == .init(right: 0, total: 1) && trial.memory.windows.count == 1)
    }

    @Test func aTaskThatCannotTakeTheTimeChangesNothing() async throws {
        let world = World(), store = world.store, trial = world.trial!, day = LocalDay(world.date)
        await world.run(300)
        let entries = trial.log.entries
        #expect(!trial.confirm(entries, as: ActivityChoice(kind: .task, taskID: UUID(), title: "Gone"), on: day))
        let id = try #require(store.addTask(title: "Kotlin")); store.delete(id: id)
        #expect(!trial.confirm(entries, as: ActivityChoice(kind: .task, taskID: id, title: "Kotlin"), on: day))
        #expect(!trial.confirm(entries, as: .unreadable, on: day))
        #expect(trial.log.entries == entries && trial.memory.windows.isEmpty && store.sessions.isEmpty)
    }

    @Test func knownWindowsAreNotReadAgain() async throws {
        let world = World(), trial = world.trial!
        await world.run(60); #expect(world.asked == 1)
        #expect(trial.confirm(trial.log.entries, as: .leisure, on: LocalDay(world.date)))
        world.date += 86_400
        await world.run(600)
        #expect(world.asked == 1)
        let entry = try #require(trial.log.entries.last)
        #expect(trial.log.entries.count == 2 && entry.learned == true && !entry.sure && entry.choice == .leisure)
        #expect(trial.confirm([entry], as: .leisure, on: LocalDay(world.date)))
        world.date += 86_400; await world.run(60)
        #expect(trial.log.entries.last?.sure == true && world.asked == 1)
        // A different answer sends it back to the screen, and it is never sure again.
        #expect(trial.confirm([trial.log.entries.last!], as: ActivityChoice(kind: .newTask), on: LocalDay(world.date)))
        world.date += 86_400; await world.run(60)
        #expect(world.asked == 2 && trial.log.entries.last?.sure == false && trial.log.entries.last?.learned == nil)
    }

    @Test func timersTeachTitlesWithoutReadingTheScreen() async throws {
        let world = World(), store = world.store, trial = world.trial!
        let id = try #require(store.addTask(title: "Kotlin")); store.start(id)
        await world.run(20, task: id); world.title = "Glance"; await world.run(20, task: id)
        world.title = "Kotlin tutorial"
        #expect(trial.memory.windows.isEmpty)                                   // glances
        await world.run(20 * 60, task: id)
        store.pause(); store.start(id)
        await world.run(20 * 60, task: id)
        #expect(world.asked == 0 && trial.log.entries.isEmpty)
        let use = try #require(trial.memory.windows.values.first?.timers.first)
        #expect(trial.memory.windows.count == 1 && use.sessions == 2 && (2280...2400).contains(use.seconds))
        store.pause()
        await world.run(60)
        #expect(world.asked == 0 && trial.log.entries.last?.choice.taskID == id && trial.log.entries.last?.sure == false)
    }

    @Test func timersTeachNothingWhenItShouldNot() async throws {
        let world = World(), trial = world.trial!
        let id = try #require(world.store.addTask(title: "Kotlin")); world.store.start(id)
        let looks = world.looked
        await world.run(300, task: id, settings: PresenceSettings(judgeScreen: true, learnFromTimers: false))
        await world.run(300, task: id, settings: PresenceSettings())
        await world.run(300, task: id, settings: PresenceSettings(excludedBundleIDs: ["chrome"], judgeScreen: true))
        await world.run(300, idle: 90, task: id)
        world.allowed = false; await world.run(300, task: id); world.allowed = true
        #expect(world.looked == looks)                                          // not even the title was asked for
        world.title = "ING Bank - Overview"; await world.run(300, task: id)
        world.title = "12:30"; await world.run(300, task: id)
        #expect(trial.memory.windows.isEmpty)
        // Forgetting in the middle starts from nothing.
        world.title = "Docs"; await world.run(300, task: id); #expect(trial.memory.windows.count == 1)
        trial.forgetAll(); #expect(trial.memory.windows.isEmpty)
        await world.run(60, task: id); #expect((trial.memory.windows.values.first?.timers.first?.seconds ?? 0) <= 60)
    }

    @Test func oldUsageLogGoesAfterFourteenDays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("old-log-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("Disciplina-usage.json"), other = root.appendingPathComponent(ActivityTrial.fileName)
        for file in [log, other] { try Data("{}".utf8).write(to: file) }
        AppDependencies.removeOldUsageLog(in: root, now: Date() + 13 * 86_400)
        #expect(FileManager.default.fileExists(atPath: log.path))
        AppDependencies.removeOldUsageLog(in: root, now: Date() + 15 * 86_400)
        #expect(!FileManager.default.fileExists(atPath: log.path) && FileManager.default.fileExists(atPath: other.path))
    }

    @Test func turningOffOrDeletingDropsADecisionInProgress() async {
        for off in [true, false] {
            let world = World()
            let gate = AsyncStream<Void>.makeStream()
            let trial = ActivityTrial(store: world.store, file: nil, unit: 60, front: { .init(windowID: 1, bundleID: "chrome", appName: "Chrome", title: "Page") },
                judge: { _, _ in for await _ in gate.stream { break }; return ActivityDecision(choice: .leisure, sure: true) },
                readiness: { (.ready, true) })
            func sample(_ on: Bool) { world.date += 5; trial.observe(PresenceSample(date: world.date, idleSeconds: 0, frontmostBundleID: "chrome", runningTaskID: nil), settings: PresenceSettings(judgeScreen: on)) }
            for _ in 0..<8 { sample(true) }
            await Task.yield()
            if off { sample(false) } else { trial.deleteLog() }
            gate.continuation.yield(); gate.continuation.finish()
            try? await Task.sleep(for: .milliseconds(50))
            #expect(trial.log.entries.isEmpty)
        }
    }
}

/// Accuracy of the shipping judge on invented examples. It needs Apple Intelligence and about two minutes, so it
/// runs only on request: TEST_RUNNER_JUDGE=1 xcodebuild test … -only-testing:DisciplinaTests/ActivityJudgeAccuracyTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["JUDGE"] == "1")) struct ActivityJudgeAccuracyTests {
    static let tasks = [
        "Prepare the kitchen renovation budget",
        "Write cover letters for nurse jobs",
        "Record a song demo",
        "Study for the driving theory test",
        "Launch online shop for handmade candles",
        "Organize the school fundraiser",
        "Fix login bug in the customer portal",
        "Write chapter 5 of my crime novel",
        "Plan the hiking trip to Norway",
        "Do the annual performance reviews",
        "Learn Spanish",
        "Sell the old car",
        "Migrate the database to Postgres",
        "Read papers about sleep and memory"
    ]
    /// Expected answer (task number, L for leisure, N for new), app, title, text.
    static let examples: [(String, String, String, String)] = [
        ("1", "Chrome", "Worktop prices per metre - IKEA", "oak, laminate, quartz, installation cost, add to list"),
        ("1", "Mail", "Quote from contractor", "Removing the old cabinets and tiling the wall would come to 3,400 euro"),
        ("2", "Chrome", "Registered nurse - St. Mary Hospital - Careers", "requirements, shifts, apply before 12 January"),
        ("2", "Claude", "Improve my letter", "Make this paragraph about my experience on the ward sound more confident"),
        ("3", "GarageBand", "Untitled 7", "Vocals take 3, acoustic guitar, reverb, 96 bpm"),
        ("4", "Chrome", "Practice exam 12 - Theory", "Who has right of way at this junction? Question 14 of 50"),
        ("4", "YouTube", "Traffic signs explained in 15 minutes", "priority road, no entry, speed limits"),
        ("5", "Shopify", "Products", "Lavender soy candle, price 18, stock 40, add photos"),
        ("5", "Claude", "Product descriptions", "Write a warm description for a vanilla scented candle in a glass jar"),
        ("6", "WhatsApp", "Parents committee", "We still need two volunteers for the cake stand and someone for the raffle"),
        ("6", "Sheets", "Donations 2026", "class 3B, amount raised, target 2,000"),
        ("7", "VS Code", "session.ts - portal", "if (!token) { return redirect('/login') } // expires too early"),
        ("7", "Slack", "Support", "Three customers say they get logged out right after entering their password"),
        ("8", "Pages", "Ch5 draft", "The inspector closed the door behind her. The blood on the carpet was already dry."),
        ("9", "Chrome", "Trolltunga trail guide", "27 km, 10 hours, best season June to September, mountain huts"),
        ("9", "Chrome", "Flights Amsterdam to Bergen", "direct, 1 h 40, cabin bag, two adults"),
        ("10", "Word", "Review - J. Peters.docx", "Strengths, areas to improve, goals for next year, rating"),
        ("11", "Duolingo", "Unit 8", "El gato bebe leche. Translate this sentence"),
        ("12", "Chrome", "Place an advert - AutoScout24", "Volkswagen Golf 2012, mileage, asking price, upload photos"),
        ("13", "Terminal", "psql", "CREATE TABLE orders (id bigserial primary key, created_at timestamptz);"),
        ("14", "Preview", "Walker 2017.pdf", "slow wave sleep supports the consolidation of episodic memories in the hippocampus"),
        ("L", "Netflix", "The Crown", "season 3 episode 4, next episode"),
        ("L", "WhatsApp", "Mum", "Are you coming for dinner on Sunday? Dad is making lasagne"),
        ("L", "YouTube", "Try not to laugh challenge", "14M views, funny fails"),
        ("L", "Chrome", "Reddit - r/aww", "my puppy meets the cat for the first time"),
        ("L", "Spotify", "Chill evening mix", "playlist, 58 songs, shuffle"),
        ("L", "Chrome", "Sudoku of the day", "medium, timer 03:12, hints"),
        ("L", "Chrome", "Celebrity news", "who wore what at the awards last night"),
        ("L", "Chess.com", "Play blitz", "3 minutes, new game, rating 1040"),
        ("N", "Mail", "Your energy contract ends soon", "choose a new tariff before 31 January"),
        ("N", "Chrome", "Book a vet appointment", "vaccination, dog, available times"),
        ("N", "Claude", "Letter to the council", "Object to the parking permit fee increase"),
        ("N", "Chrome", "Childcare allowance - Government", "change your income, submit"),
        ("N", "Zoom", "Neighbourhood association call", "agenda, roof repair, monthly fee")
    ]

    @available(macOS 26, *)
    @Test func judgesInventedExamples() async throws {
        #expect(JudgeStatus.current == .ready)
        let candidates = Self.tasks.map { ActivityCandidate(id: UUID(), title: $0) }
        var right = 0, sure = 0, sureRight = 0
        for (expected, app, title, text) in Self.examples {
            let started = Date()
            let decision = await ActivityJudge.shared.decide(ScreenText(bundleID: app, appName: app, title: title, text: text), candidates: candidates)
            let got: String = switch decision.choice.kind {
            case .task: String(candidates.firstIndex { $0.id == decision.choice.taskID }! + 1)
            case .leisure: "L"
            case .newTask: "N"
            case .unreadable: "?"
            }
            if got == expected { right += 1 }
            if decision.sure { sure += 1; if got == expected { sureRight += 1 } }
            print("[judge] \(got == expected ? "ok  " : "MISS") want \(expected) got \(got) sure=\(decision.sure) \(String(format: "%.1f", Date().timeIntervalSince(started)))s \(title) \(got == "N" ? "=> " + (decision.choice.title ?? "-") : "")")
        }
        print("[judge] right \(right)/\(Self.examples.count), when sure \(sureRight)/\(sure)")
        // It got 28 of 34 and 14 of 15 when the wording was chosen. This catches changes that make it clearly worse.
        #expect(Double(right) >= 0.75 * Double(Self.examples.count))
        #expect(sure >= 10 && Double(sureRight) >= 0.9 * Double(sure))
    }

    /// A second invented person with short task titles, as many people write them. Only their goals say what they are about.
    static let shortTasks: [(task: String, goal: String)] = [
        ("App", "Launch my budgeting app"), ("Course", "Become a data analyst"), ("Practice", "Play piano at my sister's wedding"),
        ("Applications", "Rent a flat in Utrecht"), ("Admin", "Run my photography business"), ("Training plan", "Finish a half marathon")
    ]
    /// Expected answer, app, title, text.
    static let shortTaskExamples: [(String, String, String, String)] = [
        ("App", "Xcode", "BudgetView.swift", "struct BudgetView: View { @State private var total = 0"),
        ("App", "Claude", "Fix the category chart", "The pie chart shows the wrong colors when a category has no expenses"),
        ("App", "Figma", "Budget - onboarding screens", "Welcome, connect your account, set a monthly limit"),
        ("App", "Chrome", "App Store review guidelines", "3.1.1 In-app purchase, subscriptions, privacy labels"),
        ("Course", "Chrome", "Week 4: Joins and subqueries | Coursera", "SELECT customers.name FROM orders INNER JOIN customers"),
        ("Course", "Chrome", "Pandas groupby exercise - Colab", "df.groupby('region').sum() expected output"),
        ("Practice", "Chrome", "A Thousand Years - piano tutorial - YouTube", "left hand slowly, measure 12, 60 bpm"),
        ("Practice", "Preview", "Canon in D.pdf", "Adagio, piano, Pachelbel"),
        ("Applications", "Chrome", "Two-room apartment Lombok - Funda", "1,450 per month, 58 m2, available from February, contact the agent"),
        ("Applications", "Mail", "Viewing on Saturday at 11:00", "Please bring your income statement and a copy of your employer's letter"),
        ("Admin", "Numbers", "Invoices 2026", "wedding shoot, 850 euro, paid, VAT 21%"),
        ("Admin", "Mail", "Contract for your wedding photos", "Attached is the signed contract. When do we pay the deposit?"),
        ("Training plan", "Chrome", "12-week half marathon schedule", "week 5: 3 x 2 km at threshold, long run 14 km"),
        ("L", "Chrome", "Funny piano fails compilation - YouTube", "9M views, try not to laugh"),
        ("L", "WhatsApp", "Lisa", "haha that was the best party in years, look at this photo"),
        ("L", "Chrome", "Formula 1 results", "Verstappen wins, standings, next race"),
        ("N", "Mail", "Your dentist appointment", "Please confirm Tuesday 9:15 or choose another time"),
        ("N", "Chrome", "File your income tax return", "Log in with DigiD, deadline 1 May")
    ]

    @available(macOS 26, *)
    @Test(arguments: [false, true]) func judgesShortTasksWithAndWithoutGoals(goals: Bool) async throws {
        #expect(JudgeStatus.current == .ready)
        let candidates = Self.shortTasks.map { ActivityCandidate(id: UUID(), title: $0.task, goal: goals ? $0.goal : nil) }
        func name(_ choice: ActivityChoice) -> String { choice.kind == .task ? choice.title ?? "?" : choice.kind == .leisure ? "L" : choice.kind == .newTask ? "N" : "?" }
        var right = 0, sure = 0, sureRight = 0
        for (expected, app, title, text) in Self.shortTaskExamples {
            let decision = await ActivityJudge.shared.decide(ScreenText(bundleID: app, appName: app, title: title, text: text), candidates: candidates)
            let got = name(decision.choice)
            if got == expected { right += 1 }
            if decision.sure { sure += 1; if got == expected { sureRight += 1 } }
            print("[judge2 goals=\(goals)] \(got == expected ? "ok  " : "MISS") want \(expected) got \(got) sure=\(decision.sure) \(title)")
        }
        print("[judge2 goals=\(goals)] TOTAL right \(right)/\(Self.shortTaskExamples.count), when sure \(sureRight)/\(sure)")
        // 13 of 18 and 5 of 5 with goals when they were added; 9 of 18 and 3 of 3 without.
        if goals { #expect(right >= 11 && sureRight >= sure - 1) }
    }
}
