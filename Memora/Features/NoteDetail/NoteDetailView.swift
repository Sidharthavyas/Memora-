//
//  NoteDetailView.swift
//  Memora
//
//  One note.
//
//  Identity
//  --------
//  This view takes a `UUID` and fetches that note. It cannot be constructed
//  from a title, and it does not accept an index into a list. If the note has
//  been deleted, it says so rather than showing a different note.
//
//  "Go to this note"
//  -----------------
//  The primary action. It hands the note's identity to the navigator, which
//  switches to the Notebook tab and leaves a `.goToNote` intent; the notebook
//  resolves the note's stored `NotebookLocation` and scrolls to that exact
//  place, growing the notebook first if the target is past the current end.
//  It works after a restart because the location is persisted, and it works
//  after the notebook has grown because the location is keyed on a segment
//  UUID rather than an offset from the top.
//

import SwiftUI
import SwiftData

struct NoteDetailView: View {

    let noteID: UUID

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator
    @Environment(\.calendarService) private var calendarService
    @Environment(\.notebookStore) private var store
    @Environment(\.reminderService) private var reminderService
    @Environment(\.notificationService) private var notificationService
    @Environment(\.intelligence) private var intelligence
    @Environment(\.toastCenter) private var toast
    @Environment(\.dismiss) private var dismiss

    @State private var calendarDraft: CalendarEventDraft?
    @State private var addingTask = false

    @Query private var matches: [Note]
    @Query(sort: \Note.updatedAt, order: .reverse) private var allNotes: [Note]

