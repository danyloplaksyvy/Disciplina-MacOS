import XCTest

@MainActor
final class DisciplinaUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.outlines["main-task-list"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["navigate-today"].exists)
        XCTAssertFalse(app.radioButtons["All tasks"].exists)
        XCTAssertTrue(app.textFields["new-task"].waitForExistence(timeout: 10))
    }

    override func tearDownWithError() throws { app.terminate() }

    func testTodayCreationCompletionRemovalAndUndo() {
        let list = app.outlines["main-task-list"]
        add("Plan work")
        XCTAssertTrue(list.staticTexts["Plan work"].exists)
        list.buttons["Complete Plan work"].click()
        XCTAssertTrue(app.buttons["Expand planned completed"].waitForExistence(timeout: 5))
        app.buttons["Expand planned completed"].click()
        list.buttons["Reopen Plan work"].click()
        openTaskDetails(list.staticTexts["Plan work"])
        clickDetailButton("Remove from plan")
        XCTAssertTrue(list.buttons["Collapse Created today"].waitForExistence(timeout: 5))
        XCTAssertEqual(list.staticTexts.matching(identifier: "Plan work").count, 1)
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Plan work"].exists)
        clickDetailButton("Add to Today")
        XCTAssertTrue(list.staticTexts["Plan work"].waitForExistence(timeout: 5))
        XCTAssertFalse(list.buttons["Collapse Created today"].exists)
        app.buttons["Close details"].click()
        list.staticTexts["Plan work"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        XCTAssertFalse(list.staticTexts["Plan work"].exists)
        app.buttons["Undo"].firstMatch.click()
        XCTAssertTrue(list.staticTexts["Plan work"].waitForExistence(timeout: 5))
    }

    func testCommandFFromTodayPreservesDetails() {
        add("Existing work")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Existing work"])
        clickDetailButton("Remove from plan")
        XCTAssertTrue(list.buttons["Collapse Created today"].waitForExistence(timeout: 5))
        let todayHeader = app.buttons["today-section"]
        todayHeader.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).click()
        let sheet = app.sheets.firstMatch
        sheet.searchFields["plan-task-search"].typeText("existing")
        sheet.buttons["Add Existing work to Today"].click()
        XCTAssertTrue(list.staticTexts["Existing work"].waitForExistence(timeout: 5))
        XCTAssertFalse(list.buttons["Collapse Created today"].exists)
        XCTAssertFalse(taskSearch.exists)
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(taskSearch.waitForExistence(timeout: 5))
        taskSearch.typeText("Existing")
        XCTAssertEqual(taskSearch.value as? String, "Existing")
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Existing work"].exists)
        XCTAssertEqual(list.staticTexts.matching(identifier: "Existing work").count, 1)
        app.buttons["Close search"].click()
        XCTAssertFalse(taskSearch.exists)
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Existing work"].exists)
    }

    func testTodayReorderingAndCompactDetails() {
        add("First plan"); add("Second plan")
        let list = app.outlines["main-task-list"]
        XCTAssertLessThan(list.staticTexts["First plan"].frame.minY, list.staticTexts["Second plan"].frame.minY)
        list.staticTexts["Second plan"].rightClick()
        app.windows["main"].menuItems["Move Up"].click()
        XCTAssertLessThan(list.staticTexts["Second plan"].frame.minY, list.staticTexts["First plan"].frame.minY)
        let window = app.windows["main"]
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: 780 - window.frame.width, dy: -80)))
        XCTAssertTrue(app.menuButtons["compact-navigation"].waitForExistence(timeout: 5))
        openTaskDetails(list.staticTexts["First plan"])
        XCTAssertGreaterThanOrEqual(list.frame.width, 360)
        XCTAssertGreaterThanOrEqual(app.scrollViews["task-details"].frame.width, 300)
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "today-compact-details"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testExpandedSearchPreservesCreationDraftAndDetails() {
        add("Selected work")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Selected work"])
        let field = app.textFields["new-task"]
        field.click()
        field.typeText("Draft for today")
        app.buttons["show-task-search"].click()
        taskSearch.typeText("Unmatched")
        XCTAssertEqual(taskSearch.value as? String, "Unmatched")
        XCTAssertEqual(field.value as? String, "Draft for today")
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Selected work"].exists)
        XCTAssertTrue(app.staticTexts["filtered-details-notice"].exists)
        field.click()
        field.typeKey(.return, modifierFlags: [])
        XCTAssertFalse(list.staticTexts["Draft for today"].exists)
        app.buttons["Close search"].click()
        XCTAssertTrue(list.staticTexts["Draft for today"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Selected work"].exists)
        XCTAssertFalse(list.buttons["Collapse Created today"].exists)
    }

    func testTodayFiltersPreventPartialReordering() {
        add("Plan Alpha"); add("Plan Beta")
        let list = app.outlines["main-task-list"]
        app.buttons["show-task-search"].click()
        taskSearch.typeText("Beta")
        list.staticTexts["Plan Beta"].rightClick()
        XCTAssertFalse(app.windows["main"].menuItems["Move Up"].exists)
        app.typeKey(.escape, modifierFlags: [])
        app.buttons["Close search"].click()
        list.staticTexts["Plan Beta"].rightClick()
        XCTAssertTrue(app.windows["main"].menuItems["Move Up"].exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testTaskDraggingMovesBetweenDaysAndInsertsBeforeAnotherTask() {
        add("Moving task"); add("Anchor task"); add("Completed move")
        let list = app.outlines["main-task-list"]
        let yesterday = list.buttons["Collapse Yesterday"]
        let today = list.buttons["today-section"]
        XCTAssertTrue(yesterday.exists)
        list.buttons["Start Moving task"].click()
        list.staticTexts["Anchor task"].press(forDuration: 0.2, thenDragTo: yesterday)
        XCTAssertGreaterThan(list.staticTexts["Anchor task"].frame.minY, yesterday.frame.minY)
        let summary = list.staticTexts["Moving task"].coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 1))
            .withOffset(CGVector(dx: 0, dy: 8))
        let anchor = list.staticTexts["Anchor task"].coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        summary.press(forDuration: 0.2, thenDragTo: anchor, withVelocity: .default, thenHoldForDuration: 0.4)
        XCTAssertGreaterThan(list.staticTexts["Moving task"].frame.minY, yesterday.frame.minY)
        XCTAssertLessThan(list.staticTexts["Moving task"].frame.minY, list.staticTexts["Anchor task"].frame.minY)
        XCTAssertTrue(list.buttons["Pause Moving task"].exists)

        list.buttons["Complete Completed move"].click()
        list.buttons["Expand planned completed"].click()
        list.staticTexts["Completed move"].press(forDuration: 0.2, thenDragTo: yesterday)
        XCTAssertGreaterThan(list.buttons["Reopen Completed move"].frame.minY, yesterday.frame.minY)

        let emptyRowSpace = list.staticTexts["Anchor task"].coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 48, dy: 0))
        let header = today.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        emptyRowSpace.press(forDuration: 0.2, thenDragTo: header, withVelocity: .default, thenHoldForDuration: 0.3)
        let movedToToday = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            list.staticTexts["Anchor task"].frame.minY < yesterday.frame.minY
        }, object: nil)
        wait(for: [movedToToday], timeout: 5)
        XCTAssertFalse(app.sheets.firstMatch.exists)
        XCTAssertFalse(app.scrollViews["task-details"].exists)
        list.staticTexts["Anchor task"].press(forDuration: 0.2, thenDragTo: app.staticTexts["My Tasks"])
        XCTAssertLessThan(list.staticTexts["Anchor task"].frame.minY, yesterday.frame.minY)
        XCTAssertFalse(app.scrollViews["task-details"].exists)
    }

    func testTaskDraggingWithTenThousandStoredTasks() {
        app.terminate()
        // Start filtered: with all 10,000 rows on screen, each accessibility query walks every
        // row, and on CI a single one took over a minute. Typing the search is measured by
        // scripts/run-benchmarks.sh instead.
        app.launchArguments = ["--ui-testing", "--seed-goals-performance", "--seed-drag-performance",
                               "--initial-search", "Work 42-"]
        app.launch()
        XCTAssertTrue(app.staticTexts["100 of 10000 tasks · Local storage"].waitForExistence(timeout: 60))

        let list = app.outlines["main-task-list"]
        let first = list.staticTexts["Work 42-1"]
        let second = list.staticTexts["Work 42-2"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let yesterday = list.buttons["Collapse Yesterday"]
        FileHandle.standardError.write(Data("TASK_DRAG_PROFILE_BEGIN\n".utf8))
        let header = yesterday.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: header, withVelocity: .default, thenHoldForDuration: 0.5)
        XCTAssertGreaterThan(first.frame.minY, yesterday.frame.minY)
        let anchor = first.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: anchor, withVelocity: .default, thenHoldForDuration: 0.5)
        FileHandle.standardError.write(Data("TASK_DRAG_PROFILE_END\n".utf8))
        XCTAssertGreaterThan(second.frame.minY, yesterday.frame.minY)
        XCTAssertLessThan(second.frame.minY, first.frame.minY)
        XCTAssertEqual(taskSearch.value as? String, "Work 42-")
    }

    // MARK: Drag and drop (seeded long list)

    func testDailyReviewSavesTimeAndLearns() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--seed-drag-demo", "--seed-trial", "--open-default-page"]
        app.launch()
        let link = app.links["overview-daily-review"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.click()
        let confirm = app.buttons.matching(identifier: "review-confirm"), change = app.buttons.matching(identifier: "review-change")
        XCTAssertTrue(confirm.firstMatch.waitForExistence(timeout: 10))
        // Two windows of one task make one line; then leisure and work without a task.
        XCTAssertEqual(confirm.count, 3)
        attachWindow("review-before")

        // The longest line is first. Confirming saves its time, and Undo takes it back.
        revealInActivity(confirm.firstMatch); confirm.firstMatch.click()
        let undo = app.buttons["review-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertEqual(confirm.count, 2)
        XCTAssertTrue(app.staticTexts["Detected and assigned"].waitForExistence(timeout: 5))
        attachWindow("review-saved")
        revealInActivity(undo); undo.click()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        XCTAssertEqual(confirm.count, 3)
        XCTAssertFalse(app.staticTexts["Detected and assigned"].exists)

        let last = change.element(boundBy: 2)
        revealInActivity(last); last.click()
        let leisure = app.buttons["Leisure"].firstMatch
        XCTAssertTrue(leisure.waitForExistence(timeout: 5))
        leisure.click()
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        XCTAssertEqual(confirm.count, 2)

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.descendants(matching: .any)["trial-toggle"].firstMatch.waitForExistence(timeout: 5))
        // The corrected window was learned, and can be forgotten.
        let learned = app.buttons["learned-windows"], pane = app.scrollViews.containing(.button, identifier: "learned-windows").firstMatch
        XCTAssertTrue(learned.waitForExistence(timeout: 5))
        for _ in 0..<12 where !learned.isHittable { pane.scroll(byDeltaX: 0, deltaY: -120) }
        learned.click()
        let forget = app.buttons["forget-window"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: 5))
        for _ in 0..<12 where !forget.isHittable { pane.scroll(byDeltaX: 0, deltaY: -80) }
        attachWindow("review-settings")
        forget.click()
        XCTAssertTrue(learned.waitForNonExistence(timeout: 5))
    }

    func testOverviewOpensFirstAndItsAdviceWorks() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--seed-overview", "--open-default-page"]
        app.launch()
        XCTAssertTrue(app.staticTexts["overview-heading"].waitForExistence(timeout: 15))
        let pane = app.scrollViews["overview"]
        func reveal(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 5))
            for _ in 0..<12 where !element.isHittable { pane.scroll(byDeltaX: 0, deltaY: -120) }
            XCTAssertTrue(element.isHittable, "pane=\(pane.frame) element=\(element.frame)")
        }
        func attach(_ name: String) {
            let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            shot.name = name; shot.lifetime = .keepAlways; add(shot)
        }
        attach("overview")
        XCTAssertTrue(app.staticTexts["0 of 1 planned task done"].exists)

        // The course is behind, so its open task is offered first. Planning it settles that advice.
        let plan = app.buttons["advice-plan"].firstMatch
        XCTAssertTrue(app.staticTexts["Plan “Read the Generics chapter” for today"].waitForExistence(timeout: 5))
        reveal(plan); plan.click()
        XCTAssertTrue(plan.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["0 of 2 planned tasks done"].waitForExistence(timeout: 5))

        let undated = app.staticTexts["Set a target date for “Find a new job”"]
        XCTAssertTrue(undated.exists)
        let dismiss = app.buttons["Not now: Set a target date for “Find a new job”"]
        reveal(dismiss); dismiss.click()
        XCTAssertTrue(undated.waitForNonExistence(timeout: 5))
        attach("overview-after")

        let goal = app.buttons.matching(identifier: "overview-goal").firstMatch
        reveal(goal); goal.click()
        XCTAssertTrue(app.scrollViews["goal-details"].waitForExistence(timeout: 5))
    }

    func testOverviewOpensTheWeeklyReview() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--seed-overview", "--open-default-page"]
        app.launch()
        let link = app.links["overview-weekly-review"]
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.click()
        XCTAssertTrue(app.staticTexts["review-total"].waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "weekly-story"; shot.lifetime = .keepAlways; add(shot)
    }

    /// Scrolls Activity straight down to a trial button. On a small screen, such as CI's
    /// 1024×768, they start below the fold, and XCTest's own diagonal scroll barely moves the page.
    private func revealInActivity(_ button: XCUIElement) {
        let pane = app.scrollViews.containing(.button, identifier: "review-change").firstMatch
        for _ in 0..<12 where !button.isHittable { pane.scroll(byDeltaX: 0, deltaY: -150) }
        XCTAssertTrue(button.isHittable, "pane=\(pane.frame) button=\(button.frame)")
    }

    private func launchDragDemo() -> XCUIElement {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--seed-drag-demo"]
        app.launch()
        let list = app.outlines["main-task-list"]
        XCTAssertTrue(list.staticTexts["Day 0 task 1"].waitForExistence(timeout: 15))
        return list
    }

    private func center(_ element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
    }

    /// Scrolls until both `upper` and `lower` are fully on screen, with a margin.
    private func reveal(upper: XCUIElement, lower: XCUIElement, in list: XCUIElement) {
        for _ in 0..<40 {
            let top = list.frame.minY + 30, bottom = list.frame.maxY - 30
            let upperVisible = upper.exists && upper.frame.minY >= top && upper.frame.maxY <= bottom
            let lowerVisible = lower.exists && lower.frame.minY >= top && lower.frame.maxY <= bottom
            if upperVisible && lowerVisible { return }
            let scrollUp = upper.exists ? upper.frame.minY < top : lower.exists && lower.frame.maxY <= bottom
            list.scroll(byDeltaX: 0, deltaY: scrollUp ? 40 : -40)
        }
        XCTFail("Could not show both rows")
    }

    /// "2 unfinished", read from the Today header's accessibility value ("Today, 2 unfinished").
    private func todaySummary() -> String {
        (app.buttons["today-section"].value as? String)?.replacingOccurrences(of: "Today, ", with: "") ?? ""
    }

    private func drag(_ source: XCUIElement, to target: XCUICoordinate, hold: TimeInterval = 0.5) {
        center(source).press(forDuration: 0.3, thenDragTo: target, withVelocity: .default, thenHoldForDuration: hold)
    }

    func testSelectedTodayRowStaysVisible() throws {
        let list = launchDragDemo()
        let title = list.staticTexts["Day 0 task 1"]
        title.click()
        XCTAssertTrue(app.scrollViews["task-details"].waitForExistence(timeout: 5))
        XCTAssertTrue(title.isHittable)
        XCTAssertGreaterThan(title.frame.height, 0)
        // A selected row draws a selection background; white text on a clear background has no contrast.
        let image = try XCTUnwrap(title.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertGreaterThan(luminanceSpread(image), 0.25, "Selected Today row is not visibly drawn")
    }

    func testDropIntoAnotherDaysToDoPlansItThere() {
        let list = launchDragDemo()
        list.buttons["Collapse Created today"].click()
        // Drag upward from Day 2 onto Yesterday's To Do.
        let source = list.staticTexts["Day 2 task 1"], target = list.staticTexts["Day 1 task 1"]
        reveal(upper: target, lower: source, in: list)
        drag(source, to: center(target))
        // Yesterday now has a planned list holding the task, above its To Do group.
        let planned = list.staticTexts["Planned · 1"]
        XCTAssertTrue(planned.waitForExistence(timeout: 5))
        // On a small screen the list is scrolled and the day header stays pinned at the top while
        // rows slide under it, so bring the header and both rows into view before comparing.
        let header = list.buttons["Collapse Yesterday"]
        reveal(upper: header, lower: target, in: list)
        XCTAssertGreaterThan(source.frame.minY, header.frame.minY)
        XCTAssertLessThan(source.frame.minY, target.frame.minY)
        // Undo puts it back.
        app.typeKey("z", modifierFlags: .command)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !planned.exists }, object: nil)
        wait(for: [restored], timeout: 5)
    }

    func testDropIntoCompletedGroupCompletesTask() {
        let list = launchDragDemo()
        list.buttons["Collapse Created today"].click()
        // Upward from Day 2's To Do onto Yesterday's Completed group: completed and planned for yesterday.
        let source = list.staticTexts["Day 2 task 1"], target = list.staticTexts["Day 1 task 3"]
        reveal(upper: target, lower: source, in: list)
        drag(source, to: center(target))
        XCTAssertTrue(list.buttons["Reopen Day 2 task 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(list.staticTexts["Completed planned · 1"].exists)
    }

    func testReorderWithinTodayPreviewsAndCommits() {
        let list = launchDragDemo()
        let first = list.staticTexts["Day 0 task 1"], second = list.staticTexts["Day 0 task 2"]
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        drag(second, to: first.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)))
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in second.frame.minY < first.frame.minY }, object: nil)
        wait(for: [reordered], timeout: 5)
        XCTAssertEqual(todaySummary(), "2 unfinished")
    }

    func testCollapsedDayExpandsWhileHovering() {
        let list = launchDragDemo()
        list.buttons["Collapse Created today"].click()
        list.buttons["Collapse Yesterday"].click()
        let header = list.buttons["Expand Yesterday"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        drag(list.staticTexts["Day 0 task 1"], to: center(header), hold: 1.2)
        XCTAssertTrue(list.buttons["Collapse Yesterday"].waitForExistence(timeout: 5))
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.todaySummary() == "1 unfinished" }, object: nil)
        wait(for: [moved], timeout: 5)
    }

    func testDraggingToListEdgeAutoScrolls() {
        let list = launchDragDemo()
        let today = list.buttons["today-section"]
        let todayTop = today.frame.minY
        let bottomEdge = list.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.97))
        drag(list.staticTexts["Day 0 task 1"], to: bottomEdge, hold: 2.0)
        // The list scrolled while held at the edge, and the task left Today for a lower section.
        XCTAssertTrue(!today.exists || !today.isHittable || today.frame.minY < todayTop - 100)
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.todaySummary() == "1 unfinished" }, object: nil)
        wait(for: [moved], timeout: 5)
    }

    func testDroppingOutsideListCancels() {
        let list = launchDragDemo()
        drag(list.staticTexts["Day 0 task 1"], to: center(app.staticTexts["My Tasks"]), hold: 0.3)
        XCTAssertEqual(todaySummary(), "2 unfinished")
        XCTAssertFalse(app.scrollViews["task-details"].exists)
    }

    private func luminanceSpread(_ image: CGImage) -> Double {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var low = 1.0, high = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let l = (0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])) / 255
            low = min(low, l); high = max(high, l)
        }
        return high - low
    }

    func testSidebarTogglePreservesSearchAndOpenDetails() {
        add("Sidebar task")
        let window = app.windows["main"]
        let list = window.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Sidebar task"])
        app.typeKey("f", modifierFlags: .command)
        taskSearch.typeText("Sidebar")
        XCTAssertEqual(window.buttons.matching(identifier: "Settings").count, 1)
        XCTAssertEqual(window.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Hide Sidebar", "Open Sidebar")).count, 1)
        let toggle = window.buttons["sidebar-toggle"]
        for _ in 0..<3 {
            toggle.click()
            XCTAssertTrue(window.menuButtons["compact-navigation"].waitForExistence(timeout: 3))
            toggle.click()
            XCTAssertTrue(window.buttons["navigate-goals"].waitForExistence(timeout: 3))
            XCTAssertEqual(taskSearch.value as? String, "Sidebar")
            XCTAssertTrue(window.scrollViews["task-details"].staticTexts["Sidebar task"].exists)
        }
    }

    private func add(_ title: String) {
        let field = app.textFields["new-task"]
        field.click(); field.typeText(title)
        XCTAssertEqual(field.value as? String, title)
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "")
    }

    private func openTaskDetails(_ title: XCUIElement) {
        title.click()
    }

    private func clickDetailButton(_ label: String) {
        let button = app.buttons[label].firstMatch
        revealInDetails(button)
        button.click()
    }

    /// Scrolls the details pane until `element` is fully visible. Rows below the fold do not
    /// exist yet (on a small screen, such as CI's 1024×768, the work sessions start there),
    /// so a missing element means "scroll down", until it appears.
    @discardableResult
    private func revealInDetails(_ element: XCUIElement) -> Bool {
        let pane = app.scrollViews["task-details"]
        _ = element.waitForExistence(timeout: 1)
        for _ in 0..<12 {
            if element.exists {
                let frame = element.frame
                if frame.minY >= pane.frame.minY && frame.maxY <= pane.frame.maxY { return true }
                pane.scroll(byDeltaX: 0, deltaY: frame.midY > pane.frame.midY ? -150 : 150)
            } else {
                pane.scroll(byDeltaX: 0, deltaY: -150)
                _ = element.waitForExistence(timeout: 0.5)
            }
        }
        return element.exists
    }

    private func expectMenuBarStatus(_ label: String) {
        let status = app.statusItems.firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        // AppKit can expose a status button's accessible name as its title instead of label.
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ OR title == %@", label, label), object: status)
        let result = XCTWaiter.wait(for: [expectation], timeout: 5)
        attachMenuBarScreenshot("status-\(label)")
        XCTAssertEqual(result, .completed, status.debugDescription)
        // An icon-only fallback is about 24 pt wide. Text must actually be rendered.
        XCTAssertGreaterThan(status.frame.width, 50)
    }

    private func attachMenuBarScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.statusItems.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openGoals() {
        let button = app.buttons["navigate-goals"].firstMatch
        if button.exists && button.isHittable { button.click() }
        else {
            app.menuButtons["compact-navigation"].click()
            app.menuItems["Goals"].click()
        }
        XCTAssertTrue(app.buttons["New Goal"].waitForExistence(timeout: 5))
    }
    private func createGoal(_ title: String) {
        app.buttons["New Goal"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        sheet.textFields["goal-title"].click(); sheet.textFields["goal-title"].typeText(title)
        let criterion = sheet.textViews["goal-criteria"]
        criterion.click(); criterion.typeText("A verified outcome")
        sheet.buttons["Save"].click()
        XCTAssertTrue(app.scrollViews["goal-details"].waitForExistence(timeout: 5))
    }
    private func goalButton(_ label: String) -> XCUIElement {
        let pane = app.scrollViews["goal-details"]
        let button = pane.buttons[label].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        for _ in 0..<15 {
            let frame = button.frame
            if frame.minY >= pane.frame.minY && frame.maxY <= pane.frame.maxY { break }
            pane.scroll(byDeltaX: 0, deltaY: frame.midY > pane.frame.midY ? -180 : 180)
        }
        return button
    }
    func testGoalsMilestonesLifecycleAndUndo() {
        openGoals(); createGoal("Launch project")
        goalButton("Add Milestone").click()
        var sheet = app.sheets.firstMatch
        sheet.textFields["milestone-title"].typeText("First release")
        sheet.buttons["Save"].click()
        goalButton("Complete milestone First release").click()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "1 of 1 milestones completed")).firstMatch.waitForExistence(timeout: 5))
        goalButton("Mark Achieved").click()
        XCTAssertTrue(app.buttons["Reopen Goal"].exists)
        goalButton("Archive Goal").click(); goalButton("Restore Goal").click()
        XCTAssertTrue(app.buttons["Reopen Goal"].exists)
        goalButton("Reopen Goal").click()
        let menu = app.scrollViews["goal-details"].menuButtons["Actions for milestone First release"]
        menu.click(); app.menuItems["Delete Milestone"].click()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "No milestones defined")).firstMatch.waitForExistence(timeout: 5))
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["First release"].waitForExistence(timeout: 5))
        goalButton("Edit Goal").click()
        sheet = app.sheets.firstMatch
        sheet.textFields["goal-title"].click(); sheet.textFields["goal-title"].typeKey("a", modifierFlags: .command)
        sheet.textFields["goal-title"].typeText("Cancelled title")
        sheet.buttons["Cancel"].click()
        XCTAssertTrue(app.staticTexts["Launch project"].exists)
        XCTAssertFalse(app.staticTexts["Cancelled title"].exists)
        let attachment = XCTAttachment(screenshot: app.windows["main"].screenshot())
        attachment.name = "goals-milestones"; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func expectLabel(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch.waitForExistence(timeout: 5), label, file: file, line: line)
    }
    private func attachWindow(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    func testNumberGoalCountsTasksAndEntries() {
        openGoals()
        app.buttons["New Goal"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        sheet.textFields["goal-title"].click(); sheet.textFields["goal-title"].typeText("Squats")
        sheet.textViews["goal-criteria"].click(); sheet.textViews["goal-criteria"].typeText("500 done")
        sheet.radioButtons["Number"].click()
        sheet.textFields["goal-target"].click(); sheet.textFields["goal-target"].typeText("500")
        sheet.textFields["goal-unit"].click(); sheet.textFields["goal-unit"].typeText("squats")
        attachWindow("goal-editor-number")
        sheet.buttons["Save"].click()
        let pane = app.scrollViews["goal-details"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        expectLabel("0 of 500 squats")

        // Completing a task adds the number in its title, and reopening it takes that back.
        let field = pane.textFields["new-task"]
        for _ in 0..<8 where !(field.exists && field.isHittable) { pane.scroll(byDeltaX: 0, deltaY: -150) }
        field.click(); field.typeText("120 squats\n")
        XCTAssertTrue(pane.staticTexts["120 squats"].waitForExistence(timeout: 5))
        goalButton("Complete 120 squats").click()
        expectLabel("120 of 500 squats")
        goalButton("Reopen 120 squats").click()
        expectLabel("0 of 500 squats")

        goalButton("Add progress to Squats").click()
        let amount = app.textFields["entry-amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.click(); amount.typeKey("a", modifierFlags: .command); amount.typeText("30")
        app.buttons["entry-save"].click()
        expectLabel("30 of 500 squats")
        attachWindow("goal-number")
    }
    func testMilestonesBecomeANumberAndHabitIsTicked() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--seed-goal-types", "--open-default-page"]
        app.launch()
        XCTAssertTrue(app.staticTexts["overview-heading"].waitForExistence(timeout: 15))
        let overview = app.scrollViews["overview"]
        let tick = app.buttons["Done today: Stretch"]
        XCTAssertTrue(tick.waitForExistence(timeout: 5))
        for _ in 0..<15 where !tick.isHittable { overview.scroll(byDeltaX: 0, deltaY: -150) }
        tick.click()
        XCTAssertTrue(app.buttons["Clear today for Stretch"].waitForExistence(timeout: 5))
        attachWindow("overview-goal-types")

        openGoals()
        app.buttons["Open goal 3000 push-ups this month"].click()
        goalButton("Measure by Number…").click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        XCTAssertEqual(sheet.textFields["goal-target"].value as? String, "3000")
        XCTAssertEqual(sheet.textFields["goal-done"].value as? String, "1800")
        XCTAssertEqual(sheet.textFields["goal-unit"].value as? String, "push-ups")
        attachWindow("goal-conversion")
        sheet.buttons["Save"].click()
        expectLabel("\(1800.formatted()) of \(3000.formatted()) push-ups")
        attachWindow("goal-converted")
    }
    func testGoalMilestonesAndTasksDragToReorder() {
        openGoals(); createGoal("Ship it")
        let pane = app.scrollViews["goal-details"]
        for title in ["Alpha", "Beta", "Gamma"] {
            goalButton("Add Milestone").click()
            let sheet = app.sheets.firstMatch
            sheet.textFields["milestone-title"].typeText(title)
            sheet.buttons["Save"].click()
            XCTAssertTrue(pane.staticTexts[title].waitForExistence(timeout: 5))
        }
        let alpha = pane.staticTexts["Alpha"], gamma = pane.staticTexts["Gamma"]
        gamma.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.3, thenDragTo: alpha.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)), withVelocity: .default, thenHoldForDuration: 0.5)
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in gamma.frame.minY < alpha.frame.minY }, object: nil)
        wait(for: [reordered], timeout: 5)
        app.typeKey("z", modifierFlags: .command)
        let undone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in gamma.frame.minY > alpha.frame.minY }, object: nil)
        wait(for: [undone], timeout: 5)

        // A related task dragged onto the empty Completed group completes.
        let field = pane.textFields["new-task"]
        for _ in 0..<8 {
            if field.exists && field.frame.minY >= pane.frame.minY && field.frame.maxY <= pane.frame.maxY { break }
            pane.scroll(byDeltaX: 0, deltaY: -150)
        }
        field.click(); field.typeText("Write notes\n")
        let task = pane.staticTexts["Write notes"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        // Keep the drop point well above the pane's bottom edge, where dragging auto-scrolls.
        // On a small screen (CI's 1024x768) the new task otherwise sits near that edge.
        for _ in 0..<6 where task.frame.maxY > pane.frame.maxY - 160 {
            pane.scroll(byDeltaX: 0, deltaY: -150)
        }
        // While dragging, empty groups appear as "Mark In Progress" (left) and "Mark Completed" (right) below the list.
        let start = task.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let toRight = pane.frame.maxX - 150 - (task.frame.minX + task.frame.width * 0.3)
        start.press(forDuration: 0.3, thenDragTo: start.withOffset(CGVector(dx: toRight, dy: 60)), withVelocity: .default, thenHoldForDuration: 0.8)
        XCTAssertTrue(pane.buttons["Reopen Write notes"].waitForExistence(timeout: 5))
    }

    func testGoalTaskEditsAndUnlinkingKeepTiming() {
        openGoals(); createGoal("Learn Swift")
        let pane = app.scrollViews["goal-details"]
        let field = pane.textFields["new-task"]
        for _ in 0..<8 {
            if field.exists && field.frame.minY >= pane.frame.minY && field.frame.maxY <= pane.frame.maxY { break }
            pane.scroll(byDeltaX: 0, deltaY: -150)
        }
        field.click(); field.typeText("Practice Swift\n")
        XCTAssertTrue(pane.staticTexts["Practice Swift"].waitForExistence(timeout: 5))
        goalButton("Start Practice Swift").click()
        goalButton("Edit title for Practice Swift").click()
        let title = pane.textFields["edit-task"]
        title.typeKey("a", modifierFlags: .command)
        title.typeText("Practice concurrency\n")
        expectMenuBarStatus("Disciplina: Timing Practice concurrency")
        openTaskDetails(pane.staticTexts["Practice concurrency"])
        XCTAssertTrue(app.scrollViews["task-details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Goal: Learn Swift"].firstMatch.exists)
        clickDetailButton("Change Goal…")
        let sheet = app.sheets.firstMatch
        sheet.popUpButtons["goal-picker"].click(); app.menuItems["Unassigned"].click()
        sheet.buttons["Cancel"].click()
        expectMenuBarStatus("Disciplina: Timing Practice concurrency")
        XCTAssertTrue(app.staticTexts["Goal: Learn Swift"].firstMatch.exists)
        clickDetailButton("Change Goal…")
        sheet.popUpButtons["goal-picker"].click(); app.menuItems["Unassigned"].click()
        sheet.buttons["Save"].click()
        XCTAssertTrue(app.buttons["Pause Practice concurrency"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Goal: Unassigned"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Goal: Learn Swift"].exists)
        app.buttons["goals-back"].click()
        XCTAssertFalse(app.scrollViews["goal-details"].staticTexts["Practice concurrency"].exists)
        app.buttons["navigate-tasks"].firstMatch.click()
        assertTaskIsInToday("Practice concurrency")
    }
    func testGoalsValidationAndNavigationPreserveTaskSelection() {
        add("Keep selection")
        openTaskDetails(app.outlines["main-task-list"].staticTexts["Keep selection"])
        openGoals(); app.buttons["New Goal"].click()
        let sheet = app.sheets.firstMatch
        sheet.buttons["Save"].click()
        XCTAssertTrue(sheet.staticTexts["goal-editor-error"].waitForExistence(timeout: 5))
        sheet.buttons["Cancel"].click()
        app.buttons["navigate-tasks"].firstMatch.click()
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Keep selection"].exists)
        XCTAssertGreaterThanOrEqual(app.outlines["main-task-list"].frame.width, 360)
        XCTAssertGreaterThanOrEqual(app.scrollViews["task-details"].frame.width, 300)
        XCTAssertEqual(app.statusItems.count, 1)
    }

    /// The task title nearest the middle of a list and its vertical position.
    /// The snapshot only finds the title: while it is taken, SwiftUI builds every row, and the list sits several
    /// rows off until about a second later. Asking for one row, as `assertRow` does, leaves the list in place.
    private func visibleRow(in list: XCUIElement, prefix: String) -> (label: String, y: CGFloat)? {
        guard let label = readVisibleRow(in: list, prefix: prefix)?.label else { return nil }
        let row = list.staticTexts[label].firstMatch
        var y = row.frame.midY, steady = 0
        for _ in 0..<15 where steady < 3 {
            Thread.sleep(forTimeInterval: 1)
            let now = row.frame.midY
            steady = abs(now - y) < 1 ? steady + 1 : 0
            y = now
        }
        return steady < 3 ? nil : (label, y)
    }

    /// One snapshot instead of one query per row.
    private func readVisibleRow(in list: XCUIElement, prefix: String) -> (label: String, y: CGFloat)? {
        guard let snapshot = try? list.snapshot() else { return nil }
        let middle = list.frame.midY
        var best: (label: String, y: CGFloat)?
        func visit(_ node: XCUIElementSnapshot) {
            if node.elementType == .staticText, let title = node.value as? String, title.hasPrefix(prefix),
               best.map({ abs(node.frame.midY - middle) < abs($0.y - middle) }) ?? true {
                best = (title, node.frame.midY)
            }
            node.children.forEach(visit)
        }
        visit(snapshot)
        return best
    }

    private func assertRow(_ anchor: (label: String, y: CGFloat)?, staysIn list: XCUIElement, prefix: String,
                           file: StaticString = #filePath, line: UInt = #line) {
        guard let anchor else { return XCTFail("No visible row to compare", file: file, line: line) }
        let row = list.staticTexts[anchor.label].firstMatch
        // Within half a row, once positions settle (see visibleRow).
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            row.exists && abs(row.frame.midY - anchor.y) < 25
        }, object: nil)
        if XCTWaiter.wait(for: [settled], timeout: 5) != .completed {
            XCTFail("\(anchor.label) moved from y \(anchor.y) to \(row.exists ? "\(row.frame.midY)" : "out of view")", file: file, line: line)
        }
    }

    func testHundredGoalsWithHundredTasksRemainNavigable() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--seed-goals-performance"]
        app.launch()
        XCTAssertTrue(app.textFields["new-task"].firstMatch.waitForExistence(timeout: 60))
        openGoals()
        let goal = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Open goal Performance Goal")).firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 5)); goal.click()
        XCTAssertTrue(app.scrollViews["goal-details"].waitForExistence(timeout: 5))
        let start = app.scrollViews["goal-details"].buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Start Work")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        let label = start.label
        goalButton(label).click()
        let pause = app.buttons[label.replacingOccurrences(of: "Start ", with: "Pause ")]
        XCTAssertTrue(pause.waitForExistence(timeout: 10)); pause.click()
        XCTAssertTrue(app.buttons[label.replacingOccurrences(of: "Start ", with: "Resume ")].waitForExistence(timeout: 10))
        app.buttons["navigate-tasks"].firstMatch.click()
        XCTAssertTrue(app.outlines["main-task-list"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 5))
        // Send Command-F through a small element: typing at the app root snapshots the whole
        // accessibility tree, all 10,000 rows, which takes about a minute and times out.
        let showSearch = app.buttons["show-task-search"].firstMatch
        XCTAssertTrue(showSearch.waitForExistence(timeout: 5))
        showSearch.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(taskSearch.waitForExistence(timeout: 5))
        taskSearch.typeText("Work 42-")
        XCTAssertTrue(app.staticTexts["100 of 10000 tasks · Local storage"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.outlines["main-task-list"].staticTexts["Work 42-0"].exists)
        let list = app.outlines["main-task-list"]
        list.scroll(byDeltaX: 0, deltaY: -500)
        // Compare the rows on screen, not the scroll bar's value: that value is a fraction of the
        // content height, which shifts while a List re-estimates row heights even though the
        // rows themselves stay put.
        let anchor = visibleRow(in: list, prefix: "Work 42-")
        XCTAssertNotNil(anchor)
        openGoals()
        app.buttons["navigate-tasks"].firstMatch.click()
        XCTAssertEqual(taskSearch.value as? String, "Work 42-")
        assertRow(anchor, staysIn: list, prefix: "Work 42-")

        let window = app.windows["main"]
        let toggle = window.buttons["sidebar-toggle"]
        FileHandle.standardError.write(Data("SIDEBAR_PROFILE_BEGIN\n".utf8))
        for _ in 0..<4 {
            toggle.click()
            XCTAssertTrue(window.menuButtons["compact-navigation"].waitForExistence(timeout: 3))
            toggle.click()
            XCTAssertTrue(window.buttons["navigate-goals"].waitForExistence(timeout: 3))
        }
        FileHandle.standardError.write(Data("SIDEBAR_PROFILE_END\n".utf8))
        XCTAssertEqual(taskSearch.value as? String, "Work 42-")
        assertRow(anchor, staysIn: list, prefix: "Work 42-")
    }

    private var taskSearch: XCUIElement { app.searchFields["task-search"].firstMatch }

    private func selectFilter(_ group: String, value: String) {
        app.menuButtons["task-filters"].click()
        app.menuItems[group].hover()
        let option = app.menuItems[value].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.click()
    }

    func testSearchRestoresDayExpansionAndSurvivesNavigationAndWindowReopen() {
        add("Alpha task"); add("Beta task")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Alpha task"])
        clickDetailButton("Remove from plan")
        app.buttons["Close details"].click()
        list.buttons["Collapse Created today"].click()
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(taskSearch.waitForExistence(timeout: 5))
        taskSearch.typeText("alpha")
        XCTAssertTrue(list.staticTexts["Alpha task"].waitForExistence(timeout: 5))
        XCTAssertFalse(list.staticTexts["Beta task"].exists)
        openGoals()
        app.typeKey("f", modifierFlags: .command)
        XCTAssertEqual(taskSearch.value as? String, "alpha")
        app.windows["main"].buttons[XCUIIdentifierCloseWindow].click()
        app.typeKey("o", modifierFlags: .command)
        XCTAssertTrue(taskSearch.waitForExistence(timeout: 5))
        XCTAssertEqual(taskSearch.value as? String, "alpha")
        taskSearch.click(); taskSearch.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(taskSearch.value as? String, "")
        XCTAssertTrue(list.buttons["Expand Created today"].exists)
        XCTAssertFalse(list.staticTexts["Alpha task"].exists)
        taskSearch.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(taskSearch.exists)
        list.buttons["Expand Created today"].click()
        XCTAssertTrue(list.staticTexts["Alpha task"].exists)
    }

    func testSearchKeepsHiddenDetailsAndCancelsInlineDraft() {
        add("Alpha original"); add("Beta task")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Alpha original"])
        list.staticTexts["Alpha original"].rightClick()
        app.menuItems["Edit title"].click()
        let editor = app.textFields["edit-task"]
        editor.click(); editor.typeKey("a", modifierFlags: .command); editor.typeText("Unfinished title")
        XCTAssertEqual(editor.value as? String, "Unfinished title")
        app.buttons["show-task-search"].click()
        taskSearch.typeText("Beta")
        XCTAssertTrue(app.staticTexts["filtered-details-notice"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.scrollViews["task-details"].staticTexts["Alpha original"].exists)
        XCTAssertFalse(editor.exists)
        taskSearch.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(list.staticTexts["Alpha original"].waitForExistence(timeout: 5))
        XCTAssertFalse(editor.exists)
    }

    func testTitleEditingClickAwayKeepsTargetActionAndTiming() {
        add("Live work"); add("Next work")
        let list = app.outlines["main-task-list"]
        list.buttons["Start Live work"].click()
        list.buttons["Edit title for Live work"].click()
        let editor = app.textFields["edit-task"]
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Discarded live title")
        list.staticTexts["Next work"].click()
        let details = app.scrollViews["task-details"]
        XCTAssertTrue(details.staticTexts["Next work"].waitForExistence(timeout: 5))
        XCTAssertFalse(editor.exists)
        XCTAssertTrue(list.buttons["Pause Live work"].exists)

        details.buttons["Edit title for Next work"].click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Discarded detail title")
        app.staticTexts["My Tasks"].click()
        XCTAssertFalse(editor.exists)
        XCTAssertTrue(details.staticTexts["Next work"].exists)

        details.buttons["Edit title for Next work"].click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("Saved detail title")
        details.buttons["Save"].click()
        XCTAssertTrue(details.staticTexts["Saved detail title"].waitForExistence(timeout: 5))
        XCTAssertTrue(list.buttons["Pause Live work"].exists)
    }

    func testCombinedFiltersAndHiddenCreation() {
        add("Finished task"); add("Open task")
        let list = app.outlines["main-task-list"]
        list.buttons["Complete Finished task"].click()
        selectFilter("Status", value: "Completed")
        XCTAssertTrue(list.staticTexts["Finished task"].exists)
        XCTAssertFalse(list.staticTexts["Open task"].exists)
        selectFilter("Goal", value: "Unassigned")
        app.typeKey("f", modifierFlags: .command); taskSearch.typeText("Finished")
        XCTAssertTrue(list.staticTexts["Finished task"].exists)
        let input = app.textFields["new-task"]
        input.click(); input.typeText("Hidden new task"); input.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.otherElements["filtered-creation-notice"].exists || app.staticTexts["Created “Hidden new task”. It is hidden by the current filters."].waitForExistence(timeout: 5))
        XCTAssertFalse(list.staticTexts["Hidden new task"].exists)
        app.buttons["Clear filters"].firstMatch.click()
        XCTAssertTrue(list.staticTexts["Hidden new task"].waitForExistence(timeout: 5))
        XCTAssertTrue(list.staticTexts["Open task"].exists)
        app.typeKey("f", modifierFlags: .command); taskSearch.typeText("Open")
        list.staticTexts["Open task"].rightClick(); app.windows["main"].menuItems["Delete"].click()
        XCTAssertFalse(list.staticTexts["Open task"].exists)
        app.buttons["Undo"].firstMatch.click()
        XCTAssertTrue(list.staticTexts["Open task"].waitForExistence(timeout: 5))
        XCTAssertEqual(taskSearch.value as? String, "Open")
    }

    func testSearchInResizedCompactWindowKeepsDetailsReadable() {
        add("Compact search task")
        let window = app.windows["main"]
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -2, dy: -2))
        corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: 780 - window.frame.width, dy: -80)))
        XCTAssertLessThan(window.frame.width, 1000)
        XCTAssertTrue(app.menuButtons["compact-navigation"].waitForExistence(timeout: 5))
        app.typeKey("f", modifierFlags: .command); taskSearch.typeText("Compact")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Compact search task"])
        XCTAssertGreaterThanOrEqual(list.frame.width, 360)
        XCTAssertGreaterThanOrEqual(app.scrollViews["task-details"].frame.width, 300)
        XCTAssertTrue(taskSearch.isHittable)
        XCTAssertTrue(app.menuButtons["task-filters"].isHittable)
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "compact-task-search"; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func openActivity() {
        let button = app.buttons["navigate-activity"].firstMatch
        if button.exists && button.isHittable {
            // Exercise the trailing empty area, not just the text or symbol.
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).click()
        } else {
            app.menuButtons["compact-navigation"].click(); app.menuItems["Activity"].click()
        }
        XCTAssertTrue(app.buttons["activity-current-period"].waitForExistence(timeout: 5))
    }

    func testActivityCalendarWeeklyReviewAndFullRowNavigation() {
        add("Calendar work")
        openTaskDetails(app.outlines["main-task-list"].staticTexts["Calendar work"])
        clickDetailButton("Add time…")
        let sheet = app.windows["main"].sheets.firstMatch
        let minutes = sheet.textFields["duration-minutes"]
        minutes.click(); minutes.typeKey("a", modifierFlags: .command); minutes.typeText("1")
        sheet.buttons["Save"].click()
        openActivity()
        XCTAssertTrue(app.staticTexts["Manual or corrected"].waitForExistence(timeout: 5))
        XCTAssertEqual(activityTypeTotal("unclassified").label, "Unclassified, 1m")
        let taskLink = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "activity-task-")).firstMatch
        XCTAssertTrue(taskLink.exists)
        app.buttons["Next month"].click(); app.buttons["activity-current-period"].click()
        let activityPane = app.scrollViews.containing(.button, identifier: taskLink.identifier).firstMatch
        for _ in 0..<12 {
            if taskLink.isHittable { break }
            print("Activity scroll: pane=\(activityPane.frame) task=\(taskLink.frame) bars=\(activityPane.scrollBars.debugDescription)")
            activityPane.scroll(byDeltaX: 0, deltaY: -150)
        }
        taskLink.click()
        XCTAssertTrue(app.scrollViews["task-details"].waitForExistence(timeout: 5))
        let taskType = app.popUpButtons["task-type"]
        XCTAssertTrue(taskType.waitForExistence(timeout: 5))
        taskType.click()
        app.menuItems["Work"].click()
        app.buttons["Back to Activity"].click()
        XCTAssertTrue(activityTypeTotal("work").waitForExistence(timeout: 5))
        XCTAssertEqual(activityTypeTotal("work").label, "Work, 1m")
        XCTAssertFalse(activityTypeTotal("unclassified").exists)
        app.radioButtons["Weekly Review"].click()
        XCTAssertTrue(app.staticTexts["Currently completed during this week"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["This Week"].exists)
        XCTAssertEqual(activityTypeTotal("work").label, "Work, 1m")
    }

    private func activityTypeTotal(_ type: String) -> XCUIElement {
        app.descendants(matching: .any)["activity-type-\(type)"].firstMatch
    }

    func testOptionalTaskAppearanceSavesAndCancels() {
        add("Recognizable task")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Recognizable task"])
        clickDetailButton("Appearance…")
        let sheet = app.windows["main"].sheets.firstMatch
        sheet.popUpButtons["appearance-symbol"].click(); app.menuItems["Book"].click()
        sheet.buttons["Cancel"].click()
        XCTAssertFalse(list.images.matching(NSPredicate(format: "identifier BEGINSWITH %@", "task-symbol-")).firstMatch.exists)
        clickDetailButton("Appearance…")
        sheet.popUpButtons["appearance-symbol"].click(); app.menuItems["Book"].click()
        sheet.popUpButtons["appearance-color"].click(); app.menuItems["Blue"].click()
        sheet.buttons["Save"].click()
        XCTAssertTrue(list.images.matching(NSPredicate(format: "identifier BEGINSWITH %@", "task-symbol-")).firstMatch.waitForExistence(timeout: 5))
    }

    func testPopoverListDragsToReorder() {
        add("Popover first"); add("Popover second")
        app.statusItems.firstMatch.click()
        let popover = app.dialogs["status-panel"]
        let list = popover.scrollViews["popover-task-list"]
        let first = list.staticTexts["Popover first"], second = list.staticTexts["Popover second"]
        XCTAssertTrue(first.waitForExistence(timeout: 5) && second.exists)
        let (upper, lower) = first.frame.minY < second.frame.minY ? (first, second) : (second, first)
        lower.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.3, thenDragTo: upper.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)), withVelocity: .default, thenHoldForDuration: 0.5)
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in lower.frame.minY < upper.frame.minY }, object: nil)
        wait(for: [reordered], timeout: 5)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testPopoverUndoAndDismissedUndoRemainsAvailable() {
        add("Recover from popover")
        let list = app.outlines["main-task-list"]
        list.staticTexts["Recover from popover"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        app.statusItems.firstMatch.click()
        let popover = app.dialogs["status-panel"]
        XCTAssertTrue(popover.buttons["Undo"].waitForExistence(timeout: 5))
        popover.buttons["Undo"].click()
        XCTAssertTrue(popover.staticTexts["Recover from popover"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        list.staticTexts["Recover from popover"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        app.buttons["Dismiss deletion feedback"].click()
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(list.staticTexts["Recover from popover"].waitForExistence(timeout: 5))
    }

    func testUndoFeedbackExpiresInBothWindowsAndCommandZRestores() {
        add("Restore after expiry")
        let list = app.outlines["main-task-list"]
        list.staticTexts["Restore after expiry"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        let mainUndo = app.windows["main"].buttons["Undo"]
        XCTAssertTrue(mainUndo.waitForExistence(timeout: 3))
        app.statusItems.firstMatch.click()
        XCTAssertTrue(app.buttons["Open Disciplina"].waitForExistence(timeout: 3), app.debugDescription)
        let panel = app.descendants(matching: .any)["status-panel"].firstMatch
        let popupUndo = panel.buttons["Undo"]
        XCTAssertTrue(popupUndo.waitForExistence(timeout: 3))
        let absent = NSPredicate(format: "exists == false")
        wait(for: [XCTNSPredicateExpectation(predicate: absent, object: mainUndo),
                   XCTNSPredicateExpectation(predicate: absent, object: popupUndo)], timeout: 12)
        panel.buttons["Open Disciplina"].click()
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(list.staticTexts["Restore after expiry"].waitForExistence(timeout: 3))
    }

    func testLoginLaunchHasStatusItemWithoutMainWindow() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--simulate-login-launch"]
        app.launch()
        expectMenuBarStatus("Disciplina: All clear")
        XCTAssertFalse(app.windows["main"].isHittable)
        XCTAssertEqual(app.statusItems.count, 1)
        app.statusItems.firstMatch.click()
        let field = app.textFields["new-task"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.typeText("Login capture\n")
        XCTAssertTrue(app.staticTexts["Login capture"].waitForExistence(timeout: 5))
        app.buttons["Open Disciplina"].click()
        XCTAssertTrue(app.windows["main"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.statusItems.count, 1)
    }

    func testLoginStorageRecoveryRetainsOneStatusItem() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--simulate-login-launch", "--simulate-storage-failure"]
        app.launch()
        XCTAssertTrue(app.statusItems.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.windows["main"].isHittable)
        app.statusItems.firstMatch.click()
        XCTAssertTrue(app.staticTexts["Unable to open tasks"].waitForExistence(timeout: 5))
        app.buttons["Retry"].click()
        XCTAssertEqual(app.statusItems.count, 1)
        app.statusItems.firstMatch.click()
        XCTAssertTrue(app.textFields["new-task"].waitForExistence(timeout: 5))
    }

    func testDayCollapseAndRecurringTaskEditor() {
        add("Recurring practice")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Recurring practice"])
        app.buttons["Repeat…"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        sheet.popUpButtons.firstMatch.click()
        app.menuItems["Every day"].click()
        sheet.buttons["Save"].click()
        XCTAssertTrue(app.staticTexts["Current occurrence"].waitForExistence(timeout: 5))
        clickDetailButton("Remove from plan")
        app.buttons["Close details"].click()
        list.buttons["Collapse Created today"].click()
        XCTAssertFalse(list.staticTexts["Recurring practice"].exists)
        list.buttons["Expand Created today"].click()
        XCTAssertTrue(list.staticTexts["Recurring practice"].exists)
        list.buttons["Complete Recurring practice"].click()
        XCTAssertTrue(list.buttons["Reopen Recurring practice"].waitForExistence(timeout: 5))
        expectMenuBarStatus("Disciplina: All clear")
        list.buttons["Reopen Recurring practice"].click()
        expectMenuBarStatus("Disciplina: 1 active task")
        openTaskDetails(list.staticTexts["Recurring practice"])
        let attachment = XCTAttachment(screenshot: app.windows["main"].screenshot())
        attachment.name = "selected-recurring-row"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testRecurringSeriesCanStopBetweenOccurrencesInSettings() {
        add("Scheduled practice")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Scheduled practice"])
        app.buttons["Repeat…"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        sheet.popUpButtons.firstMatch.click(); app.menuItems["Every day"].click()
        sheet.buttons["Save"].click()
        list.buttons["Complete Scheduled practice"].click()
        app.buttons["Settings"].firstMatch.click()
        let stop = app.buttons["Stop repeating"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.click()
        XCTAssertTrue(app.staticTexts["No repeating tasks"].waitForExistence(timeout: 5))
    }

    func testCreateEditCompleteReopenDelete() {
        expectMenuBarStatus("Disciplina: All clear")
        attachMenuBarScreenshot("menu-bar-all-clear")
        add("UI task")
        expectMenuBarStatus("Disciplina: 1 active task")
        attachMenuBarScreenshot("menu-bar-one-task")
        app.buttons["Edit title for UI task"].click()
        let edit = app.textFields["edit-task"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        edit.typeKey("a", modifierFlags: .command)
        edit.typeText("Updated task\n")
        expectMenuBarStatus("Disciplina: 1 active task")
        app.buttons["Complete Updated task"].click()
        expectMenuBarStatus("Disciplina: All clear")
        app.buttons["Expand planned completed"].click()
        XCTAssertTrue(app.buttons["Reopen Updated task"].waitForExistence(timeout: 3))
        app.buttons["Reopen Updated task"].click()
        expectMenuBarStatus("Disciplina: 1 active task")
        app.staticTexts["Updated task"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        XCTAssertFalse(app.staticTexts["Updated task"].exists)
        app.buttons["Undo"].click()
        XCTAssertTrue(app.staticTexts["Updated task"].exists)
        app.staticTexts["Updated task"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        expectMenuBarStatus("Disciplina: All clear")
    }

    func testDeletionSupportsCommandZ() {
        add("Undo target")
        let list = app.outlines["main-task-list"]
        list.staticTexts["Undo target"].click()
        list.staticTexts["Undo target"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        XCTAssertFalse(list.staticTexts["Undo target"].exists)
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(list.staticTexts["Undo target"].waitForExistence(timeout: 3))
    }

    func testTextUndoKeepsDeletionHistorySeparate() {
        add("Deleted task")
        app.staticTexts["Deleted task"].rightClick()
        app.windows["main"].menuItems["Delete"].click()
        let input = app.textFields["new-task"]
        input.click()
        input.typeText("Draft")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(input.value as? String, "")
        XCTAssertFalse(app.staticTexts["Deleted task"].exists)
    }

    func testCancelEditingAndCapture() {
        add("Original title")
        app.buttons["Edit title for Original title"].click()
        let edit = app.textFields["edit-task"]
        edit.typeKey("a", modifierFlags: .command)
        edit.typeText("Discard this")
        edit.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Original title"].exists)
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Quick Capture"].click()
        let capture = app.textFields["capture-task"]
        XCTAssertTrue(capture.waitForExistence(timeout: 3))
        capture.typeText("Unsaved capture")
        capture.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(app.staticTexts["Unsaved capture"].exists)
    }

    func testCaptureSavesIntoMainWindow() {
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Quick Capture"].click()
        let capture = app.textFields["capture-task"]
        XCTAssertTrue(capture.waitForExistence(timeout: 3))
        app.typeText("Captured task\n")
        XCTAssertTrue(app.staticTexts["Captured task"].waitForExistence(timeout: 3))
        assertTaskIsInToday("Captured task")
    }

    func testGlobalCaptureFromFinderAndRepeatedShortcut() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--enable-test-shortcut"]
        app.launch()
        XCTAssertTrue(app.outlines["main-task-list"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["navigate-today"].exists)
        XCTAssertTrue(app.textFields["new-task"].waitForExistence(timeout: 10))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        app.statusItems.firstMatch.click()
        let statusPanel = app.dialogs["status-panel"]
        XCTAssertTrue(statusPanel.buttons["Open Disciplina"].waitForExistence(timeout: 3))
        finder.typeKey(" ", modifierFlags: [.control, .option])
        let capture = app.textFields["capture-task"]
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        XCTAssertFalse(statusPanel.exists)
        app.typeText("From Finder")
        app.typeKey(" ", modifierFlags: [.control, .option])
        XCTAssertEqual(capture.value as? String, "From Finder")
        app.typeText(" captured\n")
        app.activate()
        XCTAssertTrue(app.staticTexts["From Finder captured"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "From Finder captured").count, 1)
    }

    func testCloseAndReopenSingleWindow() {
        app.typeKey("w", modifierFlags: .command)
        XCTAssertFalse(app.windows["main"].exists)
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Open Task Window"].click()
        XCTAssertTrue(app.windows["main"].waitForExistence(timeout: 3))
        app.typeKey("o", modifierFlags: .command)
        XCTAssertEqual(app.windows.matching(identifier: "main").count, 1)
    }

    func testMenuBarCountCrossesDigitBoundaryWhileClosed() {
        for index in 1...9 { add("Task \(index)") }
        expectMenuBarStatus("Disciplina: 9 active tasks")
        attachMenuBarScreenshot("menu-bar-nine-tasks")
        add("Tenth task")
        expectMenuBarStatus("Disciplina: 10 active tasks")
        attachMenuBarScreenshot("menu-bar-ten-tasks")
        app.statusItems.firstMatch.click()
        let list = app.descendants(matching: .any)["popover-task-list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        attachMenuBarScreenshot("menu-bar-selected")
    }

    func testTimerLabelAndPauseRestoreCount() {
        add("Timed task")
        app.buttons["Start Timed task"].click()
        expectMenuBarStatus("Disciplina: Timing Timed task")
        attachMenuBarScreenshot("running-timer-dot")
        let appearance = XCTAttachment(screenshot: app.windows["main"].screenshot())
        appearance.name = "main-window-running-timer"
        appearance.lifetime = .keepAlways
        add(appearance)
        app.statusItems.firstMatch.click()
        attachMenuBarScreenshot("running-timer-selected")
        XCTAssertTrue(app.buttons["Open Disciplina"].waitForExistence(timeout: 3))
        app.statusItems.firstMatch.click()
        app.buttons["Pause Timed task"].click()
        expectMenuBarStatus("Disciplina: 1 active task")
        XCTAssertTrue(app.buttons["Resume Timed task"].exists)
    }

    func testMainAndPopoverShareTasks() throws {
        add("Shared task")
        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 5), "Menu bar status item must be available")
        statusItem.click()
        let list = app.descendants(matching: .any)["popover-task-list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        XCTAssertTrue(list.staticTexts["Shared task"].exists)
        app.windows["main"].textFields["new-task"].click()
        XCTAssertFalse(list.exists)
        statusItem.click()
        XCTAssertTrue(list.waitForExistence(timeout: 3))
        list.buttons["Complete Shared task"].click()
        app.buttons["Open Disciplina"].click()
        app.buttons["Expand planned completed"].click()
        XCTAssertTrue(app.buttons["Reopen Shared task"].waitForExistence(timeout: 3))
    }

    func testPopoverCreatesInToday() {
        app.statusItems.firstMatch.click()
        let field = app.descendants(matching: .any)["status-panel"].firstMatch.textFields["new-task"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("From the popup\n")
        app.buttons["Open Disciplina"].click()
        assertTaskIsInToday("From the popup")
    }

    private func assertTaskIsInToday(_ title: String) {
        let list = app.outlines["main-task-list"]
        let row = list.staticTexts[title]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(row.frame.minY, list.buttons["today-section"].frame.minY)
        XCTAssertLessThan(row.frame.minY, list.buttons["Collapse Yesterday"].frame.minY)
    }
    func testDetailsLayoutAndSessionEditing() {
        add("A long task title that must remain readable while its details are open")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["A long task title that must remain readable while its details are open"])
        let close = app.buttons["Close details"]
        XCTAssertTrue(close.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(list.frame.width, 360)
        let snapshot = XCTAttachment(screenshot: app.windows["main"].screenshot())
        snapshot.name = "readable-task-details"; snapshot.lifetime = .keepAlways; add(snapshot)
        clickDetailButton("Add time…")
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3))
        let minutes = sheet.textFields["duration-minutes"]
        minutes.click(); minutes.typeKey("a", modifierFlags: .command); minutes.typeText("2")
        sheet.buttons["Save"].click()
        XCTAssertTrue(revealInDetails(app.staticTexts["Manually added"]))
        XCTAssertTrue(app.staticTexts["00:02:00"].firstMatch.exists)
        clickDetailButton("Edit duration")
        let editMinutes = app.sheets.firstMatch.textFields["duration-minutes"]
        editMinutes.click(); editMinutes.typeKey("a", modifierFlags: .command); editMinutes.typeText("1")
        app.sheets.firstMatch.buttons["Cancel"].click()
        XCTAssertTrue(app.staticTexts["00:02:00"].firstMatch.exists)
        clickDetailButton("Edit duration")
        let savedMinutes = app.sheets.firstMatch.textFields["duration-minutes"]
        savedMinutes.click(); savedMinutes.typeKey("a", modifierFlags: .command); savedMinutes.typeText("1")
        app.sheets.firstMatch.buttons["Save"].click()
        XCTAssertTrue(app.staticTexts["00:01:00"].firstMatch.waitForExistence(timeout: 3))
        clickDetailButton("Delete session…")
        app.sheets.firstMatch.buttons["Cancel"].click()
        XCTAssertTrue(app.staticTexts["Manually added"].exists)
        clickDetailButton("Delete session…")
        app.sheets.firstMatch.buttons["Delete session"].click()
        XCTAssertTrue(revealInDetails(app.staticTexts["No work sessions yet."]))
        clickDetailButton("Close details")
        XCTAssertFalse(close.exists)
        XCTAssertGreaterThan(list.frame.width, 650)
    }

    func testTimeEditorsKeepRunningThroughCancelAndSave() {
        add("Time while editing")
        app.buttons["Start Time while editing"].click()
        expectMenuBarStatus("Disciplina: Timing Time while editing")
        openTaskDetails(app.outlines["main-task-list"].staticTexts["Time while editing"])
        clickDetailButton("Add time…")
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 3))
        expectMenuBarStatus("Disciplina: Timing Time while editing")
        sheet.buttons["Cancel"].click()
        clickDetailButton("Edit duration")
        XCTAssertTrue(sheet.waitForExistence(timeout: 3))
        expectMenuBarStatus("Disciplina: Timing Time while editing")
        let minutes = sheet.textFields["duration-minutes"]
        minutes.click(); minutes.typeKey("a", modifierFlags: .command); minutes.typeText("2")
        sheet.buttons["Save"].click()
        let total = app.scrollViews["task-details"].staticTexts["task-details-total"]
        XCTAssertTrue(total.waitForExistence(timeout: 3))
        XCTAssertTrue((total.value as? String)?.contains("00:02:") == true, total.debugDescription)
        XCTAssertTrue(app.buttons["Pause Time while editing"].firstMatch.exists)
    }

    func testPopupShowsTaskTotalsAndEditsTitlesWhileTiming() {
        add("Recorded work"); add("Active work")
        let list = app.outlines["main-task-list"]
        openTaskDetails(list.staticTexts["Recorded work"])
        clickDetailButton("Add time…")
        let sheet = app.sheets.firstMatch
        let minutes = sheet.textFields["duration-minutes"]
        minutes.click(); minutes.typeKey("a", modifierFlags: .command); minutes.typeText("1")
        sheet.buttons["Save"].click()
        app.buttons["Close details"].click()
        app.buttons["Start Active work"].click()
        app.statusItems.firstMatch.click()

        XCTAssertTrue(app.buttons["Open Disciplina"].waitForExistence(timeout: 3), app.debugDescription)
        let panel = app.descendants(matching: .any)["status-panel"].firstMatch
        let activeEdit = panel.buttons["Edit title for Active work"]
        XCTAssertTrue(activeEdit.waitForExistence(timeout: 3), app.debugDescription)
        let currentSession = panel.descendants(matching: .any)["popover-current-session"].firstMatch
        XCTAssertFalse(currentSession.exists)
        let screenshot = XCTAttachment(screenshot: panel.screenshot())
        screenshot.name = "popover-running-task-and-totals"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let totals = panel.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "popover-task-total-"))
        XCTAssertEqual(totals.firstMatch.value as? String, "Task total 00:01:00")
        activeEdit.click()
        let editor = panel.textFields["edit-task"]
        editor.typeKey("a", modifierFlags: .command); editor.typeText("Focused work\n")
        XCTAssertTrue(panel.buttons["Pause Focused work"].waitForExistence(timeout: 3))
        expectMenuBarStatus("Disciplina: Timing Focused work")

        panel.buttons["Edit title for Recorded work"].click()
        editor.typeKey("a", modifierFlags: .command); editor.typeText("Discard this")
        panel.buttons["Edit title for Focused work"].click()
        XCTAssertEqual(editor.value as? String, "Focused work")
        editor.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.buttons["Edit title for Recorded work"].exists)
        panel.buttons["Edit title for Recorded work"].click()
        editor.typeKey("a", modifierFlags: .command); editor.typeText("Saved work\n")
        XCTAssertTrue(panel.buttons["Edit title for Saved work"].waitForExistence(timeout: 3))
        XCTAssertEqual(totals.firstMatch.value as? String, "Task total 00:01:00")
        panel.buttons["Pause Focused work"].click()
        XCTAssertFalse(currentSession.exists)
        panel.buttons["Resume Focused work"].click()
        XCTAssertTrue(panel.buttons["Pause Focused work"].waitForExistence(timeout: 3))
        XCTAssertTrue(currentSession.waitForExistence(timeout: 3), panel.debugDescription)
        panel.buttons["Open Disciplina"].click()
        XCTAssertTrue(list.staticTexts["Saved work"].exists)
        XCTAssertTrue(list.staticTexts["Focused work"].exists)
    }

    func testPopoverAcceptsTypingOverAnotherApplication() {
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        app.statusItems.firstMatch.click()
        XCTAssertTrue(app.buttons["Open Disciplina"].waitForExistence(timeout: 3))
        app.typeText("Popover focused without clicking\n")
        let popoverList = app.descendants(matching: .any)["popover-task-list"].firstMatch
        XCTAssertTrue(popoverList.staticTexts["Popover focused without clicking"].waitForExistence(timeout: 3))
        app.typeKey(.escape, modifierFlags: [])
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["Open Disciplina"])
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 3), .completed)
    }

    func testPopoverAboveFullScreenTaskWindow() {
        let window = app.windows["main"]
        let initialHeight = window.frame.height
        app.menuBars.menuBarItems["View"].click()
        app.menuItems["Enter Full Screen"].click()
        let fullscreen = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.frame.height > initialHeight + 20
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [fullscreen], timeout: 8), .completed)
        // Native full screen auto-hides the menu bar. Reveal it before targeting
        // the status item, whose accessibility frame is otherwise off-screen.
        // A native navigation toolbar changes the accessible window's top inset.
        // Reveal the menu bar at the display edge, not the content's top edge.
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: window.frame.width * 0.75, dy: 1 - window.frame.minY)).hover()
        let status = app.statusItems.firstMatch
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed)
        status.click()
        XCTAssertTrue(app.buttons["Open Disciplina"].waitForExistence(timeout: 5))
        app.typeText("Full screen popover capture\n")
        let list = app.descendants(matching: .any)["popover-task-list"].firstMatch
        XCTAssertTrue(list.staticTexts["Full screen popover capture"].waitForExistence(timeout: 3))
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "popover-above-full-screen"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.statusItems.firstMatch.click()
        app.menuBars.menuBarItems["View"].click()
        app.menuItems["Exit Full Screen"].click()
    }

}

