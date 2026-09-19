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

            action(primaryTitle, isPrimary: true) { performPrimary() }
            action(secondaryTitle) { performSecondary() }
            action(dismissTitle) {
                Task { await engine.resolveMarker(marker.id) }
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
            CalendarConfirmationSheet(draft: draft) { savedDraft, identifier in
                guard let sourceID = savedDraft.sourceEventID,
                      let event = events.first(where: { $0.id == sourceID }) else { return }
                event.title = savedDraft.title
                event.startDate = savedDraft.startDate
                event.durationMinutes = savedDraft.durationMinutes
                event.isAllDay = savedDraft.isAllDay
                event.location = savedDraft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                event.notes = savedDraft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                event.isInCalendar = true
                event.calendarEventIdentifier = identifier
                toast.show("Added to Calendar")
                Task { await engine.resolveMarker(marker.id) }
                dismiss()
            }
        }
    }

    private var sheetHeight: CGFloat { 300 }

    private var primaryTitle: String {
        switch marker.kind {
        case .event, .meeting: return "Add to Apple Calendar"
        case .reminder:        return "Set a reminder"
        case .task:            return "Keep as a task"
        case .unrecognised:    return "Review now"
        default:               return "Keep as a task"
        }
    }

    private var secondaryTitle: String {
        switch marker.kind {
        case .event, .meeting: return "Add as a task"
        case .reminder:        return "Keep as a task"
        case .task:            return "Set a reminder"
        case .unrecognised:    return "Open the note"
        default:               return "Set a reminder"
        }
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

    private func performPrimary() {
        switch marker.kind {
        case .event, .meeting: addToCalendar()
        case .reminder:        setReminder()
        case .task:            keepAsTask()
        case .unrecognised:    openNote()
        default:               keepAsTask()
        }
    }

    private func performSecondary() {
        switch marker.kind {
        case .event, .meeting: createTaskFromEvent()
        case .reminder:        keepAsTask()
        case .task:            setReminder()
        case .unrecognised:    openNote()
        default:               setReminder()
        }
    }

    private func addToCalendar() {
        guard let sourceEvent else {
            toast.show("That event is no longer available. Your note is unchanged.")
            return
        }
        calendarDraft = CalendarEventDraft(event: sourceEvent)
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
                dueDate: sourceEvent?.startDate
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
