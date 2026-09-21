//
//  NoteTitleTests.swift
//  MemoraTests
//
//  What a note is called in Recent Notes.
//
//  A title is the one line of a note the reader sees without opening it, so a
//  bad one is more visible than a bad summary. These cover both halves of how
//  a title is arrived at: the local reading of the writing, which is always
//  available, and the name the day's summary supplies once it has read the
//  whole note.
//

import XCTest
@testable import Memora

final class NoteTitleTests: XCTestCase {

    // MARK: - Read from the writing

    func testTheFirstLineThatNamesSomethingWins() {
        // A notebook page that opens with a datestamp is the ordinary case,
        // and "12 Sept" is not what the page is about.
        let title = NotebookStore.derivedTitle(
            from: "12 Sept\nMeeting with OS about the launch",
            fallback: "Untitled"
        )
        XCTAssertEqual(title, "Meeting with OS about the launch")
    }

    func testPageFurnitureIsSkipped() {
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "Monday\n10:30\nStandup notes", fallback: "Untitled"),
            "Standup notes"
        )
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "Page 12\nGrocery list", fallback: "Untitled"),
            "Grocery list"
        )
    }

    func testBulletsAndLabelsAreNotPartOfTheName() {
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "- [ ] Call the dentist", fallback: "Untitled"),
            "Call the dentist"
        )
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "Notes: launch retro", fallback: "Untitled"),
            "Launch retro"
        )
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "•  budget review —", fallback: "Untitled"),
            "Budget review"
        )
    }

    func testTheReadersOwnCapitalisationSurvives() {
        // "alwaysON" is somebody's name, not a typo to be tidied.
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "call with alwaysON", fallback: "Untitled"),
            "Call with alwaysON"
        )
    }

    func testALongLineIsCutAtAWordBoundary() {
        let long = "Quarterly planning discussion about hiring and the roadmap for next year"
        let title = NotebookStore.derivedTitle(from: long, fallback: "Untitled")

        XCTAssertLessThanOrEqual(title.count, 49)
        XCTAssertTrue(title.hasSuffix("…"))
        // Cut between words, never through the middle of one.
        let body = String(title.dropLast())
        XCTAssertTrue(long.hasPrefix(body), "the title was cut mid-word: \(title)")
        XCTAssertFalse(body.hasSuffix(" "))
    }

    func testAParagraphOnOneLineIsTitledByItsFirstSentence() {
        let title = NotebookStore.derivedTitle(
            from: "Reviewed the launch plan today. Everything slips a week.",
            fallback: "Untitled"
        )
        XCTAssertEqual(title, "Reviewed the launch plan today")
    }

    func testAPageOfNothingButADateStillUsesTheDate() {
        // Better an honest datestamp than "Untitled".
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "12 Sept", fallback: "Untitled"),
            "12 Sept"
        )
    }

    func testWritingThatCouldNotBeReadKeepsTheFallback() {
        XCTAssertEqual(NotebookStore.derivedTitle(from: "", fallback: "Untitled"), "Untitled")
        XCTAssertEqual(NotebookStore.derivedTitle(from: "   \n  ", fallback: "Untitled"), "Untitled")
    }

    // MARK: - The name intelligence supplies

    func testAGoodTitleIsAccepted() {
        XCTAssertEqual(
            NotebookStore.acceptableIntelligentTitle("  meeting with OS  "),
            "Meeting with OS"
        )
        XCTAssertEqual(
            NotebookStore.acceptableIntelligentTitle("\"Launch retro\""),
            "Launch retro"
        )
    }

    func testAModelDecliningIsNotATitle() {
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle(nil))
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle(""))
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle("Untitled"))
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle("note"))
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle("-"))
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle("12"))
    }

    func testTheWholeNoteIsNotAName() {
        let essay = String(repeating: "a long answer instead of a title ", count: 4)
        XCTAssertNil(NotebookStore.acceptableIntelligentTitle(essay))
    }
    // MARK: - Writing that was read, but not read correctly

    /// The reported case, exactly: "client meet on saturday", written in a
    /// hand Vision merged into one run. It used to become the note's name and
    /// follow the reader into Recent Notes, Search and the Timeline.
    func testAMisreadingWithNoWordInItNeverBecomesTheTitle() {
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "clntmeetonday", fallback: "Untitled"),
            "Untitled"
        )
    }

    /// A page where one line survived recognition and another did not is
    /// titled by the one that survived.
    func testALegibleLineIsPreferredOverDebrisAboveIt() {
        XCTAssertEqual(
            NotebookStore.derivedTitle(
                from: "clntmeetonday\nBudget review with Priya",
                fallback: "Untitled"
            ),
            "Budget review with Priya"
        )
    }

    /// Badly read is not the same as unreadable. The reader can see what this
    /// says, so it keeps its place as the title.
    func testPartiallyMisreadWritingIsStillGoodEnoughToNameANote() {
        XCTAssertEqual(
            NotebookStore.derivedTitle(from: "clnt meet on satrday", fallback: "Untitled"),
            "Clnt meet on satrday"
        )
    }

    /// The thing this must never do is refuse a name. No lexicon contains
    /// "Nidhi" or "Ashford", and a notebook is mostly names.
    func testNamesAreStillAllowedToTitleANote() {
        for title in ["Nidhi", "Ashford review call", "Sid", "OS", "Venkataraman"] {
            XCTAssertEqual(
                NotebookStore.derivedTitle(from: title, fallback: "Untitled"),
                title.prefix(1).uppercased() + title.dropFirst(),
                "a real name was rejected as a misreading"
            )
        }
    }

}
