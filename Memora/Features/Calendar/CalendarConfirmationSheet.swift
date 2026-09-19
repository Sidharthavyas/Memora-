import SwiftUI
import EventKit
import UIKit

/// A value copy of a detected event. The editor never mutates SwiftData until
/// EventKit has successfully saved the user's confirmed event.
struct CalendarEventDraft: Identifiable, Equatable {
    let id = UUID()
    let sourceEventID: UUID?
    var title: String
    var startDate: Date
    var durationMinutes: Int
    var isAllDay: Bool
    var location: String
    var notes: String

    init(event: NoteEvent) {
        sourceEventID = event.id
        title = event.title
        startDate = event.startDate
        durationMinutes = max(15, event.durationMinutes)
        isAllDay = event.isAllDay
        location = event.location ?? ""
        notes = event.notes ?? "Detected in \(Brand.appName)."
    }

    init(
        title: String,
        startDate: Date,
        durationMinutes: Int = 60,
        isAllDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        sourceEventID: UUID? = nil
    ) {
        self.sourceEventID = sourceEventID
        self.title = title
        self.startDate = startDate
        self.durationMinutes = max(15, durationMinutes)
        self.isAllDay = isAllDay
        self.location = location ?? ""
        self.notes = notes ?? "Detected in \(Brand.appName)."
    }
}

/// Explicit EventKit confirmation with every field required by the product
/// contract, including writable-calendar selection. Nothing is written until
/// the user taps Add to Calendar here.
struct CalendarConfirmationSheet: View {
    let initialDraft: CalendarEventDraft
    let onSaved: (CalendarEventDraft, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendarService) private var calendarService
    @Environment(\.tokens) private var tokens

    @State private var draft: CalendarEventDraft
    @State private var selectedCalendarID: String?
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(draft: CalendarEventDraft, onSaved: @escaping (CalendarEventDraft, String) -> Void) {
        self.initialDraft = draft
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Event") {
                    TextField("Title", text: $draft.title)
                    Toggle("All-day", isOn: $draft.isAllDay)
                    DatePicker(
                        "Starts",
                        selection: $draft.startDate,
                        displayedComponents: draft.isAllDay ? [.date] : [.date, .hourAndMinute]
                    )
                    if !draft.isAllDay {
                        Picker("Duration", selection: $draft.durationMinutes) {
                            Text("15 min").tag(15)
                            Text("30 min").tag(30)
                            Text("45 min").tag(45)
                            Text("1 hour").tag(60)
                            Text("1½ hours").tag(90)
                            Text("2 hours").tag(120)
                        }
                    }
                    TextField("Location", text: $draft.location)
                }

                Section("Calendar") {
                    calendarPicker
                }

