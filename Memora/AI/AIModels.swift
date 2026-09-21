//
//  AIModels.swift
//  Memora
//
//  Provider-neutral contract for ONE combined Daily Summary request.
//  No provider name, model identifier, API key, handwriting drawing, or
//  PencilKit data is part of this contract.
//
//  Legacy per-note DTO/domain types are retained below only so the frozen
//  frontend and existing local SwiftData fields continue to compile and render
//  old/seeded data. The current network client never sends a per-note AI call.
//

import Foundation
import CryptoKit

// MARK: - Daily Summary request

struct DailySummaryRequest: Codable, Sendable {
    struct NoteInput: Codable, Sendable, Hashable {
        let noteId: String
        let timestamp: String
        let text: String

        init(noteID: UUID, timestamp: Date, text: String) {
            self.noteId = noteID.uuidString
            self.timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(timestamp)
            self.text = text
        }
    }

    let date: String
    let timeZone: String
    let contentHash: String
    let contentRevision: Int
    let schemaVersion: Int
    let notes: [NoteInput]

    init(date: String, timeZone: TimeZone, contentRevision: Int, notes: [NoteInput]) {
        self.date = date
        self.timeZone = timeZone.identifier
        self.contentRevision = max(1, contentRevision)
        self.schemaVersion = DailySummaryResponse.schemaVersion
        self.notes = notes
        self.contentHash = Self.hash(date: date, timeZone: timeZone.identifier, notes: notes)
    }

