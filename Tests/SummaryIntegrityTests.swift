//
//  SummaryIntegrityTests.swift
//  MemoraTests
//
//  The Daily Summary must describe what the reader wrote — the version they
//  wrote last — and must never become a source of actions they did not write.
//
//  The AI service is replaced by clients that answer from the test, so these
//  check Memora's handling of a summary: staleness, failures and grounding.
//  Whether the real model's prose is faithful can only be judged against the
//  live service (see HANDOVER.md, "Not verified").
//

import XCTest
import SwiftData
@testable import Memora

/// Answers with a scripted response; can hold the answer until released.
private final class ScriptedSummaryClient: AIClient, @unchecked Sendable {
    enum Answer { case summary(String, tasks: [String], events: [String]), failure(AIError) }

    private let lock = NSLock()
    private var answer: Answer
    private var _requests: [DailySummaryRequest] = []
    private let hold: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    init(_ answer: Answer, hold: Bool = false) {
        self.answer = answer
        self.hold = hold
    }

    var requests: [DailySummaryRequest] { lock.withLock { _requests } }

    func release() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }

    func generateDailySummary(_ request: DailySummaryRequest) async throws -> DailySummaryResponse {
        lock.withLock { _requests.append(request) }
        if hold {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let resumeNow: Bool = lock.withLock {
                    if released { return true }
                    continuation = c
                    return false
                }
                if resumeNow { c.resume() }
            }
        }
        switch answer {
        case .failure(let error):
            throw error
        case let .summary(text, tasks, events):
            let start = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(86_400))
            let taskJSON = tasks.map { "{\"text\":\"\($0)\"}" }.joined(separator: ",")
            let eventJSON = events.map { "{\"title\":\"\($0)\",\"start\":\"\(start)\"}" }.joined(separator: ",")
            let json = """
            {"schema_version":1,"date":"\(request.date)","summary":"\(text)","key_points":[],
             "tasks":[\(taskJSON)],"events":[\(eventJSON)],
             "people":[],"projects":[],"topics":[],"important_points":[],"reflection":""}
            """
            return try JSONDecoder().decode(DailySummaryResponse.self, from: Data(json.utf8))
        }
    }

    func isReachable() async -> Bool { true }
}

