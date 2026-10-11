//
//  Components.swift
//  Memora
//
//  The shared surfaces of the approved design.
//
//  Every measurement here is transcribed from the approved CSS. Where the
//  approved design used a pixel value that Dynamic Type should scale, the
//  value becomes padding around a scalable text style rather than a fixed
//  frame — so an accessibility text size grows the card instead of clipping
//  the words inside it.
//

import SwiftUI

// MARK: - Note card
//
// .notecard — paper, radius 20, preview 132 tall, caption 13/15/15.
// Paper, not glass: it carries handwriting.

struct NoteCard: View {

    let note: Note
    let action: () -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @State private var isPressed = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                NotePreview(note: note)
                    .frame(height: 132)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(tokens.sep).frame(height: 0.5)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title)
                        .font(MemoraFont.callout)
                        .fontWeight(.medium)
                        .tracking(-0.25)
                        .foregroundStyle(tokens.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(note.updatedAt.memoraRelative)
                        .font(MemoraFont.caption2)
                        .foregroundStyle(tokens.ink3)

                    if !note.chips.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(note.chips, id: \.self) { chip in
                                Chip(chip, accented: chip.contains("task") || chip.contains("event"))
                            }
                        }
                        .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15)
                .padding(.top, 13)
                .padding(.bottom, 15)
            }
            .background(tokens.paper)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(tokens.paperEdge, lineWidth: 0.5)
            )
            .shadow(
                color: tokens.paperShadow.color,
                radius: isPressed ? 26 : tokens.paperShadow.radius,
                y: isPressed ? 14 : tokens.paperShadow.y
            )
            .offset(y: isPressed && !appearance.reduceMotion ? -4 : 0)
        }
        .buttonStyle(.plain)
        .animation(MemoraMotion.spring(appearance), value: isPressed)
        .onLongPressGesture(minimumDuration: 0, pressing: { isPressed = $0 }, perform: {})
        // The label carries the note's title, so VoiceOver announces which
        // note this is rather than "handwriting preview, button".
        .accessibilityElement(children: .combine)
        .accessibilityLabel(note.title)
        .accessibilityValue(note.chips.joined(separator: ", "))
        .accessibilityHint("Opens this note")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Chip

struct Chip: View {
    let text: String
    var accented: Bool = false

    @Environment(\.tokens) private var tokens

    init(_ text: String, accented: Bool = false) {
        self.text = text
        self.accented = accented
    }

    var body: some View {
        Text(text)
            .font(MemoraFont.caption2)
            .fontWeight(.medium)
            .foregroundStyle(accented ? tokens.blue : tokens.ink2)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                if accented {
                    Capsule().fill(tokens.blueSoft)
                } else {
                    Capsule().fill(Color.clear).glassCapsule(.g1)
                }
            }
    }
}

// MARK: - Primary CTA
//
// .cta — accent fill, radius 22, 20/24 padding, title 19/600 + sub 13.

struct PrimaryCTA: View {
    let title: String
    let subtitle: String?
    let icon: MemoraIcon
    let action: () -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @State private var isPressed = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(MemoraFont.title2)
                        .fontWeight(.semibold)
                        .tracking(-0.4)
                    if let subtitle {
                        Text(subtitle)
                            .font(MemoraFont.foot)
                            .opacity(0.78)
                    }
                }
                .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                Glyph(icon, size: 20)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 520, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(tokens.blue)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center))
                    )
            )
            .shadow(color: tokens.blue.opacity(0.45), radius: isPressed ? 28 : 20, y: isPressed ? 14 : 10)
            .offset(y: isPressed && !appearance.reduceMotion ? -2 : 0)
        }
        .buttonStyle(.plain)
        .animation(MemoraMotion.spring(appearance), value: isPressed)
        .onLongPressGesture(minimumDuration: 0, pressing: { isPressed = $0 }, perform: {})
        .accessibilityLabel(subtitle.map { "\(title). \($0)" } ?? title)
    }
}

// MARK: - Task row
//
// .task — 21pt circular box, 15pt text, 11.5 meta, hairline separator.

struct TaskRow: View {
    let task: NoteTask
    let onToggle: () -> Void
    var onOpenNote: (() -> Void)?

