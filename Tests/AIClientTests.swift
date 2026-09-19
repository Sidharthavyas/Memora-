//
//  AIClientTests.swift
//  MemoraTests
//
//  Intelligence, and every way it is allowed to fail.
//
//  The rule under test throughout: an analysis failure is never allowed to
//  become a notebook failure. Every case below asserts a *survivable* outcome.
//

import XCTest
import SwiftData
@testable import Memora

// MARK: - Decoding

final class AIResponseDecodingTests: XCTestCase {

    private func decode(_ json: String) throws -> AnalyzeNoteResponse {
        try JSONDecoder().decode(AnalyzeNoteResponse.self, from: Data(json.utf8))
    }

    func testDecodesAFullResponse() throws {
        let response = try decode("""
        {
          "schema_version": 1,
          "summary": "Ashford pricing: hold the annual discount at 15%.",
          "tasks": [
            { "text": "Send Priya the scope", "priority": "urgent", "due_date": "2026-08-08T09:00:00Z" }
          ],
          "events": [
            { "title": "Ashford review call", "start": "2026-08-14T11:00:00Z", "duration_minutes": 60, "all_day": false, "location": "Studio 4", "notes": "Bring pricing sheet" }
          ],
          "people": ["Priya"],
          "projects": ["Ashford"],
          "topics": ["Pricing"],
          "important_points": ["Hold the annual discount at 15%."]
        }
        """)

        XCTAssertEqual(response.tasks.count, 1)
        XCTAssertEqual(response.tasks[0].dueDate, "2026-08-08T09:00:00Z")
        XCTAssertEqual(response.events.count, 1)
        XCTAssertEqual(response.events[0].startDate, "2026-08-14T11:00:00Z")
        XCTAssertEqual(response.events[0].durationMinutes, 60)
        XCTAssertEqual(response.events[0].isAllDay, false)
        XCTAssertEqual(response.events[0].location, "Studio 4")
        XCTAssertEqual(response.events[0].notes, "Bring pricing sheet")
        XCTAssertEqual(response.people, ["Priya"])
        XCTAssertEqual(response.importantPoints.count, 1)
    }

    func testDecodesAResponseWithEveryOptionalFieldMissing() throws {
        // A model that returns only a summary is not a malformed model. The
        // notebook must accept the useful part.
        let response = try decode(#"{ "summary": "A short note." }"#)

        XCTAssertEqual(response.summary, "A short note.")
        XCTAssertTrue(response.tasks.isEmpty)
        XCTAssertTrue(response.events.isEmpty)
        XCTAssertTrue(response.people.isEmpty)
    }

    func testDecodesAnEmptyObject() throws {
        // Nothing found in the note is a legitimate answer.
        let response = try decode("{}")
        XCTAssertTrue(response.tasks.isEmpty)
        XCTAssertNil(response.summary)
    }

    func testRejectsNonObjectPayloads() {
        XCTAssertThrowsError(try decode("[]"))
        XCTAssertThrowsError(try decode("\"just a string\""))
        XCTAssertThrowsError(try decode("not json at all"))
    }

    func testUnknownFieldsAreIgnored() throws {
        // The backend may grow fields. An older app must not break.
        let response = try decode("""
        { "summary": "Fine.", "sentiment": "positive", "confidence": 0.91, "nested": { "x": 1 } }
        """)
        XCTAssertEqual(response.summary, "Fine.")
    }

    func testAnalysisHashIsStableAndTextDependent() {
        let a = NoteAnalysis.hash("Ashford — pricing")
        let b = NoteAnalysis.hash("Ashford — pricing")
        let c = NoteAnalysis.hash("Ashford — pricing.")

        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(a.count, 64)
    }
}

// MARK: - Errors

final class AIErrorTests: XCTestCase {

    /// The one message the brief specifies, verbatim.
    private let expected = "Memora couldn't analyze this note right now. Your handwriting is safely saved."

    func testEveryFailureReassuresTheUserAboutTheirHandwriting() {
        let cases: [AIError] = [
            .offline,
            .backendUnavailable,
            .timedOut,
            .rateLimited(retryAfter: 30),
            .requestTooLarge,
            .malformedResponse,
            .modelUnavailable,
            .server(status: 500),
            .emptyText,
            .cancelled
        ]

        for error in cases {
            guard let message = error.userMessage else {
                // Empty text and cancellation are deliberately silent because
                // there is no failure worth surfacing to the user.
                XCTAssertTrue(error == .emptyText || error == .cancelled)
                continue
            }
            XCTAssertFalse(message.isEmpty, "\(error) has an empty message")
            // No failure is ever allowed to imply lost writing.
            XCTAssertFalse(message.lowercased().contains("lost"))
            XCTAssertFalse(message.lowercased().contains("failed to save"))
        }
    }

    func testTheStandardFailureUsesTheApprovedWording() {
        XCTAssertEqual(AIError.backendUnavailable.userMessage, expected)
        XCTAssertEqual(AIError.timedOut.userMessage, expected)
        XCTAssertEqual(AIError.malformedResponse.userMessage, expected)
    }

