//
//  DetectionSheet.swift
//  Memora
//
//  The contextual sheet behind a margin glyph. Every external side effect is
//  explicitly confirmed by the user and operates on the exact extracted item
//  that created the glyph.
//

import SwiftUI
import SwiftData

struct DetectionSheet: View {

    let marker: MarginMarker

    @Environment(\.dismiss) private var dismiss
    @Environment(\.tokens) private var tokens
    @Environment(\.notebookEngine) private var engine
    @Environment(\.notebookStore) private var store
    @Environment(\.reminderService) private var reminderService
    @Environment(\.notificationService) private var notificationService
    @Environment(\.toastCenter) private var toast
    @Environment(\.navigator) private var navigator

    @Query private var events: [NoteEvent]
    @Query private var tasks: [NoteTask]

    @State private var calendarDraft: CalendarEventDraft?
    @State private var isWorking = false

    private var sourceEvent: NoteEvent? {
        guard let id = marker.relatedEventID else { return nil }
        return events.first { $0.id == id }
    }

    private var sourceTask: NoteTask? {
        guard let id = marker.relatedTaskID else { return nil }
        return tasks.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 4) {
            VStack(spacing: 5) {
                Text(marker.kind == .unrecognised
                     ? "Some handwriting couldn't be confidently recognised."
                     : marker.title)
                    .font(MemoraFont.head)
                    .foregroundStyle(tokens.ink)
                    .multilineTextAlignment(.center)

                Text(marker.kind == .unrecognised
                     ? "Your writing is saved exactly as you wrote it. You can review this later, or leave it."
                     : marker.subtitle)
                    .font(MemoraFont.foot)
                    .foregroundStyle(tokens.ink2)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                action(choice.title, isPrimary: index == 0, perform: choice.perform)
            }

            action(dismissTitle) {
                Task {
                    // "Not an event" means not anywhere: Home and the Calendar
                    // tab stop offering it too, not just this margin chip.
                    if let eventID = marker.relatedEventID, marker.kind == .event || marker.kind == .meeting {
                        await store.dismissEvent(id: eventID)
                    }
                    await engine.resolveMarker(marker.id)
                }
                dismiss()
            }
        }
        .padding(8)
        .presentationDetents([.height(sheetHeight)])
        .presentationBackground(.clear)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.clear)
                .glassSurface(.g4, cornerRadius: 28, rim: .horizontal)
        }
        .sheet(item: $calendarDraft) { draft in
            CalendarConfirmationSheet(draft: draft) { outcome in
                let savedDraft = outcome.draft

                if let taskID = savedDraft.sourceTaskID,
                   let task = tasks.first(where: { $0.id == taskID }) {
                    task.dueDate = savedDraft.startDate
                    task.dueHasTime = !savedDraft.isAllDay
                    task.isInCalendar = true
                    task.calendarEventIdentifier = outcome.eventIdentifier
                    if let reminderIdentifier = outcome.reminderIdentifier {
                        task.isInReminders = true
                        task.reminderIdentifier = reminderIdentifier
                    }
                    toast.show(outcome.toastMessage)
                    Task { await engine.resolveMarker(marker.id) }
                    dismiss()
                    return
                }

                guard let sourceID = savedDraft.sourceEventID,
                      let event = events.first(where: { $0.id == sourceID }) else { return }
                event.title = savedDraft.title
                event.startDate = savedDraft.startDate
                event.durationMinutes = savedDraft.durationMinutes
                event.isAllDay = savedDraft.isAllDay
                event.location = savedDraft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                event.notes = savedDraft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                event.isInCalendar = true
                event.calendarEventIdentifier = outcome.eventIdentifier
                event.alertMinutesBefore = savedDraft.alert.minutesBefore
                if let reminderIdentifier = outcome.reminderIdentifier {
                    event.isInReminders = true
                    event.reminderIdentifier = reminderIdentifier
                }
                toast.show(outcome.toastMessage)
                Task { await engine.resolveMarker(marker.id) }
                dismiss()
            }
        }
    }

    /// Height follows the number of choices, because the number of choices
    /// now follows what the detection actually is.
    private var sheetHeight: CGFloat {
        CGFloat(choices.count + 1) * 58 + 122
    }

    /// One thing the reader can do with this detection.
    private struct Choice: Identifiable {
        let id: String
        let title: String
        let perform: () -> Void
    }

    /// Everything still worth offering, most likely first.
    ///
    /// The sheet used to show exactly two actions chosen by a switch on the
    /// detection's kind, which meant the third destination was unreachable
    /// from the page: a meeting could go to the calendar and to Reminders but
    /// never into the task list, and a dated task could go to Reminders but
    /// never onto the calendar — the one the reader was actually looking for.
    /// A written date belongs to all three, so all three are here, minus
    /// whatever has already been done.
    private var choices: [Choice] {
        if marker.kind == .unrecognised {
            return [
                Choice(id: "review", title: "Review now", perform: openNote),
                Choice(id: "open", title: "Open the note", perform: openNote)
            ]
        }

        var offered: [Choice] = []

        let calendar = Choice(id: "calendar", title: "Add to Apple Calendar", perform: addToCalendar)
        let reminder = Choice(id: "reminder", title: "Set a reminder", perform: setReminder)
        let task = Choice(id: "task", title: "Keep as a task", perform: keepAsTask)

        switch marker.kind {
        case .event, .meeting:
            if sourceEvent?.isInCalendar != true { offered.append(calendar) }
            if sourceEvent?.isInReminders != true {
                offered.append(Choice(id: "reminder", title: "Set a reminder", perform: remindAboutEvent))
            }
            offered.append(Choice(id: "task", title: "Add as a task", perform: createTaskFromEvent))

        case .reminder:
            // A dated task. Reminders is what it asked for; the calendar is
            // what makes the time itself visible, and both are one tap away.
            // Reminders is only offered when there is a time to be reminded
            // at — it attaches no alarm without one.
            if sourceTask?.isInReminders != true, sourceTask?.dueDate != nil {
                offered.append(reminder)
            }
            if sourceTask?.isInCalendar != true, sourceTask?.dueDate != nil {
                offered.append(Choice(id: "calendar", title: "Add to Apple Calendar", perform: addTaskToCalendar))
            }
            offered.append(task)

        default:
            offered.append(task)
            if sourceTask?.isInReminders != true, sourceTask?.dueDate != nil {
                offered.append(reminder)
            }
            if sourceTask?.dueDate != nil, sourceTask?.isInCalendar != true {
                offered.append(Choice(id: "calendar", title: "Add to Apple Calendar", perform: addTaskToCalendar))
            }
        }

        return offered
    }

    private var dismissTitle: String {
        switch marker.kind {
        case .event, .meeting: return "Not an event"
        case .task, .reminder: return "Not a task"
        case .unrecognised:    return "Leave it"
        default:               return "Dismiss"
        }
    }

    private func action(_ title: String, isPrimary: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 8) {
                if isWorking && isPrimary { ProgressView().controlSize(.small) }
                Text(title)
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
        .disabled(isWorking)
    }

    private func addToCalendar() {
        guard let sourceEvent else {
            toast.show("That event is no longer available. Your note is unchanged.")
            return
        }
        calendarDraft = CalendarEventDraft(event: sourceEvent)
    }

    /// The same offer for a task the reader dated: the calendar confirmation
    /// sheet, with nothing written until it is confirmed there.
    private func addTaskToCalendar() {
        guard let sourceTask else {
            toast.show("That task is no longer available. Your note is unchanged.")
            return
        }
        calendarDraft = CalendarEventDraft(task: sourceTask)
    }

    private func setReminder() {
        guard let task = sourceTask else {
            toast.show("That task is no longer available. Your note is unchanged.")
            return
        }
        isWorking = true
        Task {
            let result = await reminderService.add(title: task.text, due: task.dueDate, notes: "Detected in \(Brand.appName).")
            isWorking = false
            switch result {
            case .success(let identifier):
                task.isInReminders = true
                task.reminderIdentifier = identifier
                if let due = task.dueDate {
                    _ = await notificationService.schedule(taskID: task.id, title: task.text, at: due)
                }
                toast.show("Reminder set")
                await engine.resolveMarker(marker.id)
                dismiss()
            case .failure(let error):
                toast.show(error.message)
            }
        }
    }

    /// Files an event into Reminders as well as the calendar, alerting with
    /// whatever lead the calendar entry was given.
    private func remindAboutEvent() {
        guard let event = sourceEvent else {
            toast.show("That event is no longer available. Your note is unchanged.")
            return
        }
        guard !event.isInReminders else {
            toast.show("That's already in Reminders")
            return
        }
        let lead = event.alertMinutesBefore
            ?? EventAlertLead.suggested(isAllDay: event.isAllDay).minutesBefore
        isWorking = true
        Task {
            let result = await reminderService.add(
                title: event.title,
                due: event.startDate,
                notes: "Detected in \(Brand.appName).",
                alertMinutesBefore: lead
            )
            isWorking = false
            switch result {
            case .success(let identifier):
                event.isInReminders = true
                event.reminderIdentifier = identifier
                toast.show("Reminder set")
                await engine.resolveMarker(marker.id)
                dismiss()
            case .failure(let error):
                toast.show(error.message)
            }
        }
    }

    private func keepAsTask() {
        Task {
            // Analysis has normally already created the exact task. If this is
            // a legacy marker without that identity, create it idempotently.
            if sourceTask == nil, let noteID = marker.noteID {
                _ = await store.addTaskFromDetection(noteID: noteID, text: marker.title)
            }
            await engine.resolveMarker(marker.id)
            toast.show("Kept in Tasks")
            dismiss()
        }
    }

    private func createTaskFromEvent() {
        guard let noteID = marker.noteID else { return }
        Task {
            _ = await store.addTaskFromDetection(
                noteID: noteID,
                text: marker.title,
                dueDate: sourceEvent?.startDate,
                dueHasTime: sourceEvent.map { !$0.isAllDay } ?? false
            )
            await engine.resolveMarker(marker.id)
            toast.show("Added to Tasks")
            dismiss()
        }
    }

    private func openNote() {
        if let noteID = marker.noteID {
            dismiss()
            navigator.openNote(noteID, from: .notebook)
        } else {
            dismiss()
        }
    }
}
