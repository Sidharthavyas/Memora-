//
//  CalendarTabTests.swift
//  MemoraTests
//
//  Regression: a task added to Calendar from Today's Tasks went into Apple
//  Calendar but never appeared on that day in Memora's Calendar tab, which
//  read only detected events.
//

import XCTest
import SwiftData
@testable import Memora

@MainActor
final class CalendarTabTests: XCTestCase {

    private let calendar = Calendar.memora
    private var container: ModelContainer!

    override func setUp() { container = PersistenceController.makeInMemoryContainer() }

    private var day: Date { calendar.date(byAdding: .day, value: 3, to: calendar.startOfDay(for: .now))! }

    func testATaskPutOnTheCalendarAppearsOnItsDay() {
        let task = NoteTask(text: "Submit the project", dueDate: day.addingTimeInterval(9 * 3600), isInCalendar: true)
        ModelContext(container).insert(task)
        let shown = CalendarScreen.tasks([task], shownOn: day, alongside: [], calendar: calendar)
        XCTAssertEqual(shown.map(\.text), ["Submit the project"])
    }

    func testADatedTaskNotYetOnTheCalendarIsAlsoShown() {
        let task = NoteTask(text: "Pay rent", dueDate: day)
        let shown = CalendarScreen.tasks([task], shownOn: day, alongside: [], calendar: calendar)
        XCTAssertEqual(shown.map(\.text), ["Pay rent"])
    }

    func testDoneUndatedAndOtherDayTasksAreNot() {
        let done = NoteTask(text: "Done thing", isDone: true, dueDate: day)
        let undated = NoteTask(text: "Someday")
        let otherDay = NoteTask(text: "Later", dueDate: day.addingTimeInterval(2 * 86_400))
        let shown = CalendarScreen.tasks([done, undated, otherDay], shownOn: day, alongside: [], calendar: calendar)
        XCTAssertTrue(shown.isEmpty, "\(shown.map(\.text))")
    }

    func testALineThatIsBothAnEventAndATaskShowsOnce() {
        let start = day.addingTimeInterval(17 * 3600)
        let event = NoteEvent(title: "Call Rahul", startDate: start)
        let task = NoteTask(text: "Call Rahul", dueDate: start, dueHasTime: true)
        let shown = CalendarScreen.tasks([task], shownOn: day, alongside: [event], calendar: calendar)
        XCTAssertTrue(shown.isEmpty, "Shown twice: as the event and again as its task")
    }
}
