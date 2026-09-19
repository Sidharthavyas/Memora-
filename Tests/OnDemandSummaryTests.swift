//
//  OnDemandSummaryTests.swift
//  MemoraTests
//
//  "Summarise today now" — the one place in Memora where a cloud request is
//  the point rather than a side effect.
//
//  The rules under test: it is the same single request the scheduler sends, it
//  says which of the two "nothing to do" cases applies, it never asks the same
//  question twice, and a failure is reported to the reader rather than
//  swallowed — while the notebook itself is untouched either way.
//

import XCTest
import SwiftData
@testable import Memora

/// A client that answers from the test rather than from the network.
private struct StubAIClient: AIClient {

    enum Behaviour {
        case succeed(summary: String)
        case fail(AIError)
    }

    let behaviour: Behaviour
    /// Requests actually sent, so a test can assert nothing was asked twice.
    let sent: Sent

    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [DailySummaryRequest] = []
        var count: Int {
            lock.lock(); defer { lock.unlock() }
            return requests.count
        }
        func record(_ request: DailySummaryRequest) {
            lock.lock(); requests.append(request); lock.unlock()
        }
    }

    func generateDailySummary(_ request: DailySummaryRequest) async throws -> DailySummaryResponse {
        sent.record(request)
        switch behaviour {
        case .fail(let error):
            throw error
        case .succeed(let summary):
            let json = """
            {"schema_version":1,"date":"\(request.date)","summary":"\(summary)",
             "key_points":["A point"],"tasks":[],"events":[],"people":["Priya"],
             "projects":[],"topics":["Scope"],"important_points":[],"reflection":"A day."}
            """
            return try JSONDecoder().decode(DailySummaryResponse.self, from: Data(json.utf8))
        }
    }

    func isReachable() async -> Bool { true }
}

@MainActor
final class OnDemandSummaryTests: XCTestCase {

    private var container: ModelContainer!
    private var store: NotebookStore!
    private var documentID: UUID!
    private var segmentID: UUID!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
        documentID = await store.primaryDocumentID()
        let segments = await store.createSegments(documentID: documentID, startingAt: 0, count: 1)
        segmentID = segments[0].id
    }

    override func tearDown() {
        store = nil
        container = nil
        documentID = nil
        segmentID = nil
    }

    private func makeSettings(summaries: Bool = true, recognise: Bool = true) -> AppSettings {
        let settings = AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        settings.periodicSummaries = summaries
        settings.recogniseHandwriting = recognise
        return settings
    }

    /// Writing in one place on today's page. Called twice with different text,
    /// it is the same note revised — which is exactly the case that has to
    /// make the day askable again.
    private func writeANoteToday(_ text: String = "Send Priya the scope") async {
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 100, height: 60),
            recognisedText: text,
            displayPage: 1
        )
    }

    func testAskingWithNothingWrittenTodaySaysSo() async {
        let coordinator = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .succeed(summary: "Unused"), sent: .init()),
            store: store,
            settings: makeSettings()
        )

        let outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .nothingWritten)
    }

    func testAskingSummarisesTodayAndThenSaysItIsAlreadyCurrent() async {
        await writeANoteToday()
        let sent = StubAIClient.Sent()
        let coordinator = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .succeed(summary: "Priya needs the scope."), sent: sent),
            store: store,
            settings: makeSettings()
        )

        var outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .updated)

        let record = try! ModelContext(container)
            .fetch(FetchDescriptor<DailySummary>())
            .first { $0.dateKey == DailySummary.dateKey(for: .now) }
        XCTAssertEqual(record?.summary, "Priya needs the scope.")
        XCTAssertEqual(record?.state, .current)
        XCTAssertEqual(record?.people, ["Priya"])

        // Nothing has changed on the page, so asking again must not ask the
        // model the same question a second time.
        outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .alreadyCurrent)
        XCTAssertEqual(sent.count, 1)
    }

    func testNewWritingMakesItAskableAgain() async {
        await writeANoteToday()
        let sent = StubAIClient.Sent()
        let coordinator = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .succeed(summary: "A summary."), sent: sent),
            store: store,
            settings: makeSettings()
        )
        var outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .updated)

        await writeANoteToday("And book the room for Thursday")
        outcome = await coordinator.generateNow()
        XCTAssertEqual(outcome, .updated)
        XCTAssertEqual(sent.count, 2)
    }

    func testAFailureIsReportedToTheReaderAndLeavesTheNotesAlone() async {
        await writeANoteToday()
        let coordinator = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .fail(.backendUnavailable), sent: .init()),
            store: store,
            settings: makeSettings()
        )

        let outcome = await coordinator.generateNow()
        guard case .unavailable(let message) = outcome else {
            return XCTFail("expected an unavailable outcome, got \(outcome)")
        }
        XCTAssertTrue(message.contains("couldn't reach"), message)
        XCTAssertTrue(message.contains("notebook is unaffected"), message)

        // The writing is exactly as it was, and the day is marked failed
        // rather than summarised.
        let context = ModelContext(container)
        XCTAssertEqual(try! context.fetch(FetchDescriptor<Note>()).count, 1)
        let record = try! context.fetch(FetchDescriptor<DailySummary>()).first
        XCTAssertEqual(record?.state, .failed)
        XCTAssertNil(record?.summary)
    }

    func testAFailedDayCanBeRetriedImmediatelyByHand() async {
        await writeANoteToday()
        let failing = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .fail(.timedOut), sent: .init()),
            store: store,
            settings: makeSettings()
        )
        _ = await failing.generateNow()

        // The scheduled path backs off after a failure. A person pressing a
        // button is not a retry loop, so the same day must be askable now.
        let sent = StubAIClient.Sent()
        let retrying = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .succeed(summary: "Second time."), sent: sent),
            store: store,
            settings: makeSettings()
        )
        let outcome = await retrying.generateNow()
        XCTAssertEqual(outcome, .updated)
        XCTAssertEqual(sent.count, 1)
    }

    func testItRefusesWhenSummariesAreTurnedOff() async {
        await writeANoteToday()
        let sent = StubAIClient.Sent()
        let coordinator = DailySummaryCoordinator(
            client: StubAIClient(behaviour: .succeed(summary: "Unused"), sent: sent),
            store: store,
            settings: makeSettings(summaries: false)
        )

        let outcome = await coordinator.generateNow()
        guard case .unavailable(let message) = outcome else {
            return XCTFail("expected an unavailable outcome")
        }
        XCTAssertTrue(message.contains("turned off"), message)
        XCTAssertEqual(sent.count, 0)
    }
}
