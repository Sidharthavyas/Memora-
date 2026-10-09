//
//  EventKitIntegrationTests.swift
//  MemoraTests
//
//  The real thing: CalendarService and ReminderService writing to the
//  simulator's EventKit database, read back through EventKit to prove the
//  entry exists with the right fields — not that a toast appeared.
//
//  Needs Calendar and Reminders access for the test host (com.memora.notebook.dev):
//      xcrun simctl privacy <device> grant calendar  com.memora.notebook.dev
//      xcrun simctl privacy <device> grant reminders com.memora.notebook.dev
//  Without it every test here is SKIPPED (reported as skipped, never passed).
//
//  Only entries these tests create are touched; each one is deleted by its own
//  identifier at the end. Run on a simulator, never against a personal device.
//

import XCTest
import EventKit
@testable import Memora

@MainActor
final class EventKitIntegrationTests: XCTestCase {

    // EventKit limits how many stores one process may open, so the whole
    // class shares one of each — as the app does.
    private static let sharedStore = EKEventStore()
    private static let calendarService = CalendarService()
    private static let reminderService = ReminderService()
    private var store: EKEventStore { Self.sharedStore }
    private var createdEvents: [String] = []
    private var createdReminders: [String] = []
    /// Every title carries this, so a stray entry is recognisably a test's.
    private let marker = "[Memora test \(UUID().uuidString.prefix(6))]"

    override func tearDown() async throws {
        for id in createdEvents {
            if let event = store.event(withIdentifier: id) {
                try? store.remove(event, span: .thisEvent, commit: true)
            }
        }
        for id in createdReminders {
            if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder {
                try? store.remove(reminder, commit: true)
            }
        }
        try await super.tearDown()
    }

    private func requireCalendarAccess() throws {
        let status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess else {
            throw XCTSkip("Calendar access not granted to the test host (status \(status.rawValue)); see file header")
        }
    }

    private func requireReminderAccess() throws {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        guard status == .fullAccess else {
            throw XCTSkip("Reminders access not granted to the test host (status \(status.rawValue)); see file header")
        }
    }

    // MARK: Calendar

    func testAnEventFromHandwritingIsReallyInTheCalendar() async throws {
        try requireCalendarAccess()
        // What "Call Rahul tomorrow at 5 pm." extracts to.
        let extracted = NoteItemExtractor.extract(from: "Call Rahul tomorrow at 5 pm.")
        let event = try XCTUnwrap(extracted.events.first)

        let service = Self.calendarService
        service.refreshAccess()
        let result = await service.add(
            title: "\(event.title) \(marker)",
            start: event.startDate,
            durationMinutes: event.durationMinutes,
            isAllDay: event.isAllDay,
            location: "Office",
            notes: "Detected in Memora.",
            alertMinutesBefore: 30
        )
        let identifier = try result.get()
        createdEvents.append(identifier)

        let saved = try XCTUnwrap(store.event(withIdentifier: identifier), "Not in EventKit")
        XCTAssertEqual(saved.title, "Call Rahul \(marker)")
        XCTAssertEqual(saved.startDate, event.startDate)
        XCTAssertEqual(saved.endDate.timeIntervalSince(saved.startDate), 60 * 60)
        XCTAssertFalse(saved.isAllDay)
        XCTAssertEqual(saved.location, "Office")
        XCTAssertEqual(saved.alarms?.first?.relativeOffset, -30 * 60)
    }

    func testAnAllDayDeadlineIsAnAllDayEntry() async throws {
        try requireCalendarAccess()
        let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0,
                                          of: Date.now.addingTimeInterval(3 * 86_400))!
        let service = Self.calendarService
        service.refreshAccess()
        let identifier = try await service.add(
            title: "Submit the project \(marker)", start: start, durationMinutes: 60,
            isAllDay: true, location: nil, notes: nil
        ).get()
        createdEvents.append(identifier)
        let saved = try XCTUnwrap(store.event(withIdentifier: identifier))
        XCTAssertTrue(saved.isAllDay)
        XCTAssertTrue(Calendar.current.isDate(saved.startDate, inSameDayAs: start))
    }

    func testARangeKeepsItsRealLength() async throws {
        try requireCalendarAccess()
        let event = try XCTUnwrap(NoteItemExtractor.extract(from: "Meeting from 11 pm to 1 am.").events.first)
        let service = Self.calendarService
        service.refreshAccess()
        let identifier = try await service.add(
            title: "\(event.title) \(marker)", start: event.startDate,
            durationMinutes: event.durationMinutes, isAllDay: false, location: nil, notes: nil
        ).get()
        createdEvents.append(identifier)
        let saved = try XCTUnwrap(store.event(withIdentifier: identifier))
        XCTAssertEqual(saved.endDate.timeIntervalSince(saved.startDate), 2 * 3600, "11 pm → 1 am")
    }

    /// Adding the same item twice through the service does create two
    /// entries — EventKit has no idempotency of its own. Duplicate prevention
    /// therefore lives in the app's `isInCalendar` flag and the sheets' guards
    /// (see CalendarFlowUITests); this test documents that boundary.
    func testEventKitItselfDoesNotDeduplicate() async throws {
        try requireCalendarAccess()
        let start = Date.now.addingTimeInterval(5 * 86_400)
        let service = Self.calendarService
        service.refreshAccess()
        for _ in 0..<2 {
            let id = try await service.add(title: "Dup check \(marker)", start: start, durationMinutes: 30,
                                           isAllDay: false, location: nil, notes: nil).get()
            createdEvents.append(id)
        }
        let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-60),
                                                 end: start.addingTimeInterval(3600), calendars: nil)
        let matches = store.events(matching: predicate).filter { $0.title.contains(marker) }
        XCTAssertEqual(matches.count, 2)
    }

    // MARK: Reminders

    func testAReminderFromHandwritingIsReallyInReminders() async throws {
        try requireReminderAccess()
        let task = try XCTUnwrap(NoteItemExtractor.extract(from: "Remind me in 20 minutes.").tasks.first)
        let due = try XCTUnwrap(task.dueDate)

        let service = Self.reminderService
        let identifier = try await service.add(title: "\(task.text) \(marker)", due: due, notes: nil).get()
        createdReminders.append(identifier)

        let saved = try XCTUnwrap(store.calendarItem(withIdentifier: identifier) as? EKReminder)
        XCTAssertTrue(saved.title.hasSuffix(marker))
        let components = try XCTUnwrap(saved.dueDateComponents)
        let savedDue = try XCTUnwrap(Calendar.current.date(from: components))
        XCTAssertEqual(savedDue.timeIntervalSince(due), 0, accuracy: 60)
        XCTAssertFalse(saved.isCompleted)
    }

    func testAnUndatedReminderHasNoInventedDueDate() async throws {
        try requireReminderAccess()
        let service = Self.reminderService
        let identifier = try await service.add(title: "Send the invoice \(marker)", due: nil, notes: nil).get()
        createdReminders.append(identifier)
        let saved = try XCTUnwrap(store.calendarItem(withIdentifier: identifier) as? EKReminder)
        XCTAssertNil(saved.dueDateComponents)
        XCTAssertTrue(saved.alarms?.isEmpty ?? true)
    }
}
