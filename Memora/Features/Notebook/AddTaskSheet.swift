//
//  AddTaskSheet.swift
//  Memora
//
//  The fallback, for when reading worked and understanding didn't.
//
//  Memora's normal path is handwriting → recognition → intelligence →
//  a detected task or date → the contextual sheet. Every step of that can
//  decline: `NoteItemExtractor` is deliberately shy, the backend is allowed
//  to find nothing, and recognition itself sometimes comes back empty. When
//  it does, the reader used to be left with a page full of their own writing
//  and no way to get any of it into Reminders or Calendar without leaving the
//  app and typing it out again.
//
//  This is the door. What it deliberately is not
//  ---------------------------------------------
//   * It is not a second interpreter. Nothing here guesses at what the
//     handwriting said, asks the backend to invent a reading, or infers a
//     date the reader did not write. The field starts as the exact text
//     Memora read, or empty when it read nothing, and the words that reach
//     Reminders or Calendar are the reader's.
//   * It is not a task manager. It creates one `NoteTask` on the note that
//     already exists, through the same store call a detected task uses.
//   * It never writes to Calendar on its own. The destination is a separate,
//     explicit tap, exactly as it is for a detection.
//   * It offers no standalone reminder. A task made here has no time, and a
//     Reminders item with no time is given no alarm — a reminder that never
//     reminds. The calendar sheet asks for the time and can file the reminder
//     alongside the event, which is the only way one of them works.
//
//  Fail-safe
//  ---------
//  The drawing, the strokes, the note and its recognised text are never
//  touched by anything in this file. The Memora-side task is created first
//  and EventKit is asked second, so a refused permission or a failed save
//  costs the reader an error message and nothing else — the item is already
//  in the note, and the sheet stays open to be retried.
//

import SwiftUI
import SwiftData

struct AddTaskSheet: View {

    /// The note the task will belong to.
    let noteID: UUID

    /// The reader's own words, as Memora read them. Empty when it read none.
    let initialText: String