    init(noteID: UUID) {
        self.noteID = noteID
        // The fetch is by identity. This is the mechanism that makes it
        // impossible for the wrong note to appear here.
        _matches = Query(filter: #Predicate<Note> { $0.id == noteID })
    }

    private var note: Note? { matches.first }

    var body: some View {
        // Grouped so the sheet is attached to the whole body rather than to
        // whichever branch the `if` happens to produce.
        Group {
            if let note {
                content(note)
            } else {
                MemoraPage {
                    backButton
                    EmptyStateView(
                        icon: .book,
                        title: "This note is no longer here",
                        message: "It may have been deleted. Your other pages are untouched."
                    )
                }
            }
        }
        .sheet(item: $calendarDraft) { draft in
            CalendarConfirmationSheet(draft: draft) { outcome in
                applyCalendarSave(outcome)
            }
        }
        .sheet(isPresented: $addingTask) {
            if let note {
                AddTaskSheet(
                    noteID: note.id,
                    initialText: note.ocrStatus == .completed ? note.recognisedText : ""
                )
            }
        }
    }

    private func content(_ note: Note) -> some View {
        MemoraPage {
            backButton

            Eyebrow(note.updatedAt.memoraRelative.uppercased()).padding(.bottom, 12)

            Text(note.title)
                .memoraTitle()
                .foregroundStyle(tokens.ink)

            // The original writing, first. Paper, never glass.
            NotePreview(note: note, cornerRadius: 20)
                .frame(height: appearance.density == .phone ? 220 : 300)
                .frame(maxWidth: 720)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(tokens.paperEdge, lineWidth: 0.5)
                )
                .shadow(
                    color: tokens.paperShadow.color,
                    radius: tokens.paperShadow.radius,
                    y: tokens.paperShadow.y
                )
                .padding(.top, 26)

            PrimaryCTA(
                title: "Go to this note",
                subtitle: locationSubtitle(note),
                icon: .book
            ) {
                // Carries the note's real identity into the notebook.
                navigator.goToNoteInNotebook(note.id)
            }
            .padding(.top, 22)
            // Air under the button. Every section below is a `Block`, which
            // carries its own 44 underneath and none above, so without this
            // whichever section happens to come first reads as a trimmed-off
            // continuation of the button rather than a new thing.
            .padding(.bottom, 44)

            if let summary = note.summary, !summary.isEmpty {
                Block(title: "Summary") {
                    Text(summary)
                        .memoraParagraph()
                        .foregroundStyle(tokens.ink)
                        .measure(58)
                }
            }

            if !note.importantPoints.isEmpty {
                Block(title: "Worth remembering") {
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(note.importantPoints, id: \.self) { point in
                            HStack(alignment: .top, spacing: 11) {
                                Circle().fill(tokens.blue).frame(width: 5, height: 5).padding(.top, 8)
                                Text(point)
                                    .font(MemoraFont.callout)
                                    .foregroundStyle(tokens.ink)
                                    .measure(54)
                            }
                        }
                    }
                }
            }

            if let tasks = note.tasks, !tasks.isEmpty {
                Block(title: "Tasks") {
                    VStack(spacing: 0) {
                        ForEach(tasks.sorted { $0.priority.rank < $1.priority.rank }) { task in
                            itemRow {
                                TaskRow(task: task, onToggle: { toggle(task) }, showsSeparator: false)
                            } actions: {
                                // Only for a task the reader dated. Reminders
                                // is given no alarm without one, so this would
                                // otherwise promise a nudge and file something
                                // silent.
                                if !task.isInReminders, task.dueDate != nil {
                                    itemAction("Remind me", icon: .bell) { remind(task) }
                                }
                                if !task.isInCalendar {
                                    // A dated job is also a thing that
                                    // occupies a time. Which of the two the
                                    // notebook happened to file it as is not
                                    // the reader's problem, so both are here.
                                    itemAction("Add to calendar", icon: .calendar) { addToCalendar(task) }
                                }
                            }
                        }
                    }
                }
            }

            if let events = note.events, !events.isEmpty {
                Block(title: "Dates") {
                    VStack(spacing: 0) {
                        ForEach(events.sorted { $0.startDate < $1.startDate }) { event in
                            itemRow {
                                EventRow(event: event, showsSeparator: false)
                            } actions: {
                                if !event.isInCalendar {
                                    itemAction("Add to calendar", icon: .calendar) { add(event) }
                                }
                                if !event.isInReminders {
                                    // On the calendar and still nowhere that
                                    // will nudge you. This is the one tap that
                                    // used to mean opening Reminders and
                                    // typing the meeting out again by hand.
                                    itemAction("Remind me", icon: .bell) { remind(event) }
                                }
                                if !hasTask(for: event, in: note) {
                                    itemAction("Add as task", icon: .check) { addAsTask(event) }
                                }
                            }
                        }
                    }
                }
            }

            facets(note)

            relatedNotesSection(note)

            recognisedTextSection(note)

            if note.aiStatus == .failed {
                analysisFailedNotice(note)
            }
        }
    }

    // MARK: Pieces

    private var backButton: some View {
        Button {
            dismiss()
        } label: {
            HStack(spacing: 6) {
                Glyph(.back, size: 15)
                Text("Back").font(MemoraFont.foot).fontWeight(.medium)
            }
            .foregroundStyle(tokens.ink2)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .glassCapsule(.g1, interactive: true)
        }
        .buttonStyle(ToolButtonStyle())
        .padding(.bottom, 24)
        .accessibilityLabel("Back")
    }

    /// Says where in the notebook the note lives, without pretending to know
    /// a page number the notebook doesn't have.
    private func locationSubtitle(_ note: Note) -> String {
        guard note.location != nil else { return "Opens your notebook" }
        return "Page \(note.displayPage) of your notebook"
    }

    @ViewBuilder
    private func facets(_ note: Note) -> some View {
        let groups: [(String, [String])] = [
            ("People", note.people),
            ("Projects", note.projects),
            ("Topics", note.topics)
        ].filter { !$0.1.isEmpty }

        if !groups.isEmpty {
            Block(title: "Mentioned") {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.0)
                                .font(MemoraFont.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(tokens.ink3)
                            FlowRow(spacing: 6) {
                                ForEach(group.1, id: \.self) { Chip($0) }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func relatedNotesSection(_ note: Note) -> some View {
        let related = RelatedNoteService().related(to: note, among: allNotes)
        if !related.isEmpty {
            Block(title: "Related notes") {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: appearance.density == .phone ? 150 : 210), spacing: 14)],
                    spacing: 14
                ) {
                    ForEach(related) { candidate in
                        NoteCard(note: candidate) {
                            navigator.openNote(candidate.id, from: navigator.selectedTab)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func recognisedTextSection(_ note: Note) -> some View {
        Block(title: note.sourceKind == .typed ? "Typed text" : "Recognised text") {
            VStack(alignment: .leading, spacing: 16) {
                recognisedTextBody(note)

                // The way out when nothing was detected.
                //
                // Reading the writing and understanding it are two different
                // jobs, and the second one declines far more often than the
                // first fails: the extractor is conservative on purpose and
                // the backend is allowed to find nothing. Without this, a note
                // whose sentence was plainly an errand has no Tasks block, no
                // Dates block and therefore no route to Reminders or Calendar
                // at all. It is offered whatever the recognition did, because
                // the reader can type when Memora couldn't read.
                itemAction("Add as task", icon: .check) {
                    addingTask = true
                }
            }
        }
    }

    @ViewBuilder
    private func recognisedTextBody(_ note: Note) -> some View {
        Group {
            if note.sourceKind == .typed {
                Text(note.recognisedText)
                    .memoraRecognisedText()
                    .foregroundStyle(tokens.ink)
                    .measure(58)
                    .textSelection(.enabled)
            } else {
                switch note.ocrStatus {
                case .completed where !note.recognisedText.isEmpty:
                    VStack(alignment: .leading, spacing: 10) {
                        Text(note.recognisedText)
                            .memoraRecognisedText()
                            .foregroundStyle(tokens.ink)
                            .measure(58)
                            .textSelection(.enabled)

                        Text("Read from your handwriting. Your original writing is what's saved — this is only a reading of it.")
                            .font(MemoraFont.caption)
                            .foregroundStyle(tokens.ink3)
                            .measure(48)
                    }
                case .running, .pending:
                    Text("Still reading this page.")
                        .font(MemoraFont.callout)
                        .foregroundStyle(tokens.ink3)
                default:
                    // Recognition failing is normal, not an error state.
                    Text("This page couldn't be read confidently. Your handwriting is saved exactly as you wrote it, and you can still find this note by date.")
                        .font(MemoraFont.callout)
                        .foregroundStyle(tokens.ink2)
                        .measure(52)
                }
            }
        }
    }

    private func analysisFailedNotice(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AIError.backendUnavailable.userMessage ?? "Your handwriting is safely saved.")
                .font(MemoraFont.foot)
                .foregroundStyle(tokens.ink2)
                .measure(46)

            Button("Try again") {
                _Concurrency.Task { await intelligence.retry(noteID: note.id) }
            }
            .font(MemoraFont.foot)
            .fontWeight(.medium)
            .foregroundStyle(tokens.blue)
        }
        .padding(18)
        .glassSurface(.text, cornerRadius: 18)
        .padding(.bottom, 40)
    }

    // MARK: Actions

    private func add(_ event: NoteEvent) {
        calendarDraft = CalendarEventDraft(event: event)
    }

    /// Offers a task to the calendar, through the same confirmation sheet a
    /// detected date goes through. Nothing is written until the reader
    /// confirms it there.
    private func addToCalendar(_ task: NoteTask) {
        calendarDraft = CalendarEventDraft(task: task)
    }

    /// Puts a date into the task list as well, so it can be ticked off.
    private func addAsTask(_ event: NoteEvent) {
        guard let note else { return }
        _Concurrency.Task {
            _ = await store.addTaskFromDetection(
                noteID: note.id,
                text: event.title,
                dueDate: event.startDate,
                dueHasTime: !event.isAllDay
            )
            toast.show("Added to Tasks")
        }
    }

    private func applyCalendarSave(_ outcome: CalendarSaveOutcome) {
        let draft = outcome.draft
        guard let note else { return }

        // A task the reader put on the calendar stays a task — it is still
        // theirs to tick off — and records where it went so it is never
        // offered there a second time.
        if let taskID = draft.sourceTaskID,
           let task = (note.tasks ?? []).first(where: { $0.id == taskID }) {
            task.dueDate = draft.startDate
            task.dueHasTime = !draft.isAllDay
            task.isInCalendar = true
            task.calendarEventIdentifier = outcome.eventIdentifier
            if let reminderIdentifier = outcome.reminderIdentifier {
                task.isInReminders = true
                task.reminderIdentifier = reminderIdentifier
            }
            toast.show(outcome.toastMessage)
            return
        }

        guard let sourceID = draft.sourceEventID,
              let event = (note.events ?? []).first(where: { $0.id == sourceID }) else { return }
        event.title = draft.title
        event.startDate = draft.startDate
        event.durationMinutes = draft.durationMinutes
        event.isAllDay = draft.isAllDay
        event.location = draft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        event.notes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        event.isInCalendar = true
        event.calendarEventIdentifier = outcome.eventIdentifier
        event.alertMinutesBefore = draft.alert.minutesBefore
        if let reminderIdentifier = outcome.reminderIdentifier {
            event.isInReminders = true
            event.reminderIdentifier = reminderIdentifier
        }
        toast.show(outcome.toastMessage)
    }

    /// Files an event the reader already put on their calendar into Reminders
    /// as well, due at the event's own time and alerting with whatever lead
    /// the calendar entry was given — half an hour if it was given none.
    private func remind(_ event: NoteEvent) {
        let lead = event.alertMinutesBefore ?? EventAlertLead.suggested(isAllDay: event.isAllDay).minutesBefore
        _Concurrency.Task {
            let result = await reminderService.add(
                title: event.title,
                due: event.startDate,
                notes: "From your notebook in \(Brand.appName).",
                alertMinutesBefore: lead
            )
            switch result {
            case .success(let identifier):
                event.isInReminders = true
                event.reminderIdentifier = identifier
                toast.show("Reminder set")
            case .failure(let error):
                toast.show(error.message)
            }
        }
    }

    /// One extracted item: the row, then everything the reader can still do
    /// with it, then the hairline under both.
    ///
    /// The actions sit *under* the row rather than beside it because there
    /// are now up to three of them. Squeezed into the same line they either
    /// clipped or crushed the item's own words, which is how "Add to
    /// calendar" came to be a button nobody could find.
    private func itemRow<Row: View, Actions: View>(
        @ViewBuilder _ row: () -> Row,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row()
            FlowRow(spacing: 8) { actions() }
                .padding(.bottom, 14)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.sep).frame(height: 0.5)
        }
    }

    private func itemAction(
        _ title: String,
        icon: MemoraIcon,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                Glyph(icon, size: 12)
                Text(title).font(MemoraFont.caption).fontWeight(.medium)
            }
            .foregroundStyle(tokens.blue)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .glassCapsule(.g1, interactive: true)
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(title)
    }

    /// Whether this date is already sitting in the reader's task list.
    ///
    /// Matched on the words rather than on a stored flag, because the task
    /// may have come from the same sentence via the extractor's own mirroring
    /// rather than from a tap here.
    private func hasTask(for event: NoteEvent, in note: Note) -> Bool {
        (note.tasks ?? []).contains {
            $0.text.caseInsensitiveCompare(event.title) == .orderedSame
        }
    }

    private func toggle(_ task: NoteTask) {
        let isCompleting = !task.isDone
        task.isDone.toggle()

        if isCompleting {
            notificationService.cancel(taskID: task.id)
        } else if task.isInReminders, let due = task.dueDate, due > .now {
            _Concurrency.Task {
                _ = await notificationService.schedule(taskID: task.id, title: task.text, at: due)
            }
        }
        Haptics.shared.selectionChanged()
    }

    private func remind(_ task: NoteTask) {
        _Concurrency.Task {
            let result = await reminderService.add(title: task.text, due: task.dueDate, notes: nil)
            switch result {
            case .success(let identifier):
                task.isInReminders = true
                task.reminderIdentifier = identifier
                if let due = task.dueDate {
                    _ = await notificationService.schedule(taskID: task.id, title: task.text, at: due)
                }
                toast.show("Reminder set")
            case .failure(let error):
                toast.show(error.message)
            }
        }
    }
}

// MARK: - Flow layout
//
// Chips wrap. A fixed HStack would clip them at accessibility text sizes.

struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth == .infinity ? x : maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