    static func hash(date: String, timeZone: String, notes: [NoteInput]) -> String {
        let sorted = notes.sorted {
            if $0.noteId == $1.noteId { return $0.timestamp < $1.timestamp }
            return $0.noteId < $1.noteId
        }

        var canonical = "date:\(date)\ntimeZone:\(timeZone)\n"
        for note in sorted {
            canonical += "note:\(note.noteId)\n"
            canonical += "timestamp:\(note.timestamp)\n"
            canonical += "text-bytes:\(note.text.utf8.count)\n"
            canonical += note.text
            canonical += "\n"
        }

        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Daily Summary response

struct DailySummaryResponse: Codable, Sendable {
    static let schemaVersion = 1

    let schemaVersion: Int
    let date: String
    let summary: String
    let keyPoints: [String]
    let tasks: [TaskDTO]
    let events: [EventDTO]
    let people: [String]
    let projects: [String]
    let topics: [String]
    let importantPoints: [String]
    let reflection: String
    let noteTitles: [NoteTitleDTO]

    /// A name for one of the notes that went into the day.
    ///
    /// Titles are the one piece of per-note language the combined request
    /// still returns. It costs nothing extra — the model has already read
    /// every note to write the summary — and it is what turns a card called
    /// "12 Sept, 10 am -" into one called "Meeting with OS".
    struct NoteTitleDTO: Codable, Sendable {
        let noteId: String
        let title: String

        enum CodingKeys: String, CodingKey {
            case title
            case noteId = "note_id"
        }
    }

    struct TaskDTO: Codable, Sendable {
        let text: String
        let priority: String?
        let dueDate: String?
        let sourceNoteId: String?

        enum CodingKeys: String, CodingKey {
            case text, priority
            case dueDate = "due_date"
            case sourceNoteId = "source_note_id"
        }
    }

    struct EventDTO: Codable, Sendable {
        let title: String
        let startDate: String
        let durationMinutes: Int?
        let isAllDay: Bool?
        let location: String?
        let notes: String?
        let sourceNoteId: String?

        enum CodingKeys: String, CodingKey {
            case title, location, notes
            case startDate = "start"
            case durationMinutes = "duration_minutes"
            case isAllDay = "all_day"
            case sourceNoteId = "source_note_id"
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case date, summary, tasks, events, people, projects, topics, reflection
        case keyPoints = "key_points"
        case importantPoints = "important_points"
        case noteTitles = "note_titles"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        date = try container.decode(String.self, forKey: .date)
        summary = try container.decode(String.self, forKey: .summary)
        keyPoints = try container.decodeIfPresent([String].self, forKey: .keyPoints) ?? []
        tasks = try container.decodeIfPresent([TaskDTO].self, forKey: .tasks) ?? []
        events = try container.decodeIfPresent([EventDTO].self, forKey: .events) ?? []
        people = try container.decodeIfPresent([String].self, forKey: .people) ?? []
        projects = try container.decodeIfPresent([String].self, forKey: .projects) ?? []
        topics = try container.decodeIfPresent([String].self, forKey: .topics) ?? []
        importantPoints = try container.decodeIfPresent([String].self, forKey: .importantPoints) ?? []
        reflection = try container.decodeIfPresent(String.self, forKey: .reflection) ?? ""
        noteTitles = try container.decodeIfPresent([NoteTitleDTO].self, forKey: .noteTitles) ?? []
    }
}

// MARK: - Daily Summary domain result

struct DailySummaryResult: Sendable {
    let date: String
    let summary: String
    let keyPoints: [String]
    let tasks: [DailySummaryTask]
    let events: [DailySummaryEvent]
    let people: [String]
    let projects: [String]
    let topics: [String]
    let importantPoints: [String]
    let reflection: String?
    let noteTitles: [NoteTitle]
    let sourceContentHash: String
    let sourceContentRevision: Int
    let sourceNoteIDs: Set<UUID>

    struct NoteTitle: Sendable {
        let noteID: UUID
        let title: String
    }

    init(response: DailySummaryResponse, request: DailySummaryRequest) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()

        func parse(_ value: String?) -> Date? {
            guard let value, !value.isEmpty else { return nil }
            return formatter.date(from: value) ?? plain.date(from: value)
        }

        self.date = response.date
        self.summary = response.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keyPoints = response.keyPoints.cleaned(maxLength: 600)
        self.people = response.people.cleaned(maxLength: 120)
        self.projects = response.projects.cleaned(maxLength: 120)
        self.topics = response.topics.cleaned(maxLength: 120)
        self.importantPoints = response.importantPoints.cleaned(maxLength: 600)
        self.reflection = response.reflection.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.noteTitles = response.noteTitles.compactMap { dto in
            let title = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, let id = UUID(uuidString: dto.noteId) else { return nil }
            return NoteTitle(noteID: id, title: title)
        }
        self.sourceContentHash = request.contentHash
        self.sourceContentRevision = request.contentRevision
        self.sourceNoteIDs = Set(request.notes.compactMap { UUID(uuidString: $0.noteId) })

        self.tasks = response.tasks.compactMap { dto in
            let text = dto.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return DailySummaryTask(
                text: text,
                priority: TaskPriority(rawValue: dto.priority ?? "none") ?? .none,
                dueDate: parse(dto.dueDate),
                sourceNoteID: dto.sourceNoteId.flatMap(UUID.init(uuidString:))
            )
        }

        self.events = response.events.compactMap { dto in
            let title = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, let start = parse(dto.startDate) else { return nil }
            return DailySummaryEvent(
                title: title,
                startDate: start,
                durationMinutes: max(0, dto.durationMinutes ?? 60),
                isAllDay: dto.isAllDay ?? false,
                location: dto.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                notes: dto.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                sourceNoteID: dto.sourceNoteId.flatMap(UUID.init(uuidString:))
            )
        }
    }
}

// MARK: - Legacy per-note compatibility only

/// Retained for decoding old fixtures/local compatibility. The current app
/// does not post this DTO and the Worker does not expose an analyze-note route.
struct AnalyzeNoteRequest: Codable, Sendable {
    let noteId: String
    let text: String
    let timestamp: String
    let timeZone: String
    let schemaVersion: Int

    init(noteID: UUID, text: String, timestamp: Date = .now, timeZone: TimeZone = .current) {
        self.noteId = noteID.uuidString
        self.text = text
        self.timestamp = ISO8601DateFormatter().string(from: timestamp)
        self.timeZone = timeZone.identifier
        self.schemaVersion = AnalyzeNoteResponse.schemaVersion
    }
}

struct AnalyzeNoteResponse: Codable, Sendable {
    static let schemaVersion = 1

    let schemaVersion: Int
    let summary: String?
    let title: String?
    let tasks: [TaskDTO]
    let events: [EventDTO]
    let people: [String]
    let topics: [String]
    let projects: [String]
    let importantPoints: [String]

    struct TaskDTO: Codable, Sendable {
        let text: String
        let priority: String?
        let dueDate: String?
        enum CodingKeys: String, CodingKey {
            case text, priority
            case dueDate = "due_date"
        }
    }

    struct EventDTO: Codable, Sendable {
        let title: String
        let startDate: String
        let durationMinutes: Int?
        let isAllDay: Bool?
        let location: String?
        let notes: String?
        enum CodingKeys: String, CodingKey {
            case title, location, notes
            case startDate = "start"
            case durationMinutes = "duration_minutes"
            case isAllDay = "all_day"
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case summary, title, tasks, events, people, topics, projects
        case importantPoints = "important_points"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        tasks = try container.decodeIfPresent([TaskDTO].self, forKey: .tasks) ?? []
        events = try container.decodeIfPresent([EventDTO].self, forKey: .events) ?? []
        people = try container.decodeIfPresent([String].self, forKey: .people) ?? []
        topics = try container.decodeIfPresent([String].self, forKey: .topics) ?? []
        projects = try container.decodeIfPresent([String].self, forKey: .projects) ?? []
        importantPoints = try container.decodeIfPresent([String].self, forKey: .importantPoints) ?? []
    }
}

struct NoteAnalysis: Sendable {
    let summary: String?
    let title: String?
    let tasks: [Task]
    let events: [Event]
    let people: [String]
    let topics: [String]
    let projects: [String]
    let importantPoints: [String]
    let sourceTextHash: String

    struct Task: Sendable {
        let text: String
        let priority: TaskPriority
        let dueDate: Date?
    }

    struct Event: Sendable {
        let title: String
        let startDate: Date
        let durationMinutes: Int
        let isAllDay: Bool
        let location: String?
        let notes: String?
    }

    init(response: AnalyzeNoteResponse, sourceText: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()

        func parse(_ string: String?) -> Date? {
            guard let string, !string.isEmpty else { return nil }
            return formatter.date(from: string) ?? plain.date(from: string)
        }

        self.summary = response.summary?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.title = response.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.tasks = response.tasks.compactMap { dto in
            let text = dto.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Task(
                text: text,
                priority: TaskPriority(rawValue: dto.priority ?? "none") ?? .none,
                dueDate: parse(dto.dueDate)
            )
        }
        self.events = response.events.compactMap { dto in
            let title = dto.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, let start = parse(dto.startDate) else { return nil }
            return Event(
                title: title,
                startDate: start,
                durationMinutes: max(0, dto.durationMinutes ?? 60),
                isAllDay: dto.isAllDay ?? false,
                location: dto.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                notes: dto.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
        }
        self.people = response.people.cleaned(maxLength: 120)
        self.topics = response.topics.cleaned(maxLength: 120)
        self.projects = response.projects.cleaned(maxLength: 120)
        self.importantPoints = response.importantPoints.cleaned(maxLength: 120)
        self.sourceTextHash = NoteAnalysis.hash(sourceText)
    }

    static func hash(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Errors

enum AIError: Error, Sendable, Equatable {
    case offline
    case backendUnavailable
    case timedOut
    case rateLimited(retryAfter: TimeInterval?)
    case requestTooLarge
    case malformedResponse
    case emptyText
    case emptyDay
    case modelUnavailable
    case backendMisconfigured
    case contentFiltered
    case invalidRequest
    case contentHashMismatch
    case unsupportedSchema(Int)
    case server(status: Int)
    case cancelled

    /// Kept compatible with the frozen Note Detail UI. Daily Summary banners
    /// use coordinator-specific copy so this legacy message does not change.
    var userMessage: String? {
        switch self {
        case .offline, .backendUnavailable, .timedOut, .server, .modelUnavailable,
             .backendMisconfigured, .contentFiltered, .invalidRequest, .contentHashMismatch,
             .unsupportedSchema, .malformedResponse, .requestTooLarge:
            return "Memora couldn't analyze this note right now. Your handwriting is safely saved."
        case .rateLimited:
            return "Memora is catching up on your notes. Your handwriting is safely saved."
        case .emptyText, .emptyDay, .cancelled:
            return nil
        }
    }

    var isRetryable: Bool {
        switch self {
        case .offline, .backendUnavailable, .timedOut, .rateLimited:
            return true
        case .server(let status):
            return status >= 500
        case .malformedResponse, .requestTooLarge, .emptyText, .emptyDay,
             .modelUnavailable, .backendMisconfigured, .contentFiltered,
             .invalidRequest, .contentHashMismatch, .unsupportedSchema, .cancelled:
            return false
        }
    }
}

// MARK: - Small helpers

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension Array where Element == String {
    func cleaned(maxLength: Int) -> [String] {
        var seen = Set<String>()
        return compactMap { raw in
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= maxLength else { return nil }
            let key = value.lowercased()
            guard seen.insert(key).inserted else { return nil }
            return value
        }
    }
}
