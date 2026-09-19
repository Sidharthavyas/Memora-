//
//  DailySummaryTests.swift
//  MemoraTests
//
//  Regression coverage for the Daily Summary sidecar architecture. Existing
//  frozen frontend tests remain in place unchanged except for the endpoint name.
//

import XCTest
import SwiftData
@testable import Memora

final class DailySummaryContractTests: XCTestCase {
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!

    func testFiveNotesBecomeOneCombinedRequest() {
        let notes = (0..<5).map { index in
            DailySummaryRequest.NoteInput(
                noteID: UUID(),
                timestamp: Date(timeIntervalSince1970: 1_780_000_000 + Double(index)),
                text: "Note \(index + 1)"
            )
        }

        let request = DailySummaryRequest(
            date: "2026-09-05",
            timeZone: kolkata,
            contentRevision: 100,
            notes: notes
        )

        XCTAssertEqual(request.notes.count, 5)
        XCTAssertEqual(request.contentRevision, 100)
        XCTAssertEqual(request.contentHash.count, 64)
    }

    func testHashIsStableAcrossNoteOrderAndChangesWhenContentChanges() {
        let a = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        let b = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        let first = DailySummaryRequest.NoteInput(
            noteID: a,
            timestamp: Date(timeIntervalSince1970: 1_780_000_000),
            text: "Fix login API"
        )
        let second = DailySummaryRequest.NoteInput(
            noteID: b,
            timestamp: Date(timeIntervalSince1970: 1_780_000_100),
            text: "Workout in the evening"
        )
        let changed = DailySummaryRequest.NoteInput(
            noteID: b,
            timestamp: Date(timeIntervalSince1970: 1_780_000_100),
            text: "Workout after dinner"
        )

        let hash1 = DailySummaryRequest.hash(date: "2026-09-05", timeZone: "Asia/Kolkata", notes: [first, second])
        let hash2 = DailySummaryRequest.hash(date: "2026-09-05", timeZone: "Asia/Kolkata", notes: [second, first])
        let hash3 = DailySummaryRequest.hash(date: "2026-09-05", timeZone: "Asia/Kolkata", notes: [first, changed])

        XCTAssertEqual(hash1, hash2)
        XCTAssertNotEqual(hash1, hash3)
    }

    func testStructuredResponseDecodes() throws {
        let response = try JSONDecoder().decode(DailySummaryResponse.self, from: Data("""
        {
          "schema_version": 1,
          "date": "2026-09-05",
          "summary": "Work moved forward and the evening ended with a workout.",
          "key_points": ["Finished auth middleware."],
          "tasks": [],
          "events": [],
          "people": [],
          "projects": ["Login API"],
          "topics": ["Authentication"],
          "important_points": ["Client wants deployment Friday."],
          "reflection": "A productive day."
        }
        """.utf8))

        XCTAssertEqual(response.schemaVersion, 1)
        XCTAssertEqual(response.date, "2026-09-05")
        XCTAssertEqual(response.projects, ["Login API"])
    }
}

@MainActor
final class DailySummaryStoreTests: XCTestCase {
    private var container: ModelContainer!
    private var store: NotebookStore!
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!

    override func setUp() async throws {
        container = PersistenceController.makeInMemoryContainer()
        store = NotebookStore(modelContainer: container)
    }

    override func tearDown() {
        store = nil
        container = nil
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func insertNotes(_ values: [(Date, String)]) throws {
        let context = ModelContext(container)
        let documentID = UUID()
        for (timestamp, text) in values {
            context.insert(Note(
                createdAt: timestamp,
                updatedAt: timestamp,
                notebookDocumentID: documentID,
                recognisedText: text,
                ocrStatus: .completed
            ))
        }
        try context.save()
    }

    func testSameDayNotesAreCombinedAndOtherDayIsExcluded() async throws {
        try insertNotes([
            (date("2026-09-05T03:00:00Z"), "Need to fix login API."),
            (date("2026-09-05T06:00:00Z"), "Client wants deployment Friday."),
            (date("2026-09-05T09:00:00Z"), "Finished auth middleware."),
            (date("2026-09-05T13:00:00Z"), "Workout in the evening."),
            (date("2026-09-04T06:00:00Z"), "Yesterday only.")
        ])

        let request = await store.dailySummaryRequest(
            for: date("2026-09-05T12:00:00Z"),
            timeZone: kolkata
        )

        XCTAssertEqual(request?.date, "2026-09-05")
        XCTAssertEqual(request?.notes.count, 4)
        XCTAssertFalse(request?.notes.contains(where: { $0.text == "Yesterday only." }) ?? true)
    }

    func testUnchangedContentDoesNotRegenerate() async throws {
        try insertNotes([(date("2026-09-05T06:00:00Z"), "Finished auth middleware.")])
        let day = date("2026-09-05T12:00:00Z")
        let pending = await store.dailySummaryRequest(for: day, timeZone: kolkata)
        let request = try XCTUnwrap(pending)
        let response = try JSONDecoder().decode(DailySummaryResponse.self, from: Data("""
        {"schema_version":1,"date":"2026-09-05","summary":"Authentication work was completed.","key_points":[],"tasks":[],"events":[],"people":[],"projects":[],"topics":[],"important_points":[],"reflection":""}
        """.utf8))

        let applied = await store.applyDailySummary(
            DailySummaryResult(response: response, request: request),
            timeZone: kolkata
        )
        XCTAssertTrue(applied)
        let afterApply = await store.dailySummaryRequest(for: day, timeZone: kolkata)
        XCTAssertNil(afterApply)
    }

    func testFailedRefreshKeepsLastValidSummary() async throws {
        try insertNotes([(date("2026-09-05T06:00:00Z"), "Initial text")])
        let day = date("2026-09-05T12:00:00Z")
        let pending = await store.dailySummaryRequest(for: day, timeZone: kolkata)
        let first = try XCTUnwrap(pending)
        let response = try JSONDecoder().decode(DailySummaryResponse.self, from: Data("""
        {"schema_version":1,"date":"2026-09-05","summary":"First valid summary.","key_points":[],"tasks":[],"events":[],"people":[],"projects":[],"topics":[],"important_points":[],"reflection":""}
        """.utf8))
        let appliedFirst = await store.applyDailySummary(
            DailySummaryResult(response: response, request: first),
            timeZone: kolkata
        )
        XCTAssertTrue(appliedFirst)

        let context = ModelContext(container)
        var descriptor = FetchDescriptor<Note>()
        descriptor.fetchLimit = 1
        let note = try XCTUnwrap(context.fetch(descriptor).first)
        note.recognisedText = "Initial text plus a late update"
        note.updatedAt = date("2026-09-05T14:00:00Z")
        try context.save()

        let refreshPending = await store.dailySummaryRequest(for: day, timeZone: kolkata)
        let refresh = try XCTUnwrap(refreshPending)
        await store.markDailySummaryFailed(refresh)

        let verify = ModelContext(container)
        let records = try verify.fetch(FetchDescriptor<DailySummary>())
        let record = try XCTUnwrap(records.first(where: { $0.dateKey == "2026-09-05" }))
        XCTAssertEqual(record.summary, "First valid summary.")
        XCTAssertEqual(record.state, .failed)
        XCTAssertTrue(record.isStale)
    }
}
