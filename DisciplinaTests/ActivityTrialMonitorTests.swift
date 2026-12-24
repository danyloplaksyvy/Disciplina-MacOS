import Foundation
import Testing
@testable import Disciplina

@Suite @MainActor struct ActivityTrialMonitorTests {
    @MainActor final class World {
        var title = "Kotlin tutorial", answer = ActivityDecision(choice: .leisure, sure: true), asked = 0
        var status = JudgeStatus.ready, allowed = true, date = Date(timeIntervalSince1970: 1_700_000_000)
        let store: TaskStore
        var trial: ActivityTrial!
        init(file: URL? = nil) {
            store = TaskStore(service: TaskService(repository: MemoryRepository()))
            trial = ActivityTrial(store: store, file: file, unit: 60,
                front: { [unowned self] in .init(windowID: 1, bundleID: "chrome", appName: "Chrome", title: title) },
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

    @Test func decisionsAndReviewsSurviveRelaunchAndDelete() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("trial-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let world = World(file: file)
        await world.run(60)
        world.trial.review(try #require(world.trial.log.entries.first?.id))
        let reopened = World(file: file)
        #expect(reopened.trial.log.score(sure: true) == .init(right: 1, total: 1))
        reopened.trial.deleteLog()
        #expect(World(file: file).trial.log.entries.isEmpty)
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
}
