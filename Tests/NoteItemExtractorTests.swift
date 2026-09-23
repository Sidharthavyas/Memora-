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
        // Zero-padded so no line is a prefix of another — otherwise the
        // fragment guard absorbs "number 1" into "number 10" and this stops
        // measuring the cap.
        let text = (1...60)
            .map { "call person number \(String(format: "%02d", $0))" }
            .joined(separator: "\n")
        let result = NoteItemExtractor.extract(from: text)
        XCTAssertEqual(result.tasks.count, NoteItemExtractor.maxItemsPerKind)
    }

    func testAnOrdinaryLongToDoListIsNotCutOffAtEight() {
        // The cap exists for a page of prose that trips the classifier, not
        // for the thing people actually write. Twenty real jobs on one page
        // used to reach the reader as the first eight, silently.
        let jobs = [
            "call the dentist", "book the flights", "pay the electricity bill",
            "email Priya the deck", "renew the parking permit", "order more coffee",
            "send the invoice", "water the plants", "collect the dry cleaning",
            "confirm the venue", "print the handouts", "review the contract",
            "update the spreadsheet", "cancel the old subscription",
            "register for the conference", "reply to Daniel", "pack the charger",
            "check the tyre pressure", "submit the expenses", "reschedule physio"
        ]
        let result = NoteItemExtractor.extract(from: jobs.joined(separator: "\n"))
        XCTAssertEqual(result.tasks.count, jobs.count)
    }

    // MARK: - Reading writing that recognition nearly got right

    /// Every string here is real output from the recogniser, captured by
    /// running synthesised handwriting through the actual pipeline. The point
    /// is that a date word missed by one character used to cost the reader the
    /// whole date — silently.
    func testDateWordsRecognitionNearlyGotRightAreRepaired() {
        let cases: [(String, String)] = [
            // Split in half by the recogniser.
            ("call proya tom orrow", "tomorrow"),
            // One wrong letter in a long word.
            ("pay the electricbty blll frdday", "friday"),
            ("call mum tonlght 8pm", "tonight"),
            // A short one, rescued only because a number sits beside it.
            ("dentlst 12 Cug 3pm", "aug")
        ]
        for (input, expected) in cases {
            let repaired = NoteItemExtractor.repairDateWords(in: input).lowercased()
            XCTAssertTrue(
                repaired.contains(expected),
                "\(input) -> \(repaired), expected to contain \(expected)"
            )
        }
    }

    /// The repair pass used to glue any two adjacent tokens together whenever
    /// the result landed one edit from a date word. Every case here is a
    /// silent wrong answer it produced — worse than no answer, because the
    /// reader has no way to notice it happened.
    func testTheDayOfTheMonthIsNeverSwallowedByTheRepairPass() {
        let untouched = [
            // "1 October" is one edit from "october". Joining it deleted the
            // first of the month and dated the task to the wrong day.
            "remind me to pay rent on 1 October",
            "Book flight for 3 Nov",
            "meeting on 5 May 2pm",
            "pay 2 fri"
        ]
        for line in untouched {
            XCTAssertEqual(
                NoteItemExtractor.repairDateWords(in: line), line,
                "the repair pass rewrote a written date"
            )
        }
    }

    /// A token sitting exactly as close to two different dates is not a
    /// reading with a typo in it — it is two readings, and the repair pass has
    /// no basis for choosing. It used to choose anyway, by array order: "jxn"
    /// became January because "jan" is written above "jun" in the vocabulary,
    /// and "san" became Saturday because "sat" is written above "sun". Both
    /// are a wrong date that looks exactly like a right one.
    func testAWordEquallyCloseToTwoDatesIsLeftAlone() {
        let ambiguous = [
            // One edit from both "jan" and "jun".
            "invoice due 3 jxn",
            // One edit from "sat", "sun" *and* "jan".
            "gym 3 san"
        ]
        for line in ambiguous {
            XCTAssertEqual(
                NoteItemExtractor.repairDateWords(in: line), line,
                "an ambiguous token was repaired to one of several equally likely dates"
            )
        }
    }

    /// Refusing ties must not refuse the abbreviations, which tie with the
    /// words they stand for and mean the same day either way.
    func testAnAbbreviationTyingWithItsOwnLongFormIsStillRepaired() {
        // "thurs" is reachable from both "thur" and "thurs"; both are Thursday.
        XCTAssertTrue(
            NoteItemExtractor.repairDateWords(in: "standup thurxs 9am").lowercased().contains("thur"),
            "a tie between two spellings of one day should still repair"
        )
        // And the ordinary single-candidate repairs are untouched.
        XCTAssertTrue(
            NoteItemExtractor.repairDateWords(in: "review on wednesdayy").lowercased().contains("wednesday")
        )
    }

    /// The repair runs once per line; the dictionary it consults should not.
    /// This is the shared-checker path, exercised against the same inputs the
    /// per-line path is covered by above.
    func testASharedDictionaryRepairsExactlyAsAPrivateOneDoes() {
        let shared = NoteItemExtractor.WordChecker()
        let lines = [
            "pay the electricbty blll frdday",
            "call mum tonlght 8pm",
            "remind me to pay rent on 1 October",
            "dentlst 12 Cug 3pm"
        ]
        for line in lines {
            XCTAssertEqual(
                NoteItemExtractor.repairDateWords(in: line, dictionary: shared),
                NoteItemExtractor.repairDateWords(in: line)
            )
        }
    }

    func testTwoRealWordsAreNeverGluedIntoADate() {
        // "to" + "pay" is one edit from "today". This turned "remind me to
        // pay rent on 1 October" into a task due this morning, with the words
        // "to pay" gone from its text.
        let result = NoteItemExtractor.extract(from: "remind me to pay rent on 1 October")

        XCTAssertEqual(result.tasks.count, 1)
        XCTAssertEqual(result.tasks[0].text, "Remind me to pay rent")

        let due = result.tasks[0].dueDate
        XCTAssertNotNil(due)
        if let due {
            XCTAssertEqual(calendar.component(.month, from: due), 10, "not October")
            XCTAssertEqual(calendar.component(.day, from: due), 1)
        }
    }

    // MARK: - A date written on its own ruled line

    func testADateOnItsOwnLineBelongsToTheWritingBesideIt() {
        // Vision hands back one line per line of handwriting, and a reader
        // who ran out of room mid-thought gets the date on one line and the
        // thing it is about on the next. Read separately the date names
        // nothing and is thrown away, and the reader gets neither.
        for text in ["12 PM tomorrow\nmeet", "meet\n12 PM tomorrow"] {
            let result = NoteItemExtractor.extract(from: text)
            XCTAssertEqual(result.events.map(\.title), ["Meet"], "for \(text)")
            XCTAssertEqual(result.events.first.map { calendar.component(.hour, from: $0.startDate) }, 12)
        }
    }

    func testADateHeadingIsNotAbsorbedIntoTheListUnderIt() {
        // The other half of the same rule: a date written as a heading over a
        // list must not date the first item of the list.
        let result = NoteItemExtractor.extract(
            from: "Monday 21 September:\n- buy milk\n- call bank"
        )
        XCTAssertEqual(result.tasks.map(\.text), ["Buy milk", "Call bank"])
        XCTAssertTrue(result.tasks.allSatisfy { $0.dueDate == nil })
    }

    // MARK: - Cues on word boundaries

    func testACueThatEndsTheLineIsStillACue() {
        // "meet" used to be looked for as "meet " — with a trailing space, to
        // keep it from matching "meeting" — which could never match a line
        // that ended on it. "12 PM tomorrow meet" reached the reader as
        // nothing at all.
        let result = NoteItemExtractor.extract(from: "12 PM tomorrow meet")
        XCTAssertEqual(result.events.map(\.title), ["Meet"])
    }

    func testACueIsNotMatchedInsideALongerWord() {
        // The word-boundary test has to cut both ways: "must" must not fire
        // on "mustard".
        XCTAssertTrue(NoteItemExtractor.extract(from: "the mustard was fine").isEmpty)
    }

    // MARK: - Whether a clock time was written

    func testWhetherAClockTimeWasWrittenIsCarriedWithTheDueDate() {
        // A due date on its own cannot be told apart from the notebook's own
        // default hour, and the difference decides whether offering the task
        // on the calendar produces an all-day entry or a 9 AM appointment the
        // reader never asked for.
        let timed = NoteItemExtractor.extract(from: "pick up laundry tomorrow 5pm")
        XCTAssertEqual(timed.tasks.count, 1)
        XCTAssertTrue(timed.tasks[0].dueHasTime)

        let dayOnly = NoteItemExtractor.extract(from: "Call mom tomorrow")
        XCTAssertEqual(dayOnly.tasks.count, 1)
        XCTAssertFalse(dayOnly.tasks[0].dueHasTime)

        let undated = NoteItemExtractor.extract(from: "Email Priya the revised deck")
        XCTAssertEqual(undated.tasks.count, 1)
        XCTAssertFalse(undated.tasks[0].dueHasTime)
    }

    func testAnEverydayDatedJobIsBothSomethingToDoAndSomethingAtATime() {
        // "pick" was missing from the verbs the notebook knows, so this
        // reached the reader as an appointment with nothing to tick off.
        let result = NoteItemExtractor.extract(from: "pick up laundry tomorrow 5pm")
        XCTAssertEqual(result.tasks.map(\.text), ["Pick up laundry"])
        XCTAssertEqual(result.events.map(\.title), ["Pick up laundry"])
    }

    func testTheReadersOwnWordsAreNeverRewrittenIntoDates() {
        // Each of these sits one edit from a date word and is a real English
        // word the reader actually meant. Rewriting "the" to "tue" or "deck"
        // to "dec" would put a date in a note that never had one.
        let untouched = [
            "review the Q3 deck tomorrow",
            "big cup of coffee",
            "made a note about the design",
            "buy a new deck of cards",
            "the notebook never ends"
        ]
        for line in untouched {
            let repaired = NoteItemExtractor.repairDateWords(in: line)
            let expected = line.replacingOccurrences(of: "tomorrow", with: "tomorrow")
            XCTAssertEqual(
                repaired, expected,
                "the repair pass rewrote a line it should have left alone"
            )
        }
    }

    func testARepairedDateBecomesTheRightDueDate() {
        let calendar = Calendar.current
        let result = NoteItemExtractor.extract(from: "call proya tom orrow")

        XCTAssertEqual(result.tasks.count, 1)
        let due = try? XCTUnwrap(result.tasks.first?.dueDate)
        XCTAssertNotNil(due, "a split date word still cost the task its due date")
        if let due {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now)!
            XCTAssertTrue(calendar.isDate(due, inSameDayAs: tomorrow))
        }
        // And the broken word is not left sitting in the task's text.
        XCTAssertFalse(result.tasks[0].text.lowercased().contains("orrow"))
    }

    func testARepairedMonthLandsOnTheRightDayRatherThanToday() {
        let calendar = Calendar.current
        let result = NoteItemExtractor.extract(from: "dentlst 12 Cug 3pm")

        XCTAssertEqual(result.events.count, 1)
        let start = try? XCTUnwrap(result.events.first?.startDate)
        if let start {
            // The failure this guards against is silent and worse than
            // nothing: an unreadable month used to fall back to *today*.
            XCTAssertEqual(calendar.component(.month, from: start), 8, "not August")
            XCTAssertEqual(calendar.component(.day, from: start), 12)
            XCTAssertEqual(calendar.component(.hour, from: start), 15)
        }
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

    func testAnImprovedExtractorIsAllowedToReadTheNotebookAgain() async {
        // The gap this closes: a fix to the reader used to be unable to reach
        // writing that already existed. The text had not changed, so the note
        // was considered read, and a task the old reader dated to the wrong
        // day stayed wrong for as long as the note did — which is how it came
        // to look as though only the cloud summary could find anything.
        let (store, _, documentID, segmentID) = await makeStore()
        let text = "Email Priya the revised deck"
        let noteID = await note(in: store, documentID: documentID, segmentID: segmentID, text: text)

        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)
        var pending = await store.notesAwaitingLocalExtraction(documentID: documentID)
        XCTAssertTrue(pending.isEmpty)

        // What an earlier build of the extractor left behind: the same text,
        // stamped by a reader that no longer exists.
        await store.stampExtraction(noteID: noteID, stamp: "v1:" + NoteAnalysis.hash(text))

        pending = await store.notesAwaitingLocalExtraction(documentID: documentID)
        XCTAssertEqual(
            pending.map(\.id), [noteID],
            "a notebook read by an older extractor was never offered to the new one"
        )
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

    // MARK: - One thought, however many ruled lines it took

    func testAnInstructionWrappedOverThreeLinesIsOneTask() {
        // Exactly what Vision hands over for one sentence written across
        // three ruled lines: three lines, and previously three tasks.
        let result = NoteItemExtractor.extract(from: """
        Send the quarterly deck to
        the design team and
        the finance leads
        """)

        XCTAssertEqual(result.tasks.count, 1, "one instruction became \(result.tasks.count) tasks")
        XCTAssertEqual(result.tasks[0].text, "Send the quarterly deck to the design team and the finance leads")
    }

    func testABulletAlwaysStartsANewItemHoweverTheLineReads() {
        let result = NoteItemExtractor.extract(from: """
        - call the dentist
        - book the flights
        """)
        XCTAssertEqual(result.tasks.count, 2)
    }

    func testASentenceThatEndedIsNotJoinedToTheNextOne() {
        let result = NoteItemExtractor.extract(from: """
        Call the dentist.
        Book the flights.
        """)
        XCTAssertEqual(result.tasks.count, 2)
    }

    func testAReferenceOnItsOwnLineIsStillItsOwnItem() {
        // "remind" opens a thought, so joining must not swallow it — this is
        // the line the whole back-reference feature depends on.
        XCTAssertEqual(
            NoteItemExtractor.logicalLines(in: "Meeting with OS tomorrow 12 PM\nremind me of that"),
            ["Meeting with OS tomorrow 12 PM", "remind me of that"]
        )
    }

    func testUnrelatedLinesAreLeftAlone() {
        XCTAssertEqual(
            NoteItemExtractor.logicalLines(in: "buy milk\ncall Priya"),
            ["buy milk", "call Priya"]
        )
    }

    // MARK: - Prose is not a task list

    func testAProseSentenceOpeningWithAVerbIsNotATask() {
        // Opens with "take", which is an action verb, and is plainly a
        // recollection rather than an instruction to self.
        let result = NoteItemExtractor.extract(
            from: "Take the seven o'clock train and you arrive before the others have even had breakfast"
        )
        XCTAssertTrue(result.tasks.isEmpty, "prose was read as a task: \(result.tasks.map(\.text))")
    }

    func testAShortImperativeIsStillATask() {
        let result = NoteItemExtractor.extract(from: "send the deck to Priya")
        XCTAssertEqual(result.tasks.count, 1)
        XCTAssertEqual(result.tasks[0].text, "Send the deck to Priya")
    }

    func testAnExplicitCueCountsAtAnyLength() {
        // The reader has said outright that this is a job, so length is not
        // the app's business.
        let result = NoteItemExtractor.extract(
            from: "I need to go through every one of the supplier invoices before the auditors arrive next week"
        )
        XCTAssertEqual(result.tasks.count, 1)
    }

    func testAFragmentOfALongerTaskIsNotOfferedTwice() {
        let result = NoteItemExtractor.extract(from: """
        - send the deck
        - send the deck to the design team
        """)
        XCTAssertEqual(result.tasks.count, 1)
        XCTAssertEqual(result.tasks[0].text, "Send the deck to the design team")
    }

    // MARK: - Pointing back at something already written

    func testARemindMeLineInheritsTheTimeOfTheLineAboveIt() {
        let result = NoteItemExtractor.extract(from: """
        Meeting with OS tomorrow 12 PM
        remind me of that
        """)

        XCTAssertEqual(result.events.count, 1)
        let meeting = result.events[0]

        // Two lines, two items — the meeting and the reminder for it.
        let reminder = result.tasks.first { !$0.mirrorsEvent }
        XCTAssertNotNil(reminder, "the reminder line produced nothing")
        // "Remind me of that" is useless in a list of reminders; the thing it
        // was pointing at is the reminder the reader meant.
        XCTAssertEqual(reminder?.text, "Meeting with OS")
        XCTAssertEqual(reminder?.dueDate, meeting.startDate, "the reminder lost the meeting's time")
        XCTAssertEqual(reminder?.referentTitle, "Meeting with OS")
    }

    func testAReferenceIsCarriedAcrossTheSplitBetweenTwoNotes() {
        // Exactly what the page geometry does to these two lines when the
        // reader leaves a gap between them: two separate notes, extracted
        // one after the other.
        let first = NoteItemExtractor.extract(from: "Meeting with OS tomorrow 12 PM")
        let anchor = first.trailingAnchor
        XCTAssertNotNil(anchor, "the dated note offered nothing to the writing below it")

        let second = NoteItemExtractor.extract(from: "remind me of that", inheriting: anchor)
        XCTAssertEqual(second.tasks.count, 1)
        XCTAssertEqual(second.tasks[0].text, "Meeting with OS")
        XCTAssertEqual(second.tasks[0].dueDate, first.events[0].startDate)
    }

    func testAReferenceWithNothingToPointAtKeepsTheReadersOwnWords() {
        let result = NoteItemExtractor.extract(from: "remind me of that")

        XCTAssertEqual(result.tasks.count, 1)
        XCTAssertEqual(result.tasks[0].text, "Remind me of that")
        XCTAssertNil(result.tasks[0].dueDate, "a time was invented out of nothing")
        XCTAssertNil(result.tasks[0].referentTitle)
    }

    func testALineThatNamesItsOwnTimeIsNeverOverruledByTheOneAbove() {
        let result = NoteItemExtractor.extract(from: """
        Meeting with OS tomorrow 12 PM
        remind me about that at 9 AM
        """)

        let reminder = result.tasks.first { $0.text.lowercased().contains("remind") }
            ?? result.tasks.first { !$0.mirrorsEvent }
        let hour = reminder?.dueDate.map { calendar.component(.hour, from: $0) }
        XCTAssertEqual(hour, 9, "the reader's own time was replaced by the line above")
    }

    func testAnAnchorIsNotRelayedPastTheNoteThatUsedIt() {
        // One hop only. A date at the top of a page must not attach itself to
        // every line written under it for the rest of the page.
        let anchor = NoteItemExtractor.Anchor(title: "Meeting with OS", date: .now, hasTime: true)
        let result = NoteItemExtractor.extract(from: "remind me of that", inheriting: anchor)
        XCTAssertNil(result.trailingAnchor, "an inherited date was passed further down the page")
    }

    func testAnOrdinarySentenceDoesNotCollectADateFromAboveIt() {
        let result = NoteItemExtractor.extract(from: """
        Meeting with OS tomorrow 12 PM
        buy milk
        """)

        let milk = result.tasks.first { $0.text.lowercased().contains("milk") }
        XCTAssertNotNil(milk)
        XCTAssertNil(milk?.dueDate, "an unrelated line was given the meeting's time")
    }

    func testReferenceClassification() {
        XCTAssertEqual(NoteItemExtractor.reference(in: "remind me of that"), .whole)
        XCTAssertEqual(NoteItemExtractor.reference(in: "remind me"), .whole)
        XCTAssertEqual(NoteItemExtractor.reference(in: "don't forget this"), .whole)
        XCTAssertEqual(NoteItemExtractor.reference(in: "send the deck before that"), .qualified)
        // A sentence that merely contains "this" is not a back-reference.
        XCTAssertNil(NoteItemExtractor.reference(in: "this quarter was hard"))
        XCTAssertNil(NoteItemExtractor.reference(in: "buy milk"))
    }

    // MARK: - Debris never becomes an item

    /// A misreading has no business in the upcoming dates.
    ///
    /// The time is what made this reachable: a written "3pm" is recognised
    /// perfectly even when the words beside it are not, so the line produced a
    /// real, dated, confident event called "Clntmeetonday" — which is how a
    /// misreading ends up on the reader's calendar strip under a name nobody
    /// wrote. The date is genuine; the thing it is attached to is not.
    func testAMisreadingBesideAGoodTimeStillProducesNoEvent() {
        for line in ["clntmeetonday 3pm", "mtngwthashfrd 4pm", "clntmeetonday tomorrow 3pm"] {
            let result = NoteItemExtractor.extract(from: line)
            XCTAssertTrue(result.events.isEmpty, "'\(line)' became a dated event")
            XCTAssertTrue(result.tasks.isEmpty, "'\(line)' became a task")
        }
    }

    /// The same sentence, read well enough to be acted on, still produces its
    /// item. This is the line the gate must not cross.
    func testABadlyReadButReadableLineStillProducesItsItem() {
        let result = NoteItemExtractor.extract(from: "call clnt on Saturday 3pm")
        XCTAssertFalse(
            result.tasks.isEmpty && result.events.isEmpty,
            "a readable line was thrown away with the debris"
        )
    }

    /// Names carry tasks. Refusing them would be worse than the bug.
    func testATaskNamedOnlyForAPersonSurvives() {
        let result = NoteItemExtractor.extract(from: "call Nidhi tomorrow")
        XCTAssertFalse(result.tasks.isEmpty)
    }


    // MARK: - A thought that ran out of paper
    //
    // Handwriting wraps, and it wraps hardest on the lines readers most want
    // picked up — an appointment, whose time is the last thing written and so
    // the thing that falls off the end of the ruled line.

    /// The reported failure, in the reader's own hand: "meet with / uwais on
    /// 5 / pm, tomorrow" written across three ruled lines. Every piece was on
    /// the page and legible; the seams alone lost the appointment.
    func testATimeTornAcrossARuledLineIsStillATime() throws {
        let result = NoteItemExtractor.extract(from: "meet with\nuwais on 5\npm , tomorrow")

        XCTAssertEqual(result.events.count, 1)
        let event = try XCTUnwrap(result.events.first)
        XCTAssertFalse(event.isAllDay)
        XCTAssertEqual(calendar.component(.hour, from: event.startDate), 17)
        // Tomorrow, not today — which is the half the reader had to fix by
        // hand every time.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date.now)!
        XCTAssertTrue(calendar.isDate(event.startDate, inSameDayAs: tomorrow))
    }

    /// The same writing, with the misspelling a hand actually produces.
    func testAMisspeltTomorrowAcrossASeamStillLandsTomorrow() throws {
        let result = NoteItemExtractor.extract(from: "meet with\nuwais on 5\npm , tommorrow")

        XCTAssertEqual(result.events.count, 1)
        let event = try XCTUnwrap(result.events.first)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date.now)!
        XCTAssertTrue(calendar.isDate(event.startDate, inSameDayAs: tomorrow))
        XCTAssertEqual(calendar.component(.hour, from: event.startDate), 17)
    }

    /// A date word torn in half at the end of a ruled line. `repairDateWords`
    /// has always glued these back together, but only ever within one line —
    /// so the seam was the one tear it could not reach.
    func testADateWordTornAtTheSeamIsRejoined() {
        XCTAssertEqual(
            NoteItemExtractor.logicalLines(in: "call the vet\ntomorr\now"),
            ["call the vet tomorr ow"]
        )
    }

    /// "pm" opening a line only continues one when the line before ended in a
    /// number. Otherwise it is a word like any other and starts its own item.
    func testAClockEnderOnlyJoinsANumber() {
        XCTAssertEqual(
            NoteItemExtractor.logicalLines(in: "standup 9\nam daily"),
            ["standup 9 am daily"]
        )
        XCTAssertEqual(
            NoteItemExtractor.logicalLines(in: "Book the room\nPM sync notes"),
            ["Book the room", "PM sync notes"]
        )
    }

    /// The guard that matters most: joining is only ever allowed to rescue a
    /// torn thought, never to weld two errands into one.
    func testTwoSeparateErrandsAreStillTwo() {
        let result = NoteItemExtractor.extract(from: "Call the bank\nPay the rent")
        XCTAssertEqual(result.tasks.count, 2)
    }

}

