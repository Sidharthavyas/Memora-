//
//  NotebookPageRail.swift
//  Memora
//
//  Which page you are on, which day it belongs to, and the two ways out of it.
//
//  The notebook is a book of dated pages rather than one endless scroll, and
//  this is the only control that says so. It reads as one sentence —
//
//      ‹      Mon 22 Sep · Page 2 of 3      +
//
//  — because that is the whole of what there is to know: where you are, and
//  that there is a page before this one and a page after it.
//
//  The right-hand control is a › when somebody has already written on the next
//  page and a + when they have not. Both do the same thing: turn forward. The
//  difference is only what the reader is being told — that there is something
//  there, or that they are about to start something. A separate "add page"
//  button would have been a second control for one action, and would have left
//  the reader wondering which of the two they wanted.
//
//  It hides with the rest of the chrome while the pen is down, for the same
//  reason everything else does: nothing floats over the page being written on.
//

import SwiftUI

struct NotebookPageRail: View {

    let context: NotebookPageContext
    let isHidden: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance

    private var isCompressed: Bool { appearance.density != .regular }
    private var buttonSize: CGFloat { isCompressed ? 34 : 38 }

    var body: some View {
        HStack(spacing: isCompressed ? 2 : 6) {
            turnButton(
                icon: "chevron.left",
                label: "Previous page",
                isEnabled: context.hasPrevious,
                action: onPrevious
            )

            label
                .padding(.horizontal, isCompressed ? 6 : 10)

            turnButton(
                // A + rather than a › once there is nothing ahead: the reader
                // is starting a page, not visiting one.
                icon: context.hasNextWrittenPage ? "chevron.right" : "plus",
                label: context.hasNextWrittenPage ? "Next page" : "New page",
                isEnabled: true,
                action: onNext
            )
        }
        .padding(MemoraTokens.radiusPad)
        .glassSurface(
            .g2,
            cornerRadius: MemoraTokens.radiusOuter,
            rim: .horizontal,
            interactive: true
        )
        .offset(y: isHidden ? 90 : 0)
        .opacity(isHidden ? 0 : 1)
        .animation(MemoraMotion.spring(appearance), value: isHidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages")
    }

    // MARK: - Pieces

    private var label: some View {
        VStack(spacing: 1) {
            Text(dayLabel)
                .font(MemoraFont.caption)
                .fontWeight(.semibold)
                .foregroundStyle(tokens.ink)
            Text(pageLabel)
                .font(MemoraFont.caption2)
                .foregroundStyle(tokens.ink3)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .contentTransition(.numericText())
        .animation(MemoraMotion.spring(appearance), value: pageLabel)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(dayLabel), \(pageLabel)")
    }

    private func turnButton(
        icon: String,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.shared.snap()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: isCompressed ? 13 : 15, weight: .semibold))
                .foregroundStyle(isEnabled ? tokens.ink : tokens.ink4)
                .frame(width: buttonSize, height: buttonSize)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    // MARK: - Wording

    private var dayLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(context.day) { return "Today" }
        if calendar.isDateInYesterday(context.day) { return "Yesterday" }

        let formatter = DateFormatter()
        // The year only when it is not this one. "Mon 22 Sep" every day of the
        // year you are actually in, and "22 Sep 2024" when you have scrolled
        // back far enough that the year is the thing you needed to know.
        formatter.setLocalizedDateFormatFromTemplate(
            calendar.isDate(context.day, equalTo: .now, toGranularity: .year)
                ? "EEE d MMM"
                : "d MMM yyyy"
        )
        return formatter.string(from: context.day)
    }

    private var pageLabel: String {
        // A page nobody has started is "New page", not "Page 3 of 3". It is
        // not one of the day's pages yet, and calling it one would have the
        // count go up and back down again as the reader scrolled past it.
        guard context.isDated else { return "New page" }
        guard context.pagesInDay > 1 else { return "Page \(context.pageInDay)" }
        return "Page \(context.pageInDay) of \(context.pagesInDay)"
    }
}
