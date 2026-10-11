//
//  HomeView.swift
//  Memora
//
//  Home.
//
//  Calm, personal, and not a greeting. No "Good morning, Sid." The page opens
//  with the date, the word Notebook, and one sentence about what the notebook
//  is for. Everything below is the user's own writing, reflected back.
//
//  Layout, transcribed: page padding 56/64/130/116 (narrow 52/32/120/96,
//  phone 70/24/118), a two-column grid with a 292pt aside pinned at top 136.
//
//  The aside is pinned by aligning it with the *title*, not by a magic offset:
//  a custom vertical alignment carries the top of the word "Notebook" across to
//  the aside column, so "Today's Tasks" sits level with it whatever the
//  datestamp or the weather row happens to measure. That is what "pinned at
//  top 136" means once the type is real.
//

import SwiftUI
import SwiftData

struct HomeView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator
    @Environment(\.notebookStore) private var store
    @Environment(\.toastCenter) private var toast
    @Environment(\.calendarService) private var calendarService
    @Environment(\.reminderService) private var reminderService
    @Environment(\.notificationService) private var notificationService
    @Environment(\.appSettings) private var settings
    @Environment(\.weatherStore) private var weather
    @Environment(\.intelligence) private var intelligence

    /// Recent notes, newest first.
    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]
    @Query(sort: \DailySummary.dateStart, order: .reverse) private var dailySummaryRecords: [DailySummary]
    /// Open tasks the notebook found.
    @Query(filter: #Predicate<NoteTask> { !$0.isDone }, sort: \NoteTask.createdAt, order: .reverse)
    private var openTasks: [NoteTask]
    @Query(sort: \NoteEvent.startDate, order: .forward) private var events: [NoteEvent]

    @State private var lastWritingDate: Date?
    @State private var lastWritingPage: Int?
    @State private var calendarDraft: CalendarEventDraft?
    @State private var calendarBatch: CalendarBatchDraft?
    @State private var remindersInFlight: Set<UUID> = []
    /// Which page of open tasks the aside is showing.
    @State private var taskPage = 0
    /// True while the reader's own "summarise now" request is in flight.
    @State private var isSummarising = false

    private var isSingleColumn: Bool { appearance.density != .regular }

    var body: some View {
        MemoraPage {
            if isSingleColumn {
                // One column: the aside follows the page, because there is no
                // second column to pin it to.
                VStack(alignment: .leading, spacing: 0) {
                    header
                    mainColumn.padding(.top, 38)
                    asideColumn.padding(.top, 40)
                }
            } else {
                // Two columns. The aside starts level with the word "Notebook"
                // rather than below the whole header, so open tasks and
                // upcoming events are readable without scrolling.
                HStack(alignment: .memoraTitleTop, spacing: 56) {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        mainColumn.padding(.top, 52)
                    }

                    asideColumn
                        .frame(width: 292)
                        .alignmentGuide(.memoraTitleTop) { $0[.top] }
                }
            }
        }
        .task { await loadContinueWriting() }
        .task { await weather.refreshIfStale() }
        .sheet(item: $calendarDraft) { draft in
            CalendarConfirmationSheet(draft: draft) { outcome in
                applyCalendarSave(outcome)
            }
        }
        .sheet(item: $calendarBatch) { batch in
            CalendarBatchConfirmationSheet(batch: batch) { saved in
                applyBatchCalendarSave(saved)
            }
        }
    }

    // MARK: Header

    /// Datestamp, weather, title, lede, and any calendar suggestions — the part
    /// of the page that is Memora talking rather than the reader's own writing.
    @ViewBuilder
    private var header: some View {
        datestamp

        Text("Notebook")
            .memoraLargeTitle()
            .foregroundStyle(tokens.ink)
            // Carries the top of the title across to the aside column.
            .alignmentGuide(.memoraTitleTop) { $0[.top] }

        Text(Brand.homeLede)
            .memoraLede()
            .foregroundStyle(tokens.ink2)
            .measure(30)
            .padding(.top, 14)

        // Dates the notebook found that aren't on the calendar yet.
        if settings.suggestCalendarEvents, !pendingEvents.isEmpty {
            CalendarSyncCard(
                events: pendingEvents,
                onAdd: { addEvent($0) },
                onAddAll: { addAll() },
                onDismiss: { event in
                    Task { await store.dismissEvent(id: event.id) }
                    toast.show("Won't suggest that date again")
                }
            )
            .padding(.top, 34)
        }
    }

    // MARK: Datestamp

    /// The date, and beside it the weather if there is any.
    ///
    /// The weather is deliberately set in the same size and colour as the date
    /// and separated only by a hairline: it is context, not a widget, and it
    /// must never out-shout the one line of the page that is always true.
    private var datestamp: some View {
        HStack(spacing: 10) {
            Text(Date.now.memoraDatestamp.uppercased())
                .font(MemoraFont.caption)
                .fontWeight(.medium)
                .tracking(0.4)
                .foregroundStyle(tokens.ink3)

            if let snapshot = weather.snapshot {
                Rectangle()
                    .fill(tokens.ink4)
                    .frame(width: 1, height: 10)

                WeatherStamp(snapshot: snapshot, attribution: weather.attribution)
                    .transition(.opacity)
            }
        }
        .padding(.bottom, 14)
        .animation(MemoraMotion.fast(appearance), value: weather.snapshot)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Main column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Block(title: "Today's Summary") {
                if !settings.periodicSummaries {
                    Text("Daily summaries are turned off in Settings.")
                        .memoraParagraph()
                        .foregroundStyle(tokens.ink2)
                        .measure(62)
                } else {
                    if let summary = todaysSummary {
                        Text(summary)
                            .memoraParagraph()
                            .foregroundStyle(tokens.ink)
                            .measure(62)
                    } else if notes.isEmpty {
                        Text("Nothing written today yet. When you write, this is where the day gets summarised.")
                            .memoraParagraph()
                            .foregroundStyle(tokens.ink2)
                            .measure(62)
                    } else {
                        Text("Today isn't summarised yet. Memora does it in the evening, or you can ask for it now.")
                            .memoraParagraph()
                            .foregroundStyle(tokens.ink2)
                            .measure(62)
                    }

                    summariseNowRow.padding(.top, 16)
                }
            }

            PrimaryCTA(
                title: "Continue writing",
                subtitle: continueWritingSubtitle,
                icon: .pen
            ) {
                navigator.continueWriting()
            }

            // A hairline and real air above Recent Notes. Below the CTA the
            // page changes from what Memora has to say to what the reader
            // wrote, and without a break the cards read as a trimmed-off
            // continuation of the button.
            Rectangle()
                .fill(tokens.sep)
                .frame(height: 0.5)
                .padding(.top, 46)

            Block(title: "Recent Notes") {
                if notes.isEmpty {
                    EmptyStateView(
                        icon: .book,
                        title: "The page is already there",
                        message: "Open the notebook and start writing. Everything you write shows up here.",
                        actionTitle: "Open the notebook",
                        action: { navigator.openNotebook() }
                    )
                } else {
                    NoteGrid(notes: Array(notes.prefix(3))) { note in
                        navigator.openNote(note.id, from: .home)
                    }
                }
            }
            .padding(.top, 38)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Summarise now

    /// The one place in Memora where a cloud request is the point rather than
    /// a side effect: the reader asking for today's summary instead of waiting
    /// for the evening. It is the same single request the scheduler sends, so
    /// pressing it cannot produce a second, different summary of the same day.
    private var summariseNowRow: some View {
        HStack(spacing: 12) {
            Button {
                summariseNow()
            } label: {
                HStack(spacing: 7) {
                    if isSummarising {
                        ProgressView().controlSize(.small)
                    } else {
                        Glyph(.sparkle, size: 13)
                    }
                    Text(isSummarising ? "Summarising today…" : "Summarise today now")
                }
                .font(MemoraFont.foot)
                .fontWeight(.medium)
                .foregroundStyle(isSummarising ? tokens.ink2 : tokens.blue)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassCapsule(.g1, interactive: true)
            }
            .buttonStyle(ToolButtonStyle())
            .disabled(isSummarising)
            .accessibilityLabel("Summarise today now")
            .accessibilityHint("Asks Memora's summary service to read today's writing")

            if let status = summaryStatus {
                Text(status)
                    .font(MemoraFont.caption)
                    .foregroundStyle(tokens.ink3)
            }

            Spacer(minLength: 0)
        }
    }

    /// Where today's summary stands, in the reader's terms rather than the
    /// state machine's.
    private var summaryStatus: String? {
        guard let record = todaysSummaryRecord else { return nil }
        switch record.state {
        case .current:
            guard let generatedAt = record.generatedAt else { return nil }
            return "Updated \(generatedAt.formatted(.dateTime.hour().minute()))"
        case .stale:
            return "Today's writing has changed since this summary"
        case .failed:
            return "The last attempt didn't come back"
        case .generating:
            return nil
        case .pending:
            return nil
        }
    }

    private func summariseNow() {
        guard !isSummarising else { return }
        isSummarising = true
        Task {
            let outcome = await intelligence.generateNow()
            isSummarising = false
            switch outcome {
            case .updated:
                toast.show("Today's summary updated")
                Haptics.shared.snap()
            case .alreadyCurrent:
                toast.show("Today's summary is already up to date")
            case .nothingWritten:
                toast.show("Nothing written today yet")
            case .busy:
                toast.show("Memora is already summarising today")
            case .unavailable(let message):
                toast.show(message)
            }
        }
    }

    // MARK: Aside

    private var asideColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Block(title: "Today's Tasks") {
                if openTasks.isEmpty {
                    Text("No open tasks. Anything you write that looks like a task appears here.")
                        .font(MemoraFont.foot)
                        .foregroundStyle(tokens.ink3)
                        .measure(34)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(pagedTasks) { task in
                            VStack(alignment: .leading, spacing: 0) {
                                TaskRow(
                                    task: task,
                                    onToggle: { toggle(task) },
                                    onOpenNote: task.note.map { note in { navigator.openNote(note.id, from: .home) } },
                                    showsSeparator: false
                                )

                                // Where the job can still go. Today's Tasks is
                                // where the reader actually looks at their
                                // tasks, and it was the one place that showed
                                // them without offering to do anything with
                                // them.
                                FlowRow(spacing: 6) {
                                    // A dated task only. Reminders attaches no
                                    // alarm without a time, so offering this on
                                    // an undated one files something that never
                                    // speaks up.
                                    if !task.isInReminders, task.dueDate != nil {
                                        taskAction("Remind me", icon: .bell) { remind(task) }
                                    }
                                    if !task.isInCalendar {
                                        taskAction("Calendar", icon: .calendar) { addToCalendar(task) }
                                    }
                                }
                                .padding(.leading, 34)
                                .padding(.bottom, 13)
                            }
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(tokens.sep).frame(height: 0.5)
                            }
                        }

                        // A long list pages rather than growing without end.
                        // The aside is a fixed-width column beside the writing;
                        // letting forty tasks stack down it would push Upcoming
                        // Events off the page and turn a glance into a scroll.
                        if taskPageCount > 1 {
                            Pager(
                                page: taskPage,
                                pageCount: taskPageCount,
                                itemCount: openTasks.count,
                                itemNoun: "task",
                                onChange: { taskPage = $0 }
                            )
                            .padding(.top, 14)
                        }
                    }
                    // Completing the last task on the final page would leave the
                    // aside showing an empty page, so the window follows the list.
                    .onChange(of: openTasks.count) { _, _ in clampTaskPage() }
                }
            }

            Block(title: "Upcoming Events") {
                if upcomingEvents.isEmpty {
                    Text("Nothing coming up. Write a date and Memora will offer to add it.")
                        .font(MemoraFont.foot)
                        .foregroundStyle(tokens.ink3)
                        .measure(34)
                } else {
                    VStack(spacing: 0) {
                        ForEach(upcomingEvents) { event in
                            EventRow(event: event) {
                                if let note = event.note {
                                    navigator.openNote(note.id, from: .home)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Task paging

    /// Tasks per page of the aside. Five is what fits beside the writing
    /// without the column outgrowing the main content next to it.
    private static let tasksPerPage = 5

    private var taskPageCount: Int {
        max(1, Int(ceil(Double(openTasks.count) / Double(Self.tasksPerPage))))
    }

    private var pagedTasks: [NoteTask] {
        let start = min(taskPage, taskPageCount - 1) * Self.tasksPerPage
        guard start < openTasks.count else { return [] }
        let end = min(start + Self.tasksPerPage, openTasks.count)
        return Array(openTasks[start..<end])
    }

    /// Keeps the visible page inside the list as tasks are completed elsewhere.
    private func clampTaskPage() {
        let last = taskPageCount - 1
        if taskPage > last { taskPage = max(0, last) }
    }

    // MARK: Derived content

    /// The persisted Daily Summary for the current local day. The existing
    /// UI stays unchanged; only its data source moved from per-note summaries
    /// to the one local DailySummary record.
    private var todaysSummaryRecord: DailySummary? {
        let key = DailySummary.dateKey(for: .now)
        return dailySummaryRecords.first { $0.dateKey == key }
    }

    private var todaysSummary: String? {
        todaysSummaryRecord?
            .summary?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
    }

    private var upcomingEvents: [NoteEvent] {
        events.filter { $0.startDate > .now && !$0.isDismissed }.prefix(3).map { $0 }
    }

    private var pendingEvents: [NoteEvent] {
        events.filter { !$0.isInCalendar && !$0.isDismissed && $0.startDate > .now.addingTimeInterval(-86_400) }
    }

    private var continueWritingSubtitle: String {
        guard let lastWritingDate else { return "Start a new page" }
        let page = lastWritingPage.map { "Page \($0) · " } ?? ""
        return page + lastWritingDate.memoraAgo
    }

    private func loadContinueWriting() async {
        let documentID = await store.primaryDocumentID()
        lastWritingDate = await store.lastWritingDate(documentID: documentID)
        if let location = await store.lastWritingLocation(documentID: documentID) {
            let descriptors = await store.loadSegmentDescriptors(documentID: documentID)
            if let index = descriptors.sorted(by: { $0.index < $1.index })
                .firstIndex(where: { $0.id == location.segmentID }) {
                lastWritingPage = index + 1
            }
        }
    }

    // MARK: Actions

    private func toggle(_ task: NoteTask) {
        let isCompleting = !task.isDone
        task.isDone.toggle()

        if isCompleting {
            notificationService.cancel(taskID: task.id)
        } else if task.isInReminders, let due = task.dueDate, due > .now {
            Task {
                _ = await notificationService.schedule(taskID: task.id, title: task.text, at: due)
            }
        }
        Haptics.shared.selectionChanged()
    }

    private func addEvent(_ event: NoteEvent) {
        calendarDraft = CalendarEventDraft(event: event)
    }

    /// Offers a task to the calendar through the same confirmation sheet a
    /// detected date goes through. Nothing is written until it is confirmed.
    private func addToCalendar(_ task: NoteTask) {
        calendarDraft = CalendarEventDraft(task: task)
    }

    private func remind(_ task: NoteTask) {
        // A second tap while the first save is still in flight would file a
        // second reminder: the chip only disappears once the first succeeds.
        guard !task.isInReminders, !remindersInFlight.contains(task.id) else { return }
        remindersInFlight.insert(task.id)
        Task {
            defer { remindersInFlight.remove(task.id) }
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

    private func taskAction(
        _ title: String,
        icon: MemoraIcon,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                Glyph(icon, size: 11)
                Text(title).font(MemoraFont.caption2).fontWeight(.medium)
            }
            .foregroundStyle(tokens.blue)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .glassCapsule(.g1, interactive: true)
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(title)
    }

    private func applyCalendarSave(_ outcome: CalendarSaveOutcome) {
        let draft = outcome.draft

        // A task the reader put on the calendar stays a task, and records
        // where it went so it is never offered there twice.
        if let taskID = draft.sourceTaskID,
           let task = openTasks.first(where: { $0.id == taskID }) {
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

    private func addAll() {
        let drafts = pendingEvents.map(CalendarEventDraft.init(event:))
        guard !drafts.isEmpty else { return }
        calendarBatch = CalendarBatchDraft(events: drafts)
    }

    private func applyBatchCalendarSave(
        _ saved: [(sourceEventID: UUID, identifier: String, alertMinutesBefore: Int?)]
    ) {
        for result in saved {
            guard let event = events.first(where: { $0.id == result.sourceEventID }) else { continue }
            event.isInCalendar = true
            event.calendarEventIdentifier = result.identifier
            event.alertMinutesBefore = result.alertMinutesBefore
        }
        toast.show(saved.count > 1 ? "\(saved.count) events added to Calendar"
                   : saved.count == 1 ? "Added to Calendar"
                   : "Nothing was added")
    }
}

// MARK: - Note grid
//
// .notes — three columns, two when narrow, two on phone; gap 20/14.

struct NoteGrid: View {
    let notes: [Note]
    let onSelect: (Note) -> Void

    @Environment(\.memoraAppearance) private var appearance

    private var columns: [GridItem] {
        let count: Int
        switch appearance.density {
        case .regular: count = 3
        case .narrow:  count = 2
        case .phone:   count = 2
        }
        let spacing: CGFloat = appearance.density == .phone ? 14 : 20
        return Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: appearance.density == .phone ? 14 : 20) {
            ForEach(notes) { note in
                // Every card carries the note's real identity through to the
                // navigator. There is no path here that opens "a note".
                NoteCard(note: note) { onSelect(note) }
            }
        }
    }
}

// MARK: - Title alignment
//
// Lets the aside column line its first row up with the top of the word
// "Notebook" in the other column. A constant offset would drift the moment the
// datestamp wrapped, the weather appeared, or Dynamic Type changed the title's
// size; carrying the guide across means the two columns stay level by
// construction.

private enum MemoraTitleTopAlignment: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.top] }
}

extension VerticalAlignment {
    static let memoraTitleTop = VerticalAlignment(MemoraTitleTopAlignment.self)
}

// MARK: - Weather stamp
//
// One temperature beside the date. Not a forecast and not a card. It is
// tappable for one reason only: a live WeatherKit reading has to be able to
// show the Apple Weather mark and its legal link, and the place a reader looks
// for where a number came from is the number itself.

struct WeatherStamp: View {

    let snapshot: WeatherSnapshot
    let attribution: WeatherAttributionInfo?

    @Environment(\.tokens) private var tokens
    @State private var showsAttribution = false

    var body: some View {
        if let attribution {
            Button { showsAttribution = true } label: { reading }
                .buttonStyle(.plain)
                .accessibilityHint("Shows where the weather comes from")
                .popover(isPresented: $showsAttribution) {
                    WeatherAttributionView(attribution: attribution)
                        .padding(18)
                        .presentationCompactAdaptation(.popover)
                }
        } else {
            reading
        }
    }

    private var reading: some View {
        HStack(spacing: 5) {
            Image(systemName: snapshot.symbolName)
                // Multicolour keeps a sun yellow and a cloud grey without the
                // app having to know which symbol arrived.
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 12))

            Text(snapshot.formattedTemperature)
                .font(MemoraFont.caption)
                .fontWeight(.medium)
                .tracking(0.4)
                .foregroundStyle(tokens.ink3)
        }
        .contentShape(Rectangle())
        // The glyph and the number are one fact, so VoiceOver reads one phrase.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.accessibilityDescription)
    }
}

// MARK: - Weather attribution
//
// The Apple Weather mark and the "Other data sources" link, as WeatherKit's
// terms require. Shown from the weather stamp and on the Privacy page.

struct WeatherAttributionView: View {

    let attribution: WeatherAttributionInfo

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    private var markURL: URL? {
        appearance.isDark ? attribution.markDarkURL : attribution.markLightURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: markURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    // The mark itself is only an image URL; until it loads, or
                    // if it cannot, the words stand in for it.
                    Text("\u{F8FF} Weather")
                        .font(MemoraFont.callout)
                        .fontWeight(.semibold)
                        .foregroundStyle(tokens.ink)
                }
            }
            .frame(height: 16, alignment: .leading)
            .accessibilityLabel("Apple Weather")

            Link("Other data sources", destination: attribution.legalPageURL)
                .font(MemoraFont.foot)
                .foregroundStyle(tokens.ink2)
                .underline()
        }
    }
}

