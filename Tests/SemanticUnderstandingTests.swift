//
//  SemanticUnderstandingTests.swift
//  MemoraTests
//
//  Recognised handwriting → structured meaning, checked against the meaning a
//  person intended rather than against whatever the extractor happens to do.
//
//  Every expectation here is a product rule:
//  - a cancellation never creates the thing it cancels;
//  - "do not …" never creates anything;
//  - a moved meeting takes the time it was moved *to*;
//  - a range gives a start and a real duration, across midnight if needed;
//  - "in 20 minutes" is twenty minutes from the moment of writing;
//  - two independent actions on one line are two items;
//  - a deadline is something to do, not an appointment;
//  - nothing is ever confirmed (on the calendar / in Reminders) by extraction —
//    that only happens when the reader taps Add.
//
//  Clock and timezone. The extractor resolves relative words ("tomorrow",
//  "Friday") through NSDataDetector, which reads the real clock, so these tests
//  fix the *timezone* (Asia/Kolkata, the client's) and compute every expected
//  date from the same `now` the extractor receives. A run within two minutes of
//  local midnight is skipped rather than allowed to flake.
//

import XCTest
@testable import Memora

final class SemanticUnderstandingTests: XCTestCase {

    private var savedTimeZone: TimeZone!
    private var calendar: Calendar!
    private var now: Date!

