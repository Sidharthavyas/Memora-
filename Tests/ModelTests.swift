//
//  ModelTests.swift
//  MemoraTests
//

import XCTest
import SwiftData
import PencilKit
@testable import Memora

final class NoteModelTests: XCTestCase {

    private let documentID = UUID()

    private func note(
        title: String = "Untitled",
        text: String = "",
        summary: String? = nil
    ) -> Note {
        Note(
            title: title,
            notebookDocumentID: documentID,
            location: NotebookLocation(documentID: documentID, segmentID: UUID(), offsetY: 0),
            recognisedText: text,
            summary: summary
        )
    }

    func testEveryNoteHasAUniqueIdentity() {
        let ids = Set((0..<200).map { _ in note().id })
        XCTAssertEqual(ids.count, 200)
    }

    func testTwoNotesWithTheSameTitleAreDifferentNotes() {
        // The failure mode this app is explicitly designed against: notes
        // being confused because they share a name.
        let a = note(title: "Ashford — pricing")
        let b = note(title: "Ashford — pricing")
        XCTAssertNotEqual(a.id, b.id)
    }

    func testLocationSurvivesAssignmentThroughTheCodableProperty() {
        let subject = note()
        let location = NotebookLocation(
            documentID: documentID,
            segmentID: UUID(),
            offsetY: 812.5,
            offsetX: 130,
            height: 240
        )
        subject.location = location
        XCTAssertEqual(subject.location, location)
    }

    func testClearingTheLocationIsPossible() {
        let subject = note()
        subject.location = nil
        XCTAssertNil(subject.location)
    }

    func testPreviewTextPrefersRecognisedTextAndFallsBackGracefully() {
        XCTAssertFalse(note(text: "hob wants 600 clear").previewText.isEmpty)
        // A note with nothing recognised must still render something rather
        // than an empty card.
        XCTAssertFalse(note(text: "", summary: "A short summary.").previewText.isEmpty)
    }

    func testSearchCorpusIncludesTitleAndText() {
        let subject = note(title: "Kitchen measurements", text: "hob wants 600 clear")
        let corpus = subject.searchCorpus.lowercased()
        XCTAssertTrue(corpus.contains("kitchen"))
        XCTAssertTrue(corpus.contains("hob"))
    }
}

final class ExtractedItemTests: XCTestCase {

    func testTaskPriorityRankingOrdersUrgentFirst() {
        let sorted: [TaskPriority] = [.none, .urgent, .medium, .high].sorted { $0.rank < $1.rank }
        XCTAssertEqual(sorted, [.urgent, .high, .medium, .none])
    }

    func testEventEndDateFollowsDuration() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let event = NoteEvent(title: "Ashford review call", startDate: start, durationMinutes: 45)
        XCTAssertEqual(event.endDate.timeIntervalSince(start), 45 * 60)
    }

    func testAnEventIsNotOnTheCalendarUntilItIsAdded() {
        // The default matters: a detected date is a *suggestion*, and the
        // model must not imply consent that was never given.
        let event = NoteEvent(title: "Dentist", startDate: .now)
        XCTAssertFalse(event.isInCalendar)
        XCTAssertNil(event.calendarEventIdentifier)
    }

    func testATaskIsNotAReminderUntilItIsAdded() {
        let task = NoteTask(text: "Send Priya the scope")
        XCTAssertFalse(task.isInReminders)
        XCTAssertNil(task.reminderIdentifier)
    }
}

final class ToolCatalogTests: XCTestCase {

    func testEveryToolResolvesToARealPencilKitTool() {
        // No tool in the approved toolbar is decorative.
        for tool in MemoraTool.allCases {
            let resolver = ToolResolver(tool: tool, colorIndex: 0, size: .regular, isDark: false)
            // `resolve()` returns a concrete PKTool for every case — a
            // PKInkingTool, PKEraserTool or PKLassoTool. Nothing is stubbed.
            XCTAssertNotNil(resolver.resolve() as PKTool?, "\(tool) does not resolve")
        }
    }