// MARK: - Calendar sync card
//
// .calsync — glass-text, radius 22, 38pt accent glyphbox, "Add all" pill.

struct CalendarSyncCard: View {
    let events: [NoteEvent]
    let onAdd: (NoteEvent) -> Void
    let onAddAll: () -> Void
    /// "Not for my calendar": the date leaves Home and is not offered again.
    var onDismiss: ((NoteEvent) -> Void)? = nil

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    private var isStacked: Bool { appearance.density != .regular }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            VStack(spacing: 0) {
                ForEach(events) { event in
                    row(event)
                }
            }
            .padding(.top, 13)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.sep).frame(height: 0.5)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 17)
        .padding(.bottom, 13)
        .frame(maxWidth: 560, alignment: .leading)
        .glassSurface(.text, cornerRadius: 22)
    }

    private var header: some View {
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 13))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 13))

        return layout {
            HStack(spacing: 13) {
                Glyph(.calendar, size: 18)
                    .foregroundStyle(tokens.blue)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tokens.blueSoft)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(MemoraFont.callout)
                        .fontWeight(.medium)
                        .foregroundStyle(tokens.ink)
                    Text("Dates picked up from your handwriting")
                        .font(MemoraFont.caption)
                        .foregroundStyle(tokens.ink2)
                }

                if !isStacked { Spacer(minLength: 0) }
            }

            // Styling inside the label: the whole blue shape is the button.
            Button(action: onAddAll) {
                Text(events.count > 1 ? "Add all \(events.count)" : "Add")
                    .font(MemoraFont.foot)
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
                    .padding(.horizontal, isStacked ? 0 : 16)
                    .padding(.vertical, isStacked ? 11 : 9)
                    .frame(maxWidth: isStacked ? .infinity : nil)
                    .background(
                        RoundedRectangle(cornerRadius: isStacked ? 14 : 999, style: .continuous)
                            .fill(tokens.blue)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: isStacked ? 14 : 999, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var title: String {
        let n = events.count
        return n == 1
            ? "1 new date not on your calendar yet"
            : "\(n) new dates not on your calendar yet"
    }

    private func row(_ event: NoteEvent) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title)
                    .font(MemoraFont.callout)
                    .foregroundStyle(tokens.ink)
                Text(event.startDate.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()))
                    .font(MemoraFont.caption2)
                    .foregroundStyle(tokens.ink3)
            }
            Spacer(minLength: 0)
            // The padding and glass live inside the label so the whole pill
            // is the button, not just the word.
            Button { onAdd(event) } label: {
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

            if let onDismiss {
                Button { onDismiss(event) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.ink3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .padding(-8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss \(event.title)")
                .accessibilityHint("Not for your calendar. It won't be suggested again.")
            }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            if event.id != events.last?.id {
                Rectangle().fill(tokens.sep).frame(height: 0.5)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
