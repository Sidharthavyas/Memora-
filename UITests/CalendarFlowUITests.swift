//
//  CalendarFlowUITests.swift
//  MemoraUITests
//
//  Written line → detected → reviewed → confirmed → really in Calendar,
//  through the app's own screens.
//
//  Input: each test types one known line onto page 1 with -MemoraUITestNote
//  (development builds under UI testing only). Typed text goes through the
//  same reading, extraction and margin detection as handwriting; only Vision
//  is skipped — OCR is covered by HandwritingCorpusTests, and real Pencil
//  input needs a device.
//
//  Verification is through EventKit from the test runner, not a toast:
//      xcrun simctl privacy <device> grant calendar com.memora.notebook.dev
//      xcrun simctl privacy <device> grant calendar com.memora.notebook.uitests.xctrunner
//  Without runner access the persistence checks are SKIPPED, never assumed.
//  Only events created during the test (creationDate after it began) are
//  deleted afterwards.
//

import XCTest
import EventKit

final class CalendarFlowUITests: MemoraUITestCase {

    private static let eventStore = EKEventStore()
    private var startedAt = Date()

    override func setUpWithError() throws {
        try super.setUpWithError()
        startedAt = Date().addingTimeInterval(-5)
    }

    override func tearDown() {
        for event in createdEvents(titled: nil) {
            try? Self.eventStore.remove(event, span: .thisEvent, commit: true)
        }
        super.tearDown()
    }

    private func createdEvents(titled title: String?) -> [EKEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = Self.eventStore
        store.refreshSourcesIfNecessary()
        let predicate = store.predicateForEvents(
            withStart: Date().addingTimeInterval(-2 * 86_400),
            end: Date().addingTimeInterval(60 * 86_400),
            calendars: nil
        )
        return store.events(matching: predicate).filter { event in
            (event.creationDate ?? .distantPast) >= startedAt && (title == nil || event.title == title)
        }
    }

