//
//  Note.swift
//  Memora
//
//  A note is a *region of the notebook*, not a file.
//
//  Memora has no folders and nothing to name. The user simply writes; a note
//  is the cluster of strokes that a writing session produced at a particular
//  place on the page. That is why a note carries a `NotebookLocation` rather
//  than owning its own canvas: the handwriting lives in the notebook, and the
//  note is the notebook's memory of what that handwriting was about.
//
//  Identity
//  --------
//  `id` is a stable UUID assigned at creation and never derived from the
//  title. Titles are generated from recognised text and change as the user
//  keeps writing; identity does not. Every navigation path in the app — Home,
//  Search, Timeline, Calendar — carries this `id`.
//
//  Source-of-truth hierarchy (non-negotiable)
//  ------------------------------------------
//      original PKDrawing  →  recognisedText  →  AI interpretation
//
//  The drawing is owned by the notebook segment and is never mutated by
//  recognition or by intelligence. `recognisedText` and `summary` are
//  derived, disposable caches. If they are wrong, or missing, or the network
//  never comes back, the handwriting is still exactly what the user wrote.
//

import Foundation
import SwiftData
import CoreGraphics

/// Internal provenance for derived note text. Handwriting and keyboard text
/// share the same navigation/search model but are reconciled independently,
/// so deleting typed text can never delete nearby Pencil ink (or vice versa).
enum NoteSourceKind: String, Codable, Sendable {
    case handwriting
    case typed
}

@Model
final class Note {

    /// Stable unique identity. Never depend on the title.
    var id: UUID = UUID()

    /// Automatically derived title. Display-only.
    ///
    /// Read from the writing when the writing changes, and replaced by the
    /// name the day's summary gives the note once it has read the whole of
    /// it. The order matters: the summarised name is usually better, and it
    /// survives until the reader writes something that makes it untrue.
    var title: String = "Untitled"

    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now

    /// Which notebook document this note lives in.
    var notebookDocumentID: UUID = UUID()

    // MARK: Location
    //
    // Stored as Codable so the address travels with the note.

    private var locationData: Data?

    /// The note's stable physical address in the notebook.
    var location: NotebookLocation? {
        get {
            guard let locationData else { return nil }
            return try? JSONDecoder().decode(NotebookLocation.self, from: locationData)
        }
        set {
            locationData = newValue.flatMap { try? JSONEncoder().encode($0) }
        }
    }

    // MARK: Derived content

    /// Where this derived note text came from. Defaults to handwriting so
    /// existing on-disk notes migrate without losing meaning.
    var sourceKindRaw: String = NoteSourceKind.handwriting.rawValue

    var sourceKind: NoteSourceKind {
        get { NoteSourceKind(rawValue: sourceKindRaw) ?? .handwriting }
        set { sourceKindRaw = newValue.rawValue }
    }

    /// Text derived from handwriting OCR, or exact keyboard text for a typed
    /// note. The original source remains in the notebook segment.
    var recognisedText: String = ""

    /// One-paragraph summary produced by intelligence. Derived.
    var summary: String?

    var ocrStatus: OCRStatus = OCRStatus.pending
    var aiStatus: AIStatus = AIStatus.idle

    /// When intelligence last succeeded, so we don't re-ask needlessly.
    var lastAnalyzedAt: Date?

    /// Hash of the recognised text at the time of the last successful analysis.
    /// Used to suppress duplicate requests for unchanged text.
    var lastAnalyzedTextHash: String?

    /// Hash of the text the on-device extractor last read.
    ///
    /// It is what lets a notebook written before this device could read a line
    /// be caught up exactly once, instead of every launch re-offering
    /// suggestions the reader has already dealt with.
    var lastExtractedTextHash: String?

    /// Human-readable page number, purely for display ("Page 148").
    /// Derived from the location; stored so lists don't have to resolve.
    var displayPage: Int = 1

    // MARK: Extracted knowledge

    @Relationship(deleteRule: .cascade, inverse: \NoteTask.note)
    var tasks: [NoteTask]? = []

    @Relationship(deleteRule: .cascade, inverse: \NoteEvent.note)
    var events: [NoteEvent]? = []

    /// People, projects, topics and important points are lightweight string
    /// facets rather than entities: they exist to be searched and displayed,
    /// and modelling them as tables would add joins with no user-facing gain.
    var people: [String] = []
    var projects: [String] = []
    var topics: [String] = []
    var importantPoints: [String] = []

    /// IDs of notes intelligence considered related. Stored as IDs so a
    /// deleted note can never resurrect a dangling object.
    var relatedNoteIDs: [UUID] = []

    init(
        id: UUID = UUID(),
        title: String = "Untitled",
        createdAt: Date = .now,
        updatedAt: Date = .now,
        notebookDocumentID: UUID,
        location: NotebookLocation? = nil,
        sourceKind: NoteSourceKind = .handwriting,
        recognisedText: String = "",
        summary: String? = nil,
        ocrStatus: OCRStatus = .pending,
        aiStatus: AIStatus = .idle,
        displayPage: Int = 1,
        people: [String] = [],
        projects: [String] = [],
        topics: [String] = [],
        importantPoints: [String] = [],
        relatedNoteIDs: [UUID] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.notebookDocumentID = notebookDocumentID
        self.sourceKindRaw = sourceKind.rawValue
        self.recognisedText = recognisedText
        self.summary = summary
        self.ocrStatus = ocrStatus
        self.aiStatus = aiStatus
        self.displayPage = displayPage
        self.people = people
        self.projects = projects
        self.topics = topics
        self.importantPoints = importantPoints
        self.relatedNoteIDs = relatedNoteIDs
        self.locationData = location.flatMap { try? JSONEncoder().encode($0) }
    }
}

// MARK: - Derived display helpers

extension Note {

    /// The chips shown on a note card, e.g. "2 tasks", "1 person".
    var chips: [String] {
        var out: [String] = []
        if let tasks, !tasks.isEmpty { out.append("\(tasks.count) task\(tasks.count == 1 ? "" : "s")") }
        if let events, !events.isEmpty { out.append("\(events.count) event\(events.count == 1 ? "" : "s")") }
        if !people.isEmpty { out.append("\(people.count) person\(people.count == 1 ? "" : "s")") }
        return out
    }

    /// A short preview line for search results and timeline cards.
    var previewText: String {
        if let summary, !summary.isEmpty { return summary }
        let trimmed = recognisedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Handwriting not yet recognised." }
        return String(trimmed.prefix(180))
    }

    /// Everything about this note that search should match against.
    var searchCorpus: String {
        var parts: [String] = [title, recognisedText]
        if let summary { parts.append(summary) }
        parts.append(contentsOf: (tasks ?? []).map(\.text))
        parts.append(contentsOf: (events ?? []).map(\.title))
        parts.append(contentsOf: people)
        parts.append(contentsOf: projects)
        parts.append(contentsOf: topics)
        parts.append(contentsOf: importantPoints)
        return parts.joined(separator: " ").lowercased()
    }
}
