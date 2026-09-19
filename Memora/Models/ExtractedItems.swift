//
//  ExtractedItems.swift
//  Memora
//
//  Tasks and events extracted from handwriting.
//
//  Both are modelled as real entities rather than string facets because both
//  have state the user changes (done / added-to-calendar) and both need to be
//  addressable from Home and Calendar while still pointing back at the exact
//  note — and through the note, the exact place on the page.
//

import Foundation
import SwiftData

@Model
final class NoteTask {

    var id: UUID = UUID()

    /// The task as the notebook understood it.
    var text: String = ""

    var priority: TaskPriority = TaskPriority.none
    var isDone: Bool = false

    /// A date the notebook read out of the handwriting, if any.
    var dueDate: Date?

    /// True when the user explicitly created this local task from a detection
    /// rather than it being a passive AI extraction. Re-analysis never removes
    /// a task the user deliberately promoted into their task list.
    var isUserCreated: Bool = false

    /// True when this task came from Memora's own on-device reading of the
    /// note's text. Each producer prunes only its own suggestions: a task the
    /// local extractor no longer finds in the writing is withdrawn by the
    /// extractor, and the Daily Summary leaves it alone (and vice versa), so
    /// the two passes cannot delete each other's work.
    var isLocallyExtracted: Bool = false

    /// Whether the user has confirmed this into Reminders.
    var isInReminders: Bool = false

    /// Identifier returned by EventKit, so we never create a duplicate.
    var reminderIdentifier: String?

    var createdAt: Date = Date.now

    /// The note this came from. The whole point of the relationship: a task in
    /// the Home sidebar can always take you back to the handwriting that
    /// produced it.
    var note: Note?

    init(
        id: UUID = UUID(),
        text: String,
        priority: TaskPriority = .none,
        isDone: Bool = false,
        dueDate: Date? = nil,
        isUserCreated: Bool = false,
        isLocallyExtracted: Bool = false,
        isInReminders: Bool = false,
        reminderIdentifier: String? = nil,
        createdAt: Date = .now,
        note: Note? = nil
    ) {
        self.id = id
        self.text = text
        self.priority = priority
        self.isDone = isDone
        self.dueDate = dueDate
        self.isUserCreated = isUserCreated
        self.isLocallyExtracted = isLocallyExtracted
        self.isInReminders = isInReminders
        self.reminderIdentifier = reminderIdentifier
        self.createdAt = createdAt
        self.note = note
    }
}

@Model
final class NoteEvent {

    var id: UUID = UUID()

    var title: String = ""

    /// Start instant, resolved from the handwriting.
    var startDate: Date = Date.now

    /// Duration in minutes. Defaults to an hour when the writing didn't say.
    var durationMinutes: Int = 60

    /// True when the handwriting gave a day but no time.
    var isAllDay: Bool = false

    var location: String?
    var notes: String?

    /// True when this date came from Memora's own on-device reading of the
    /// note's text. See `NoteTask.isLocallyExtracted`.
    var isLocallyExtracted: Bool = false

    /// Whether the user has confirmed this into Calendar.
    var isInCalendar: Bool = false

    /// EventKit identifier, so "Add" is idempotent.
    var calendarEventIdentifier: String?

    var createdAt: Date = Date.now

    var note: Note?

    init(
        id: UUID = UUID(),
        title: String,
        startDate: Date,
        durationMinutes: Int = 60,
        isAllDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        isLocallyExtracted: Bool = false,
        isInCalendar: Bool = false,
        calendarEventIdentifier: String? = nil,
        createdAt: Date = .now,
        note: Note? = nil
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.durationMinutes = durationMinutes
        self.isAllDay = isAllDay
        self.location = location
        self.notes = notes
        self.isLocallyExtracted = isLocallyExtracted
        self.isInCalendar = isInCalendar
        self.calendarEventIdentifier = calendarEventIdentifier
        self.createdAt = createdAt
        self.note = note
    }

    var endDate: Date {
        startDate.addingTimeInterval(TimeInterval(durationMinutes * 60))
    }
}

/// A margin detection: the small contextual glyph the approved design places
/// beside recognised handwriting. Persisted so the glyph survives a relaunch
/// instead of only existing for the life of one session.
@Model
final class MarginDetection {

    var id: UUID = UUID()

    var kind: DetectionKind = DetectionKind.unrecognised

    /// The headline shown in the contextual sheet.
    var title: String = ""

    /// The supporting line ("Tuesday 12 August, 5:00 PM · found on this page").
    var subtitle: String = ""

    /// Whether the user has acted on or dismissed it.
    var isResolved: Bool = false

    var createdAt: Date = Date.now

    /// Where the glyph sits, as a stable notebook address.
    private var locationData: Data?

    var location: NotebookLocation? {
        get {
            guard let locationData else { return nil }
            return try? JSONDecoder().decode(NotebookLocation.self, from: locationData)
        }
        set { locationData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// The note this detection belongs to.
    var noteID: UUID?

    /// Exact extracted item identity. A margin action must operate on the
    /// event/task that produced the glyph, never reconstruct data from a title.
    var relatedEventID: UUID?
    var relatedTaskID: UUID?

    init(
        id: UUID = UUID(),
        kind: DetectionKind,
        title: String,
        subtitle: String,
        isResolved: Bool = false,
        createdAt: Date = .now,
        location: NotebookLocation? = nil,
        noteID: UUID? = nil,
        relatedEventID: UUID? = nil,
        relatedTaskID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.isResolved = isResolved
        self.createdAt = createdAt
        self.noteID = noteID
        self.relatedEventID = relatedEventID
        self.relatedTaskID = relatedTaskID
        self.locationData = location.flatMap { try? JSONEncoder().encode($0) }
    }
}