    /// The margin glyph that opened this, if one did. Resolved once the
    /// reader has acted or declined, so the page does not keep asking.
    var markerID: UUID?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.tokens) private var tokens
    @Environment(\.notebookEngine) private var engine
    @Environment(\.notebookStore) private var store
    @Environment(\.toastCenter) private var toast

    @Query private var tasks: [NoteTask]

    @State private var text: String = ""
    @State private var calendarDraft: CalendarEventDraft?
    @State private var working: Destination?
    @FocusState private var isEditing: Bool

    private enum Destination: Equatable { case task, calendar }

    init(noteID: UUID, initialText: String, markerID: UUID? = nil) {
        self.noteID = noteID
        self.initialText = initialText
        self.markerID = markerID
        _text = State(initialValue: Self.firstLine(of: initialText))
    }

    /// A task is one line. Recognised text for a region is often several, and
    /// carrying the whole paragraph into a Reminders title helps nobody — but
    /// it is a starting point the reader can edit, never a decision.
    private static func firstLine(of raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let line = trimmed
            .split(separator: "\n", omittingEmptySubsequences: true)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        else { return "" }
        return line
    }

    private var title: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool { !title.isEmpty && working == nil }

    var body: some View {
        VStack(spacing: 4) {
            VStack(spacing: 5) {
                Text(initialText.isEmpty ? "What should this be?" : "Make this a task")
                    .font(MemoraFont.head)
                    .foregroundStyle(tokens.ink)
                    .multilineTextAlignment(.center)

                Text(initialText.isEmpty
                     ? "Memora couldn't read this writing, and it won't guess. Your writing stays exactly as it is — type what it should remind you of."
                     : "These are the words Memora read. Edit them if they're wrong, then choose where this should go.")
                    .font(MemoraFont.foot)
                    .foregroundStyle(tokens.ink2)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 14)

            TextField(
                "",
                text: $text,
                prompt: Text("Something to do").foregroundStyle(tokens.ink3),
                axis: .vertical
            )
            .font(MemoraFont.body)
            .foregroundStyle(tokens.ink)
            .lineLimit(1...2)
            .focused($isEditing)
            .submitLabel(.done)
            .textInputAutocapitalization(.sentences)
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
            .glassSurface(.text, cornerRadius: 20)
            .padding(.bottom, 4)
            .accessibilityLabel("Task")

            action("Keep as a task", isPrimary: true, destination: .task, perform: keepAsTask)
            // No standalone "Set a reminder" here, deliberately. A task made
            // in this sheet has no date — the reader has not been asked for
            // one — and `ReminderService` only attaches a due date and an
            // alarm when it is given one. The button would have filed a
            // Reminders item that never speaks up, which is the one thing a
            // reminder has to do. The calendar sheet below asks for the time
            // and carries "Also add to Reminders", so the reminder that comes
            // out of it actually fires.
            action("Add to Apple Calendar", destination: .calendar, perform: addToCalendar)
            action("Cancel", destination: nil, enabled: working == nil, perform: cancel)
        }
        .padding(8)
        .presentationDetents([.height(378)])
        .presentationBackground(.clear)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.clear)
                .glassSurface(.g4, cornerRadius: 28, rim: .horizontal)
        }
        .onAppear { if initialText.isEmpty { isEditing = true } }
        .sheet(item: $calendarDraft) { draft in
            CalendarConfirmationSheet(draft: draft) { outcome in
                applyCalendarSave(outcome)
            }
        }
    }

    // MARK: Actions

    /// Creates the Memora-side task, or finds the one an earlier tap in this
    /// same sheet already made.
    ///
    /// `addTaskFromDetection` matches on the text, so tapping "Add to Apple
    /// Calendar" after "Keep as a task" reuses the task rather than making a
    /// second one saying the same thing.
    private func makeTask() async -> NoteTask? {
        guard let id = await store.addTaskFromDetection(noteID: noteID, text: title) else {
            return nil
        }
        return tasks.first { $0.id == id }
    }

    private func keepAsTask() {
        working = .task
        Task {
            let created = await makeTask()
            working = nil
            guard created != nil else {
                toast.show("That couldn't be saved. Your writing is unchanged.")
                return
            }
            Haptics.shared.confirm()
            toast.show("Kept in Tasks")
            await finish()
        }
    }

    /// Hands the task to the existing confirmation sheet, where the reader
    /// sets the date and time. Nothing reaches Calendar until they confirm it
    /// there, and the task survives whatever they decide.
    private func addToCalendar() {
        working = .calendar
        Task {
            guard let task = await makeTask() else {
                working = nil
                toast.show("That couldn't be saved. Your writing is unchanged.")
                return
            }
            working = nil
            calendarDraft = CalendarEventDraft(task: task)
        }
    }

    private func applyCalendarSave(_ outcome: CalendarSaveOutcome) {
        let draft = outcome.draft
        guard
            let taskID = draft.sourceTaskID,
            let task = tasks.first(where: { $0.id == taskID })
        else { return }

        task.text = draft.title
        task.dueDate = draft.startDate
        task.dueHasTime = !draft.isAllDay
        task.isInCalendar = true
        task.calendarEventIdentifier = outcome.eventIdentifier
        if let reminderIdentifier = outcome.reminderIdentifier {
            task.isInReminders = true
            task.reminderIdentifier = reminderIdentifier
        }
        toast.show(outcome.toastMessage)
        Task { await finish() }
    }

    /// Declining is an answer. The glyph goes, the writing stays, and nothing
    /// was created.
    private func cancel() {
        Task { await finish() }
    }

    private func finish() async {
        if let markerID { await engine.resolveMarker(markerID) }
        dismiss()
    }

    // MARK: Pieces

    private func action(
        _ label: String,
        isPrimary: Bool = false,
        destination: Destination?,
        enabled: Bool? = nil,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 8) {
                if let destination, working == destination {
                    ProgressView().controlSize(.small)
                }
                Text(label)
                    .font(MemoraFont.body)
                    .fontWeight(isPrimary ? .semibold : .medium)
            }
            .foregroundStyle(isPrimary ? .white : tokens.ink)
            .frame(maxWidth: .infinity)
            .padding(15)
            .background {
                if isPrimary {
                    RoundedRectangle(cornerRadius: 20, style: .continuous).fill(tokens.blue)
                } else {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.clear)
                        .glassSurface(.g1, cornerRadius: 20, interactive: true)
                }
            }
        }
        .buttonStyle(ToolButtonStyle())
        .disabled(!(enabled ?? canSave))
        .opacity((enabled ?? canSave) ? 1 : 0.45)
    }
}
