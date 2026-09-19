//
//  TimelineView.swift
//  Memora
//
//  Everything, in the order it was written.
//
//  The timeline is the honest view of a notebook: one continuous sequence,
//  grouped by day. Each entry carries its note's identity, so tapping through
//  and then choosing "Go to this note" lands on the ink itself.
//
//  Why it pages instead of scrolling forever
//  -----------------------------------------
//  A notebook that never ends produces a timeline that never ends, and every
//  row here renders a real slice of handwriting — not a string. Scrolling a
//  thousand of those is both a worse way to find a page and a thousand
//  drawings rasterised for one screenful. A page of a fixed size is the same
//  answer Home already gives its task list, and it uses the same control.
//

import SwiftUI
import SwiftData

struct TimelineView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.navigator) private var navigator
    @Environment(\.notebookEngine) private var engine
    @Environment(\.toastCenter) private var toast

    @Query(sort: \Note.createdAt, order: .reverse) private var notes: [Note]

    /// Which page of the timeline is showing.
    @State private var page = 0

    /// The note the reader has asked to delete, held until they confirm.
    ///
    /// A value rather than the model object on purpose: the dialog is still
    /// on screen for a frame after the note is gone, and reading a deleted
    /// SwiftData object is not something to do in a message string.
    @State private var pendingDeletion: PendingDeletion?
    @State private var isDeleting = false

    private struct PendingDeletion: Identifiable, Equatable {
        let id: UUID
        let title: String
    }

    /// Entries per page. Enough that a day usually stays whole, few enough
    /// that a page is one glance and a bounded number of ink previews.
    private static let notesPerPage = 12

    private var pageCount: Int {
        max(1, Int(ceil(Double(notes.count) / Double(Self.notesPerPage))))
    }

    private var pagedNotes: [Note] {
        let start = min(page, pageCount - 1) * Self.notesPerPage
        guard start < notes.count else { return [] }
        return Array(notes[start..<min(start + Self.notesPerPage, notes.count)])
    }

    /// The current page's entries, grouped by the day they were written.
    private var groups: [(day: Date, notes: [Note])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: pagedNotes) { calendar.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.createdAt > $1.createdAt }) }
    }

    var body: some View {
        MemoraPage {
            Eyebrow("Timeline").padding(.bottom, 12)

            Text("Everything, in order")
                .memoraTitle()
                .foregroundStyle(tokens.ink)

            Text("Your notebook from the most recent page backwards.")
                .memoraLede()
                .foregroundStyle(tokens.ink2)
                .measure(34)
                .padding(.top, 12)

            if notes.isEmpty {
                EmptyStateView(
                    icon: .clock,
                    title: "Your first page is waiting",
                    message: "As soon as you write something, it appears here with the day you wrote it.",
                    actionTitle: "Open the notebook",
                    action: { navigator.openNotebook() }
                )
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(groups, id: \.day) { group in
                        daySection(group)
                    }

                    if pageCount > 1 {
                        Pager(
                            page: min(page, pageCount - 1),
                            pageCount: pageCount,
                            itemCount: notes.count,
                            itemNoun: "entry",
                            onChange: { page = $0 }
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 6)
                    }
                }
                .padding(.top, 44)
                // Deleting the last entry on the final page would otherwise
                // leave the reader looking at an empty page.
                .onChange(of: notes.count) { _, _ in clampPage() }
            }
        }
        .confirmationDialog(
            "Delete this note?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { pending in
            Button("Delete note and its writing", role: .destructive) {
                delete(pending)
            }
            Button("Keep it", role: .cancel) { pendingDeletion = nil }
        } message: { pending in
            Text("“\(pending.title)” and the writing it came from will be erased from the notebook. Anything you already added to Calendar or Reminders stays there. This can't be undone.")
        }
    }

    private func daySection(_ group: (day: Date, notes: [Note])) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(dayLabel(group.day))
                    .font(MemoraFont.foot)
                    .fontWeight(.semibold)
                    .foregroundStyle(tokens.ink2)
                Rectangle().fill(tokens.sep).frame(height: 0.5)
            }
            .padding(.bottom, 6)

            VStack(spacing: 0) {
                ForEach(group.notes) { note in
                    TimelineRow(
                        note: note,
                        isBusy: isDeleting && pendingDeletion?.id == note.id,
                        action: { navigator.openNote(note.id, from: .timeline) },
                        onDelete: {
                            pendingDeletion = PendingDeletion(id: note.id, title: note.title)
                        }
                    )
                }
            }
        }
        .padding(.bottom, 34)
    }

    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func clampPage() {
        let last = pageCount - 1
        if page > last { page = max(0, last) }
    }

    /// The delete itself runs through the engine, which owns the live ink for
    /// a loaded segment — see `NotebookEngine.deleteNote(_:)`.
    private func delete(_ pending: PendingDeletion) {
        guard !isDeleting else { return }
        isDeleting = true
        Task {
            let deleted = await engine.deleteNote(pending.id)
            isDeleting = false
            pendingDeletion = nil
            clampPage()
            toast.show(deleted ? "Deleted “\(pending.title)”" : "That note couldn't be deleted.")
            Haptics.shared.snap()
        }
    }
}

struct TimelineRow: View {
    let note: Note
    var isBusy: Bool = false
    let action: () -> Void
    let onDelete: () -> Void

    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: action) {
                HStack(alignment: .top, spacing: 16) {
                    Text(note.createdAt.formatted(.dateTime.hour().minute()))
                        .font(MemoraFont.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(tokens.ink3)
                        .frame(width: 62, alignment: .leading)
                        .padding(.top, 2)

                    // A slice of the real handwriting, so the timeline looks like
                    // a notebook rather than a list of strings.
                    NotePreview(note: note, cornerRadius: 12)
                        .frame(width: 96, height: 66)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(tokens.paperEdge, lineWidth: 0.5)
                        )

                    VStack(alignment: .leading, spacing: 5) {
                        Text(note.title)
                            .font(MemoraFont.callout)
                            .fontWeight(.medium)
                            .foregroundStyle(tokens.ink)
                            .multilineTextAlignment(.leading)

                        Text(note.previewText)
                            .font(MemoraFont.foot)
                            .foregroundStyle(tokens.ink2)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !note.chips.isEmpty {
                            HStack(spacing: 5) {
                                ForEach(note.chips, id: \.self) { Chip($0) }
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(note.title), written \(note.createdAt.memoraRelative)")
            .accessibilityHint("Opens this note")

            deleteButton
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.sep).frame(height: 0.5)
        }
        .opacity(isBusy ? 0.5 : 1)
    }

    /// Deliberately quiet: a delete on the reader's own writing should be
    /// reachable but never the loudest thing in the row. It asks before it
    /// does anything, which is why it can afford to sit here in plain sight.
    private var deleteButton: some View {
        Button(role: .destructive, action: onDelete) {
            Group {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Glyph(.trash, size: 15)
                }
            }
            .frame(width: 36, height: 36)
            .foregroundStyle(tokens.ink3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .padding(.top, 2)
        .hoverEffect(.highlight)
        .accessibilityLabel("Delete note")
        .accessibilityHint("Asks first, then erases this note and the writing it came from")
        .help("Delete note")
    }
}
