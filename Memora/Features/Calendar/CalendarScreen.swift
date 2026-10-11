//
//  CalendarScreen.swift
//  Memora
//
//  The month, with the dates the notebook found.
//
//  Two kinds of dot appear under a day: filled blue for something already on
//  the user's Apple Calendar, hollow for something Memora read in the
//  handwriting but has *not* added. The distinction is the whole point — the
//  app never quietly writes to a calendar.
//
//  Grid, transcribed: week starts Monday, 7 columns, day cells 1:1 with an
//  11pt radius, today filled with the accent, dots 5pt at the bottom.
//

import SwiftUI
import SwiftData

struct CalendarScreen: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator
    @Environment(\.calendarService) private var calendarService
    @Environment(\.toastCenter) private var toast

    @Query(sort: \NoteEvent.startDate) private var events: [NoteEvent]
    /// Dated tasks belong on the calendar too — above all the ones the reader
    /// put on their calendar from Today's Tasks, which this screen used not to
    /// show at all ("I added it to Calendar and it isn't on that day").
    @Query(sort: \NoteTask.createdAt) private var tasks: [NoteTask]

    @State private var monthAnchor: Date = Calendar.memora.startOfMonth(for: .now)
    @State private var selectedDay: Date?
    @State private var calendarDraft: CalendarEventDraft?

    private var calendar: Calendar { .memora }

    var body: some View {
        MemoraPage {
            Eyebrow("Calendar").padding(.bottom, 12)

            // The month name and the controls that change it are one cluster,
            // left-aligned together. Pushed apart by a Spacer they read as two
            // unrelated things — on a wide iPad the arrows ended up a hand's
            // width away from the month they belong to, which is why moving
            // through the year did not feel like an offered action at all.
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(monthAnchor.formatted(.dateTime.month(.wide).year()))
                    .memoraTitle()
                    .foregroundStyle(tokens.ink)
                    .contentTransition(.numericText())

                monthStepper

                if !isShowingCurrentMonth {
                    todayButton
                }

                Spacer(minLength: 0)
            }

            Text("Dates Memora read in your handwriting, alongside what's already on your calendar.")
                .font(MemoraFont.callout)
                .foregroundStyle(tokens.ink2)
                .measure(46)
                .padding(.top, 10)

            monthGrid
                .padding(.top, 34)
                .frame(maxWidth: 620)
                // Dragging the month is the gesture people try first on a
                // calendar. The arrows stay for pointers and VoiceOver.
                .gesture(
                    DragGesture(minimumDistance: 24)
                        .onEnded { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            step(value.translation.width < 0 ? 1 : -1)
                        }
                )

            legend.padding(.top, 20)

            dayDetail.padding(.top, 40)
        }
        .sheet(item: $calendarDraft) { draft in
            CalendarConfirmationSheet(draft: draft) { outcome in
                applyCalendarSave(outcome)
            }
        }
    }

    // MARK: Stepper

    private var monthStepper: some View {
        HStack(spacing: 4) {
            Button { step(-1) } label: {
                Glyph(.back, size: 16).foregroundStyle(tokens.ink2).frame(width: 38, height: 38)
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityLabel("Previous month")
            .help("Previous month")

            Button { step(1) } label: {
                Glyph(.chevron, size: 16).foregroundStyle(tokens.ink2).frame(width: 38, height: 38)
            }
            .buttonStyle(ToolButtonStyle())
            .accessibilityLabel("Next month")
            .help("Next month")
        }
        .padding(3)
        .glassSurface(.g2, cornerRadius: 16, interactive: true)
        // A pointer or a keyboard should move through months too — on a Mac
        // there is no thumb to swipe with.
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
    }

    /// Only present when it has somewhere to go. A permanently visible
    /// "Today" on the current month is a control that does nothing.
    private var todayButton: some View {
        Button {
            withAnimation(MemoraMotion.transition(appearance)) {
                monthAnchor = calendar.startOfMonth(for: .now)
                selectedDay = nil
            }
            Haptics.shared.selectionChanged()
        } label: {
            Text("Today")
                .font(MemoraFont.foot)
                .fontWeight(.medium)
                .foregroundStyle(tokens.blue)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassCapsule(.g1, interactive: true)
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel("Back to this month")
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private var isShowingCurrentMonth: Bool {
        calendar.isDate(monthAnchor, equalTo: .now, toGranularity: .month)
    }

    private func step(_ months: Int) {
        guard let next = calendar.date(byAdding: .month, value: months, to: monthAnchor) else { return }
        withAnimation(MemoraMotion.transition(appearance)) {
            monthAnchor = calendar.startOfMonth(for: next)
            selectedDay = nil
        }
    }

    // MARK: Grid

    private var monthGrid: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(calendar.mondayFirstWeekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(MemoraFont.caption2)
                        .fontWeight(.semibold)
                        .tracking(0.5)
                        .foregroundStyle(tokens.ink3)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                ForEach(Array(gridDays.enumerated()), id: \.offset) { _, day in
                    if let day {
                        dayCell(day)
                    } else {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                    }
                }
            }
        }
        .padding(16)
        .glassSurface(.text, cornerRadius: 22)
    }

    /// The month laid out from Monday, with leading blanks.
    private var gridDays: [Date?] {
        let range = calendar.range(of: .day, in: .month, for: monthAnchor) ?? 1..<29
        let firstWeekday = calendar.component(.weekday, from: monthAnchor)
        // Convert Sunday-first (1...7) to Monday-first (0...6).
        let leading = (firstWeekday + 5) % 7
        var days: [Date?] = Array(repeating: nil, count: leading)
        for offset in range {
            days.append(calendar.date(byAdding: .day, value: offset - 1, to: monthAnchor))
        }
        return days
    }

    private func dayCell(_ day: Date) -> some View {
        let isToday = calendar.isDateInToday(day)
        let isSelected = selectedDay.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let dayEvents = events(on: day)
        let dayTasks = tasks(on: day)
        let hasCalendar = dayEvents.contains { $0.isInCalendar } || dayTasks.contains { $0.isInCalendar }
        let hasPending = dayEvents.contains { !$0.isInCalendar } || dayTasks.contains { !$0.isInCalendar }

        return Button {
            selectedDay = isSelected ? nil : day
            Haptics.shared.selectionChanged()
        } label: {
            VStack(spacing: 4) {
                Text("\(calendar.component(.day, from: day))")
                    .font(MemoraFont.callout)
                    .fontWeight(isToday ? .semibold : .regular)
                    .foregroundStyle(isToday ? .white : tokens.ink)

                HStack(spacing: 3) {
                    if hasCalendar {
                        Circle().fill(isToday ? Color.white : tokens.blue).frame(width: 5, height: 5)
                    }
                    if hasPending {
                        Circle()
                            .strokeBorder(isToday ? Color.white : tokens.blue, lineWidth: 1.2)
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(1, contentMode: .fit)
            .background {
                if isToday {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tokens.blue)
                } else if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tokens.fill2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .accessibilityValue(accessibilityValue(dayEvents))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func accessibilityValue(_ dayEvents: [NoteEvent]) -> String {
        guard !dayEvents.isEmpty else { return "No events" }
        let onCalendar = dayEvents.filter(\.isInCalendar).count
        let pending = dayEvents.count - onCalendar
        var parts: [String] = []
        if onCalendar > 0 { parts.append("\(onCalendar) on your calendar") }
        if pending > 0 { parts.append("\(pending) found in your notebook, not added") }
        return parts.joined(separator: ", ")
    }

    private var legend: some View {
        HStack(spacing: 18) {
            HStack(spacing: 7) {
                Circle().fill(tokens.blue).frame(width: 6, height: 6)
                Text("On your calendar").font(MemoraFont.caption).foregroundStyle(tokens.ink3)
            }
            HStack(spacing: 7) {
                Circle().strokeBorder(tokens.blue, lineWidth: 1.2).frame(width: 6, height: 6)
                Text("Found in your notebook").font(MemoraFont.caption).foregroundStyle(tokens.ink3)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Day detail

    @ViewBuilder
    private var dayDetail: some View {
        if let selectedDay {
            let dayEvents = events(on: selectedDay)
            let dayTasks = tasks(on: selectedDay)
            Block(title: selectedDay.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                if dayEvents.isEmpty && dayTasks.isEmpty {
                    Text("Nothing on this day.")
                        .font(MemoraFont.callout)
                        .foregroundStyle(tokens.ink3)
                } else {
                    VStack(spacing: 0) {
                        ForEach(dayEvents) { event in
                            HStack(spacing: 12) {
                                EventRow(event: event) {
                                    if let note = event.note {
                                        navigator.openNote(note.id, from: .calendar)
                                    }
                                }
                                if !event.isInCalendar {
                                    addButton { add(event) }
                                }
                            }
                        }
                        ForEach(dayTasks) { task in
                            HStack(spacing: 12) {
                                taskRow(task)
                                if !task.isInCalendar {
                                    addButton { calendarDraft = CalendarEventDraft(task: task) }
                                }
                            }
                        }
                    }
                }
            }
        } else if events.isEmpty && !tasks.contains(where: { $0.dueDate != nil && !$0.isDone }) {
            EmptyStateView(
                icon: .calendar,
                title: "No dates yet",
                message: "Write “lunch with Priya on Thursday” and Memora will offer to put it on your calendar. It never adds anything without asking."
            )
        }
    }

    private func events(on day: Date) -> [NoteEvent] {
        events.filter { !$0.isDismissed && calendar.isDate($0.startDate, inSameDayAs: day) }
    }

    private func tasks(on day: Date) -> [NoteTask] {
        Self.tasks(tasks, shownOn: day, alongside: events, calendar: calendar)
    }

    /// The dated, open tasks that belong on `day`. A line that produced both
    /// an event and its mirror task ("Call Rahul tomorrow at 5 pm") shows
    /// once — as the event — not twice.
    static func tasks(
        _ tasks: [NoteTask],
        shownOn day: Date,
        alongside events: [NoteEvent],
        calendar: Calendar
    ) -> [NoteTask] {
        let dayEvents = events.filter { calendar.isDate($0.startDate, inSameDayAs: day) }
        let eventTitles = Set(dayEvents.map { $0.title.lowercased() })
        return tasks.filter { task in
            guard !task.isDone, let due = task.dueDate, calendar.isDate(due, inSameDayAs: day) else { return false }
            return !eventTitles.contains(task.text.lowercased())
        }
    }

    private func addButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("Add")
                .font(MemoraFont.caption)
                .fontWeight(.medium)
                .foregroundStyle(tokens.blue)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .glassCapsule(.g1, interactive: true)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add to Calendar")
    }

    private func taskRow(_ task: NoteTask) -> some View {
        Button {
            if let note = task.note { navigator.openNote(note.id, from: .calendar) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Glyph(.check, size: 15)
                    .foregroundStyle(tokens.blue)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.text)
                        .font(MemoraFont.callout)
                        .foregroundStyle(tokens.ink)
                        .multilineTextAlignment(.leading)
                    Text(taskStatus(task))
                        .font(MemoraFont.caption)
                        .foregroundStyle(tokens.ink3)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(task.text). \(taskStatus(task))")
    }

    private func taskStatus(_ task: NoteTask) -> String {
        var parts: [String] = []
        if task.dueHasTime, let due = task.dueDate {
            parts.append(due.formatted(date: .omitted, time: .shortened))
        }
        parts.append(task.isInCalendar ? "On your calendar" : "Task from your notebook")
        return parts.joined(separator: " · ")
    }

    private func add(_ event: NoteEvent) {
        calendarDraft = CalendarEventDraft(event: event)
    }

    private func applyCalendarSave(_ outcome: CalendarSaveOutcome) {
        let draft = outcome.draft
        if let taskID = draft.sourceTaskID, let task = tasks.first(where: { $0.id == taskID }) {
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
              let event = events.first(where: { $0.id == sourceID }) else { return }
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

}

// MARK: - Calendar helpers

extension Calendar {
    /// The approved design's week starts on Monday.
    static var memora: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    func startOfMonth(for date: Date) -> Date {
        self.date(from: dateComponents([.year, .month], from: date)) ?? date
    }

    /// Localised single-letter weekday symbols, Monday first.
    var mondayFirstWeekdaySymbols: [String] {
        let symbols = veryShortStandaloneWeekdaySymbols
        guard symbols.count == 7 else { return symbols }
        return Array(symbols[1...6]) + [symbols[0]]
    }
}
