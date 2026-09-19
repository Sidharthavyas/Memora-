//
//  AutomaticSummaryTests.swift
//  MemoraTests
//
//  The day summarising itself.
//
//  The rule under test: nobody should have to press anything. Writing settles,
//  and a few minutes later the day is summarised — while still respecting a
//  free-tier quota, which means never summarising mid-sentence, never asking
//  the same question twice, and never more than a bounded number of times a
//  day.
//

import XCTest
import SwiftData
@testable import Memora

@MainActor
final class AutomaticSummaryTests: XCTestCase {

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

    private func makeCoordinator(
        summaries: Bool = true,
        client: AIClient = HTTPAIClient()
    ) -> DailySummaryCoordinator {
        let settings = AppSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        settings.periodicSummaries = summaries
        settings.recogniseHandwriting = true
        return DailySummaryCoordinator(client: client, store: store, settings: settings)
    }

    private func progress(
        contentRevision: Int = 2,
        summaryRevision: Int = 1,
        state: DailySummaryState = .pending,
        lastContentChangeAt: Date?,
        generationCount: Int = 0
    ) -> NotebookStore.DailySummaryProgress {
        NotebookStore.DailySummaryProgress(
            dateKey: "2026-09-09",
            state: state,
            contentRevision: contentRevision,
            summaryRevision: summaryRevision,
            lastContentChangeAt: lastContentChangeAt,
            generatedAt: nil,
            generationCount: generationCount
        )
    }

    // MARK: - The policy

    func testWritingThatHasSettledIsSummarisedWithoutBeingAsked() {
        let coordinator = makeCoordinator()
        let now = Date.now
        let settled = progress(lastContentChangeAt: now.addingTimeInterval(-600))
        XCTAssertTrue(coordinator.shouldRefreshAutomatically(settled, now: now))
    }

    func testWritingStillInProgressIsLeftAlone() {
        let coordinator = makeCoordinator()
        let now = Date.now
        // Ten seconds ago is mid-sentence, not a finished thought.
        let active = progress(lastContentChangeAt: now.addingTimeInterval(-10))
        XCTAssertFalse(coordinator.shouldRefreshAutomatically(active, now: now))
    }

    func testADayWithNothingWrittenIsNotSummarised() {
        let coordinator = makeCoordinator()
        XCTAssertFalse(coordinator.shouldRefreshAutomatically(nil, now: .now))
    }

    func testADayAlreadySummarisedIsNotSummarisedAgain() {
        let coordinator = makeCoordinator()
        let now = Date.now
        let current = progress(
            contentRevision: 4,
            summaryRevision: 4,
            state: .current,
            lastContentChangeAt: now.addingTimeInterval(-3_600)
        )
        XCTAssertFalse(coordinator.shouldRefreshAutomatically(current, now: now))
    }

    func testADayInFlightIsNotStartedTwice() {
        let coordinator = makeCoordinator()
        let now = Date.now
        let inFlight = progress(
            state: .generating,
            lastContentChangeAt: now.addingTimeInterval(-3_600)
        )
        XCTAssertFalse(coordinator.shouldRefreshAutomatically(inFlight, now: now))
    }

    func testALongWritingSessionCannotBecomeFortyRequests() {
        let coordinator = makeCoordinator()
        let now = Date.now
        let spent = progress(
            lastContentChangeAt: now.addingTimeInterval(-3_600),
            generationCount: 8
        )
        XCTAssertFalse(coordinator.shouldRefreshAutomatically(spent, now: now))

        let withinBudget = progress(
            lastContentChangeAt: now.addingTimeInterval(-3_600),
            generationCount: 7
        )
        XCTAssertTrue(coordinator.shouldRefreshAutomatically(withinBudget, now: now))
    }

    func testSummariesTurnedOffMeansNothingAutomaticEither() async {
        let coordinator = makeCoordinator(summaries: false)
        let now = Date.now
        // The policy itself is preference-independent; `refreshTodayIfSettled`
        // is the gate, and it must do nothing at all.
        await coordinator.refreshTodayIfSettled(now: now)
        let record = try! ModelContext(container).fetch(FetchDescriptor<DailySummary>()).first
        XCTAssertNil(record?.summary)
    }

    // MARK: - What the store records

    func testWritingRecordsWhenTheDayLastChanged() async {
        let before = Date.now.addingTimeInterval(-1)
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 100, height: 60),
            recognisedText: "Send Priya the scope",
            displayPage: 1
        )

        let progress = await store.dailySummaryProgress(for: .now)
        let changed = try! XCTUnwrap(progress?.lastContentChangeAt)
        XCTAssertGreaterThan(changed, before)
        XCTAssertTrue(progress?.hasUnsummarisedContent ?? false)
    }

    func testEachAttemptCountsAgainstTheDaysBudget() async {
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 100, height: 60),
            recognisedText: "Send Priya the scope",
            displayPage: 1
        )
        let pending = await store.dailySummaryRequest(for: .now)
        let request = try! XCTUnwrap(pending)

        await store.markDailySummaryGenerating(request)
        await store.markDailySummaryGenerating(request)

        let progress = await store.dailySummaryProgress(for: .now)
        XCTAssertEqual(progress?.generationCount, 2)
    }

    func testAFailedDayIsHeldBackAutomaticallyButNotWhenAsked() async {
        _ = await store.upsertNote(
            documentID: documentID,
            location: .init(documentID: documentID, segmentID: segmentID, offsetY: 100, height: 60),
            recognisedText: "Send Priya the scope",
            displayPage: 1
        )
        let pending = await store.dailySummaryRequest(for: .now)
        let request = try! XCTUnwrap(pending)
        await store.markDailySummaryFailed(request)

        // The scheduled path backs off.
        let scheduled = await store.dailySummaryRequest(for: .now)
        XCTAssertNil(scheduled)

        // The reader's own button does not.
        let forced = await store.dailySummaryRequest(for: .now, force: true)
        XCTAssertNotNil(forced)
    }
}
