import SwiftUI
import EventKit
import UIKit

/// What actually happened when the reader confirmed an event.
///
/// Carries both identifiers because one tap can now produce two things — the
/// calendar entry and, if asked for, the reminder — and the note has to record
/// each so neither is ever offered or created twice.
struct CalendarSaveOutcome {
    let draft: CalendarEventDraft
    let eventIdentifier: String
    let reminderIdentifier: String?

    /// Says which of the two things actually happened. "Added to Calendar"
    /// after the reader also asked for a reminder is a half-truth, and the
    /// alert is worth confirming out loud because it is the part that makes
    /// the phone speak up later.
    var toastMessage: String {
        if reminderIdentifier != nil { return "Added to Calendar and Reminders" }
        guard let minutes = draft.alert.minutesBefore else { return "Added to Calendar" }
        return minutes == 0
            ? "Added to Calendar · alerts at the time"
            : "Added to Calendar · alerts \(EventAlertLead(minutesBefore: minutes).label.lowercased())"
    }
}

/// A value copy of a detected event. The editor never mutates SwiftData until
/// EventKit has successfully saved the user's confirmed event.
struct CalendarEventDraft: Identifiable, Equatable {
    let id = UUID()
    let sourceEventID: UUID?

    /// Set when the reader is putting a *task* on the calendar rather than a
    /// detected date.
    ///
    /// The two are the same sentence read two ways — "pick up laundry
    /// tomorrow 5pm" is a job to tick off and a thing that occupies five
    /// o'clock — and which one the notebook happened to file it as should
    /// not decide what the reader is allowed to do with it.
    let sourceTaskID: UUID?

    var title: String
    var startDate: Date
    var durationMinutes: Int
    var isAllDay: Bool
    var location: String
    var notes: String

    /// When to be alerted by the calendar entry itself.
    var alert: EventAlertLead

    /// Whether to also file a checkable item in Reminders. Off unless the
    /// reader turns it on: Memora does not write to two apps for one tap
    /// without being asked.
    var alsoAddToReminders: Bool = false

    init(event: NoteEvent) {
        sourceEventID = event.id
        sourceTaskID = nil
        title = event.title
        startDate = event.startDate
        durationMinutes = max(15, event.durationMinutes)
        isAllDay = event.isAllDay
        location = event.location ?? ""
        notes = event.notes ?? "Detected in \(Brand.appName)."
        alert = event.alertMinutesBefore.map(EventAlertLead.init(minutesBefore:))
            ?? .suggested(isAllDay: event.isAllDay)
        alsoAddToReminders = false
    }

    /// A task, offered to the calendar.
    ///
    /// `dueHasTime` is what keeps this honest: a task dated only by day gets
    /// an all-day entry, rather than an appointment at the notebook's own
    /// default hour that the reader never wrote down.
    init(task: NoteTask) {
        sourceEventID = nil
        sourceTaskID = task.id
        title = task.text
        let timed = task.dueHasTime
        startDate = task.dueDate ?? Self.nextRoundHour()
        durationMinutes = 60
        isAllDay = task.dueDate != nil && !timed
        location = ""
        notes = "From your notebook in \(Brand.appName)."
        alert = .suggested(isAllDay: isAllDay)
        alsoAddToReminders = false
    }

    /// The top of the next hour, for a task the reader never dated. Better
    /// than "now", which lands the picker on an event that has already begun.
    private static func nextRoundHour(from reference: Date = .now) -> Date {
        let calendar = Calendar.current
        let hour = calendar.date(byAdding: .hour, value: 1, to: reference) ?? reference
        return calendar.date(
            bySettingHour: calendar.component(.hour, from: hour), minute: 0, second: 0, of: hour
        ) ?? hour
    }

    init(
        title: String,
        startDate: Date,
        durationMinutes: Int = 60,
        isAllDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        alert: EventAlertLead? = nil,
        sourceEventID: UUID? = nil,
        sourceTaskID: UUID? = nil
    ) {
        self.sourceEventID = sourceEventID
        self.sourceTaskID = sourceTaskID
        self.title = title
        self.startDate = startDate
        self.durationMinutes = max(15, durationMinutes)
        self.isAllDay = isAllDay
        self.location = location ?? ""
        self.notes = notes ?? "Detected in \(Brand.appName)."
        self.alert = alert ?? .suggested(isAllDay: isAllDay)
    }
}