    /// Off where the caller draws the hairline itself, because it is putting
    /// the item's actions between this row and the next one and the rule
    /// belongs under both.
    var showsSeparator: Bool = true

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    /// 21pt at the default text size, growing with Dynamic Type so the
    /// circle keeps pace with the task text beside it.
    @ScaledMetric(relativeTo: .body) private var checkboxSize: CGFloat = 21

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Button(action: onToggle) {
                ZStack {
                    Circle()
                        .strokeBorder(task.isDone ? tokens.blue : tokens.ink4, lineWidth: 1.6)
                        .background(Circle().fill(task.isDone ? tokens.blue : .clear))
                    if task.isDone {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: checkboxSize, height: checkboxSize)
                .padding(.top, 1)
                // Touchable at 44pt whatever the drawn size; the negative
                // padding hands the extra back so the row does not move.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .padding(-(44 - checkboxSize) / 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.isDone ? "Mark as not done" : "Mark as done")

            VStack(alignment: .leading, spacing: 3) {
                Text(task.text)
                    .font(MemoraFont.callout)
                    .foregroundStyle(task.isDone ? tokens.ink3 : tokens.ink)
                    .strikethrough(task.isDone, color: tokens.ink3)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 6) {
                    if task.priority != .none {
                        Circle()
                            .fill(priorityColor)
                            .frame(width: 6, height: 6)
                    }
                    Text(metaText)
                        .font(MemoraFont.caption2)
                        .foregroundStyle(tokens.ink3)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .onTapGesture { onOpenNote?() }
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle().fill(tokens.sep).frame(height: 0.5)
            }
        }
        .animation(MemoraMotion.spring(appearance), value: task.isDone)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(task.text)
        .accessibilityValue(task.isDone ? "Done" : "Not done")
        .accessibilityHint(onOpenNote == nil ? "" : "Opens the note this came from")
    }

    private var priorityColor: Color {
        switch task.priority {
        case .urgent: return tokens.red
        case .high:   return tokens.orange
        case .medium: return tokens.blue
        case .none:   return tokens.ink3
        }
    }

    /// Where this task stands, said in one line.
    ///
    /// A task the reader has filed somewhere and one that is still only a
    /// suggestion look identical otherwise, which is exactly the doubt that
    /// sends someone back to Reminders to check whether the tap worked.
    private var metaText: String {
        var parts: [String] = []
        if let due = task.dueDate {
            parts.append("Due " + (task.dueHasTime
                ? due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                : due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))))
        } else {
            parts.append("Written \(task.createdAt.memoraRelative)")
        }
        if task.isInCalendar { parts.append("on your calendar") }
        if task.isInReminders { parts.append("in Reminders") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Event row
//
// .ev — 56pt accent time column, 15pt title, 12.5 sub.

struct EventRow: View {
    let event: NoteEvent
    var onTap: (() -> Void)?

    /// See `TaskRow.showsSeparator`.
    var showsSeparator: Bool = true

    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(event.startDate.formatted(.dateTime.weekday(.abbreviated)))
                Text(event.isAllDay ? "" : event.startDate.formatted(.dateTime.hour().minute()))
            }
            .font(MemoraFont.caption)
            .fontWeight(.bold)
            .foregroundStyle(tokens.blue)
            .frame(width: 56, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(MemoraFont.callout)
                    .foregroundStyle(tokens.ink)
                Text(Self.status(of: event))
                    .font(MemoraFont.caption)
                    .foregroundStyle(tokens.ink3)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle().fill(tokens.sep).frame(height: 0.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(event.title), \(event.startDate.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())). \(Self.status(of: event))")
    }

    /// Where this date currently stands, said in one line.
    ///
    /// An event on the calendar with no alarm and an event that will actually
    /// interrupt you at 11:30 look identical in a list, which is precisely the
    /// confusion that sends people back to the Calendar app to check.
    static func status(of event: NoteEvent) -> String {
        guard event.isInCalendar else { return "Detected from your notebook" }
        var parts = ["On your calendar"]
        if let minutes = event.alertMinutesBefore {
            parts.append(minutes == 0 ? "alerts at the time" : "alerts \(EventAlertLead(minutesBefore: minutes).label.lowercased())")
        }
        if event.isInReminders { parts.append("in Reminders") }
        return parts.joined(separator: " · ")
    }

}

// MARK: - Empty state
//
// .empty — 72pt glass glyph, 21pt heading, 15pt body at 34ch.
// Every empty state in Memora says what will fill it, not that it is empty.

struct EmptyStateView: View {
    let icon: MemoraIcon
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    @Environment(\.tokens) private var tokens

