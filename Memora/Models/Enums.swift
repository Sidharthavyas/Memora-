//
//  Enums.swift
//  Memora
//

import Foundation

/// Where a note is in the handwriting-recognition pipeline.
enum OCRStatus: String, Codable, CaseIterable, Sendable {
    /// Nothing recognised yet.
    case pending
    /// Recognition is running.
    case running
    /// Text was recognised. Partial recognition still lands here — partial is
    /// useful, and the original handwriting is untouched either way.
    case completed
    /// Recognition failed or produced nothing. Never a user-facing error.
    case unavailable
}

/// Where a note is in the intelligence pipeline.
enum AIStatus: String, Codable, CaseIterable, Sendable {
    /// Not yet analysed.
    case idle
    /// Waiting out the writing pause before asking.
    case queued
    /// Request in flight.
    case analyzing
    /// Analysis stored.
    case completed
    /// Analysis could not be produced. Handwriting is unaffected.
    case failed
    /// The user turned recognition off for this notebook.
    case disabled
}

/// Task priority, matching the approved design's `.pri` dots.
enum TaskPriority: String, Codable, CaseIterable, Sendable {
    case none
    case medium
    case high
    case urgent

    /// Sort weight: urgent first.
    var rank: Int {
        switch self {
        case .urgent: return 0
        case .high:   return 1
        case .medium: return 2
        case .none:   return 3
        }
    }
}

/// What kind of thing the notebook thinks it found. Drives the margin glyph
/// label and the contextual sheet's actions.
enum DetectionKind: String, Codable, CaseIterable, Sendable {
    case task
    case event
    case reminder
    case meeting
    case person
    case project
    case importantPoint
    case unrecognised

    /// Writing Memora read perfectly well and found nothing actionable in.
    ///
    /// The extractor is deliberately shy — "Sam finished breakfast" opens
    /// with a verb and is not a task — so a real errand written plainly can
    /// still produce no task, no date and therefore no glyph, leaving the
    /// reader with nothing on the page to tap. This is the offer that closes
    /// that gap. It infers nothing: it only carries the reader's own words
    /// into the same confirmation every detected item goes through.
    case manual

    var label: String {
        switch self {
        case .task:           return "Task"
        case .event:          return "Calendar"
        case .reminder:       return "Reminder"
        case .meeting:        return "Meeting"
        case .person:         return "Person"
        case .project:        return "Project"
        case .importantPoint: return "Important"
        case .unrecognised:   return "Not recognised"
        case .manual:         return "Add as task"
        }
    }
}

/// Search scope, matching the approved filter pills.
enum SearchScope: String, CaseIterable, Identifiable, Sendable {
    case all
    case handwriting
    case tasks
    case people
    case events
    case places

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:         return "All"
        case .handwriting: return "Handwriting"
        case .tasks:       return "Tasks"
        case .people:      return "People"
        case .events:      return "Events"
        case .places:      return "Places"
        }
    }
}