extension DisciplinaUITests {
    /// Drive screen coordinates through TextEdit. Sending events to Disciplina
    /// can activate its main window and mask a Space transition.
    func testStatusItemOverFullScreenTextEdit() throws {
        let id = UUID().uuidString
        let status = app.statusItems.firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("Disciplina-\(id).txt")
        try "Full-screen fixture".write(to: fixture, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: fixture) }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-a", "TextEdit", fixture.path]
        try open.run()
        open.waitUntilExit()
        XCTAssertEqual(open.terminationStatus, 0)
        let textEdit = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        let window = textEdit.windows.containing(NSPredicate(format: "title CONTAINS %@", id)).firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 8))
        addTeardownBlock { @MainActor in
            if window.exists {
                // Full screen can hide the traffic lights. Target this fixture
                // explicitly before closing it, including on a failed assertion.
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
                window.typeKey("w", modifierFlags: .command)
                let discard = window.sheets.buttons["Don't Save"]
                if discard.exists { discard.click() }
            }
        }
        textEdit.menuBars.menuBarItems["View"].click()
        let enter = textEdit.menuItems["Enter Full Screen"]
        if enter.exists { enter.click() } else { textEdit.typeKey(.escape, modifierFlags: []) }
        var displayID = CGDirectDisplayID()
        var displayCount: UInt32 = 0
        XCTAssertEqual(CGGetDisplaysWithPoint(window.frame.centerPoint, 1, &displayID, &displayCount), .success)
        XCTAssertEqual(displayCount, 1)
        let display = CGDisplayBounds(displayID)
        let editorPID = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first?.processIdentifier)
        func fullScreenWindowNumber() -> Int? {
            let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return entries.first { entry in
                guard entry[kCGWindowOwnerPID as String] as? Int32 == editorPID,
                      entry[kCGWindowLayer as String] as? Int == 0,
                      let dictionary = entry[kCGWindowBounds as String] as? [String: Any],
                      let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { return false }
                return abs(bounds.height - display.height) < 80 && abs(bounds.width - display.width) < 3 && abs(bounds.minX - display.minX) < 3
            }?[kCGWindowNumber as String] as? Int
        }
        func waitUntil(_ condition: @escaping () -> Bool) -> Bool {
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)], timeout: 8) == .completed
        }
        XCTAssertTrue(waitUntil { fullScreenWindowNumber() != nil })
        let externalID = try XCTUnwrap(fullScreenWindowNumber())
        func clickStatus() {
            let top = window.coordinate(withNormalizedOffset: .zero)
            let reveal = top.withOffset(CGVector(dx: display.minX + display.width * 0.75 - window.frame.minX,
                                                 dy: display.minY + 1 - window.frame.minY))
            reveal.hover()
            // System UI animates independently of the task application's AX tree.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
            XCTAssertTrue(waitUntil { display.contains(status.frame.centerPoint) && status.frame.height > 0 })
            let point = status.frame.centerPoint
            print("Status click at \(point), menu-bar frame \(status.frame)")
            top.withOffset(CGVector(dx: point.x - window.frame.minX, dy: point.y - window.frame.minY)).click()
        }
        let panel = app.dialogs["status-panel"]
        let openButton = panel.buttons["Open Disciplina"]
        clickStatus()
        XCTAssertTrue(openButton.waitForExistence(timeout: 5))
        XCTAssertEqual(fullScreenWindowNumber(), externalID)
        let title = "Screen work " + id.prefix(6)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, editorPID)
        let panelRect = panel.frame
        XCTAssertTrue(display.contains(panelRect))
        let ordered = try XCTUnwrap(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                                kCGNullWindowID) as? [[String: Any]])
        let editorIndex = try XCTUnwrap(ordered.firstIndex { $0[kCGWindowNumber as String] as? Int == externalID })
        let appPIDs = NSRunningApplication.runningApplications(withBundleIdentifier: "com.danyloplaksyvy.Disciplina").map(\.processIdentifier)
        XCTAssertTrue(ordered.prefix(editorIndex).contains { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? Int32, appPIDs.contains(pid),
                  let dictionary = entry[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary) else { return false }
            return bounds.insetBy(dx: -2, dy: -2).contains(panelRect) && abs(bounds.width - panelRect.width) < 4
        }, "The status panel must be onscreen in front of TextEdit.")
        XCTAssertGreaterThanOrEqual(panel.frame.minY, status.frame.maxY - 2)
        // A nonactivating panel receives keys while TextEdit remains frontmost.
        // Verify the field already owns keyboard focus before injecting any keys.
        let input = panel.textFields["new-task"]
        XCTAssertTrue(waitUntil { input.debugDescription.components(separatedBy: "\n").first?.contains("Keyboard Focused") == true })
        try sendSystemKeys(id)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, editorPID)
        let rows = app.descendants(matching: .any)["popover-task-list"].firstMatch.staticTexts.matching(identifier: title)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(fullScreenWindowNumber(), externalID)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "status-over-full-screen-TextEdit"; screenshot.lifetime = .keepAlways; add(screenshot)
        try sendSystemKeys("escape")
        XCTAssertTrue(waitUntil { !openButton.exists })
        clickStatus()
        XCTAssertTrue(openButton.waitForExistence(timeout: 5))
        XCTAssertEqual(fullScreenWindowNumber(), externalID)
        clickStatus()
        XCTAssertTrue(waitUntil { !openButton.exists })
    }

    /// The test host posts untargeted keys while the foreground process is TextEdit.
    private func sendSystemKeys(_ request: String) throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["DISCIPLINA_UI_KEY_DIR"],
                                 "Run this suite with scripts/with-full-screen-test-keys.sh.")
        let directory = URL(fileURLWithPath: path)
        let response = directory.appendingPathComponent("response")
        // Each participant writes only inside its own temporary directory.
        let outgoing = FileManager.default.temporaryDirectory.appendingPathComponent("status-keys-" + directory.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: outgoing) }
        try request.write(to: outgoing, atomically: true, encoding: .utf8)
        let replied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? String(contentsOf: response, encoding: .utf8))?.hasPrefix(request + " ") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [replied], timeout: 8), .completed)
        XCTAssertEqual(try String(contentsOf: response, encoding: .utf8), request + " ok")
    }

}

private extension CGRect {
    var centerPoint: CGPoint { CGPoint(x: midX, y: midY) }
}