    var body: some View {
        VStack(spacing: 0) {
            Glyph(icon, size: 28)
                .foregroundStyle(tokens.ink3)
                .frame(width: 72, height: 72)
                .glassSurface(.g2, cornerRadius: 26)
                .padding(.bottom, 24)

            Text(title)
                .memoraTitle2()
                .foregroundStyle(tokens.ink)
                .multilineTextAlignment(.center)

            Text(message)
                .font(MemoraFont.callout)
                .foregroundStyle(tokens.ink2)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .measure(34)
                .padding(.top, 8)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(MemoraFont.callout)
                    .fontWeight(.medium)
                    .foregroundStyle(tokens.blue)
                    .padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
        .padding(.vertical, 90)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Filter pill
//
// .filt — 12.5/540, radius 999, glass tier 1; selected inverts to ink.

struct FilterPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.tokens) private var tokens

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(MemoraFont.caption)
                .fontWeight(.medium)
                .foregroundStyle(isSelected ? tokens.bg : tokens.ink2)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background {
                    if isSelected {
                        Capsule().fill(tokens.ink)
                    } else {
                        Capsule().fill(Color.clear).glassCapsule(.g1, interactive: true)
                    }
                }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Settings group + rows
//
// .group — glass-text, radius 18; .row — 15/18 padding, hairline separators.

struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .glassSurface(.text, cornerRadius: 18)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct SettingsRow<Accessory: View>: View {
    let icon: MemoraIcon?
    let label: String
    var detail: String?
    var showsSeparator: Bool = true
    @ViewBuilder let accessory: Accessory

    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(spacing: 14) {
            if let icon {
                // A flat tinted tile — the same look the glass takes under
                // Reduce Transparency — not a live glass effect. Settings has
                // twenty-odd of these sitting *on* a glass panel: each one was
                // its own backdrop-sampling Liquid Glass layer with a shine
                // overlay and a shadow, redrawn on every frame of a scroll,
                // which is why Settings felt laggy next to Home.
                Glyph(icon, size: 17)
                    .foregroundStyle(tokens.ink2)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(tokens.glassTint(.g1))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(tokens.glassBorder, lineWidth: 0.5)
                    )
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(MemoraFont.callout)
                    .foregroundStyle(tokens.ink)
                if let detail {
                    Text(detail)
                        .font(MemoraFont.foot)
                        .foregroundStyle(tokens.ink3)
                }
            }

            Spacer(minLength: 8)

            accessory
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle().fill(tokens.sep).frame(height: 0.5).padding(.leading, 18)
            }
        }
    }
}

/// The approved 51×31 switch.
struct MemoraToggle: View {
    @Binding var isOn: Bool

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    var body: some View {
        Button {
            isOn.toggle()
            Haptics.shared.selectionChanged()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? tokens.green : tokens.fill2)
                Circle()
                    .fill(.white)
                    .padding(2)
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            }
            .frame(width: 51, height: 31)
        }
        .buttonStyle(.plain)
        .animation(MemoraMotion.spring(appearance), value: isOn)
        .accessibilityRepresentation {
            Toggle("", isOn: $isOn)
        }
    }
}

// MARK: - Section block

struct Block<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Eyebrow(title).padding(.bottom, 12)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 44)
    }
}

// MARK: - Date helpers

extension Date {
    /// "Today, 9:12 AM" / "Yesterday" / "Wednesday" / "2 August" — the
    /// approved design's relative stamps.
    var memoraRelative: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) {
            return "Today, \(formatted(.dateTime.hour().minute()))"
        }
        if calendar.isDateInYesterday(self) {
            return "Yesterday"
        }
        if let days = calendar.dateComponents([.day], from: self, to: .now).day, days < 7 {
            return formatted(.dateTime.weekday(.wide))
        }
        return formatted(.dateTime.day().month(.wide))
    }

    /// "FRIDAY, 7 AUGUST" for the Home datestamp.
    var memoraDatestamp: String {
        formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    /// A short "2 minutes ago" for the Continue writing subtitle.
    var memoraAgo: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: self, relativeTo: .now)
    }
}

// MARK: - Pager
//
// The answer to a list that will not stop — Home's open tasks, the whole
// timeline. Deliberately plain: two chevrons and a count, sized for touch,
// and reachable from a keyboard because on a Mac there is no thumb to reach
// with. A page of a fixed size is also the difference between rendering a
// dozen handwriting previews and rendering every one you have ever written.

struct Pager: View {

    let page: Int
    let pageCount: Int
    /// Total items, used only for the "6–10 of 23" label.
    let itemCount: Int
    let itemNoun: String
    let onChange: (Int) -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    private var rangeLabel: String {
        let perPage = Int(ceil(Double(itemCount) / Double(pageCount)))
        let first = page * perPage + 1
        let last = min(first + perPage - 1, itemCount)
        return "\(first)–\(last) of \(itemCount)"
    }

    var body: some View {
        HStack(spacing: 8) {
            step(.back, label: "Previous page", enabled: page > 0) { onChange(page - 1) }

            Text(rangeLabel)
                .font(MemoraFont.caption2)
                .foregroundStyle(tokens.ink3)
                .monospacedDigit()
                .frame(minWidth: 74)
                .multilineTextAlignment(.center)

            step(.chevron, label: "Next page", enabled: page < pageCount - 1) { onChange(page + 1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(itemNoun.capitalized) pages")
        .accessibilityValue("Page \(page + 1) of \(pageCount), showing \(rangeLabel)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if page < pageCount - 1 { onChange(page + 1) }
            case .decrement: if page > 0 { onChange(page - 1) }
            default: break
            }
        }
    }

    private func step(
        _ icon: MemoraIcon,
        label: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            Haptics.shared.selectionChanged()
        } label: {
            Glyph(icon, size: 11)
                .foregroundStyle(enabled ? tokens.ink2 : tokens.ink4)
                // Drawn at 28pt, but touchable at Apple's 44pt minimum: the
                // negative padding gives the extra back to the layout, so the
                // row looks exactly as before.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .padding(-8)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        // Pointer feedback on a Mac or with a trackpad; inert on touch.
        .hoverEffect(.highlight)
    }
}