    override func setUpWithError() throws {
        savedTimeZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Kolkata")!
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = NSTimeZone.default
        now = Date.now

        let minutesToMidnight = calendar.dateComponents(
            [.minute], from: now, to: calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: now)!)
        ).minute!
        let minutesSinceMidnight = calendar.dateComponents([.minute], from: calendar.startOfDay(for: now), to: now).minute!
        if minutesToMidnight < 2 || minutesSinceMidnight < 2 {
            throw XCTSkip("Too close to local midnight for relative-date expectations to be stable")
        }
    }

    override func tearDown() {
        NSTimeZone.default = savedTimeZone
        super.tearDown()
    }

    // MARK: Helpers

    private func extract(_ text: String) -> NoteItemExtractor.Result {
        NoteItemExtractor.extract(from: text, now: now, calendar: calendar)
    }

    private func day(offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
    }

    private func hourMinute(_ date: Date) -> (Int, Int) {
        (calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }

    private func describe(_ r: NoteItemExtractor.Result) -> String {
        let f = DateFormatter(); f.timeZone = calendar.timeZone; f.dateFormat = "EEE yyyy-MM-dd HH:mm"
        let tasks = r.tasks.map { "task[\($0.text) due=\($0.dueDate.map(f.string(from:)) ?? "nil") time=\($0.dueHasTime)]" }
        let events = r.events.map { "event[\($0.title) \(f.string(from: $0.startDate)) \($0.durationMinutes)m allDay=\($0.isAllDay)]" }
        return (tasks + events).joined(separator: " ")
    }

    // MARK: 1. "Call Rahul tomorrow at 5 pm."

    func test01_CallTomorrowAtFive() {
        let r = extract("Call Rahul tomorrow at 5 pm.")
        let expected = calendar.date(bySettingHour: 17, minute: 0, second: 0, of: day(offset: 1))!

        XCTAssertEqual(r.tasks.count, 1, describe(r))
        XCTAssertEqual(r.tasks.first?.text, "Call Rahul", describe(r))
        XCTAssertEqual(r.tasks.first?.dueDate, expected, describe(r))
        XCTAssertEqual(r.tasks.first?.dueHasTime, true)

        XCTAssertEqual(r.events.count, 1, describe(r))
        XCTAssertEqual(r.events.first?.title, "Call Rahul", describe(r))
        XCTAssertEqual(r.events.first?.startDate, expected, describe(r))
        XCTAssertEqual(r.events.first?.isAllDay, false)
    }

    // MARK: 2. "Dentist next Friday at 11:30 am."

    func test02_DentistNextFriday() {
        let r = extract("Dentist next Friday at 11:30 am.")
        XCTAssertEqual(r.events.count, 1, describe(r))
        guard let event = r.events.first else { return }
        XCTAssertEqual(event.title, "Dentist", describe(r))
        XCTAssertEqual(calendar.component(.weekday, from: event.startDate), 6, "Not a Friday: \(describe(r))")
        XCTAssertTrue(hourMinute(event.startDate) == (11, 30), describe(r))
        XCTAssertGreaterThan(event.startDate, now, "‘next Friday’ must be in the future: \(describe(r))")
        XCTAssertLessThanOrEqual(event.startDate.timeIntervalSince(now), 14 * 86_400, describe(r))
        XCTAssertTrue(r.tasks.isEmpty, "An appointment is not a to-do: \(describe(r))")
    }

    // MARK: 3. "Submit the project before 15 October."

    func test03_SubmitBeforeDate() {
        let r = extract("Submit the project before 15 October.")
        XCTAssertEqual(r.tasks.count, 1, describe(r))
        XCTAssertTrue(r.events.isEmpty, "A deadline is not an appointment: \(describe(r))")
        guard let task = r.tasks.first else { return }
        XCTAssertEqual(task.text, "Submit the project", describe(r))
        XCTAssertEqual(calendar.component(.month, from: task.dueDate ?? .distantPast), 10, describe(r))
        XCTAssertEqual(calendar.component(.day, from: task.dueDate ?? .distantPast), 15, describe(r))
        XCTAssertFalse(task.dueHasTime, "No time was written: \(describe(r))")
    }

    // MARK: 4. "Remind me in 20 minutes."

    func test04_RemindInTwentyMinutes() {
        let r = extract("Remind me in 20 minutes.")
        XCTAssertEqual(r.tasks.count, 1, describe(r))
        guard let due = r.tasks.first?.dueDate else {
            return XCTFail("The relative time was lost: \(describe(r))")
        }
        XCTAssertEqual(due.timeIntervalSince(now), 20 * 60, accuracy: 60, describe(r))
        XCTAssertEqual(r.tasks.first?.dueHasTime, true)
    }

    // MARK: 5. "Meeting moved from 2 pm to 4 pm."

    func test05_MovedMeetingTakesTheNewTime() {
        let r = extract("Meeting moved from 2 pm to 4 pm.")
        XCTAssertEqual(r.events.count, 1, describe(r))
        guard let event = r.events.first else { return }
        XCTAssertEqual(calendar.component(.hour, from: event.startDate), 16,
                       "A moved meeting must take the new time, not the old one: \(describe(r))")
        XCTAssertTrue(event.title.lowercased().hasPrefix("meeting"), describe(r))
    }

    // MARK: 6. "Cancel tomorrow's meeting."

    func test06_CancellationNeverCreatesTheEvent() {
        let r = extract("Cancel tomorrow's meeting.")
        XCTAssertTrue(r.events.isEmpty, "A cancellation must not create a meeting: \(describe(r))")
        // It can be a reminder to cancel — but titled sensibly.
        for task in r.tasks {
            XCTAssertFalse(task.text.contains(" 's"), "Garbled title: \(describe(r))")
        }
    }

    // MARK: 7. "Maybe meet Rahul on Friday."

    func test07_TentativePlanStaysVisiblyTentative() {
        let r = extract("Maybe meet Rahul on Friday.")
        // Offered as a suggestion is fine (nothing is ever added without a
        // tap) — but the uncertainty must survive into what the reader sees.
        for event in r.events {
            XCTAssertTrue(event.title.lowercased().contains("maybe"), "Tentativeness lost: \(describe(r))")
            XCTAssertEqual(calendar.component(.weekday, from: event.startDate), 6, describe(r))
            XCTAssertTrue(event.isAllDay, "No time was written: \(describe(r))")
        }
        XCTAssertFalse(r.events.isEmpty && r.tasks.isEmpty, "The plan vanished entirely: \(describe(r))")
    }

    // MARK: 8. "Do not schedule anything on Sunday."

    func test08_NegationCreatesNothing() {
        for text in ["Do not schedule anything on Sunday.",
                     "Do not schedule anything on Sunday",
                     "don't schedule anything sunday",
                     "No meetings on Sunday"] {
            let r = extract(text)
            XCTAssertTrue(r.events.isEmpty, "‘\(text)’ created an event: \(describe(r))")
        }
    }

    // MARK: 9. "Meeting from 11 pm to 1 am."

    func test09_RangeAcrossMidnight() {
        let r = extract("Meeting from 11 pm to 1 am.")
        XCTAssertEqual(r.events.count, 1, describe(r))
        guard let event = r.events.first else { return }
        XCTAssertEqual(calendar.component(.hour, from: event.startDate), 23, describe(r))
        XCTAssertEqual(event.durationMinutes, 120, "11 pm → 1 am is two hours: \(describe(r))")
        XCTAssertFalse(event.isAllDay)
    }

    // MARK: 10. "Deadline: 03/04/2027."

    func test10_NumericDeadline() {
        let r = extract("Deadline: 03/04/2027.")
        XCTAssertTrue(r.events.isEmpty, "A deadline is not an appointment: \(describe(r))")
        XCTAssertEqual(r.tasks.count, 1, describe(r))
        guard let due = r.tasks.first?.dueDate else { return XCTFail("No date: \(describe(r))") }
        XCTAssertEqual(calendar.component(.year, from: due), 2027, describe(r))
        // 03/04 is genuinely ambiguous. It must be one of the two readings —
        // which one follows the device's region (DD/MM in India).
        let md = (calendar.component(.month, from: due), calendar.component(.day, from: due))
        XCTAssertTrue(md == (4, 3) || md == (3, 4), describe(r))
        XCTAssertFalse(r.tasks.first?.dueHasTime ?? true)
    }

    // MARK: 11. "Finish the API integration by Monday, but deploy only after approval."

    func test11_ConditionalSecondClauseIsNotScheduled() {
        let r = extract("Finish the API integration by Monday, but deploy only after approval.")
        XCTAssertTrue(r.events.isEmpty, describe(r))
        XCTAssertEqual(r.tasks.count, 1, describe(r))
        guard let task = r.tasks.first else { return }
        XCTAssertTrue(task.text.hasPrefix("Finish the API integration"), describe(r))
        XCTAssertFalse(task.text.contains("by ,"), "Stray words left in the title: \(describe(r))")
        XCTAssertEqual(calendar.component(.weekday, from: task.dueDate ?? .distantPast), 2, "Due Monday: \(describe(r))")
        XCTAssertGreaterThan(task.dueDate ?? .distantPast, now)
    }

    // MARK: 12. "Call Priya at 5 pm and send the report by tomorrow morning."

    func test12_TwoIndependentActions() {
        let r = extract("Call Priya at 5 pm and send the report by tomorrow morning.")
        XCTAssertEqual(r.tasks.count, 2, "Two actions, two items: \(describe(r))")
        let call = r.tasks.first { $0.text.lowercased().hasPrefix("call priya") }
        let report = r.tasks.first { $0.text.lowercased().contains("send the report") }
        XCTAssertNotNil(call, describe(r))
        XCTAssertNotNil(report, describe(r))
        if let due = call?.dueDate {
            XCTAssertTrue(hourMinute(due) == (17, 0), "Call is at 5 pm: \(describe(r))")
            XCTAssertTrue(calendar.isDate(due, inSameDayAs: now), "Call is today, not tomorrow: \(describe(r))")
        } else { XCTFail("Call lost its time: \(describe(r))") }
        if let due = report?.dueDate {
            XCTAssertTrue(calendar.isDate(due, inSameDayAs: day(offset: 1)), "Report is due tomorrow: \(describe(r))")
            XCTAssertLessThanOrEqual(calendar.component(.hour, from: due), 12, "…in the morning: \(describe(r))")
        } else { XCTFail("Report lost its deadline: \(describe(r))") }
    }

    // MARK: No fabrication

    func testNothingIsInventedFromPlainText() {
        for text in ["The weather was lovely and we walked by the river.",
                     "Ideas: cleaner onboarding, darker paper, fewer buttons",
                     "1234 5678",
                     "Rahul, Priya, Daniel"] {
            let r = extract(text)
            XCTAssertTrue(r.events.isEmpty, "Invented an event from ‘\(text)’: \(describe(r))")
            for task in r.tasks {
                XCTAssertNil(task.dueDate, "Invented a date from ‘\(text)’: \(describe(r))")
            }
        }
    }

    func testNoDateIsInventedForAnUndatedAction() {
        let r = extract("Send the invoice to Priya")
        XCTAssertEqual(r.tasks.count, 1, describe(r))
        XCTAssertNil(r.tasks.first?.dueDate, describe(r))
        XCTAssertTrue(r.events.isEmpty, describe(r))
    }

    // MARK: Messy OCR variants of the same meanings

    func testMessyVariantsKeepTheirMeaning() {
        let tomorrowFive = calendar.date(bySettingHour: 17, minute: 0, second: 0, of: day(offset: 1))!
        for text in ["call rahul tomorrow at 5pm",
                     "Call Rahul tmrw 5 pm",
                     "Call Rahul tomorow at 5 pm",
                     "call Rahul tomorrow 5pm."] {
            let r = extract(text)
            XCTAssertEqual(r.tasks.first?.dueDate, tomorrowFive, "‘\(text)’ → \(describe(r))")
            XCTAssertEqual(r.tasks.first?.text.lowercased(), "call rahul", "‘\(text)’ → \(describe(r))")
        }
    }

    func testMessyRelativeTimes() {
        for text in ["remind me in 20 mins", "Remind me in 20 min", "remind me in twenty minutes"] {
            let r = extract(text)
            guard let due = r.tasks.first?.dueDate else { XCTFail("‘\(text)’ lost its time: \(describe(r))"); continue }
            XCTAssertEqual(due.timeIntervalSince(now), 20 * 60, accuracy: 60, "‘\(text)’ → \(describe(r))")
        }
        let hours = extract("Call mum in 2 hours")
        XCTAssertEqual(hours.tasks.first?.dueDate?.timeIntervalSince(now) ?? 0, 2 * 3600, accuracy: 60, describe(hours))
    }

    func testMessyMovedAndCancelled() {
        let moved = extract("mtg moved to 4pm")
        XCTAssertTrue(moved.events.allSatisfy { calendar.component(.hour, from: $0.startDate) == 16 }, describe(moved))

        let rescheduled = extract("Rescheduled meeting from 2 pm to 4 pm")
        XCTAssertTrue(rescheduled.events.allSatisfy { calendar.component(.hour, from: $0.startDate) == 16 }, describe(rescheduled))

        for text in ["cancel the meeting tomorrow", "Meeting tomorrow cancelled", "call off friday's meeting"] {
            let r = extract(text)
            XCTAssertTrue(r.events.isEmpty, "‘\(text)’ created a meeting: \(describe(r))")
        }
    }
}