// MARK: - When both passes read the same writing

@MainActor
final class LocalAndAIMergeTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var documentID: UUID!
    private var segmentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
        segmentID = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)[0].id
    }

    override func tearDown() {
        store = nil; container = nil; documentID = nil; segmentID = nil
    }

    func testTheSimilarityTestMergesRewordingsAndNotDifferentTasks() {
        // The same task, cleaned up by the model.
        XCTAssertTrue(NotebookStore.describesTheSameThing("Call proya", "Call Priya"))
        XCTAssertTrue(NotebookStore.describesTheSameThing("Pay the electricbty blll", "Pay the electricity bill"))

        // Genuinely different tasks must never be merged — merging loses one.
        XCTAssertFalse(NotebookStore.describesTheSameThing("Call Priya", "Call Daniel"))
        XCTAssertFalse(NotebookStore.describesTheSameThing("Buy milk", "Book the room"))
        XCTAssertFalse(NotebookStore.describesTheSameThing("Pay rent", "Pay the electricity bill"))
    }

    func testAnAIReadingReplacesTheLocalOneRatherThanDuplicatingIt() async {
        let text = "meetwith nad on 2 pm"
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 70),
            recognisedText: text,
            displayPage: 1
        )!
        await store.applyLocalExtraction(NoteItemExtractor.extract(from: text), to: noteID)

        let context = ModelContext(container)
        let localEvents = try! context.fetch(FetchDescriptor<NoteEvent>())
        XCTAssertEqual(localEvents.count, 1)
        let localStart = localEvents[0].startDate
        XCTAssertTrue(localEvents[0].title.lowercased().contains("nad"))

        // The model reads the same page and spells it properly. The request
        // has to come from the store, because a Daily Summary result is only
        // accepted when its content hash still matches the day on disk.
        let pending = await store.dailySummaryRequest(for: .now)
        let request = try! XCTUnwrap(pending)
        let start = ISO8601DateFormatter().string(from: localStart.addingTimeInterval(90))
        let response = try! JSONDecoder().decode(
            DailySummaryResponse.self,
            from: Data("""
            {"schema_version":1,"date":"\(request.date)","summary":"A meeting.",
             "key_points":[],"tasks":[],
             "events":[{"title":"Meet with Nad","start":"\(start)",
                        "source_note_id":"\(noteID.uuidString)"}],
             "people":[],"projects":[],"topics":[],"important_points":[],"reflection":""}
            """.utf8)
        )
        let applied = await store.applyDailySummary(
            DailySummaryResult(response: response, request: request),
            timeZone: .current
        )
        XCTAssertTrue(applied, "the summary was rejected before the merge could run")

        let after = try! ModelContext(container).fetch(FetchDescriptor<NoteEvent>())
        // One appointment, not two.
        XCTAssertEqual(after.count, 1, "the reader would see the same meeting twice")
        XCTAssertEqual(after[0].title, "Meet with Nad", "the better title did not win")
    }

    // MARK: - An item the model did not attribute

    func testASummarisedTaskWithNoSourceNoteIsStillOfferedToTheReader() async {
        // The model is asked to name the note a task came from and does not
        // always do it. Discarding the task meant the summary could describe
        // something the reader could then find nowhere and add to nothing.
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 70),
            recognisedText: "spoke to the auditors about the supplier invoices",
            displayPage: 1
        )!

        let pending = await store.dailySummaryRequest(for: .now)
        let request = try! XCTUnwrap(pending)
        let response = try! JSONDecoder().decode(
            DailySummaryResponse.self,
            from: Data("""
            {"schema_version":1,"date":"\(request.date)","summary":"Invoices.",
             "key_points":[],
             "tasks":[{"text":"Go through the supplier invoices"}],
             "events":[],
             "people":[],"projects":[],"topics":[],"important_points":[],"reflection":""}
            """.utf8)
        )
        let applied = await store.applyDailySummary(
            DailySummaryResult(response: response, request: request),
            timeZone: .current
        )
        XCTAssertTrue(applied, "the summary was rejected before the merge could run")

        let tasks = try! ModelContext(container).fetch(FetchDescriptor<NoteTask>())
        XCTAssertEqual(tasks.count, 1, "the task was dropped for want of a source note")
        XCTAssertEqual(tasks[0].text, "Go through the supplier invoices")
        XCTAssertEqual(tasks[0].note?.id, noteID, "the task was not attached to the writing it came from")
    }

    func testAnUnattributedDateStillReachesTheCalendarSuggestions() async {
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 300, height: 70),
            recognisedText: "quarterly review with the board",
            displayPage: 1
        )!

        let pending = await store.dailySummaryRequest(for: .now)
        let request = try! XCTUnwrap(pending)
        let start = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(86_400))
        let response = try! JSONDecoder().decode(
            DailySummaryResponse.self,
            from: Data("""
            {"schema_version":1,"date":"\(request.date)","summary":"A review.",
             "key_points":[],"tasks":[],
             "events":[{"title":"Quarterly review","start":"\(start)"}],
             "people":[],"projects":[],"topics":[],"important_points":[],"reflection":""}
            """.utf8)
        )
        _ = await store.applyDailySummary(
            DailySummaryResult(response: response, request: request),
            timeZone: .current
        )

        let events = try! ModelContext(container).fetch(FetchDescriptor<NoteEvent>())
        XCTAssertEqual(events.count, 1, "the date was dropped and could never be added to Calendar")
        XCTAssertFalse(events[0].isInCalendar)
    }

    func testAttributionPrefersTheNoteWhoseWordsMatch() {
        // With several notes in a day, the guess has to be the right one.
        let a = Note(notebookDocumentID: documentID, recognisedText: "groceries milk bread")
        let b = Note(notebookDocumentID: documentID, recognisedText: "call Priya about the invoices")
        XCTAssertEqual(
            NotebookStore.attribute("Call Priya about the invoices", declared: nil, among: [a, b])?.id,
            b.id
        )
    }

    func testADeclaredNoteAlwaysWins() {
        let a = Note(notebookDocumentID: documentID, recognisedText: "groceries milk bread")
        let b = Note(notebookDocumentID: documentID, recognisedText: "call Priya about the invoices")
        XCTAssertEqual(
            NotebookStore.attribute("Call Priya", declared: a.id, among: [a, b])?.id,
            a.id
        )
    }

}