/// Explicit EventKit confirmation with every field required by the product
/// contract, including writable-calendar selection. Nothing is written until
/// the user taps Add to Calendar here.
struct CalendarConfirmationSheet: View {
    let initialDraft: CalendarEventDraft
    let onSaved: (CalendarSaveOutcome) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendarService) private var calendarService
    @Environment(\.reminderService) private var reminderService
    @Environment(\.tokens) private var tokens

    @State private var draft: CalendarEventDraft
    @State private var selectedCalendarID: String?
    @State private var isSaving = false
    @State private var errorMessage: String?
    /// Set once the event is in Calendar. From then on the sheet can only be
    /// closed: a second Add would create a second event.
    @State private var eventSaved = false

    init(draft: CalendarEventDraft, onSaved: @escaping (CalendarSaveOutcome) -> Void) {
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

                Section {
                    Picker("Remind me", selection: $draft.alert) {
                        ForEach(EventAlertLead.allCases) { lead in
                            Text(lead.label).tag(lead)
                        }
                    }
                    Toggle("Also add to Reminders", isOn: $draft.alsoAddToReminders)
                } header: {
                    Text("Reminder")
                } footer: {
                    Text(reminderFooter)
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
                    if eventSaved {
                        Button("Done") { dismiss() }
                            .fontWeight(.semibold)
                    } else {
                        Button("Add") { save() }
                            .fontWeight(.semibold)
                            .disabled(!canSave || isSaving)
                    }
                }
            }
            .task { await prepareAccess() }
            .onChange(of: draft.isAllDay) { _, isAllDay in
                // An all-day entry has no "30 minutes before" worth the name,
                // and a timed one should not silently keep an all-day choice.
                draft.alert = .suggested(isAllDay: isAllDay)
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isSaving)
    }

    /// Says plainly what the two switches will and will not do, because the
    /// difference between an alert and a reminder is exactly the thing people
    /// get wrong about both apps.
    private var reminderFooter: String {
        switch (draft.alert, draft.alsoAddToReminders) {
        case (.none, false):
            return "This event won't alert you. Your note is unchanged either way."
        case (.none, true):
            return "A reminder you can tick off goes to your Reminders list, due at the event's time."
        case (let lead, false):
            return "Your calendar will alert you \(lead.label.lowercased()) this starts."
        case (let lead, true):
            return "Your calendar will alert you \(lead.label.lowercased()) this starts, and a reminder you can tick off goes to your Reminders list."
        }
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
        guard !isSaving, !eventSaved else { return }
        guard let calendar = calendarService.writableCalendars.first(where: {
            $0.calendarIdentifier == selectedCalendarID
        }) else {
            errorMessage = CalendarService.CalendarError.noWritableCalendar.message
            return
        }

        isSaving = true
        errorMessage = nil
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let result = await calendarService.add(
                title: title,
                start: draft.startDate,
                durationMinutes: draft.durationMinutes,
                isAllDay: draft.isAllDay,
                location: draft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                notes: draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                alertMinutesBefore: draft.alert.minutesBefore,
                calendar: calendar
            )

            switch result {
            case .success(let identifier):
                // The calendar entry is saved. A refused or failed reminder
                // from here is reported but does not undo it — the reader
                // asked for the event first, and silently rolling it back
                // would be worse than telling them the second half failed.
                var reminderIdentifier: String?
                if draft.alsoAddToReminders {
                    let reminder = await reminderService.add(
                        title: title,
                        due: draft.startDate,
                        notes: draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                        alertMinutesBefore: draft.alert.minutesBefore
                    )
                    switch reminder {
                    case .success(let id):
                        reminderIdentifier = id
                    case .failure(let error):
                        isSaving = false
                        eventSaved = true
                        onSaved(
                            CalendarSaveOutcome(
                                draft: draft,
                                eventIdentifier: identifier,
                                reminderIdentifier: nil
                            )
                        )
                        errorMessage = "Added to Calendar. \(error.message)"
                        return
                    }
                }

                isSaving = false
                onSaved(
                    CalendarSaveOutcome(
                        draft: draft,
                        eventIdentifier: identifier,
                        reminderIdentifier: reminderIdentifier
                    )
                )
                dismiss()

            case .failure(let error):
                isSaving = false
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
    let onSaved: ([(sourceEventID: UUID, identifier: String, alertMinutesBefore: Int?)]) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendarService) private var calendarService

    @State private var selectedCalendarID: String?
    @State private var alert: EventAlertLead = .thirtyMinutes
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

                Section {
                    Picker("Remind me", selection: $alert) {
                        ForEach(EventAlertLead.allCases) { lead in
                            Text(lead.label).tag(lead)
                        }
                    }
                } header: {
                    Text("Reminder")
                } footer: {
                    Text(alert == .none
                         ? "These events won't alert you."
                         : "Every event added here gets the same alert. You can change any of them in Calendar afterwards.")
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
        let lead = alert.minutesBefore
        Task {
            var saved: [(sourceEventID: UUID, identifier: String, alertMinutesBefore: Int?)] = []
            for draft in batch.events {
                let result = await calendarService.add(
                    title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    start: draft.startDate,
                    durationMinutes: draft.durationMinutes,
                    isAllDay: draft.isAllDay,
                    location: draft.location.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    notes: draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    alertMinutesBefore: lead,
                    calendar: calendar
                )
                switch result {
                case .success(let identifier):
                    if let sourceEventID = draft.sourceEventID {
                        saved.append((sourceEventID, identifier, lead))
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
