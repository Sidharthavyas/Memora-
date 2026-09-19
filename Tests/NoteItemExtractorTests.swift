//
//  NoteItemExtractorTests.swift
//  MemoraTests
//
//  The on-device pass that puts something the reader just wrote into Today's
//  Tasks and into the calendar suggestions, and takes it back out again when
//  the writing that produced it is erased.
//

import XCTest
import SwiftData
@testable import Memora

final class NoteItemExtractorTests: XCTestCase {

    private let calendar = Calendar.current

    // MARK: - Reading a line

    func testADatedActionLineIsBothSomethingToDoAndSomethingAtATime() {
        let result = NoteItemExtractor.extract(from: "tomorrow call with alwaysON 12 PM")

        XCTAssertEqual(result.tasks.count, 1)
        XCTAssertEqual(result.events.count, 1)

        let task = result.tasks[0]
        // The date lives in `dueDate`, not in the words of the task.
        XCTAssertEqual(task.text, "Call with alwaysON")
        // One line, one margin glyph: the event's.
        XCTAssertTrue(task.mirrorsEvent)

        let event = result.events[0]
        XCTAssertEqual(event.title, "Call with alwaysON")
        XCTAssertFalse(event.isAllDay)

        // "tomorrow" and "12 PM" are two separate detections in one line and
        // have to be read as one instant.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date.now)!
        XCTAssertTrue(calendar.isDate(event.startDate, inSameDayAs: tomorrow))
        XCTAssertEqual(calendar.component(.hour, from: event.startDate), 12)
        XCTAssertEqual(calendar.component(.minute, from: event.startDate), 0)
        XCTAssertEqual(task.dueDate, event.startDate)
    }

    func testAnActionLineWithNoDateIsATaskWithNoDueDate() {
        let result = NoteItemExtractor.extract(from: "Email Priya the revised deck")

        XCTAssertEqual(result.tasks.map(\.text), ["Email Priya the revised deck"])
        XCTAssertNil(result.tasks.first?.dueDate)
        XCTAssertTrue(result.events.isEmpty)
    }

    func testADayWithNoClockTimeIsAnAllDayDate() {
        let result = NoteItemExtractor.extract(from: "Ana's birthday 12 Aug")

        XCTAssertEqual(result.events.map(\.title), ["Ana's birthday"])
        XCTAssertTrue(result.events.first?.isAllDay ?? false)
        XCTAssertTrue(result.tasks.isEmpty)
    }

    func testProseIsLeftAlone() {
        let result = NoteItemExtractor.extract(
            from: "The call went well and we agreed on the scope of the migration."
        )
        XCTAssertTrue(result.isEmpty)
    }

    func testAQuestionIsAThoughtNotAnInstruction() {
        XCTAssertTrue(NoteItemExtractor.extract(from: "Should we call Priya?").isEmpty)
    }

    func testADatedShoppingListIsNotAnAppointment() {
        // No verb, no clock time, nothing named in particular: this must not
        // reach the reader's calendar suggestions.
        XCTAssertTrue(NoteItemExtractor.extract(from: "milk and eggs tomorrow").isEmpty)
    }

    func testAWrittenBulletIsATaskWhateverTheVerb() {
        let result = NoteItemExtractor.extract(from: "- [ ] milk and eggs")
        XCTAssertEqual(result.tasks.map(\.text), ["Milk and eggs"])
    }

    func testUrgencyIsReadAndThenTakenOutOfTheWords() {
        let bangs = NoteItemExtractor.extract(from: "Pay the invoice!!!")
        XCTAssertEqual(bangs.tasks.first?.priority, .urgent)
        XCTAssertEqual(bangs.tasks.first?.text, "Pay the invoice")

        let word = NoteItemExtractor.extract(from: "Send the contract asap")
        XCTAssertEqual(word.tasks.first?.priority, .urgent)
        XCTAssertEqual(word.tasks.first?.text, "Send the contract")

        let one = NoteItemExtractor.extract(from: "Book the room!")
        XCTAssertEqual(one.tasks.first?.priority, .medium)
    }

    func testEveryLineOfAListIsReadSeparately() {
        let result = NoteItemExtractor.extract(from: "buy tickets\nbook hotel\nfinish the deck")
        XCTAssertEqual(result.tasks.map(\.text), ["Buy tickets", "Book hotel", "Finish the deck"])
    }

    func testOneRunawayPageCannotFillTheAside() {
        let text = (1...40).map { "call person number \($0)" }.joined(separator: "\n")
        let result = NoteItemExtractor.extract(from: text)
        XCTAssertEqual(result.tasks.count, NoteItemExtractor.maxItemsPerKind)
    }

    // MARK: - Applying it to the notebook

