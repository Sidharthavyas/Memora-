//
//  NotebookStore.swift
//  Memora
//
//  All notebook writes, off the main thread.
//
//  This is a `@ModelActor`, so every operation runs on its own SwiftData
//  context on a background executor. Nothing here ever blocks the pen:
//  autosaving a large drawing, upserting a note after recognition and
//  recording the last writing position all happen away from the main actor.
//
//  Model objects never cross the actor boundary. Every method returns plain
//  Sendable values, which is both a concurrency requirement and a useful
//  discipline: the UI reads through `@Query` on the main context, and this
//  actor owns writing.
//

import Foundation
import SwiftData

@ModelActor
actor NotebookStore {

    // MARK: - Value types crossing the boundary

    struct SegmentDescriptor: Sendable, Identifiable {
        let id: UUID
        let index: Int
        let typedText: String
        let typedTextStyle: TypedTextStyle
        let hasContent: Bool
        /// Start of the day this page belongs to, or `nil` for blank runway.
        var dayStart: Date? = nil
    }

    struct SegmentWrite: Sendable {
        let id: UUID
        let drawingData: Data?
        let typedText: String
        let typedTextStyle: TypedTextStyle
        let hasContent: Bool

        /// Whether this write carries an authoritative drawing.
        ///
        /// It does not when the segment's ink has not been read off disk yet.
        /// A live segment starts with an empty placeholder `PKDrawing` and
        /// fills in when the archived one arrives; anything that saves in
        /// between is holding a blank, and `nil` here means "leave the stored
        /// ink alone" rather than "this page is empty". The difference is a
        /// page of handwriting.
        let writesDrawing: Bool

        init(
            id: UUID,
            drawingData: Data?,
            typedText: String,
            typedTextStyle: TypedTextStyle = .default,
            hasContent: Bool,
            writesDrawing: Bool = true
        ) {
            self.id = id
            self.drawingData = drawingData
            self.typedText = typedText
            self.typedTextStyle = typedTextStyle
            self.hasContent = hasContent
            self.writesDrawing = writesDrawing
        }
    }

    struct ExportSegmentSnapshot: Sendable, Identifiable {
        let id: UUID
        let index: Int
        let drawingData: Data?
        let typedText: String
        let typedTextStyle: TypedTextStyle
        let hasContent: Bool
    }

    struct DetectionDescriptor: Sendable, Identifiable {
        let id: UUID
        let kind: DetectionKind
        let title: String
        let subtitle: String
        let location: NotebookLocation?
        let noteID: UUID?
        let relatedEventID: UUID?
        let relatedTaskID: UUID?
    }

    // MARK: - Document

    /// The identity of the one notebook.
    ///
    /// Deterministic rather than random, so the notebook engine can be built
    /// synchronously at launch instead of the app having to wait on a store
    /// query before it has anything to show. Older random-id documents are
    /// atomically adopted by `ensurePrimaryDocument`, including every stored
    /// note and viewport address.
    static let canonicalPrimaryDocumentID = UUID(uuidString: "4D9E1C25-6B58-4E2A-9F31-0A7C5E8B4A10")!

    /// Returns the one notebook, creating it on first launch.
    @discardableResult
    func primaryDocumentID() -> UUID {
        let descriptor = FetchDescriptor<NotebookDocument>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        if let existing = try? modelContext.fetch(descriptor).first {
            return existing.id
        }
        let document = NotebookDocument(id: Self.canonicalPrimaryDocumentID)
        modelContext.insert(document)
        save("create primary document")
        return document.id
    }

    /// Guarantees the notebook with `id` exists. Called once at launch.
    ///
    /// If a notebook already exists under a different id — a notebook created
    /// before the id became deterministic — that one is adopted by rewriting
    /// its id, so no one loses a page to an implementation detail.
    func ensurePrimaryDocument(id: UUID) {
        if document(id) != nil { return }

        let descriptor = FetchDescriptor<NotebookDocument>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        if let existing = try? modelContext.fetch(descriptor).first {
            let previousID = existing.id
            existing.id = id

            // Earlier builds may have created the primary document with a
            // random UUID. Adopting the canonical id must migrate every stored
            // address in the same save; changing only NotebookDocument.id
            // would strand otherwise-valid Note/Continue-Writing anchors.
            if previousID != id {
                if let location = existing.lastWritingLocation {
                    existing.lastWritingLocation = Self.readdress(location, to: id)
                }
                if let location = existing.lastViewedLocation {
                    existing.lastViewedLocation = Self.readdress(location, to: id)
                }

                let noteDescriptor = FetchDescriptor<Note>(
                    predicate: #Predicate { $0.notebookDocumentID == previousID }
                )
                for note in (try? modelContext.fetch(noteDescriptor)) ?? [] {
                    note.notebookDocumentID = id
                    if let location = note.location {
                        note.location = Self.readdress(location, to: id)
                    }
                }

                let detectionDescriptor = FetchDescriptor<MarginDetection>()
                for detection in (try? modelContext.fetch(detectionDescriptor)) ?? [] {
                    if let location = detection.location, location.documentID == previousID {
                        detection.location = Self.readdress(location, to: id)
                    }
                }
            }

            save("adopt existing notebook")
            return
        }

        modelContext.insert(NotebookDocument(id: id))
        save("create primary document")
    }

    private static func readdress(_ location: NotebookLocation, to documentID: UUID) -> NotebookLocation {
        NotebookLocation(
            documentID: documentID,
            segmentID: location.segmentID,
            offsetY: location.offsetY,
            offsetX: location.offsetX,
            height: location.height
        )
    }

    private func document(_ id: UUID) -> NotebookDocument? {
        let descriptor = FetchDescriptor<NotebookDocument>(
            predicate: #Predicate { $0.id == id }
        )
        return try? modelContext.fetch(descriptor).first
    }

    // MARK: - Segments

    func loadSegmentDescriptors(documentID: UUID) -> [SegmentDescriptor] {
        guard let document = document(documentID) else { return [] }
        return document.orderedSegments.map {
            SegmentDescriptor(
                id: $0.id,
                index: $0.index,
                typedText: $0.typedText,
                typedTextStyle: $0.typedTextStyle,
                hasContent: $0.hasContent,
                dayStart: $0.dayStart
            )
        }
    }

    /// Files a page under a day. Called the first time a page takes ink.
    ///
    /// Deliberately refuses to move a page that already has a day. The date on
    /// a page is the day it was started, and a page the reader comes back to
    /// next week is still the page they started on Tuesday.
    @discardableResult
    func recordSegmentDay(segmentID: UUID, dayStart: Date) -> Bool {
        let descriptor = FetchDescriptor<NotebookSegment>(
            predicate: #Predicate { $0.id == segmentID }
        )
        guard let segment = try? modelContext.fetch(descriptor).first,
              segment.dayStart == nil else { return false }
        segment.dayStart = dayStart
        save("date page \(segment.index)")
        return true
    }

    /// Gives every page written before this build a day, so a notebook that
    /// existed before pages had dates still reads as a dated book rather than
    /// as one undated block followed by today.
    ///
    /// `updatedAt` is the only evidence available — the store never recorded
    /// when a page was *started* — so a page that was revisited is filed under
    /// the last day it was touched. That is a guess, and it is made exactly
    /// once: every page written from here on is dated by its first stroke.
    @discardableResult
    func backfillSegmentDays(documentID: UUID, timeZone: TimeZone = .current) -> Int {
        guard let document = document(documentID) else { return 0 }
        var dated = 0
        for segment in document.orderedSegments
        where segment.dayStart == nil && (segment.hasContent || !segment.typedText.isEmpty) {
            segment.dayStart = DailySummary.startOfDay(for: segment.updatedAt, timeZone: timeZone)
            dated += 1
        }
        if dated > 0 { save("backfill \(dated) page date(s)") }
        return dated
    }

    /// Appends `count` segments starting at `startingAt`.
    ///
    /// This is the only way the notebook grows. Appending is idempotent with
    /// respect to existing content: no existing segment's index, height or ink
    /// is touched, which is precisely why extension can never move the page
    /// under the user or invalidate a note's address.
    func createSegments(documentID: UUID, startingAt: Int, count: Int) -> [SegmentDescriptor] {
        guard let document = document(documentID), count > 0 else { return [] }

        let existing = Set((document.segments ?? []).map(\.index))
        var created: [SegmentDescriptor] = []

        for offset in 0..<count {
            let index = startingAt + offset
            guard !existing.contains(index) else { continue }
            let segment = NotebookSegment(index: index, document: document)
            modelContext.insert(segment)
            created.append(
                SegmentDescriptor(
                    id: segment.id,
                    index: index,
                    typedText: "",
                    typedTextStyle: .default,
                    hasContent: false
                )
            )
        }

        if !created.isEmpty {
            document.updatedAt = .now
            save("append \(created.count) segment(s)")
        }
        return created
    }

    func loadDrawingData(segmentID: UUID) -> Data? {
        let descriptor = FetchDescriptor<NotebookSegment>(
            predicate: #Predicate { $0.id == segmentID }
        )
        return (try? modelContext.fetch(descriptor).first)?.drawingData
    }

    /// Immutable, ordered content snapshots for export. Empty trailing runway
    /// segments are intentionally omitted so a new notebook does not export
    /// blank pages.
    func loadExportSegments(documentID: UUID) -> [ExportSegmentSnapshot] {
        guard let document = document(documentID) else { return [] }
        let ordered = document.orderedSegments
        guard let lastContentIndex = ordered.lastIndex(where: {
            $0.hasContent || !$0.typedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return [] }
        return ordered[...lastContentIndex].map { segment in
                ExportSegmentSnapshot(
                    id: segment.id,
                    index: segment.index,
                    drawingData: segment.drawingData,
                    typedText: segment.typedText,
                    typedTextStyle: segment.typedTextStyle,
                    hasContent: segment.hasContent
                )
            }
    }

    /// Persists ink for a batch of segments. The return value is an
    /// acknowledgement from SwiftData: the notebook engine keeps segments
    /// dirty and retries when a persistent-store save fails.
    @discardableResult
    func writeSegments(_ writes: [SegmentWrite]) -> Bool {
        guard !writes.isEmpty else { return true }
        var missingSegment = false
        var writtenCount = 0
        for write in writes {
            let id = write.id
            let descriptor = FetchDescriptor<NotebookSegment>(
                predicate: #Predicate { $0.id == id }
            )
            guard let segment = try? modelContext.fetch(descriptor).first else {
                // Never acknowledge a batch as fully persisted when a live
                // segment cannot be resolved. The engine will retain the
                // authoritative in-memory PKDrawing and retry instead of
                // silently marking potentially unsaved ink clean.
                missingSegment = true
                Log.error(Log.store, "missing notebook segment while saving \(Log.tag(id))")
                continue
            }
            if write.writesDrawing {
                segment.drawingData = write.drawingData
                segment.hasContent = write.hasContent
            } else {
                // No authoritative drawing in hand. Save the typed text and
                // keep whatever ink is already on disk — the caller has a
                // blank placeholder, not an empty page.
                segment.hasContent = write.hasContent || segment.drawingData != nil
            }
            segment.typedText = write.typedText
            segment.typedTextStyle = write.typedTextStyle
            segment.updatedAt = .now
            segment.document?.updatedAt = .now
            writtenCount += 1
        }
        let didSave = save("write \(writtenCount) segment(s)")
        return didSave && !missingSegment
    }

    // MARK: - Continue writing

    func recordLastWritingLocation(documentID: UUID, location: NotebookLocation, at date: Date) {
        guard let document = document(documentID) else { return }
        document.lastWritingLocation = location
        document.lastWritingAt = date
        document.updatedAt = date
        save("record last writing location")
    }

    func lastWritingLocation(documentID: UUID) -> NotebookLocation? {
        document(documentID)?.lastWritingLocation
    }

    func lastWritingDate(documentID: UUID) -> Date? {
        document(documentID)?.lastWritingAt
    }

    func recordLastViewedLocation(documentID: UUID, location: NotebookLocation) {
        guard let document = document(documentID) else { return }
        document.lastViewedLocation = location
        save("record last viewed location")
    }

    func lastViewedLocation(documentID: UUID) -> NotebookLocation? {
        document(documentID)?.lastViewedLocation
    }

    // MARK: - Notes

    /// Attaches recognised text to the note that owns a place on the page,
    /// creating the note if this is new writing.
    ///
    /// "Owns a place on the page" means: same segment, and vertically
    /// overlapping or immediately adjacent. That is what makes a note a
    /// *region of the notebook* rather than a file — the user never creates
    /// or names one, they just keep writing, and the writing they did in one
    /// place stays one note.
    @discardableResult
    func upsertNote(
        documentID: UUID,
        location: NotebookLocation,
        recognisedText: String,
        displayPage: Int,
        sourceKind: NoteSourceKind = .handwriting
    ) -> UUID? {
        guard let document = document(documentID) else { return nil }

        let segmentID = location.segmentID
        let descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.notebookDocumentID == documentID }
        )
        let candidates = (try? modelContext.fetch(descriptor)) ?? []

        let newRange = location.offsetY ... (location.offsetY + max(location.height, 1))

        let match = candidates.first { note in
            guard note.sourceKind == sourceKind,
                  let existing = note.location, existing.segmentID == segmentID else { return false }
            let range = existing.offsetY ... (existing.offsetY + max(existing.height, 1))
            // Overlapping, or within one ruled line of each other.
            return range.overlaps(newRange)
                || abs(range.upperBound - newRange.lowerBound) < NotebookGeometry.ruleHeight * 1.5
                || abs(newRange.upperBound - range.lowerBound) < NotebookGeometry.ruleHeight * 1.5
        }

        if let note = match {
            let contentChanged = note.recognisedText != recognisedText
            note.recognisedText = recognisedText
            note.updatedAt = .now
            note.ocrStatus = recognisedText.isEmpty ? .unavailable : .completed
            // Re-titled only when the writing itself changed. This pass runs
            // on every stroke, and re-deriving each time would both churn the
            // title and overwrite a better one the summary had supplied.
            if contentChanged {
                note.title = Self.derivedTitle(from: recognisedText, fallback: note.title)
            }
            // The segmentation pass gives us the complete *current* bounds
            // of this physical region. Keep the stable UUID, but replace the
            // address with those bounds rather than only growing an old
            // range. Otherwise erasing strokes that split one region into two
            // can leave an oversized stale anchor which makes both regions
            // match the same note on the next reconciliation pass.
            note.location = location
            note.displayPage = displayPage
            if contentChanged {
                markDailySummaryContentChanged(for: note.createdAt)
            }
            save("update note \(Log.tag(note.id))")
            return note.id
        }

        let note = Note(
            title: Self.derivedTitle(from: recognisedText, fallback: "Untitled"),
            notebookDocumentID: documentID,
            location: location,
            sourceKind: sourceKind,
            recognisedText: recognisedText,
            ocrStatus: recognisedText.isEmpty ? .unavailable : .completed,
            displayPage: displayPage
        )
        modelContext.insert(note)
        document.updatedAt = .now
        markDailySummaryContentChanged(for: note.createdAt)
        save("create note \(Log.tag(note.id))")
        return note.id
    }

    /// Removes derived notes whose source region no longer exists. Reconciliation
    /// is scoped by source kind so keyboard text and Pencil ink cannot erase one
    /// another's note identity. External Calendar/Reminders items are deliberately
    /// left alone; those were created only after explicit user confirmation.
    @discardableResult
    func reconcileNotes(
        documentID: UUID,
        segmentID: UUID,
        sourceKind: NoteSourceKind,
        keeping noteIDs: Set<UUID>
    ) -> [UUID] {
        let descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.notebookDocumentID == documentID }
        )
        let candidates = (try? modelContext.fetch(descriptor)) ?? []
        var removedTaskIDs: [UUID] = []
        var removed = false

        for note in candidates {
            guard note.sourceKind == sourceKind,
                  note.location?.segmentID == segmentID,
                  !noteIDs.contains(note.id) else { continue }
            removedTaskIDs.append(contentsOf: (note.tasks ?? []).map(\.id))
            markDailySummaryContentChanged(for: note.createdAt)
            modelContext.delete(note)
            removed = true
        }

        if removed { save("reconcile derived notes") }
        return removedTaskIDs
    }

    /// A title read out of the note's own text. Display-only: nothing in the
    /// app identifies a note by its title.
    ///
    /// The first line of a page is very often not what the page is about. A
    /// notebook opens with a datestamp, a page number, a dash, a "Notes:", or
    /// half a word the recogniser clipped — and taking any of those literally
    /// fills Recent Notes with entries called "12 Sept" and "-". So this looks
    /// for the first line that actually names something, tidies off the marks
    /// that are page furniture rather than words, and cuts at a word boundary
    /// instead of mid-syllable.
    ///
    /// It deliberately does not rewrite the reader's words. "alwaysON" stays
    /// "alwaysON"; the only change to the text itself is a capital letter at
    /// the front.
    static func derivedTitle(from text: String, fallback: String) -> String {
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { titleLine(from: String($0)) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return fallback }

        // Lines with a word in them. A title is the one piece of derived text
        // the reader sees everywhere — Recent Notes, Search, Timeline, the
        // note itself — so it is the worst place for a reading nobody wrote.
        // "client meet on saturday" read as "clntmeetonday" used to become the
        // name of the note, and there was no way to tell from any list that it
        // had happened.
        let dictionary = NoteItemExtractor.WordChecker()
        let legible = lines.filter { NoteItemExtractor.looksLikeLanguage($0, dictionary: dictionary) }

        // The first legible line that names something. Falling back to the
        // first legible line at all matters: a note whose every line is a date
        // is still better titled by that date than by "Untitled".
        guard let chosen = legible.first(where: namesSomething) ?? legible.first else {
            // Nothing on this page reads as language. The writing is still
            // here, the preview still shows it, and the note is still findable
            // by date — but it is not going to be named after a misreading.
            return fallback
        }
        return clipTitle(sentence(of: chosen))
    }

    /// The longest title worth showing on a card. Past this a title stops
    /// being a name and starts being the note.
    private static let maxTitleLength = 48

    /// One line with the marks that are page furniture taken off.
    private static func titleLine(from raw: String) -> String {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Bullets, dashes, checkboxes and quote carets, however many deep.
        let leaders = ["- [ ]", "- [x]", "[ ]", "[x]", "[]", "☐", "☑", "✓",
                       "•", "◦", "‣", "*", "–", "—", "-", "+", ">", "#"]
        var didStrip = true
        while didStrip {
            didStrip = false
            for leader in leaders where body.lowercased().hasPrefix(leader) {
                body = String(body.dropFirst(leader.count)).trimmingCharacters(in: .whitespaces)
                didStrip = true
                break
            }
        }

        // Labels that introduce the content without being any of it.
        for prefix in ["notes:", "note:", "todo:", "to do:", "to-do:", "task:",
                       "tasks:", "action:", "agenda:", "re:", "subject:"]
        where body.lowercased().hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }

        return body
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—,:;·@.…"))
    }

    /// Lines that are only page furniture — a datestamp, a page number, a
    /// clock time, a single stray letter — name nothing and make poor titles.
    private static let titleFurniture = try? NSRegularExpression(
        pattern: "^(?:page\\s*)?\\d{1,4}$"
            + "|^(?:mon|tue|tues|wed|weds|thu|thur|thurs|fri|sat|sun)(?:day)?$"
            + "|^(?:today|tonight|tomorrow|yesterday|morning|afternoon|evening|night)$"
            + "|^\\d{1,2}\\s*[:.]\\s*\\d{2}\\s*(?:am|pm)?$"
            + "|^\\d{1,2}\\s*(?:am|pm)$"
            + "|^\\d{1,2}[/.-]\\d{1,2}(?:[/.-]\\d{2,4})?$"
            + "|^\\d{1,2}(?:st|nd|rd|th)?\\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.?$"
            + "|^(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.?\\s+\\d{1,2}(?:st|nd|rd|th)?$",
        options: [.caseInsensitive]
    )

    /// Whether a line names something rather than locating the page in time.
    private static func namesSomething(_ line: String) -> Bool {
        // Two letters is the floor: "OS" is a name, "O" is a slip of the pen.
        guard line.count >= 3, line.filter(\.isLetter).count >= 2 else { return false }
        guard let titleFurniture else { return true }
        let ns = line as NSString
        return titleFurniture.firstMatch(
            in: line,
            options: [],
            range: NSRange(location: 0, length: ns.length)
        ) == nil
    }

    /// The first sentence of a line, when the reader wrote a paragraph on one
    /// line and the whole of it would be the title.
    private static func sentence(of line: String) -> String {
        guard line.count > maxTitleLength else { return line }
        let enders = CharacterSet(charactersIn: ".?!;")
        guard let end = line.unicodeScalars.firstIndex(where: { enders.contains($0) }) else {
            return line
        }
        let head = String(line[line.startIndex..<end]).trimmingCharacters(in: .whitespaces)
        // A sentence that stops after two words is an abbreviation, not an end.
        return head.count >= 12 ? head : line
    }

    /// Cuts to length at a word boundary, and gives the title a capital.
    private static func clipTitle(_ text: String) -> String {
        let capitalised = text.first.map { String($0).uppercased() + text.dropFirst() } ?? text
        guard capitalised.count > maxTitleLength else { return capitalised }

        let limit = capitalised.index(capitalised.startIndex, offsetBy: maxTitleLength)
        let head = capitalised[capitalised.startIndex..<limit]
        // Prefer the last whole word, unless that throws most of it away.
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > maxTitleLength / 2 {
            return String(head[head.startIndex..<space])
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—,:;·")) + "…"
        }
        return String(head) + "…"
    }

    func noteDescriptor(id: UUID) -> NoteSnapshot? {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == id })
        guard let note = try? modelContext.fetch(descriptor).first else { return nil }
        return NoteSnapshot(note)
    }

    func recognisedText(noteID: UUID) -> String? {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        return (try? modelContext.fetch(descriptor).first)?.recognisedText
    }

    func noteSnapshots(documentID: UUID) -> [NoteSnapshot] {
        let descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.notebookDocumentID == documentID },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        return ((try? modelContext.fetch(descriptor)) ?? []).map(NoteSnapshot.init)
    }

    // MARK: - Seeding
    //
    // Used once, on a first launch, by `SeedData`. Kept in the store rather
    // than in the seed file so that all writes still go through one actor.

    struct SeedTask: Sendable {
        let text: String
        let priority: TaskPriority
        let isDone: Bool
        let dueDate: Date?
    }

    struct SeedEvent: Sendable {
        let title: String
        let startDate: Date
        let durationMinutes: Int
        let isInCalendar: Bool
    }

    struct SeedNote: Sendable {
        let title: String
        let recognisedText: String
        let summary: String
        let location: NotebookLocation
        let displayPage: Int
        let createdAt: Date
        let people: [String]
        let projects: [String]
        let topics: [String]
        let importantPoints: [String]
        let tasks: [SeedTask]
        let events: [SeedEvent]
    }

    /// True when this notebook has never held a note.
    func isEmptyNotebook(documentID: UUID) -> Bool {
        var descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.notebookDocumentID == documentID }
        )
        descriptor.fetchLimit = 1
        return ((try? modelContext.fetch(descriptor)) ?? []).isEmpty
    }

    /// Grows the notebook so that every index up to and including
    /// `upToIndex` exists, and returns the whole segment list.
    ///
    /// Appending only. Existing segments keep their id, index and ink.
    @discardableResult
    func ensureSegments(documentID: UUID, upToIndex: Int) -> [SegmentDescriptor] {
        guard let document = document(documentID) else { return [] }

        let existing = Set((document.segments ?? []).map(\.index))
        var created = false

        for index in 0...max(upToIndex, 0) where !existing.contains(index) {
            modelContext.insert(NotebookSegment(index: index, document: document))
            created = true
        }
        if created {
            document.updatedAt = .now
            save("ensure segments up to \(upToIndex)")
        }
        return loadSegmentDescriptors(documentID: documentID)
    }

    /// Inserts seeded notes with their derived items already attached.
    ///
    /// `aiStatus` is `.completed` because these notes arrive with a summary:
    /// marking them `.idle` would make the app re-analyse them on first
    /// launch, sending traffic nobody asked for.
    func insertSeedNotes(documentID: UUID, notes: [SeedNote]) {
        guard let document = document(documentID) else { return }

        for seed in notes {
            let note = Note(
                title: seed.title,
                createdAt: seed.createdAt,
                updatedAt: seed.createdAt,
                notebookDocumentID: documentID,
                location: seed.location,
                recognisedText: seed.recognisedText,
                summary: seed.summary,
                ocrStatus: .completed,
                aiStatus: .completed,
                displayPage: seed.displayPage,
                people: seed.people,
                projects: seed.projects,
                topics: seed.topics,
                importantPoints: seed.importantPoints
            )
            note.lastAnalyzedAt = seed.createdAt
            note.lastAnalyzedTextHash = NoteAnalysis.hash(seed.recognisedText)
            modelContext.insert(note)

            for task in seed.tasks {
                let model = NoteTask(
                    text: task.text,
                    priority: task.priority,
                    isDone: task.isDone,
                    dueDate: task.dueDate,
                    createdAt: seed.createdAt,
                    note: note
                )
                modelContext.insert(model)
            }

            for event in seed.events {
                let model = NoteEvent(
                    title: event.title,
                    startDate: event.startDate,
                    durationMinutes: event.durationMinutes,
                    isInCalendar: event.isInCalendar,
                    createdAt: seed.createdAt,
                    note: note
                )
                modelContext.insert(model)

                // A date that is not yet on the calendar is exactly what the
                // margin glyph and the Home sync card exist to surface.
                if !event.isInCalendar {
                    addDetectionIfNeeded(
                        kind: .event,
                        title: event.title,
                        subtitle: event.startDate.formatted(
                            .dateTime.weekday(.wide).day().month(.wide).hour().minute()
                        ),
                        location: seed.location,
                        noteID: note.id,
                        relatedEventID: model.id
                    )
                }
            }
        }

        document.updatedAt = .now
        save("seed \(notes.count) notes")
    }

    // MARK: - Intelligence results

    /// Applies an analysis result. Everything here is *derived* data: it is
    /// written alongside the handwriting and never replaces it.
    @discardableResult
    func applyAnalysis(_ result: NoteAnalysis, to noteID: UUID) -> Bool {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return false }

        // The response must belong to the exact text revision still stored on
        // the note. This check and the write happen on one model actor, so an
        // edit cannot slip between a client-side freshness check and commit.
        guard NoteAnalysis.hash(note.recognisedText) == result.sourceTextHash else { return false }

        note.summary = result.summary
        note.people = result.people
        note.projects = result.projects
        note.topics = result.topics
        note.importantPoints = result.importantPoints
        note.aiStatus = .completed
        note.lastAnalyzedAt = .now
        note.lastAnalyzedTextHash = result.sourceTextHash
        note.updatedAt = .now
        if let title = Self.acceptableIntelligentTitle(result.title) {
            note.title = title
        }

        // Tasks — matched on text so re-analysis does not duplicate them or
        // undo user state. Suggestions that disappear from a newer analysis
        // are removed unless the user has explicitly created/completed them or
        // confirmed them into Reminders.
        var incomingTaskIDs = Set<UUID>()
        for incoming in result.tasks {
            if let existing = (note.tasks ?? []).first(where: {
                $0.text.caseInsensitiveCompare(incoming.text) == .orderedSame
            }) {
                incomingTaskIDs.insert(existing.id)
                existing.priority = incoming.priority
                if !existing.isInReminders { existing.dueDate = incoming.dueDate }
            } else {
                let task = NoteTask(
                    text: incoming.text,
                    priority: incoming.priority,
                    dueDate: incoming.dueDate,
                    note: note
                )
                modelContext.insert(task)
                incomingTaskIDs.insert(task.id)
            }
        }

        for task in note.tasks ?? [] {
            guard !incomingTaskIDs.contains(task.id) else { continue }
            guard !task.isUserCreated, !task.isInReminders, !task.isDone else { continue }
            deleteDetections(relatedTaskID: task.id)
            modelContext.delete(task)
        }

        // Events are matched by title + start. Unconfirmed suggestions that no
        // longer exist in the source text are removed; Calendar-confirmed
        // events are retained because that external action belonged to the
        // user, not to the analysis cache.
        var incomingEventIDs = Set<UUID>()
        for incoming in result.events {
            if let existing = (note.events ?? []).first(where: {
                $0.title.caseInsensitiveCompare(incoming.title) == .orderedSame
                    && abs($0.startDate.timeIntervalSince(incoming.startDate)) < 60
            }) {
                incomingEventIDs.insert(existing.id)
                if !existing.isInCalendar {
                    existing.durationMinutes = incoming.durationMinutes
                    existing.isAllDay = incoming.isAllDay
                    existing.location = incoming.location
                    existing.notes = incoming.notes
                }
            } else {
                let event = NoteEvent(
                    title: incoming.title,
                    startDate: incoming.startDate,
                    durationMinutes: incoming.durationMinutes,
                    isAllDay: incoming.isAllDay,
                    location: incoming.location,
                    notes: incoming.notes,
                    note: note
                )
                modelContext.insert(event)
                incomingEventIDs.insert(event.id)
            }
        }

        for event in note.events ?? [] {
            guard !incomingEventIDs.contains(event.id), !event.isInCalendar, !event.isDismissed else { continue }
            deleteDetections(relatedEventID: event.id)
            modelContext.delete(event)
        }

        // Margin glyphs for anything actionable, placed at the note's anchor.
        if let location = note.location {
            for task in (note.tasks ?? []) where !task.isDone && !task.isInReminders {
                addDetectionIfNeeded(
                    kind: task.dueDate == nil ? .task : .reminder,
                    title: task.text,
                    subtitle: task.dueDate.map { "Looks like a task · \(Self.relative($0))" } ?? "Looks like a task",
                    location: location,
                    noteID: note.id,
                    relatedTaskID: task.id
                )
            }
            for event in (note.events ?? []) where !event.isInCalendar && !event.isDismissed {
                addDetectionIfNeeded(
                    kind: .event,
                    title: event.title,
                    subtitle: "\(Self.long(event.startDate)) · found on this page",
                    location: location,
                    noteID: note.id,
                    relatedEventID: event.id
                )
            }
        }

        save("apply analysis to \(Log.tag(noteID))")
        return true
    }

    func markAnalysisFailed(noteID: UUID) {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return }
        note.aiStatus = .failed
        save("mark analysis failed")
    }

    /// Compatibility for the frozen Note Detail retry control. Current builds
    /// no longer restart per-note cloud analysis; this only clears a legacy
    /// failed state so the obsolete notice does not remain stuck forever.
    func resetLegacyAnalysisFailure(noteID: UUID) {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return }
        guard note.aiStatus == .failed else { return }
        note.aiStatus = .idle
        save("clear legacy analysis failure")
    }

    func markAnalysisStarted(noteID: UUID) {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return }
        note.aiStatus = .analyzing
        save("mark analysis started")
    }

    func markAnalysisQueued(noteID: UUID) {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return }
        note.aiStatus = .queued
        save("mark analysis queued")
    }

    /// Whether this note's text has changed since the last successful analysis.
    /// Prevents asking the backend the same question twice.
    func needsAnalysis(noteID: UUID) -> Bool {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return false }
        guard !note.recognisedText.isEmpty else { return false }
        guard let previous = note.lastAnalyzedTextHash else { return true }
        return previous != NoteAnalysis.hash(note.recognisedText)
    }

    // MARK: - Daily Summary

    /// Purely local revision tracking. Writing/OCR calls this whenever meaningful
    /// recognized text changes; it never performs network work.
    private func markDailySummaryContentChanged(
        for date: Date,
        timeZone: TimeZone = .current
    ) {
        let key = DailySummary.dateKey(for: date, timeZone: timeZone)
        let descriptor = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.dateKey == key }
        )

        let record: DailySummary
        if let existing = try? modelContext.fetch(descriptor).first {
            record = existing
        } else {
            record = DailySummary(
                dateStart: DailySummary.startOfDay(for: date, timeZone: timeZone),
                dateKey: key,
                timeZoneIdentifier: timeZone.identifier,
                contentRevision: 0,
                summaryRevision: 0,
                state: .pending,
                isStale: true
            )
            modelContext.insert(record)
        }

        record.contentRevision += 1
        record.timeZoneIdentifier = timeZone.identifier
        record.lastContentChangeAt = .now
        record.isStale = true
        record.state = record.generatedAt == nil ? .pending : .stale
    }

    /// Everything the summary coordinator needs to decide whether today is
    /// worth sending, without reaching a model object across the actor.
    struct DailySummaryProgress: Sendable {
        let dateKey: String
        let state: DailySummaryState
        let contentRevision: Int
        let summaryRevision: Int
        let lastContentChangeAt: Date?
        let generatedAt: Date?
        let generationCount: Int

        /// True when the day holds writing that has never been summarised, or
        /// has changed since the summary that exists.
        var hasUnsummarisedContent: Bool { contentRevision > summaryRevision }
    }

    func dailySummaryProgress(for date: Date, timeZone: TimeZone = .current) -> DailySummaryProgress? {
        let key = DailySummary.dateKey(for: date, timeZone: timeZone)
        let descriptor = FetchDescriptor<DailySummary>(predicate: #Predicate { $0.dateKey == key })
        guard let record = try? modelContext.fetch(descriptor).first else { return nil }
        return DailySummaryProgress(
            dateKey: record.dateKey,
            state: record.state,
            contentRevision: record.contentRevision,
            summaryRevision: record.summaryRevision,
            lastContentChangeAt: record.lastContentChangeAt,
            generatedAt: record.generatedAt,
            generationCount: record.generationCount
        )
    }

    /// Builds ONE deterministic request containing all meaningful notes whose
    /// latest content belongs to the requested local calendar day. Returns nil
    /// when there is no content or the exact content hash is already summarized.
    /// `force` is the reader asking for it themselves. It skips only the
    /// failure back-off — a person pressing a button is not a retry loop —
    /// and nothing else: an already-current day still returns nil, because
    /// asking the model the same question twice is waste, not service.
    func dailySummaryRequest(
        for date: Date,
        timeZone: TimeZone = .current,
        force: Bool = false
    ) -> DailySummaryRequest? {
        let start = DailySummary.startOfDay(for: date, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        let key = DailySummary.dateKey(for: start, timeZone: timeZone)

        let descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.createdAt >= start && $0.createdAt < end },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        let notes = ((try? modelContext.fetch(descriptor)) ?? []).compactMap { note -> DailySummaryRequest.NoteInput? in
            let text = note.recognisedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return DailySummaryRequest.NoteInput(
                noteID: note.id,
                timestamp: note.createdAt,
                text: text
            )
        }

        guard !notes.isEmpty else {
            let summaryDescriptor = FetchDescriptor<DailySummary>(
                predicate: #Predicate { $0.dateKey == key }
            )
            if let existing = try? modelContext.fetch(summaryDescriptor).first {
                modelContext.delete(existing)
                save("remove empty Daily Summary")
            }
            return nil
        }

        let summaryDescriptor = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.dateKey == key }
        )
        let record: DailySummary
        if let existing = try? modelContext.fetch(summaryDescriptor).first {
            record = existing
        } else {
            record = DailySummary(
                dateStart: start,
                dateKey: key,
                timeZoneIdentifier: timeZone.identifier,
                contentRevision: 1
            )
            modelContext.insert(record)
        }

        if record.contentRevision <= 0 { record.contentRevision = 1 }
        record.dateStart = start
        record.timeZoneIdentifier = timeZone.identifier

        // A failed cloud refresh is retried only at a later opportunity. This
        // prevents foreground/network churn from becoming an implicit retry
        // loop while still allowing the notebook itself to remain fully usable.
        if !force, record.state == .failed, let failedAt = record.lastFailureAt {
            let exponent = min(max(record.retryCount - 1, 0), 4)
            let retryDelay = min(6 * 60 * 60, 15 * 60 * (1 << exponent))
            if Date.now.timeIntervalSince(failedAt) < TimeInterval(retryDelay) {
                return nil
            }
        }

        var request = DailySummaryRequest(
            date: key,
            timeZone: timeZone,
            contentRevision: record.contentRevision,
            notes: notes
        )

        if let previousHash = record.sourceContentHash,
           previousHash != request.contentHash,
           record.contentRevision <= record.summaryRevision {
            record.contentRevision = record.summaryRevision + 1
            request = DailySummaryRequest(
                date: key,
                timeZone: timeZone,
                contentRevision: record.contentRevision,
                notes: notes
            )
        }

        if record.sourceContentHash == request.contentHash,
           record.generatedAt != nil,
           !(record.summary ?? "").isEmpty {
            record.summaryRevision = record.contentRevision
            record.state = .current
            record.isStale = false
            record.retryCount = 0
            save("Daily Summary already current")
            return nil
        }

        record.isStale = true
        if record.state != .generating {
            record.state = record.generatedAt == nil ? .pending : .stale
        }
        save("prepare Daily Summary")
        return request
    }

    /// What comes back when the reader asks for today's summary themselves.
    ///
    /// `dailySummaryRequest` returns nil for two completely different reasons
    /// — nothing written, or nothing changed — and a button has to be able to
    /// say which. The scheduled path does not care, so it keeps using the
    /// simpler call.
    enum DailySummaryDemand: Sendable {
        case ready(DailySummaryRequest)
        case alreadyCurrent
        case nothingWritten
    }

    func dailySummaryDemand(
        for date: Date,
        timeZone: TimeZone = .current
    ) -> DailySummaryDemand {
        if let request = dailySummaryRequest(for: date, timeZone: timeZone, force: true) {
            return .ready(request)
        }
        return hasSummarisableNotes(on: date, timeZone: timeZone) ? .alreadyCurrent : .nothingWritten
    }

    /// Whether the day holds any writing worth summarising at all.
    private func hasSummarisableNotes(on date: Date, timeZone: TimeZone) -> Bool {
        let start = DailySummary.startOfDay(for: date, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return false }
        let descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.createdAt >= start && $0.createdAt < end }
        )
        let notes = (try? modelContext.fetch(descriptor)) ?? []
        return notes.contains {
            !$0.recognisedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func markDailySummaryGenerating(_ request: DailySummaryRequest) {
        let key = request.date
        let descriptor = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.dateKey == key }
        )
        guard let record = try? modelContext.fetch(descriptor).first else { return }
        record.state = .generating
        record.isStale = true
        record.generationCount += 1
        save("mark Daily Summary generating")
    }

    /// Names and terms the reader uses, for the recogniser's `customWords`.
    ///
    /// Only from clean sources: people and projects the Daily Summary named,
    /// and words the reader *typed*. Never from handwriting readings — those
    /// contain misreads ("Praduction"), and feeding them back would teach the
    /// recogniser its own mistakes. Most frequent first, capped.
    func recognitionVocabulary(limit: Int = 200) -> [String] {
        var counts: [String: Int] = [:]
        func add(_ word: String) {
            let trimmed = word.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            guard trimmed.count >= 2, trimmed.count <= 40 else { return }
            counts[trimmed, default: 0] += 1
        }
        let notes = (try? modelContext.fetch(FetchDescriptor<Note>())) ?? []
        for note in notes {
            note.people.forEach(add)
            note.projects.forEach(add)
            if note.sourceKind == .typed {
                note.recognisedText
                    .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
                    .map(String.init)
                    .filter { ($0.first?.isUppercase ?? false) && $0.count >= 3 }
                    .forEach(add)
            }
        }
        let summaries = (try? modelContext.fetch(FetchDescriptor<DailySummary>())) ?? []
        for summary in summaries {
            summary.people.forEach(add)
            summary.projects.forEach(add)
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map(\.key)
    }

    /// A request that was cancelled or interrupted is not a failure: nothing
    /// went wrong with the summary, the work simply stopped. The day goes back
    /// to waiting for one, with no failure back-off and no banner.
    func markDailySummaryInterrupted(_ request: DailySummaryRequest) {
        let key = request.date
        let descriptor = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.dateKey == key }
        )
        guard let record = try? modelContext.fetch(descriptor).first,
              record.state == .generating else { return }
        record.state = record.generatedAt == nil ? .pending : .stale
        record.isStale = true
        save("mark Daily Summary interrupted")
    }

    func markDailySummaryFailed(_ request: DailySummaryRequest) {
        let key = request.date
        let descriptor = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.dateKey == key }
        )
        guard let record = try? modelContext.fetch(descriptor).first else { return }
        record.state = .failed
        record.isStale = true
        record.lastFailureAt = .now
        record.retryCount += 1
        save("mark Daily Summary failed")
    }

    /// Commits a successful response only when it still belongs to the exact
    /// local content hash. A note edited in flight makes the response stale and
    /// leaves the previous valid summary untouched.
    @discardableResult
    func applyDailySummary(
        _ result: DailySummaryResult,
        timeZone: TimeZone = .current
    ) -> Bool {
        let key = result.date
        let summaryDescriptor = FetchDescriptor<DailySummary>(
            predicate: #Predicate { $0.dateKey == key }
        )
        guard let record = try? modelContext.fetch(summaryDescriptor).first else { return false }

        guard let current = dailySummaryRequest(for: record.dateStart, timeZone: timeZone) else {
            // If `dailySummaryRequest` returned nil because content is already
            // current, no write is necessary. Otherwise there is no source day.
            return record.sourceContentHash == result.sourceContentHash
        }
        guard current.contentHash == result.sourceContentHash else {
            record.state = record.generatedAt == nil ? .pending : .stale
            record.isStale = true
            save("discard stale Daily Summary response")
            return false
        }

        record.summary = result.summary
        record.keyPoints = result.keyPoints
        record.tasks = result.tasks
        record.events = result.events
        record.people = result.people
        record.projects = result.projects
        record.topics = result.topics
        record.importantPoints = result.importantPoints
        record.reflection = result.reflection
        record.sourceContentHash = result.sourceContentHash
        record.summaryRevision = record.contentRevision
        record.generatedAt = .now
        record.lastFailureAt = nil
        record.retryCount = 0
        record.state = .current
        record.isStale = false

        applyDailySummaryActionItems(result)
        save("apply Daily Summary")
        return true
    }

    /// Keeps existing Tasks/Dates UI working without returning to per-note AI:
    /// tasks/events extracted by the single Daily Summary operation are attached
    /// to their source note when Gemini supplies a valid source_note_id.
    private func applyDailySummaryActionItems(_ result: DailySummaryResult) {
        let allNotes = (try? modelContext.fetch(FetchDescriptor<Note>())) ?? []
        let notesByID = Dictionary(uniqueKeysWithValues: allNotes.map { ($0.id, $0) })

        // Titles.
        //
        // The first line of the writing is a fair guess at what a note is
        // called and often a poor one — it is whatever the reader's pen
        // happened to start with. The day's summary has read the whole note
        // and can name it, so when it offers a name for a note it was
        // actually given, that name wins.
        for title in result.noteTitles {
            guard result.sourceNoteIDs.contains(title.noteID),
                  let note = notesByID[title.noteID],
                  let accepted = Self.acceptableIntelligentTitle(title.title) else { continue }
            guard note.title != accepted else { continue }
            note.title = accepted
        }

        // The notes this summary was actually built from, in writing order.
        let dayNotes = result.sourceNoteIDs
            .compactMap { notesByID[$0] }
            .sorted { $0.createdAt < $1.createdAt }

        var incomingTaskKeys = Set<String>()
        for task in result.tasks {
            // Never an action the reader did not write. A paraphrase shares
            // words with the writing; an invention does not.
            guard Self.isGrounded(task.text, in: dayNotes) else { continue }
            guard let note = Self.attribute(
                task.text,
                declared: task.sourceNoteID,
                among: dayNotes
            ) else { continue }
            let sourceID = note.id
            let key = "\(sourceID.uuidString):\(task.text.lowercased())"
            incomingTaskKeys.insert(key)

            let model: NoteTask
            if let existing = (note.tasks ?? []).first(where: {
                $0.text.caseInsensitiveCompare(task.text) == .orderedSame
            }) {
                model = existing
                model.priority = task.priority
                if !model.isInReminders { model.dueDate = task.dueDate }
            } else if let local = (note.tasks ?? []).first(where: {
                $0.isLocallyExtracted
                    && !$0.isUserCreated
                    && !$0.isInReminders
                    && !$0.isDone
                    && Self.describesTheSameThing($0.text, task.text)
            }) {
                // Same task, better words. The model reliably turns
                // "call proya" into "Call Priya"; it is the on-device pass
                // that reliably turned "tom orrow" back into a due date, so
                // a date the model did not find is kept rather than cleared.
                model = local
                model.text = task.text
                model.priority = task.priority
                if let incoming = task.dueDate { model.dueDate = incoming }
            } else {
                model = NoteTask(
                    text: task.text,
                    priority: task.priority,
                    dueDate: task.dueDate,
                    note: note
                )
                modelContext.insert(model)
            }

            if let location = note.location, !model.isDone, !model.isInReminders {
                addDetectionIfNeeded(
                    kind: task.dueDate == nil ? .task : .reminder,
                    title: task.text,
                    subtitle: task.dueDate.map { "Looks like a task · \(Self.relative($0))" } ?? "Looks like a task",
                    location: location,
                    noteID: note.id,
                    relatedTaskID: model.id
                )
            }
        }

        for sourceID in result.sourceNoteIDs {
            guard let note = notesByID[sourceID] else { continue }
            for task in note.tasks ?? [] {
                let key = "\(sourceID.uuidString):\(task.text.lowercased())"
                guard !incomingTaskKeys.contains(key),
                      !task.isLocallyExtracted,
                      !task.isUserCreated,
                      !task.isInReminders,
                      !task.isDone else { continue }
                deleteDetections(relatedTaskID: task.id)
                modelContext.delete(task)
            }
        }

        var incomingEventKeys = Set<String>()
        for event in result.events {
            guard Self.isGrounded(event.title, in: dayNotes) else { continue }
            guard let note = Self.attribute(
                event.title,
                declared: event.sourceNoteID,
                among: dayNotes
            ) else { continue }
            let sourceID = note.id
            let minute = Int(event.startDate.timeIntervalSince1970 / 60)
            let key = "\(sourceID.uuidString):\(event.title.lowercased()):\(minute)"
            incomingEventKeys.insert(key)

            let model: NoteEvent
            if let existing = (note.events ?? []).first(where: {
                $0.title.caseInsensitiveCompare(event.title) == .orderedSame
                    && abs($0.startDate.timeIntervalSince(event.startDate)) < 60
            }) {
                model = existing
                if !model.isInCalendar {
                    model.durationMinutes = event.durationMinutes
                    model.isAllDay = event.isAllDay
                    model.location = event.location
                    model.notes = event.notes
                }
            } else if let local = (note.events ?? []).first(where: {
                // The same appointment, read twice.
                //
                // On-device reading gets the *time* right from imperfect
                // recognition — it repairs the date words itself — and gets
                // the title wrong, because "meetwith nad" is what the page
                // says. The model gets the title right and is worse at a
                // mangled date. Matching on the instant rather than the words
                // lets each contribute what it is good at, instead of the
                // reader seeing "Meetwith nad" and "Meet with Nad" an hour
                // apart in the same list.
                $0.isLocallyExtracted
                    && !$0.isInCalendar
                    && abs($0.startDate.timeIntervalSince(event.startDate)) < 300
            }) {
                model = local
                model.title = event.title
                model.durationMinutes = event.durationMinutes
                model.isAllDay = event.isAllDay
                model.location = event.location ?? model.location
                model.notes = event.notes ?? model.notes
            } else {
                model = NoteEvent(
                    title: event.title,
                    startDate: event.startDate,
                    durationMinutes: event.durationMinutes,
                    isAllDay: event.isAllDay,
                    location: event.location,
                    notes: event.notes,
                    note: note
                )
                modelContext.insert(model)
            }

            if let location = note.location, !model.isInCalendar {
                addDetectionIfNeeded(
                    kind: .event,
                    title: model.title,
                    subtitle: "\(Self.long(model.startDate)) · found on this page",
                    location: location,
                    noteID: note.id,
                    relatedEventID: model.id
                )
            }
        }

        for sourceID in result.sourceNoteIDs {
            guard let note = notesByID[sourceID] else { continue }
            for event in note.events ?? [] {
                let minute = Int(event.startDate.timeIntervalSince1970 / 60)
                let key = "\(sourceID.uuidString):\(event.title.lowercased()):\(minute)"
                guard !incomingEventKeys.contains(key),
                      !event.isLocallyExtracted,
                      !event.isInCalendar,
                      !event.isDismissed else { continue }
                deleteDetections(relatedEventID: event.id)
                modelContext.delete(event)
            }
        }
    }


    // MARK: - Local extraction

    /// Applies Memora's own on-device reading of one note's text.
    ///
    /// This is the pass that makes the notebook useful the moment something is
    /// written rather than at the end of the day: it runs on the recognition
    /// pass, needs no network, and it is the only reason a line the reader
    /// wrote a second ago can already be in Today's Tasks and in the "not on
    /// your calendar yet" card.
    ///
    /// Everything here is derived from the note's current text and recomputed
    /// on every pass, so it is idempotent by construction:
    ///
    ///   * an item whose text still appears is updated, never duplicated
    ///   * an item the writing no longer names is withdrawn — unless the user
    ///     has taken it somewhere of their own (done, Reminders, Calendar, or
    ///     deliberately kept as a task), because that action was theirs
    ///   * items that came from the Daily Summary are left completely alone
    ///
    /// The margin glyph is per *line*, not per item: a line that is both
    /// something to do and something at a time gets the event glyph, whose
    /// sheet already offers "Add as a task", instead of two chips stacked on
    /// the same ruled line.
    @discardableResult
    func applyLocalExtraction(_ extraction: NoteItemExtractor.Result, to noteID: UUID) -> Bool {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return false }
        let location = note.location

        // MARK: Tasks

        var keptTaskIDs: Set<UUID> = []
        for incoming in extraction.tasks {
            let model: NoteTask
            if let existing = (note.tasks ?? []).first(where: {
                $0.text.caseInsensitiveCompare(incoming.text) == .orderedSame
            }) {
                model = existing
                model.priority = incoming.priority
                // A due date the user has already turned into a reminder or a
                // calendar entry is theirs; re-reading the same sentence must
                // not move it.
                if !model.isInReminders, !model.isInCalendar {
                    model.dueDate = incoming.dueDate
                    model.dueHasTime = incoming.dueHasTime
                }
            } else {
                model = NoteTask(
                    text: incoming.text,
                    priority: incoming.priority,
                    dueDate: incoming.dueDate,
                    dueHasTime: incoming.dueHasTime,
                    isLocallyExtracted: true,
                    referentTitle: incoming.referentTitle,
                    note: note
                )
                modelContext.insert(model)
            }
            // The note's own text still says this, whoever first created it.
            model.isLocallyExtracted = true
            model.referentTitle = incoming.referentTitle
            keptTaskIDs.insert(model.id)

            if let location, !incoming.mirrorsEvent, !model.isDone,
               !model.isInReminders, !model.isInCalendar {
                addDetectionIfNeeded(
                    kind: incoming.dueDate == nil ? .task : .reminder,
                    title: model.text,
                    subtitle: Self.taskDetectionSubtitle(for: model),
                    location: location,
                    noteID: note.id,
                    relatedTaskID: model.id
                )
            }
        }

        for task in note.tasks ?? [] {
            guard !keptTaskIDs.contains(task.id) else { continue }
            guard task.isLocallyExtracted,
                  !task.isUserCreated,
                  !task.isInReminders,
                  !task.isInCalendar,
                  !task.isDone else { continue }
            deleteDetections(relatedTaskID: task.id)
            modelContext.delete(task)
        }

        // MARK: Events

        var keptEventIDs: Set<UUID> = []
        for incoming in extraction.events {
            let model: NoteEvent
            if let existing = (note.events ?? []).first(where: {
                $0.title.caseInsensitiveCompare(incoming.title) == .orderedSame
                    && abs($0.startDate.timeIntervalSince(incoming.startDate)) < 60
            }) {
                model = existing
                if !model.isInCalendar {
                    model.durationMinutes = incoming.durationMinutes
                    model.isAllDay = incoming.isAllDay
                }
            } else {
                model = NoteEvent(
                    title: incoming.title,
                    startDate: incoming.startDate,
                    durationMinutes: incoming.durationMinutes,
                    isAllDay: incoming.isAllDay,
                    isLocallyExtracted: true,
                    note: note
                )
                modelContext.insert(model)
            }
            model.isLocallyExtracted = true
            keptEventIDs.insert(model.id)

            if let location, !model.isInCalendar {
                addDetectionIfNeeded(
                    kind: .event,
                    title: model.title,
                    subtitle: "\(Self.long(model.startDate)) · found on this page",
                    location: location,
                    noteID: note.id,
                    relatedEventID: model.id
                )
            }
        }

        for event in note.events ?? [] {
            guard !keptEventIDs.contains(event.id) else { continue }
            guard event.isLocallyExtracted, !event.isInCalendar, !event.isDismissed else { continue }
            deleteDetections(relatedEventID: event.id)
            modelContext.delete(event)
        }

        // Derived items are not the reader's writing, so this deliberately
        // does not touch `updatedAt`: reading a line must never reorder
        // Recent Notes.
        note.lastExtractedTextHash = Self.extractionStamp(for: note.recognisedText)

        guard modelContext.hasChanges else { return true }
        return save("apply local extraction to \(Log.tag(noteID))")
    }

    /// Notes whose current text has never been read by the on-device
    /// extractor — a notebook written by an earlier build, or seeded.
    ///
    /// The hash is the honest test. Re-reading everything on every launch
    /// would be both wasteful and a way to resurrect suggestions the reader
    /// has already dismissed, so each revision of a note's text is read once.
    func notesAwaitingLocalExtraction(documentID: UUID, limit: Int = 200) -> [NoteSnapshot] {
        var descriptor = FetchDescriptor<Note>(
            predicate: #Predicate { $0.notebookDocumentID == documentID },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        let notes = (try? modelContext.fetch(descriptor)) ?? []
        return notes
            .filter { note in
                guard !note.recognisedText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .isEmpty
                else { return false }
                return note.lastExtractedTextHash != Self.extractionStamp(for: note.recognisedText)
            }
            .map(NoteSnapshot.init)
    }

    /// What a note's text was last read as, and by which version of the
    /// reader.
    ///
    /// Carrying the version is what lets a fixed extractor look again at
    /// writing that has not changed. Without it the hash matches, the note is
    /// considered done, and a task the old reader dated to the wrong day
    /// stays wrong for as long as the note exists.
    static func extractionStamp(for text: String) -> String {
        "v\(NoteItemExtractor.version):\(NoteAnalysis.hash(text))"
    }

    /// Overwrites a note's extraction stamp. Tests only: it is how a notebook
    /// left behind by an earlier reader is set up.
    func stampExtraction(noteID: UUID, stamp: String) {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(descriptor).first else { return }
        note.lastExtractedTextHash = stamp
        save("stamp extraction for \(Log.tag(noteID))")
    }

    /// Which note a summarised task or date came from.
    ///
    /// The model is asked to say outright, and usually does. When it does not
    /// — or names a note that was not in the request — the item used to be
    /// discarded in silence. That is the worst possible outcome: the summary
    /// tells the reader they have a meeting on Thursday, and there is no Add
    /// to Calendar button anywhere in the app, because the one record that
    /// would have carried it was thrown away.
    ///
    /// So the declared note is preferred, then the only note there is, then
    /// the note whose own writing shares the most words with the item. A
    /// reasonable guess is offerable and correctable; nothing is neither.
    static func attribute(_ text: String, declared: UUID?, among dayNotes: [Note]) -> Note? {
        if let declared, let note = dayNotes.first(where: { $0.id == declared }) { return note }
        guard !dayNotes.isEmpty else { return nil }
        if dayNotes.count == 1 { return dayNotes[0] }

        let wanted = matchableWords(text)
        guard !wanted.isEmpty else { return nil }

        var best: (note: Note, score: Int)?
        for note in dayNotes {
            let score = wanted.intersection(matchableWords(note.recognisedText)).count
            guard score > 0, score > (best?.score ?? 0) else { continue }
            best = (note, score)
        }
        // Nothing in the day's writing resembles it. Rather than lose it, it
        // goes to the note the reader wrote first — every item stays reachable.
        return best?.note ?? dayNotes[0]
    }

    /// Words that say nothing about *what* an item is, so they cannot make
    /// an invented item look like the reader's.
    private static let groundingStopWords: Set<String> = [
        "the", "and", "for", "with", "about", "from", "into", "this", "that",
        "then", "than", "them", "they", "your", "you", "our", "are", "was",
        "were", "will", "have", "has", "had", "not", "but", "all", "any",
        "can", "get", "got", "let", "make", "need", "needs", "should", "must",
        "today", "tomorrow", "tonight", "week", "next", "before", "after",
        "call", "send", "meet", "meeting", "task", "todo", "remind", "reminder"
    ]

    /// True when an item the summary proposes shares at least one meaningful
    /// word with what the reader actually wrote that day.
    ///
    /// The model is told not to invent actions and usually does not; this is
    /// the check that does not depend on it obeying. Paraphrases pass ("Go
    /// through the supplier invoices" for "spoke to the auditors about the
    /// supplier invoices"); an invention does not ("Book flights to Paris").
    static func isGrounded(_ text: String, in dayNotes: [Note]) -> Bool {
        let wanted = matchableWords(text).subtracting(groundingStopWords)
        guard !wanted.isEmpty else { return false }
        let written = dayNotes.reduce(into: Set<String>()) {
            $0.formUnion(matchableWords($1.recognisedText).subtracting(groundingStopWords))
        }
        return !wanted.isDisjoint(with: written)
    }

    /// Words long enough to mean something when matching an item to a note.
    static func matchableWords(_ text: String) -> Set<String> {
        Set(
            text.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
                .filter { $0.count > 2 }
        )
    }

    /// What the margin glyph says under a detected task.
    ///
    /// A task whose time came from the line above it has to say so. "Looks
    /// like a task · tomorrow 12:00" beside the words "remind me of that"
    /// looks like the notebook inventing a time; naming what it was pointing
    /// at is the difference between a guess and a reading.
    static func taskDetectionSubtitle(for task: NoteTask) -> String {
        guard let due = task.dueDate else { return "Looks like a task" }
        guard let referent = task.referentTitle else {
            return "Looks like a task · \(Self.relative(due))"
        }
        // When the line said nothing but "remind me of that", the task has
        // already been given the name of the thing it meant, and repeating it
        // here would just say the same words twice.
        if task.text.caseInsensitiveCompare(referent) == .orderedSame {
            return "A reminder you wrote · \(Self.relative(due))"
        }
        return "For \(referent) · \(Self.relative(due))"
    }

    /// A title from intelligence, or nil when what came back is not worth
    /// putting on the card.
    ///
    /// The guard matters because a bad title is more visible than a bad
    /// summary: it is the one line the reader sees in Recent Notes without
    /// opening anything. A blank, a single character, or a model that has
    /// answered with the whole note instead of a name for it all fall back to
    /// the title read from the writing.
    static func acceptableIntelligentTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—,:;·\"'"))
        guard trimmed.count >= 3, trimmed.count <= 72 else { return nil }
        guard trimmed.filter(\.isLetter).count >= 2 else { return nil }
        // "Untitled" and friends are the model declining, politely.
        let lowered = trimmed.lowercased()
        guard lowered != "untitled", lowered != "note", lowered != "notes" else { return nil }
        return trimmed.first.map { String($0).uppercased() + trimmed.dropFirst() } ?? trimmed
    }

    /// Whether two task texts are the same task written two ways.
    ///
    /// Strict on purpose: merging two genuinely different tasks loses one of
    /// them, which is worse than showing a near-duplicate the reader can
    /// delete. Requires three quarters of the characters to agree.
    static func describesTheSameThing(_ a: String, _ b: String) -> Bool {
        let first = Array(a.lowercased().filter { !$0.isWhitespace })
        let second = Array(b.lowercased().filter { !$0.isWhitespace })
        guard !first.isEmpty, !second.isEmpty else { return false }
        // Wildly different lengths are different tasks, whatever the edits say.
        guard Double(min(first.count, second.count)) / Double(max(first.count, second.count)) > 0.6 else {
            return false
        }

        var previous = Array(0...second.count)
        var current = [Int](repeating: 0, count: second.count + 1)
        for i in 1...first.count {
            current[0] = i
            for j in 1...second.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (first[i - 1] == second[j - 1] ? 0 : 1)
                )
            }
            swap(&previous, &current)
        }
        let similarity = 1 - Double(previous[second.count]) / Double(max(first.count, second.count))
        return similarity >= 0.75
    }

    // MARK: - Detections

    /// Creates a local Memora task from a contextual detection without
    /// touching Reminders. Idempotent by note + case-insensitive text.
    func addTaskFromDetection(
        noteID: UUID,
        text: String,
        dueDate: Date? = nil,
        dueHasTime: Bool = false
    ) -> UUID? {
        let noteDescriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(noteDescriptor).first else { return nil }
        if let existing = (note.tasks ?? []).first(where: {
            $0.text.caseInsensitiveCompare(text) == .orderedSame
        }) {
            return existing.id
        }
        let task = NoteTask(
            text: text,
            dueDate: dueDate,
            dueHasTime: dueHasTime,
            isUserCreated: true,
            note: note
        )
        modelContext.insert(task)
        note.updatedAt = .now
        save("create task from detection")
        return task.id
    }

    /// Marks a region that holds writing Memora could not read.
    ///
    /// The alternative is what the reader actually hit: unreadable strokes
    /// become confident nonsense, the nonsense reaches search and the day's
    /// summary, and nothing on the page admits it happened. The contextual
    /// glyph for this — "Not recognised" — has been in the design all along
    /// with nothing creating it.
    func markRegionUnrecognised(noteID: UUID, location: NotebookLocation) {
        addDetectionIfNeeded(
            kind: .unrecognised,
            title: "Not recognised",
            subtitle: "Memora couldn't read this writing.",
            location: location,
            noteID: noteID
        )
        save("mark region unrecognised")
    }

    /// Offers the reader a way to act on writing that was read perfectly well
    /// and produced nothing.
    ///
    /// Recognition failing is one hole; classification declining is the other,
    /// and it is the commoner one. `NoteItemExtractor` is conservative by
    /// design and the backend is allowed to say nothing at all, so a plainly
    /// written errand can end up with no task, no date, no detection and
    /// therefore nothing on the page to tap — the reader's only route to
    /// Reminders or Calendar is to leave Memora and type it out again.
    ///
    /// Exactly one of these exists in a document at a time, at the last place
    /// the reader wrote. That is the whole reason it is safe: an offer on
    /// every unclassified paragraph would be wallpaper within a page, and
    /// wallpaper is indistinguishable from nothing.
    ///
    /// It creates nothing and asks nothing of the backend. It is a door.
    func markNoteActionable(noteID: UUID, location: NotebookLocation) {
        let noteDescriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
        guard let note = try? modelContext.fetch(noteDescriptor).first else { return }

        // Something was found after all — the door is not needed.
        guard (note.tasks ?? []).isEmpty, (note.events ?? []).isEmpty else {
            clearActionableMark(noteID: noteID)
            return
        }

        let text = note.recognisedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 3 else { return }

        // Any other unresolved offer in this document steps aside, resolved
        // rather than deleted so a reader who already dismissed one is not
        // asked again about the same writing.
        let existing = (try? modelContext.fetch(FetchDescriptor<MarginDetection>())) ?? []
        for detection in existing
        where detection.kind == .manual
            && !detection.isResolved
            && detection.noteID != noteID
            && detection.location?.documentID == location.documentID {
            modelContext.delete(detection)
        }

        addDetectionIfNeeded(
            kind: .manual,
            title: Self.openingLine(of: text),
            subtitle: "Memora didn't find anything to do here. You can still make it a task.",
            location: location,
            noteID: noteID
        )
        save("offer manual action")
    }

    /// The first thing the reader wrote, verbatim — however many ruled lines
    /// their hand took to write it.
    ///
    /// The first *ruled* line is almost never the answer. Handwriting wraps,
    /// and it wraps most on exactly the notes this offer exists for: "meet
    /// with / uwais on 5 / pm, tomorrow" reaches here as four lines, and
    /// taking the first of them offered the reader a task called "meet with"
    /// and quietly dropped who, when and what time. The reader then has to
    /// retype the thing they had already written by hand, which is the one
    /// outcome this whole feature exists to prevent.
    ///
    /// So it is the first line in `NoteItemExtractor`'s sense — one thought,
    /// however it fell on the paper. Using the extractor's own grouping is
    /// also what keeps the offer honest: this is the door that opens when
    /// extraction declines, and it should hand back the same words extraction
    /// was looking at when it did.
    ///
    /// Deliberately not `clipTitle`, which is for display and ends in an
    /// ellipsis. This string is the reader's own words on their way to being
    /// a task they can edit, and an ellipsis pasted into a Reminders title is
    /// Memora putting words in their mouth.
    static func openingLine(of text: String) -> String {
        let line = NoteItemExtractor.logicalLines(in: text)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        return String(line.prefix(180))
    }

    /// Withdraws that offer once the note has something in it — the reader
    /// made a task by hand, or a later reading found one.
    func clearActionableMark(noteID: UUID) {
        let descriptor = FetchDescriptor<MarginDetection>(
            predicate: #Predicate { $0.noteID == noteID }
        )
        let detections = (try? modelContext.fetch(descriptor)) ?? []
        var removed = false
        for detection in detections where detection.kind == .manual {
            modelContext.delete(detection)
            removed = true
        }
        if removed { save("clear manual offer") }
    }

    /// Withdraws that admission once the same place reads cleanly — the reader
    /// went over it again, or recognition simply did better on a second pass.
    func clearUnrecognisedMark(noteID: UUID) {
        let descriptor = FetchDescriptor<MarginDetection>(
            predicate: #Predicate { $0.noteID == noteID }
        )
        let detections = (try? modelContext.fetch(descriptor)) ?? []
        var removed = false
        for detection in detections where detection.kind == .unrecognised {
            modelContext.delete(detection)
            removed = true
        }
        if removed { save("clear unrecognised mark") }
    }

    private func addDetectionIfNeeded(
        kind: DetectionKind,
        title: String,
        subtitle: String,
        location: NotebookLocation,
        noteID: UUID,
        relatedEventID: UUID? = nil,
        relatedTaskID: UUID? = nil
    ) {
        let descriptor = FetchDescriptor<MarginDetection>(
            predicate: #Predicate { $0.noteID == noteID }
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        let duplicate = existing.first { item in
            if let relatedTaskID, item.relatedTaskID == relatedTaskID { return true }
            if let relatedEventID, item.relatedEventID == relatedEventID { return true }
            return item.kind == kind && item.title.caseInsensitiveCompare(title) == .orderedSame
        }
        if let duplicate {
            // Keep unresolved contextual UI in sync with revised dates/text. A
            // resolved suggestion stays resolved; re-analysis must not nag.
            if !duplicate.isResolved {
                duplicate.kind = kind
                duplicate.title = title
                duplicate.subtitle = subtitle
                duplicate.location = location
                duplicate.relatedTaskID = relatedTaskID
                duplicate.relatedEventID = relatedEventID
            }
            return
        }
        let detection = MarginDetection(
            kind: kind,
            title: title,
            subtitle: subtitle,
            location: location,
            noteID: noteID,
            relatedEventID: relatedEventID,
            relatedTaskID: relatedTaskID
        )
        modelContext.insert(detection)
    }

    private func deleteDetections(relatedTaskID: UUID) {
        let descriptor = FetchDescriptor<MarginDetection>()
        for detection in (try? modelContext.fetch(descriptor)) ?? []
            where detection.relatedTaskID == relatedTaskID {
            modelContext.delete(detection)
        }
    }

    private func deleteDetections(relatedEventID: UUID) {
        let descriptor = FetchDescriptor<MarginDetection>()
        for detection in (try? modelContext.fetch(descriptor)) ?? []
            where detection.relatedEventID == relatedEventID {
            modelContext.delete(detection)
        }
    }

    func loadUnresolvedDetections(documentID: UUID) -> [DetectionDescriptor] {
        let descriptor = FetchDescriptor<MarginDetection>(
            predicate: #Predicate { $0.isResolved == false },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        let detections = (try? modelContext.fetch(descriptor)) ?? []
        return detections
            .filter { $0.location?.documentID == documentID }
            .filter { detection in
                // A manual offer is only ever an offer to fill a hole. Once
                // the hole is filled — by a later reading, by the backend, or
                // by the reader's own hand — it retires itself here rather
                // than needing every writer of a task to remember to clear it.
                guard detection.kind == .manual, let noteID = detection.noteID else { return true }
                let noteDescriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == noteID })
                guard let note = try? modelContext.fetch(noteDescriptor).first else { return false }
                return (note.tasks ?? []).isEmpty && (note.events ?? []).isEmpty
            }
            .map {
                DetectionDescriptor(
                    id: $0.id,
                    kind: $0.kind,
                    title: $0.title,
                    subtitle: $0.subtitle,
                    location: $0.location,
                    noteID: $0.noteID,
                    relatedEventID: $0.relatedEventID,
                    relatedTaskID: $0.relatedTaskID
                )
            }
    }

    /// Deletes one derived note, everything hanging off it, and its glyphs.
    ///
    /// This is only the *record*. Erasing the writing the note was derived
    /// from belongs to the notebook engine, which owns the live ink — see
    /// `NotebookEngine.deleteNote(_:)`. Splitting it that way is what stops a
    /// delete from racing an autosave and coming back.
    ///
    /// Returns the ids of tasks that went with it, so any scheduled
    /// notifications can be cancelled.
    @discardableResult
    func deleteNote(id: UUID) -> [UUID] {
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate { $0.id == id })
        guard let note = try? modelContext.fetch(descriptor).first else { return [] }

        let taskIDs = (note.tasks ?? []).map(\.id)

        let detections = (try? modelContext.fetch(FetchDescriptor<MarginDetection>())) ?? []
        for detection in detections where detection.noteID == id {
            modelContext.delete(detection)
        }

        markDailySummaryContentChanged(for: note.createdAt)
        modelContext.delete(note)
        save("delete note \(Log.tag(id))")
        return taskIDs
    }

    /// The reader dismissed a suggested date. It stays recorded — so the same
    /// line read again matches it instead of offering it afresh — but it is
    /// never offered on Home, in the Calendar tab or in the margin again.
    func dismissEvent(id: UUID) {
        let descriptor = FetchDescriptor<NoteEvent>(predicate: #Predicate { $0.id == id })
        guard let event = try? modelContext.fetch(descriptor).first, !event.isInCalendar else { return }
        event.isDismissed = true
        let detections = (try? modelContext.fetch(FetchDescriptor<MarginDetection>())) ?? []
        for detection in detections where detection.relatedEventID == id {
            detection.isResolved = true
        }
        save("dismiss suggested date")
    }

    /// When a detected event starts, for turning its chip into a dated task.
    func eventSchedule(id: UUID?) -> (start: Date, isAllDay: Bool)? {
        guard let id else { return nil }
        let descriptor = FetchDescriptor<NoteEvent>(predicate: #Predicate { $0.id == id })
        guard let event = try? modelContext.fetch(descriptor).first else { return nil }
        return (event.startDate, event.isAllDay)
    }

    func resolveDetection(id: UUID) {
        let descriptor = FetchDescriptor<MarginDetection>(predicate: #Predicate { $0.id == id })
        guard let detection = try? modelContext.fetch(descriptor).first else { return }
        detection.isResolved = true
        save("resolve detection")
    }

    // MARK: - Saving

    @discardableResult
    private func save(_ reason: String) -> Bool {
        guard modelContext.hasChanges else { return true }
        do {
            try modelContext.save()
            return true
        } catch {
            // A failed save must never take handwriting with it. Callers on
            // the ink path use this acknowledgement to keep the live drawing
            // dirty and schedule another autosave attempt.
            Log.error(Log.store, "save failed (\(reason)): \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Formatting helpers

    private static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: .now)
    }

    private static func long(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
    }
}

// MARK: - Snapshot

/// An immutable, Sendable copy of a note, for crossing actor boundaries.
struct NoteSnapshot: Sendable, Identifiable, Hashable {
    let id: UUID
    let title: String
    let recognisedText: String
    let summary: String?
    let location: NotebookLocation?
    let updatedAt: Date
    /// Whether this note was derived from ink or from the keyboard. Deleting a
    /// note has to erase the right kind of writing.
    let sourceKind: NoteSourceKind

    init(_ note: Note) {
        self.id = note.id
        self.title = note.title
        self.recognisedText = note.recognisedText
        self.summary = note.summary
        self.location = note.location
        self.updatedAt = note.updatedAt
        self.sourceKind = note.sourceKind
    }
}