    private func requireRunnerCalendarAccess() throws {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw XCTSkip("The UI test runner has no Calendar access; persistence cannot be verified (see header)")
        }
    }

    /// Types `line` onto page 1 and waits for its margin chip.
    private func write(_ line: String, expectChip prefix: String) -> XCUIElement? {
        launch(LaunchOptions(startTab: "notebook", note: line))
        waitForShell()
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        guard chip.waitForExistence(timeout: 12) else {
            screenshot("No ‘\(prefix)’ chip for ‘\(line)’")
            return nil
        }
        return chip
    }

    private func openAddToCalendar(from chip: XCUIElement) -> Bool {
        chip.tap()
        let add = app.buttons["Add to Apple Calendar"]
        guard add.waitForExistence(timeout: 5) else { screenshot("Detection sheet without calendar choice"); return false }
        screenshot("Detection sheet")
        add.tap()
        return app.navigationBars["Add to Calendar"].waitForExistence(timeout: 5)
    }

    private func confirmAdd() {
        let add = app.navigationBars["Add to Calendar"].buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: add)
        waitForExpectations(timeout: 10)       // calendars load once access is confirmed
        add.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.navigationBars["Add to Calendar"])
        waitForExpectations(timeout: 10)
    }

    private var tomorrowAtFive: Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))!
        return calendar.date(bySettingHour: 17, minute: 0, second: 0, of: tomorrow)!
    }

    // MARK: Review and cancel

    func testReviewShowsWhatWasWrittenAndCancelWritesNothing() throws {
        guard let chip = write("Call Rahul tomorrow at 5 pm", expectChip: "Calendar detected: ") else {
            return XCTFail("The written date was not offered")
        }
        XCTAssertEqual(chip.label, "Calendar detected: Call Rahul")
        XCTAssertTrue(openAddToCalendar(from: chip), "The Add to Calendar sheet did not open")

        let title = app.textFields["Title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Call Rahul")
        screenshot("Add to Calendar – review")

        app.navigationBars["Add to Calendar"].buttons["Cancel"].tap()
        assertAlive("cancelling the calendar sheet")

        try requireRunnerCalendarAccess()
        XCTAssertTrue(createdEvents(titled: "Call Rahul").isEmpty, "Cancel wrote an event")
    }

    // MARK: Confirm

    func testConfirmingPutsTheRightEventInTheCalendarExactlyOnce() throws {
        try requireRunnerCalendarAccess()
        guard let chip = write("Call Rahul tomorrow at 5 pm", expectChip: "Calendar detected: ") else {
            return XCTFail("The written date was not offered")
        }
        XCTAssertTrue(openAddToCalendar(from: chip))
        confirmAdd()
        screenshot("After adding to Calendar")

        let saved = createdEvents(titled: "Call Rahul")
        XCTAssertEqual(saved.count, 1, "Expected exactly one ‘Call Rahul’, found \(saved.count)")
        XCTAssertEqual(saved.first?.startDate, tomorrowAtFive, "Wrong start: \(String(describing: saved.first?.startDate))")
        XCTAssertEqual(saved.first.map { $0.endDate.timeIntervalSince($0.startDate) }, 3600)
        XCTAssertEqual(saved.first?.isAllDay, false)

        // Offered again? It must not be.
        let again = app.buttons.matching(NSPredicate(format: "label ENDSWITH ': Call Rahul'")).firstMatch
        if again.waitForExistence(timeout: 3) {
            again.tap()
            XCTAssertFalse(app.buttons["Add to Apple Calendar"].waitForExistence(timeout: 2),
                           "An event already in Calendar is offered for adding again")
        }
        XCTAssertEqual(createdEvents(titled: "Call Rahul").count, 1, "A duplicate was created")
    }

    func testARangeArrivesWithItsRealLength() throws {
        try requireRunnerCalendarAccess()
        guard let chip = write("Meeting from 11 pm to 1 am", expectChip: "Calendar detected: ") else {
            return XCTFail("The meeting was not offered")
        }
        XCTAssertTrue(openAddToCalendar(from: chip))
        confirmAdd()
        let saved = createdEvents(titled: "Meeting")
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first.map { $0.endDate.timeIntervalSince($0.startDate) }, 2 * 3600, "11 pm → 1 am")
        XCTAssertEqual(saved.first.map { Calendar.current.component(.hour, from: $0.startDate) }, 23)
    }

    func testAMovedMeetingIsOfferedAtItsNewTime() throws {
        try requireRunnerCalendarAccess()
        guard let chip = write("Meeting moved from 2 pm to 4 pm", expectChip: "Calendar detected: ") else {
            return XCTFail("The meeting was not offered")
        }
        XCTAssertTrue(openAddToCalendar(from: chip))
        confirmAdd()
        let saved = createdEvents(titled: nil)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first.map { Calendar.current.component(.hour, from: $0.startDate) }, 16, "Booked at the old time")
    }

    // MARK: Calendar tab

    /// Regression: a task added to Calendar never appeared on its day in
    /// Memora's Calendar tab, which showed only detected events.
    func testADatedTaskAppearsOnItsDayAndCanBeAddedFromThere() throws {
        try requireRunnerCalendarAccess()
        let calendar = Calendar.current
        let due = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: Date()))!
        let dayName = due.formatted(.dateTime.day().month(.wide))          // e.g. "13 October"
        let line = "Submit the project before \(dayName)"

        launch(LaunchOptions(startTab: "notebook", note: line))
        waitForShell()
        _ = app.buttons.matching(NSPredicate(format: "label CONTAINS 'detected: Submit the project'")).firstMatch
            .waitForExistence(timeout: 12)
        open("Calendar")

        // Day cells are labelled with the full date.
        let label = due.formatted(.dateTime.weekday(.wide).month(.wide).day())
        let cell = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        if !cell.waitForExistence(timeout: 5) {
            app.buttons["Next month"].tap()                              // the date fell in next month
        }
        XCTAssertTrue(cell.waitForExistence(timeout: 5), "No day cell for \(label)")
        cell.tap()

        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Submit the project'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "The dated task is not on its day")
        screenshot("Calendar day with the task")

        let add = app.buttons.matching(NSPredicate(format: "label == 'Add to Calendar'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3), "No way to add the task from its day")
        add.tap()
        XCTAssertTrue(app.navigationBars["Add to Calendar"].waitForExistence(timeout: 5))
        confirmAdd()

        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'On your calendar'")).firstMatch
                        .waitForExistence(timeout: 5), "After adding, the day does not show it as on the calendar")
        XCTAssertEqual(createdEvents(titled: "Submit the project").count, 1)
        screenshot("Calendar day after adding")
    }

    // MARK: Dismissing on Home

    func testASuggestedDateCanBeDismissedOnHome() throws {
        launch(LaunchOptions(startTab: "notebook", note: "Call Rahul tomorrow at 5 pm"))
        waitForShell()
        _ = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Calendar detected: '")).firstMatch
            .waitForExistence(timeout: 12)
        open("Home")

        let dismiss = app.buttons["Dismiss Call Rahul"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5), "No way to dismiss the suggested date on Home")
        screenshot("Home with a suggested date")
        dismiss.tap()

        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: dismiss)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.staticTexts["1 new date not on your calendar yet"].exists, "The card stayed")
        screenshot("Home after dismissing")

        // And it is gone from the notebook margin too.
        open("Notebook")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Calendar detected: Call Rahul'")).firstMatch
                        .waitForExistence(timeout: 3), "Still offered in the margin after dismissing")
        try requireRunnerCalendarAccess()
        XCTAssertTrue(createdEvents(titled: nil).isEmpty, "Dismissing wrote to Calendar")
    }

    // MARK: Nothing to schedule

    func testNegationsAndCancellationsOfferNothingToSchedule() throws {
        for line in ["Do not schedule anything on Sunday", "Cancel tomorrow's meeting", "No meetings on Sunday"] {
            launch(LaunchOptions(startTab: "notebook", note: line))
            waitForShell()
            // Give the reading the same time a real one gets, then check.
            let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Calendar detected: '")).firstMatch
            XCTAssertFalse(chip.waitForExistence(timeout: 5), "‘\(line)’ was offered as a calendar event")
            screenshot("Nothing to schedule – \(line)")
            app.terminate()
        }
        try requireRunnerCalendarAccess()
        XCTAssertTrue(createdEvents(titled: nil).isEmpty)
    }

    // MARK: Reject

    func testRejectingADetectionRemovesItAndSchedulesNothing() throws {
        guard let chip = write("Send the invoice to Priya", expectChip: "Task detected: ") else {
            return XCTFail("The task was not detected")
        }
        let label = chip.label
        chip.tap()
        let reject = app.buttons["Not a task"]
        XCTAssertTrue(reject.waitForExistence(timeout: 5), "No way to reject a wrong detection")
        reject.tap()

        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons[label])
        waitForExpectations(timeout: 5)
        assertAlive("rejecting a detection")

        try requireRunnerCalendarAccess()
        XCTAssertTrue(createdEvents(titled: nil).isEmpty, "Rejecting created a calendar entry")
    }
}