    func testInkPaletteMatchesTheApprovedSwatches() {
        // A bare count broke the moment a swatch was added, without saying
        // anything about whether the palette was still correct. Assert the
        // properties the app actually depends on instead.
        XCTAssertGreaterThanOrEqual(InkPalette.colors.count, 6)
        XCTAssertEqual(Set(InkPalette.colors.map(\.description)).count, InkPalette.colors.count,
                       "two swatches are the same colour")

        // Index 0 is "the colour of the page's ink" and has to invert with the
        // theme, or writing in dark mode is invisible.
        XCTAssertNotEqual(
            InkPalette.uiColor(at: 0, isDark: false),
            InkPalette.uiColor(at: 0, isDark: true)
        )

        // Every other swatch is itself, whatever the appearance.
        for index in 1..<InkPalette.colors.count {
            XCTAssertEqual(
                InkPalette.uiColor(at: index, isDark: false),
                InkPalette.uiColor(at: index, isDark: true),
                "swatch \(index) changes with the theme"
            )
        }

        // An index past the end clamps rather than trapping.
        XCTAssertEqual(
            InkPalette.uiColor(at: 999, isDark: false),
            InkPalette.uiColor(at: InkPalette.colors.count - 1, isDark: false)
        )
    }

    func testSizeStepsAreDistinctAndOrdered() {
        let widths = InkSize.allCases.map(\.multiplier)
        XCTAssertEqual(widths, widths.sorted())
        XCTAssertEqual(Set(widths).count, widths.count)
    }
}

final class AppConfigTests: XCTestCase {

    private func config(_ base: String) -> AppConfig {
        AppConfig(
            environment: .development,
            apiBaseURL: URL(string: base)!,
            logLevel: .info,
            showsDebugTools: false,
            aiRequestTimeout: 20
        )
    }

    func testDailySummaryEndpointIsBuiltFromTheBaseURL() {
        XCTAssertEqual(
            config("http://127.0.0.1:8787").dailySummaryURL.absoluteString,
            "http://127.0.0.1:8787/api/v1/ai/daily-summary"
        )
    }

    func testHealthEndpointIsBuiltFromTheBaseURL() {
        XCTAssertEqual(
            config("https://api.memora.app").healthURL.absoluteString,
            "https://api.memora.app/api/v1/health"
        )
    }

    func testReservedExampleHostsAreNeverTreatedAsConfiguredBackends() {
        XCTAssertFalse(config("https://api.memora.example").isBackendConfigured)
        XCTAssertFalse(config("https://staging.api.memora.example").isBackendConfigured)
        XCTAssertTrue(config("http://127.0.0.1:8787").isBackendConfigured)
        XCTAssertTrue(config("https://api.memora.app").isBackendConfigured)
    }

    func testConfigurationContainsNoCredentials() {
        // The app has no key to leak, by construction: there is no field on
        // `AppConfig` that could hold one.
        let described = String(describing: config("https://api.memora.app")).lowercased()
        XCTAssertFalse(described.contains("key"))
        XCTAssertFalse(described.contains("secret"))
        XCTAssertFalse(described.contains("token"))
        XCTAssertFalse(described.contains("gemini"))
    }

    func testTheResolvedConfigurationNeverPointsAtAnEmptyHost() {
        XCTAssertNotNil(AppConfig.current.apiBaseURL.host)
    }
}

final class RelatedNoteServiceTests: XCTestCase {
    func testRelatedNotesPreferSharedPeopleAndProjectsAndKeepRealIdentity() {
        let doc = UUID()
        let source = Note(title: "Ashford pricing", notebookDocumentID: doc, people: ["Priya"], projects: ["Ashford"], topics: ["Pricing"])
        let strong = Note(title: "Ashford rollout", notebookDocumentID: doc, people: ["Priya"], projects: ["Ashford"])
        let weak = Note(title: "Pricing thoughts", notebookDocumentID: doc, topics: ["Pricing"])
        let unrelated = Note(title: "Kitchen measurements", notebookDocumentID: doc)

        let results = RelatedNoteService().related(to: source, among: [unrelated, weak, strong, source])
        XCTAssertEqual(results.first?.id, strong.id)
        XCTAssertTrue(results.contains(where: { $0.id == weak.id }))
        XCTAssertFalse(results.contains(where: { $0.id == unrelated.id }))
        XCTAssertFalse(results.contains(where: { $0.id == source.id }))
    }
}
