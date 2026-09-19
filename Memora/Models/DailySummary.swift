//
//  DailySummary.swift
//  Memora
//
//  One local, persisted Daily Summary per calendar day. SwiftData on the iPad
//  is authoritative; the Cloudflare Worker never becomes notebook storage.
//

import Foundation
import SwiftData

enum DailySummaryState: String, Codable, CaseIterable, Sendable {
    case pending
    case generating
    case current
    case stale
    case failed
}

struct DailySummaryTask: Codable, Sendable, Hashable {
    let text: String
    let priority: TaskPriority
    let dueDate: Date?
    let sourceNoteID: UUID?
}

struct DailySummaryEvent: Codable, Sendable, Hashable {
    let title: String
    let startDate: Date
    let durationMinutes: Int
    let isAllDay: Bool
    let location: String?
    let notes: String?
    let sourceNoteID: UUID?
}

@Model
final class DailySummary {
    var id: UUID = UUID()

    /// Local calendar date represented by this summary, normalized to that
    /// day's start in `timeZoneIdentifier` when the record was created.
    var dateStart: Date = Date.now
    var dateKey: String = ""
    var timeZoneIdentifier: String = TimeZone.current.identifier

    /// Local content revisions can advance hundreds of times with zero AI
    /// traffic. `summaryRevision` advances only after a successful generation.
    var contentRevision: Int = 0
    var summaryRevision: Int = 0
    var sourceContentHash: String?

    var generatedAt: Date?
    var stateRaw: String = DailySummaryState.pending.rawValue
    var isStale: Bool = true
    var lastFailureAt: Date?
    var retryCount: Int = 0

    /// When this day's writing last changed.
    ///
    /// Automatic generation waits for writing to *settle*: a summary produced
    /// mid-sentence is both wrong and a wasted request against a free quota.
    var lastContentChangeAt: Date?

    /// How many times this day has been sent to the model, successfully or
    /// otherwise. It is the budget that keeps "summarise as I write" from
    /// meaning "summarise forty times a day".
    var generationCount: Int = 0

    var summary: String?
    var keyPoints: [String] = []
    var people: [String] = []
    var projects: [String] = []
    var topics: [String] = []
    var importantPoints: [String] = []
    var reflection: String?

    private var tasksData: Data = Data()
    private var eventsData: Data = Data()

    var state: DailySummaryState {
        get { DailySummaryState(rawValue: stateRaw) ?? .pending }
        set { stateRaw = newValue.rawValue }
    }

    var tasks: [DailySummaryTask] {
        get { (try? JSONDecoder().decode([DailySummaryTask].self, from: tasksData)) ?? [] }
        set { tasksData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var events: [DailySummaryEvent] {
        get { (try? JSONDecoder().decode([DailySummaryEvent].self, from: eventsData)) ?? [] }
        set { eventsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    init(
        id: UUID = UUID(),
        dateStart: Date,
        dateKey: String,
        timeZoneIdentifier: String,
        contentRevision: Int = 0,
        summaryRevision: Int = 0,
        state: DailySummaryState = .pending,
        isStale: Bool = true
    ) {
        self.id = id
        self.dateStart = dateStart
        self.dateKey = dateKey
        self.timeZoneIdentifier = timeZoneIdentifier
        self.contentRevision = contentRevision
        self.summaryRevision = summaryRevision
        self.stateRaw = state.rawValue
        self.isStale = isStale
    }
}

extension DailySummary {
    static func dateKey(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func startOfDay(for date: Date, timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.startOfDay(for: date)
    }
}
