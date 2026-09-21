//
//  EventReminderTests.swift
//  MemoraTests
//
//  Being told about a meeting before it starts.
//
//  Adding a date to the calendar and being reminded of it are two different
//  promises, and Memora used to keep only the first: the reader had to open
//  Calendar or Reminders by hand to get anything that would actually speak up.
//  These cover the lead-time arithmetic and the wording that tells the reader
//  which of the two things they just got.
//

import XCTest
@testable import Memora

final class EventReminderTests: XCTestCase {

    // MARK: - Lead time

    func testNoneMeansNoAlarmAtAll() {
        XCTAssertNil(EventAlertLead.none.minutesBefore)
    }

    func testAtTheTimeIsAnAlarm() {
        // Zero is a real answer, not the absence of one: the alarm fires as
        // the event starts. Confusing it with "none" would silently drop it.
        XCTAssertEqual(EventAlertLead.atTime.minutesBefore, 0)
    }

    func testEveryLeadSurvivesBeingStoredAndReadBack() {
        for lead in EventAlertLead.allCases {
            XCTAssertEqual(EventAlertLead(minutesBefore: lead.minutesBefore), lead)
        }
    }

    func testAnUnrecognisedStoredLeadFallsBackToSomethingUseful() {
        // An event edited in Calendar to an odd offset should still read as an
        // alert rather than as silence.
        XCTAssertEqual(EventAlertLead(minutesBefore: 37), .thirtyMinutes)
    }

    func testATimedEventIsOfferedWarningAndAnAllDayOneIsNot() {
        XCTAssertEqual(EventAlertLead.suggested(isAllDay: false), .thirtyMinutes)
        XCTAssertEqual(EventAlertLead.suggested(isAllDay: true), .atTime)
    }

    // MARK: - Saying what happened

    private func outcome(alert: EventAlertLead, reminder: String?) -> CalendarSaveOutcome {
        CalendarSaveOutcome(
            draft: CalendarEventDraft(
                title: "Meeting with OS",
                startDate: .now.addingTimeInterval(3_600),
                alert: alert
            ),
            eventIdentifier: "event-1",
            reminderIdentifier: reminder
        )
    }

    func testTheToastNamesBothThingsWhenBothHappened() {
        XCTAssertEqual(
            outcome(alert: .thirtyMinutes, reminder: "reminder-1").toastMessage,
            "Added to Calendar and Reminders"
        )
    }

    func testTheToastNamesTheAlertWhenThereIsOne() {
        XCTAssertEqual(
            outcome(alert: .thirtyMinutes, reminder: nil).toastMessage,
            "Added to Calendar · alerts 30 minutes before"
        )
        XCTAssertEqual(
            outcome(alert: .atTime, reminder: nil).toastMessage,
            "Added to Calendar · alerts at the time"
        )
    }

    func testTheToastPromisesNothingWhenNoAlertWasAskedFor() {
        XCTAssertEqual(outcome(alert: .none, reminder: nil).toastMessage, "Added to Calendar")
    }

    // MARK: - What the row says

    func testADateNotYetFiledSaysSo() {
        let event = NoteEvent(title: "Meeting with OS", startDate: .now)
        XCTAssertEqual(EventRow.status(of: event), "Detected from your notebook")
    }

    func testARowDistinguishesACalendarEntryThatWillSpeakUpFromOneThatWontl() {
        let silent = NoteEvent(title: "Meeting with OS", startDate: .now, isInCalendar: true)
        XCTAssertEqual(EventRow.status(of: silent), "On your calendar")

        let alerting = NoteEvent(
            title: "Meeting with OS",
            startDate: .now,
            isInCalendar: true,
            alertMinutesBefore: 30
        )
        XCTAssertEqual(EventRow.status(of: alerting), "On your calendar · alerts 30 minutes before")

        let both = NoteEvent(
            title: "Meeting with OS",
            startDate: .now,
            isInCalendar: true,
            alertMinutesBefore: 60,
            isInReminders: true
        )
        XCTAssertEqual(
            EventRow.status(of: both),
            "On your calendar · alerts 1 hour before · in Reminders"
        )
    }
}