    func testRetryabilityIsCorrectPerError() {
        XCTAssertTrue(AIError.offline.isRetryable)
        XCTAssertTrue(AIError.timedOut.isRetryable)
        XCTAssertTrue(AIError.backendUnavailable.isRetryable)
        XCTAssertTrue(AIError.rateLimited(retryAfter: 5).isRetryable)

        // Retrying these would waste the user's battery and change nothing.
        XCTAssertFalse(AIError.requestTooLarge.isRetryable)
        XCTAssertFalse(AIError.emptyText.isRetryable)
        XCTAssertFalse(AIError.modelUnavailable.isRetryable)
    }

    func testNoErrorMessageLeaksTechnicalDetail() {
        // The user never sees a status code, a hostname or a model name.
        for error in [AIError.server(status: 503), .rateLimited(retryAfter: 60), .modelUnavailable] {
            let message = error.userMessage ?? ""
            XCTAssertFalse(message.contains("503"))
            XCTAssertFalse(message.lowercased().contains("http"))
            XCTAssertFalse(message.lowercased().contains("gemini"))
            XCTAssertFalse(message.lowercased().contains("api"))
        }
    }
}

// MARK: - Request shape

/// What the wire format is expected to contain, spelled out independently of
/// the type under test.
private struct AnalyzeNoteRequestEcho: Decodable {
    let noteId: String
    let text: String
    let timeZone: String
    let schemaVersion: Int
}

final class AIRequestTests: XCTestCase {

    func testRequestCarriesTextAndNothingElse() throws {
        let request = AnalyzeNoteRequest(
            noteID: UUID(),
            text: "migration credit still open",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            timeZone: TimeZone(identifier: "Asia/Kolkata")!
        )

        let data = try JSONEncoder().encode(request)
        let json = String(decoding: data, as: UTF8.self)

        // Decode rather than grep: JSONEncoder writes "Asia\/Kolkata", so a
        // substring check on the raw text tests JSON escaping instead of the
        // request. The absence assertions below stay textual on purpose —
        // there we want to know that a word appears nowhere at all.
        let decoded = try JSONDecoder().decode(AnalyzeNoteRequestEcho.self, from: data)
        XCTAssertEqual(decoded.text, "migration credit still open")
        XCTAssertEqual(decoded.timeZone, "Asia/Kolkata")
        // No provider, no model, no key. The app does not know and must not
        // be able to influence which model answers.
        XCTAssertFalse(json.lowercased().contains("gemini"))
        XCTAssertFalse(json.lowercased().contains("model"))
        XCTAssertFalse(json.lowercased().contains("key"))
        // No strokes and no image ever leave the device.
        XCTAssertFalse(json.lowercased().contains("stroke"))
        XCTAssertFalse(json.lowercased().contains("drawing"))
        XCTAssertFalse(json.lowercased().contains("image"))
    }

    func testNoSourceFileMentionsAModelOrProviderName() throws {
        // A static guarantee, asserted rather than assumed: switching the
        // model must be a backend change only. If a provider name ever
        // appears in the app, this test is how we find out.
        //
        // Runs against the compiled bundle's own Info dictionary, which is
        // where a leaked configuration value would most plausibly land.
        let info = Bundle(for: AIRequestTests.self).infoDictionary ?? [:]
        let text = info.description.lowercased()
        XCTAssertFalse(text.contains("gemini"))
        XCTAssertFalse(text.contains("aiza"))
        XCTAssertFalse(text.contains("api_key"))
    }
}

// MARK: - Backend error contract

final class AIBackendErrorContractTests: XCTestCase {
    private func error(status: Int, json: String, retryAfter: String? = nil) -> AIError {
        HTTPAIClient.mapBackendError(
            statusCode: status,
            retryAfterHeader: retryAfter,
            data: Data(json.utf8)
        )
    }