@MainActor
final class SummaryIntegrityTests: XCTestCase {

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
        store = nil; container = nil
        super.tearDown()
    }

    private func settings() -> AppSettings {
        let s = AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        s.periodicSummaries = true
        return s
    }

    private func write(_ text: String, at y: CGFloat = 100) async {
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: y, height: 60),
            recognisedText: text,
            displayPage: 1
        )
    }

    private func todaysRecord() -> DailySummary? {
        try? ModelContext(container).fetch(FetchDescriptor<DailySummary>())
            .first { $0.dateKey == DailySummary.dateKey(for: .now) }
    }

    private func tasks() -> [String] {
        ((try? ModelContext(container).fetch(FetchDescriptor<NoteTask>())) ?? []).map(\.text).sorted()
    }

    private func events() -> [String] {
        ((try? ModelContext(container).fetch(FetchDescriptor<NoteEvent>())) ?? []).map(\.title).sorted()
    }

    // MARK: Staleness

    /// The reader edits the note while the summary is being written. The
    /// summary of the old text must not be saved as if it were current.
    func testAnEditDuringTheRequestDiscardsTheOldSummary() async {
        await write("Send Priya the scope")
        let client = ScriptedSummaryClient(.summary("Priya needs the scope.", tasks: [], events: []), hold: true)
        let coordinator = DailySummaryCoordinator(client: client, store: store, settings: settings())

        let pending = Task { await coordinator.generateNow() }
        while client.requests.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }

        await write("Send Priya the budget instead")       // same place: the note revised
        client.release()
        let outcome = await pending.value

        guard case .unavailable(let message) = outcome else {
            return XCTFail("An out-of-date summary was accepted: \(outcome)")
        }
        XCTAssertTrue(message.lowercased().contains("changed"), message)
        XCTAssertNotEqual(todaysRecord()?.summary, "Priya needs the scope.", "Stale summary saved")
        XCTAssertNotEqual(todaysRecord()?.state, .current)
    }

    func testASecondRequestWhileOneIsInFlightDoesNotStartAnother() async {
        await write("Send Priya the scope")
        let client = ScriptedSummaryClient(.summary("Scope.", tasks: [], events: []), hold: true)
        let coordinator = DailySummaryCoordinator(client: client, store: store, settings: settings())

        let first = Task { await coordinator.generateNow() }
        while client.requests.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        let second = await coordinator.generateNow()
        XCTAssertEqual(second, .busy)

        client.release()
        _ = await first.value
        XCTAssertEqual(client.requests.count, 1, "Two requests were sent for one day")
    }

    // MARK: Failures keep what the reader already has

    func testEveryFailureKeepsTheNotesAndTheLastGoodSummary() async {
        await write("Send Priya the scope")
        let good = DailySummaryCoordinator(
            client: ScriptedSummaryClient(.summary("Priya needs the scope.", tasks: [], events: [])),
            store: store, settings: settings())
        let first = await good.generateNow()
        XCTAssertEqual(first, .updated)

        await write("Send Priya the scope and the budget")
        for error in [AIError.timedOut, .rateLimited(retryAfter: 30), .malformedResponse,
                      .backendUnavailable, .offline, .server(status: 503)] {
            let failing = DailySummaryCoordinator(
                client: ScriptedSummaryClient(.failure(error)), store: store, settings: settings())
            let outcome = await failing.generateNow()
            XCTAssertNotEqual(outcome, DailySummaryCoordinator.OnDemandOutcome.updated, "\(error) reported success")
            XCTAssertEqual(todaysRecord()?.summary, "Priya needs the scope.",
                           "\(error) lost the last good summary")
            let notes = (try? ModelContext(container).fetch(FetchDescriptor<Note>())) ?? []
            XCTAssertEqual(notes.map(\.recognisedText), ["Send Priya the scope and the budget"],
                           "\(error) touched the writing")
        }
    }

    /// Regression: a summary request stopped part-way (new writing, the app
    /// going to the background) used to be recorded as a failure, which
    /// backed the day off for 15+ minutes and showed "Memora will try the
    /// Daily Summary again later". Stopped is not failed.
    func testAnInterruptedRequestIsNotAFailure() async {
        await write("Send Priya the scope")
        let interrupted = DailySummaryCoordinator(
            client: ScriptedSummaryClient(.failure(.cancelled)), store: store, settings: settings())
        _ = await interrupted.generateNow()

        let record = todaysRecord()
        XCTAssertNotEqual(record?.state, .failed, "An interruption was recorded as a failure")
        XCTAssertEqual(record?.retryCount, 0, "An interruption counted towards the back-off")
        XCTAssertNil(record?.lastFailureAt)

        // And the very next attempt goes straight through.
        let next = DailySummaryCoordinator(
            client: ScriptedSummaryClient(.summary("Priya needs the scope.", tasks: [], events: [])),
            store: store, settings: settings())
        let outcome = await next.generateNow()
        XCTAssertEqual(outcome, .updated)
    }

    func testTheReleaseBuildWaitsLongEnoughForARealSummary() {
        // A day's summary measures 15–40 s and the Worker allows 45 s per model
        // attempt; the old 20 s production timeout failed most real summaries.
        XCTAssertGreaterThanOrEqual(AppConfig.requestTimeout(for: .production), 60)
        XCTAssertGreaterThanOrEqual(AppConfig.requestTimeout(for: .staging), 60)
    }

    func testMalformedSummaryJSONIsRejected() {
        let missingSummary = #"{"schema_version":1,"date":"2026-10-09"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(DailySummaryResponse.self, from: Data(missingSummary.utf8)))
        let notJSON = "Sure! Here is your summary: ..."
        XCTAssertThrowsError(try JSONDecoder().decode(DailySummaryResponse.self, from: Data(notJSON.utf8)))
    }

    func testUnusableItemsInAResponseAreDropped() throws {
        let request = DailySummaryRequest(
            date: "2026-10-09", timeZone: .current, contentRevision: 1,
            notes: [.init(noteID: UUID(), timestamp: .now, text: "x")]
        )
        let json = """
        {"schema_version":1,"date":"2026-10-09","summary":"S",
         "tasks":[{"text":"   "},{"text":"Real task"}],
         "events":[{"title":"","start":"2026-10-10T10:00:00+05:30"},{"title":"No date","start":"not a date"}]}
        """
        let response = try JSONDecoder().decode(DailySummaryResponse.self, from: Data(json.utf8))
        let result = DailySummaryResult(response: response, request: request)
        XCTAssertEqual(result.tasks.map { $0.text }, ["Real task"])
        XCTAssertTrue(result.events.isEmpty)
    }

    // MARK: No invented actions

    /// The model proposes an action the reader never wrote. It must not
    /// become a task or a calendar suggestion.
    func testAnInventedActionNeverBecomesATaskOrEvent() async {
        await write("spoke to the auditors about the supplier invoices")
        let client = ScriptedSummaryClient(.summary(
            "Auditors and invoices.",
            tasks: ["Book flights to Paris", "Go through the supplier invoices"],
            events: ["Dinner with Marco", "Auditor follow-up on invoices"]
        ))
        let coordinator = DailySummaryCoordinator(client: client, store: store, settings: settings())
        let outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .updated)

        XCTAssertEqual(tasks(), ["Go through the supplier invoices"], "An invented task was offered")
        XCTAssertEqual(events(), ["Auditor follow-up on invoices"], "An invented event was offered")
    }

    func testFillerWordsAloneDoNotGroundAnInvention() {
        let note = Note(notebookDocumentID: documentID, recognisedText: "call the plumber about the leak tomorrow")
        XCTAssertFalse(NotebookStore.isGrounded("Call the bank tomorrow", in: [note]))
        XCTAssertTrue(NotebookStore.isGrounded("Ring the plumber", in: [note]))
    }

    func testASummaryOfNothingIsNeverRequested() async {
        await write("")                                   // a drawing-only note: no text
        let client = ScriptedSummaryClient(.summary("Invented.", tasks: ["Invented"], events: []))
        let coordinator = DailySummaryCoordinator(client: client, store: store, settings: settings())
        let outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .nothingWritten)
        XCTAssertTrue(client.requests.isEmpty, "A request was sent for a day with no words")
        XCTAssertTrue(tasks().isEmpty)
    }

    func testOnlyTheDaysWordsAreSentAndNothingElse() async {
        await write("Send Priya the scope", at: 100)
        await write("", at: 400)                           // a sketch on the same page
        let client = ScriptedSummaryClient(.summary("S.", tasks: [], events: []))
        let coordinator = DailySummaryCoordinator(client: client, store: store, settings: settings())
        _ = await coordinator.generateNow()
        XCTAssertEqual(client.requests.first?.notes.map(\.text), ["Send Priya the scope"])
    }
}
