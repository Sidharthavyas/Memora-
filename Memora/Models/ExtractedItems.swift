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

    /// True when the writing named a clock time and not only a day.
    ///
    /// A due date on its own cannot be told apart from the notebook's default
    /// hour for a dateless day, and the difference is what decides whether
    /// putting this on the calendar produces an all-day entry or one at nine
    /// in the morning that the reader never asked for.
    var dueHasTime: Bool = false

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

    /// Whether the reader also put this dated job on their calendar.
    ///
    /// A task and an appointment are the same sentence read two ways —
    /// "pick up laundry tomorrow 5pm" is something to tick off *and*
    /// something that occupies five o'clock. Memora offers both and writes
    /// neither without a tap; this is what records that the tap happened, so
    /// the offer is not made twice.
    var isInCalendar: Bool = false

    /// EventKit identifier of that calendar entry, so "Add to calendar" is
    /// idempotent.
    var calendarEventIdentifier: String?

    /// What this task was pointing at when the line itself named nothing.
    ///
    /// "Remind me of that", written under a meeting, is a real instruction
    /// with an unwritten subject. Recording the thing it referred to is what
    /// lets the notebook say *which* meeting the reminder is for instead of
    /// showing the reader a due date that appeared from nowhere.
    var referentTitle: String?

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
        dueHasTime: Bool = false,
        isUserCreated: Bool = false,
        isLocallyExtracted: Bool = false,
        isInReminders: Bool = false,
        reminderIdentifier: String? = nil,
        isInCalendar: Bool = false,
        calendarEventIdentifier: String? = nil,
        referentTitle: String? = nil,
        createdAt: Date = .now,
        note: Note? = nil
    ) {
        self.id = id
        self.text = text
        self.priority = priority
        self.isDone = isDone
        self.dueDate = dueDate
        self.dueHasTime = dueHasTime
        self.isUserCreated = isUserCreated
        self.isLocallyExtracted = isLocallyExtracted
        self.isInReminders = isInReminders
        self.reminderIdentifier = reminderIdentifier
        self.isInCalendar = isInCalendar
        self.calendarEventIdentifier = calendarEventIdentifier
        self.referentTitle = referentTitle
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

    /// The reader said this is not something for their calendar ("Not an
    /// event", or dismissed on Home). It is never offered again, and
    /// re-reading the page or a new summary must not bring it back.
    var isDismissed: Bool = false

    /// EventKit identifier, so "Add" is idempotent.
    var calendarEventIdentifier: String?

    /// How long before the event the reader asked to be alerted, in minutes.
    ///
    /// An alert is not the same promise as a reminder: it is the calendar
    /// entry's own alarm, and it is what actually makes the phone speak up at
    /// 11:30 for a noon meeting. `nil` means the reader wanted none.
    var alertMinutesBefore: Int?

    /// Whether the reader also filed this as a checkable item in Reminders.
    ///
    /// Separate from the calendar alert on purpose. An alert goes off and is
    /// gone; a reminder sits in a list until it is ticked off, and some people
    /// want one, some the other, and some both. Memora offers both and writes
    /// neither without a tap.
    var isInReminders: Bool = false

    /// EventKit identifier of that reminder, so "Remind me" is idempotent.
    var reminderIdentifier: String?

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
        alertMinutesBefore: Int? = nil,
        isInReminders: Bool = false,
        reminderIdentifier: String? = nil,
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
        self.alertMinutesBefore = alertMinutesBefore
        self.isInReminders = isInReminders
        self.reminderIdentifier = reminderIdentifier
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