                Section("Notes") {
                    TextEditor(text: $draft.notes)
                        .frame(minHeight: 92)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Add to Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave || isSaving)
                }
            }
            .task { await prepareAccess() }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSaving)
    }

    @ViewBuilder
    private var calendarPicker: some View {
        switch calendarService.access {
        case .granted:
            if calendarService.writableCalendars.isEmpty {
                Text("No writable calendar is available.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Save to", selection: $selectedCalendarID) {
                    ForEach(calendarService.writableCalendars, id: \.calendarIdentifier) { calendar in
                        Text(calendar.title).tag(Optional(calendar.calendarIdentifier))
                    }
                }
            }
        case .denied, .restricted:
            VStack(alignment: .leading, spacing: 8) {
                Text("Calendar access is off. Your note is still safely saved.")
                Button("Open Settings") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
            }
        case .unknown:
            HStack(spacing: 10) {
                ProgressView()
                Text("Requesting Calendar access…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var canSave: Bool {
        calendarService.access == .granted
            && !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && selectedCalendarID != nil
    }

    private func prepareAccess() async {
        if calendarService.access != .granted {
            _ = await calendarService.requestAccess()
        }
        if selectedCalendarID == nil {
            selectedCalendarID = calendarService.defaultCalendar?.calendarIdentifier
                ?? calendarService.writableCalendars.first?.calendarIdentifier
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard let calendar = calendarService.writableCalendars.first(where: {
            $0.calendarIdentifier == selectedCalendarID
        }) else {
            errorMessage = CalendarService.CalendarError.noWritableCalendar.message
            return
        }

        isSaving = true
        errorMessage = nil
        Task {
            let result = await calendarService.add(
                title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                start: draft.startDate,
                durationMinutes: draft.durationMinutes,
                isAllDay: draft.isAllDay,
                location: draft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                notes: draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                calendar: calendar
            )
            isSaving = false
            switch result {
            case .success(let identifier):
                onSaved(draft, identifier)
                dismiss()
            case .failure(let error):
                errorMessage = error.message
            }
        }
    }
}

// MARK: - Batch confirmation

/// One explicit confirmation for the Home screen's approved "Add all" action.
/// The user sees every event that will be written and chooses the destination
/// calendar before anything is saved. Individual event editing remains
/// available through each row's normal Add action.
struct CalendarBatchDraft: Identifiable {
    let id = UUID()
    var events: [CalendarEventDraft]
}

struct CalendarBatchConfirmationSheet: View {
    let batch: CalendarBatchDraft
    let onSaved: ([(sourceEventID: UUID, identifier: String)]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendarService) private var calendarService

    @State private var selectedCalendarID: String?
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Events") {
                    ForEach(batch.events) { draft in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(draft.title)
                                .font(.body.weight(.medium))
                            Text(summary(for: draft))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if !draft.location.isEmpty {
                                Text(draft.location)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                Section("Calendar") {
                    switch calendarService.access {
                    case .granted:
                        if calendarService.writableCalendars.isEmpty {
                            Text("No writable calendar is available.")
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Save all to", selection: $selectedCalendarID) {
                                ForEach(calendarService.writableCalendars, id: \.calendarIdentifier) { calendar in
                                    Text(calendar.title).tag(Optional(calendar.calendarIdentifier))
                                }
                            }
                        }
                    case .denied, .restricted:
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Calendar access is off. Your notes are still safely saved.")
                            Button("Open Settings") {
                                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                                UIApplication.shared.open(url)
                            }
                        }
                    case .unknown:
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Requesting Calendar access…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Text("Nothing is added until you confirm below. You can edit an event individually by cancelling and using its own Add button.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(batch.events.count == 1 ? "Add to Calendar" : "Add \(batch.events.count) Events")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(batch.events.count == 1 ? "Add" : "Add All") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave || isSaving)
                }
            }
            .task { await prepareAccess() }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSaving)
    }

    private var canSave: Bool {
        !batch.events.isEmpty
            && calendarService.access == .granted
            && selectedCalendarID != nil
    }

    private func prepareAccess() async {
        if calendarService.access != .granted {
            _ = await calendarService.requestAccess()
        }
        if selectedCalendarID == nil {
            selectedCalendarID = calendarService.defaultCalendar?.calendarIdentifier
                ?? calendarService.writableCalendars.first?.calendarIdentifier
        }
    }

    private func summary(for draft: CalendarEventDraft) -> String {
        if draft.isAllDay {
            return draft.startDate.formatted(date: .abbreviated, time: .omitted) + " · all-day"
        }
        let duration = draft.durationMinutes == 60
            ? "1 hour"
            : "\(draft.durationMinutes) min"
        return draft.startDate.formatted(date: .abbreviated, time: .shortened) + " · " + duration
    }

    private func save() {
        guard !isSaving else { return }
        guard let calendar = calendarService.writableCalendars.first(where: {
            $0.calendarIdentifier == selectedCalendarID
        }) else {
            errorMessage = CalendarService.CalendarError.noWritableCalendar.message
            return
        }

        isSaving = true
        errorMessage = nil
        Task {
            var saved: [(sourceEventID: UUID, identifier: String)] = []
            for draft in batch.events {
                let result = await calendarService.add(
                    title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    start: draft.startDate,
                    durationMinutes: draft.durationMinutes,
                    isAllDay: draft.isAllDay,
                    location: draft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    notes: draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    calendar: calendar
                )
                switch result {
                case .success(let identifier):
                    if let sourceEventID = draft.sourceEventID {
                        saved.append((sourceEventID, identifier))
                    }
                case .failure(let error):
                    isSaving = false
                    if saved.isEmpty {
                        errorMessage = error.message
                    } else {
                        // Commit the successfully-created identifiers to SwiftData,
                        // then close this immutable batch. Keeping it open would let
                        // a retry create duplicates for the events Calendar already saved.
                        onSaved(saved)
                        dismiss()
                    }
                    return
                }
            }

            isSaving = false
            onSaved(saved)
            dismiss()
        }
    }
}