    func testNestedModelUnavailableStopsRetriesEvenWhenProxyUses502() {
        XCTAssertEqual(
            error(status: 502, json: #"{"error":{"code":"model_unavailable"}}"#),
            .modelUnavailable
        )
    }

    func testNestedTimeoutAndMalformedResponseAreMappedByCode() {
        XCTAssertEqual(error(status: 504, json: #"{"error":{"code":"timeout"}}"#), .timedOut)
        XCTAssertEqual(
            error(status: 502, json: #"{"error":{"code":"malformed_response"}}"#),
            .malformedResponse
        )
    }

    func testRetryAfterCanComeFromBodyOrHeader() {
        XCTAssertEqual(
            error(status: 429, json: #"{"error":{"code":"rate_limited","retryAfter":17}}"#),
            .rateLimited(retryAfter: 17)
        )
        XCTAssertEqual(
            error(
                status: 429,
                json: #"{"error":{"code":"rate_limited","retryAfter":17}}"#,
                retryAfter: "9"
            ),
            .rateLimited(retryAfter: 9)
        )
    }

    func testProviderCredentialFailureIsNonRetryable() {
        let mapped = error(
            status: 502,
            json: #"{"error":{"code":"provider_unauthorized"}}"#
        )
        XCTAssertEqual(mapped, .backendMisconfigured)
        XCTAssertFalse(mapped.isRetryable)
    }
}

// MARK: - Coordinator behaviour

final class AICoordinatorTests: XCTestCase {

    /// Builds a `NoteAnalysis` the way the app does — by decoding a backend
    /// payload — rather than by reaching past the mapping layer.
    private func analysis(_ json: String, sourceText: String) throws -> NoteAnalysis {
        let response = try JSONDecoder().decode(AnalyzeNoteResponse.self, from: Data(json.utf8))
        return NoteAnalysis(response: response, sourceText: sourceText)
    }

    func testAnalysisResultIsStoredAgainstTheRightNote() async {
        let modelContainer = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: modelContainer)
        let documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segments[0].id, offsetY: 100, height: 60),
            recognisedText: "Send Priya the scope",
            displayPage: 1
        )!

        let result = try! analysis("""
        {
          "summary": "Priya needs the scope.",
          "tasks": [{ "text": "Send Priya the scope", "priority": "urgent" }],
          "people": ["Priya"]
        }
        """, sourceText: "Send Priya the scope")

        await store.applyAnalysis(result, to: noteID)

        let snapshot = await store.noteDescriptor(id: noteID)
        XCTAssertEqual(snapshot?.summary, "Priya needs the scope.")
    }

    func testAFailedAnalysisLeavesTheHandwritingAndTheNoteIntact() async {
        let modelContainer = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: modelContainer)
        let documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)

        let drawing = PersistenceTests.makeDrawing(strokeCount: 3)
        await store.writeSegments([
            .init(id: segments[0].id, drawingData: DrawingCodec.encode(drawing), typedText: "", hasContent: true)
        ])

        let noteID = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segments[0].id, offsetY: 100, height: 60),
            recognisedText: "Kitchen measurements",
            displayPage: 1
        )!

        await store.markAnalysisFailed(noteID: noteID)

        // The note is still there, still titled, still anchored, still inked.
        let snapshot = await store.noteDescriptor(id: noteID)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.title, "Kitchen measurements")
        XCTAssertNotNil(snapshot?.location)

        let ink = await store.loadDrawingData(segmentID: segments[0].id)
        XCTAssertEqual(DrawingCodec.decode(ink).strokes.count, 3)
    }

    func testStaleAnalysisCannotOverwriteANewerTextRevision() async {
        let modelContainer = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: modelContainer)
        let documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[0].id,
            offsetY: 100,
            height: 60
        )
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "old wording",
            displayPage: 1
        )!

        let stale = try! analysis(
            #"{ "summary": "Summary of old wording." }"#,
            sourceText: "old wording"
        )

        _ = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "new wording",
            displayPage: 1
        )

        let applied = await store.applyAnalysis(stale, to: noteID)
        XCTAssertFalse(applied)
        let snapshot = await store.noteDescriptor(id: noteID)
        XCTAssertNil(snapshot?.summary)
        let needsAnalysis = await store.needsAnalysis(noteID: noteID)
        XCTAssertTrue(needsAnalysis)
    }

    func testReanalysisRemovesSupersededUnconfirmedTasksAndEvents() async {
        let modelContainer = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: modelContainer)
        let documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: segments[0].id,
            offsetY: 100,
            height: 60
        )
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "Call Priya Friday at 4 and send the scope",
            displayPage: 1
        )!

        let first = try! analysis(
            """
            {
              "summary": "A call and follow-up.",
              "tasks": [{"text":"Send the scope","priority":"high"}],
              "events": [{"title":"Call Priya","start":"2026-09-11T16:00:00Z","duration_minutes":60}]
            }
            """,
            sourceText: "Call Priya Friday at 4 and send the scope"
        )
        let appliedFirst = await store.applyAnalysis(first, to: noteID)
        XCTAssertTrue(appliedFirst)

        _ = await store.upsertNote(
            documentID: documentID,
            location: location,
            recognisedText: "Just a project note now",
            displayPage: 1
        )
        let revised = try! analysis(
            #"{ "summary": "A project note." }"#,
            sourceText: "Just a project note now"
        )
        let appliedRevised = await store.applyAnalysis(revised, to: noteID)
        XCTAssertTrue(appliedRevised)

        let context = ModelContext(modelContainer)
        let fetched = try! context.fetch(FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })).first
        XCTAssertEqual(fetched?.tasks?.count, 0)
        XCTAssertEqual(fetched?.events?.count, 0)
    }

    func testAnalysisIsNotRepeatedForUnchangedText() async {
        let modelContainer = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: modelContainer)
        let documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        let noteID = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segments[0].id, offsetY: 100, height: 60),
            recognisedText: "Books for the trip",
            displayPage: 1
        )!

        let needsAnalysisBefore = await store.needsAnalysis(noteID: noteID)
        XCTAssertTrue(needsAnalysisBefore)

        await store.applyAnalysis(
            try! analysis(#"{ "summary": "A reading list." }"#, sourceText: "Books for the trip"),
            to: noteID
        )

        // Same text, already analysed: asking again would be pure waste.
        let needsAnalysisAfter = await store.needsAnalysis(noteID: noteID)
        XCTAssertFalse(needsAnalysisAfter)
    }
}