    private func makeStore() async -> (NotebookStore, ModelContainer, UUID, UUID) {
        let container = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: container)
        let documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        return (store, container, documentID, segments[0].id)
    }

    private func note(
        in store: NotebookStore,
        documentID: UUID,
        segmentID: UUID,
        text: String
    ) async -> UUID {
        await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 60),
            recognisedText: text,
            displayPage: 1
        )!
    }

    func testWritingATaskPutsItInTheTaskListWithOneMarginGlyph() async {
        let (store, container, documentID, segmentID) = await makeStore()
        let text = "Email Priya the revised deck"
        let noteID = await note(in: store, documentID: documentID, segmentID: segmentID, text: text)

        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)

        let tasks = try! ModelContext(container).fetch(FetchDescriptor<NoteTask>())
        XCTAssertEqual(tasks.map(\.text), ["Email Priya the revised deck"])
        XCTAssertTrue(tasks[0].isLocallyExtracted)

        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertEqual(detections.count, 1)
        XCTAssertEqual(detections.first?.kind, .task)
        XCTAssertEqual(detections.first?.relatedTaskID, tasks[0].id)
    }

    func testADatedLineOffersTheDateAndStillLandsInTheTaskList() async {
        let (store, container, documentID, segmentID) = await makeStore()
        let text = "tomorrow call with alwaysON 12 PM"
        let noteID = await note(in: store, documentID: documentID, segmentID: segmentID, text: text)

        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)

        let context = ModelContext(container)
        XCTAssertEqual(try! context.fetch(FetchDescriptor<NoteTask>()).count, 1)
        let events = try! context.fetch(FetchDescriptor<NoteEvent>())
        XCTAssertEqual(events.count, 1)
        XCTAssertFalse(events[0].isInCalendar)

        // Two items, one line: the glyph is the event's, whose sheet already
        // offers "Add as a task".
        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertEqual(detections.map(\.kind), [.event])
        XCTAssertEqual(detections.first?.relatedEventID, events[0].id)
    }

    func testReadingTheSameWritingTwiceDoesNotDuplicateAnything() async {
        let (store, container, documentID, segmentID) = await makeStore()
        let text = "Call Priya tomorrow\nDinner with Sam on Friday at 8pm"
        let noteID = await note(in: store, documentID: documentID, segmentID: segmentID, text: text)

        for _ in 0..<3 {
            await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)
        }

        let context = ModelContext(container)
        XCTAssertEqual(try! context.fetch(FetchDescriptor<NoteTask>()).count, 1)
        XCTAssertEqual(try! context.fetch(FetchDescriptor<NoteEvent>()).count, 1)
        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertEqual(detections.count, 2)
    }

    func testErasingTheSentenceWithdrawsTheTaskAndItsGlyph() async {
        let (store, container, documentID, segmentID) = await makeStore()
        let noteID = await note(
            in: store,
            documentID: documentID,
            segmentID: segmentID,
            text: "Email Priya the revised deck"
        )
        await store.applyLocalExtraction(
            NoteItemExtractor.extract(from: "Email Priya the revised deck"),
            to: noteID
        )

        // The reader rubs the line out and writes something else in its place.
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 60),
            recognisedText: "Thinking about the typography again",
            displayPage: 1
        )
        await store.applyLocalExtraction(
            NoteItemExtractor.extract(from: "Thinking about the typography again"),
            to: noteID
        )

        XCTAssertTrue(try! ModelContext(container).fetch(FetchDescriptor<NoteTask>()).isEmpty)
        let detections = await store.loadUnresolvedDetections(documentID: documentID)
        XCTAssertTrue(detections.isEmpty)
    }

    func testSomethingTheReaderActedOnIsNeverWithdrawn() async {
        let (store, container, documentID, segmentID) = await makeStore()
        let noteID = await note(
            in: store,
            documentID: documentID,
            segmentID: segmentID,
            text: "Email Priya the revised deck"
        )
        await store.applyLocalExtraction(
            NoteItemExtractor.extract(from: "Email Priya the revised deck"),
            to: noteID
        )

        // The reader confirms it into Reminders. That was their action, not
        // the extractor's suggestion, so re-reading empty text must keep it.
        let writeContext = ModelContext(container)
        let task = try! writeContext.fetch(FetchDescriptor<NoteTask>())[0]
        task.isInReminders = true
        task.reminderIdentifier = "EK-1"
        try! writeContext.save()

        await store.applyLocalExtraction(NoteItemExtractor.Result(), to: noteID)

        let remaining = try! ModelContext(container).fetch(FetchDescriptor<NoteTask>())
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining[0].isInReminders)
    }

    func testANotebookWrittenEarlierIsCaughtUpOncePerRevision() async {
        let (store, _, documentID, segmentID) = await makeStore()
        let text = "Email Priya the revised deck"
        let noteID = await note(in: store, documentID: documentID, segmentID: segmentID, text: text)

        // A note the extractor has never seen — an older build, or the seeded
        // notebook — is waiting to be read.
        var pending = await store.notesAwaitingLocalExtraction(documentID: documentID)
        XCTAssertEqual(pending.map(\.id), [noteID])

        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)

        // Read once. Launching again must not re-offer what the reader has
        // already dealt with.
        pending = await store.notesAwaitingLocalExtraction(documentID: documentID)
        XCTAssertTrue(pending.isEmpty)

        // New writing in the same place is a new revision, so it is read again.
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 60),
            recognisedText: text + "\nand book the room",
            displayPage: 1
        )
        pending = await store.notesAwaitingLocalExtraction(documentID: documentID)
        XCTAssertEqual(pending.map(\.id), [noteID])
    }

    func testADateTheReaderPutOnTheirCalendarIsNeverWithdrawn() async {
        let (store, container, documentID, segmentID) = await makeStore()
        let text = "Dinner with Sam on Friday at 8pm"
        let noteID = await note(in: store, documentID: documentID, segmentID: segmentID, text: text)
        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)

        let writeContext = ModelContext(container)
        let event = try! writeContext.fetch(FetchDescriptor<NoteEvent>())[0]
        event.isInCalendar = true
        event.calendarEventIdentifier = "EK-2"
        try! writeContext.save()

        await store.applyLocalExtraction(NoteItemExtractor.Result(), to: noteID)

        let remaining = try! ModelContext(container).fetch(FetchDescriptor<NoteEvent>())
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining[0].isInCalendar)
    }
}
