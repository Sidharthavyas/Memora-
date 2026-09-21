//
//  SearchServiceTests.swift
//  MemoraTests
//

import XCTest
import SwiftData
@testable import Memora

final class SearchServiceTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!
    private let service = SearchService()
    private let documentID = UUID()

    override func setUp() {
        container = PersistenceController.makeInMemoryContainer()
        context = ModelContext(container)
    }

    @discardableResult
    private func makeNote(
        title: String,
        text: String,
        summary: String? = nil,
        people: [String] = [],
        projects: [String] = [],
        tasks: [String] = [],
        events: [String] = []
    ) -> Note {
        let note = Note(
            title: title,
            notebookDocumentID: documentID,
            location: NotebookLocation(documentID: documentID, segmentID: UUID(), offsetY: 100),
            recognisedText: text,
            summary: summary,
            ocrStatus: .completed,
            people: people,
            projects: projects
        )
        context.insert(note)
        for task in tasks {
            context.insert(NoteTask(text: task, note: note))
        }
        for event in events {
            context.insert(NoteEvent(title: event, startDate: .now.addingTimeInterval(86_400), note: note))
        }
        return note
    }

    private var allNotes: [Note] {
        (try? context.fetch(FetchDescriptor<Note>())) ?? []
    }

    // MARK: - Browsing a filter with nothing typed

    /// A filter pill that only narrows a typed query does nothing at all
    /// until you type, which is exactly how it read: tapping Tasks or People
    /// left the same list of recent notes on screen and looked broken.

    func testAFilterWithNothingTypedShowsWhatIsInIt() {
        makeNote(title: "Kitchen", text: "hob wants 600 clear", tasks: ["Call the fitter"])
        makeNote(title: "Standup", text: "notes from standup", events: ["Standup"])
        makeNote(title: "Reading", text: "just some writing", people: ["Priya"])

        XCTAssertEqual(
            service.browse(scope: .tasks, in: allNotes).map(\.title), ["Kitchen"]
        )
        XCTAssertEqual(
            service.browse(scope: .events, in: allNotes).map(\.title), ["Standup"]
        )
        XCTAssertEqual(
            service.browse(scope: .people, in: allNotes).map(\.title), ["Reading"]
        )
        // Handwriting is every note that was read at all.
        XCTAssertEqual(Set(service.browse(scope: .handwriting, in: allNotes).map(\.title)).count, 3)
    }

    func testBrowsingSaysWhatEachNoteHoldsRatherThanRepeatingItsTitle() {
        makeNote(title: "Kitchen", text: "hob wants 600 clear", tasks: ["Call the fitter"])
        let result = service.browse(scope: .tasks, in: allNotes).first
        XCTAssertEqual(result?.snippet, "Call the fitter")
    }

    func testBrowsingAllIsLeftToTheRecentList() {
        makeNote(title: "Kitchen", text: "hob wants 600 clear", tasks: ["Call the fitter"])
        XCTAssertTrue(service.browse(scope: .all, in: allNotes).isEmpty)
    }

    // MARK: - Basics

    func testFindsAMatchInRecognisedText() {
        let note = makeNote(title: "Kitchen measurements", text: "hob wants 600 clear either side")

        let results = service.search(query: "hob", in: allNotes, scope: .all)

        XCTAssertEqual(results.count, 1)
        // The result carries the note's identity, which is what navigation
        // needs. A title would not be enough.
        XCTAssertEqual(results.first?.noteID, note.id)
    }

    func testEmptyQueryReturnsNothingRatherThanEverything() {
        makeNote(title: "A", text: "something")
        XCTAssertTrue(service.search(query: "", in: allNotes, scope: .all).isEmpty)
        XCTAssertTrue(service.search(query: "    ", in: allNotes, scope: .all).isEmpty)
    }

    func testSearchIsCaseInsensitive() {
        makeNote(title: "Ashford — pricing", text: "hold at 15")
        XCTAssertEqual(service.search(query: "ASHFORD", in: allNotes, scope: .all).count, 1)
        XCTAssertEqual(service.search(query: "ashford", in: allNotes, scope: .all).count, 1)
    }

    func testAllTermsMustMatch() {
        makeNote(title: "Call with Daniel", text: "migration credit still open")
        makeNote(title: "Books for the trip", text: "something short for the plane")

        // Both terms are present in the first note only.
        let both = service.search(query: "daniel migration", in: allNotes, scope: .all)
        XCTAssertEqual(both.count, 1)

        // A term nothing has kills the match, even though "daniel" matches.
        let impossible = service.search(query: "daniel kangaroo", in: allNotes, scope: .all)
        XCTAssertTrue(impossible.isEmpty)
    }

    // MARK: - Ranking

    func testTitleMatchesOutrankBodyMatches() {
        let titled = makeNote(title: "Pricing", text: "unrelated body")
        makeNote(title: "Something else", text: "a note that mentions pricing in passing")

        let results = service.search(query: "pricing", in: allNotes, scope: .all)

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results.first?.noteID, titled.id)
    }

    func testPeopleMatchesRankHighly() {
        let person = makeNote(title: "Notes", text: "nothing", people: ["Priya"])
        makeNote(title: "Other", text: "priya was mentioned here in the body somewhere")

        let results = service.search(query: "priya", in: allNotes, scope: .all)
        XCTAssertEqual(results.first?.noteID, person.id)
    }

    // MARK: - Scopes

    func testTaskScopeOnlyMatchesTasks() {
        makeNote(title: "Scope note", text: "send the scope to priya")
        let withTask = makeNote(title: "Other", text: "unrelated", tasks: ["Send Priya the scope"])

        let results = service.search(query: "scope", in: allNotes, scope: .tasks)

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.noteID, withTask.id)
    }

    func testEventScopeOnlyMatchesEvents() {
        makeNote(title: "Review thoughts", text: "the review went well")
        let withEvent = makeNote(title: "Other", text: "unrelated", events: ["Ashford review call"])

        let results = service.search(query: "review", in: allNotes, scope: .events)
        XCTAssertEqual(results.map(\.noteID), [withEvent.id])
    }

    func testPeopleScopeIgnoresBodyMentions() {
        makeNote(title: "A", text: "daniel said the contract ends")
        let tagged = makeNote(title: "B", text: "unrelated", people: ["Daniel"])

        let results = service.search(query: "daniel", in: allNotes, scope: .people)
        XCTAssertEqual(results.map(\.noteID), [tagged.id])
    }

    func testPlaceScopeSearchesEventLocations() {
        let note = makeNote(title: "Planning", text: "meet after lunch")
        context.insert(NoteEvent(
            title: "Design review",
            startDate: Date(timeIntervalSince1970: 1_800_000_000),
            location: "North Boardroom",
            note: note
        ))

        let results = service.search(query: "boardroom", in: allNotes, scope: .places)
        XCTAssertEqual(results.map(\.noteID), [note.id])
        XCTAssertTrue(results.first?.snippet.lowercased().contains("boardroom") == true)
    }

    func testAllScopeSearchesPersistedDates() {
        let note = makeNote(title: "Dated note", text: "unrelated")
        note.createdAt = Date(timeIntervalSince1970: 1_800_000_000) // 2027
        note.updatedAt = note.createdAt

        let results = service.search(query: "2027", in: allNotes, scope: .all)
        XCTAssertEqual(results.map(\.noteID), [note.id])
    }

    // MARK: - Snippets

    func testSnippetIsCentredOnTheMatch() {
        let long = String(repeating: "filler words here ", count: 20)
            + "the migration credit is still open "
            + String(repeating: "more filler ", count: 20)
        makeNote(title: "Call", text: long)

        let result = service.search(query: "migration", in: allNotes, scope: .all).first

        XCTAssertNotNil(result)
        XCTAssertTrue(result!.snippet.lowercased().contains("migration"))
        // Short enough to render on one or two lines.
        XCTAssertLessThan(result!.snippet.count, 200)
    }

    func testNotesWithNoRecognisedTextAreStillFindableByTitle() {
        // Handwriting that Vision could not read must not become invisible.
        let note = makeNote(title: "Kitchen measurements", text: "")
        let results = service.search(query: "kitchen", in: allNotes, scope: .all)
        XCTAssertEqual(results.map(\.noteID), [note.id])
    }
}
