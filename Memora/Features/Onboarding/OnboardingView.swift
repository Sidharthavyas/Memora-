//
//  OnboardingView.swift
//  Memora
//
//  Three screens, and then you're writing.
//
//  The approved copy, kept exactly: "Just write." / "It reads your
//  handwriting, quietly." / "Before we begin."
//
//  Permissions are asked for on the third screen, with a sentence explaining
//  what each one is actually for, and every one of them is skippable. Nothing
//  here blocks the notebook: declining all three still lands on a working
//  page.
//

import SwiftUI
import EventKit
import UserNotifications

struct OnboardingView: View {

    let onFinish: () -> Void

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.calendarService) private var calendarService
    @Environment(\.notificationService) private var notificationService

    @State private var page = 0
    @State private var calendarState: PermissionState = .unasked
    @State private var notificationState: PermissionState = .unasked

    private enum PermissionState {
        case unasked, granted, declined

        var label: String {
            switch self {
            case .unasked:  return "Allow"
            case .granted:  return "Allowed"
            case .declined: return "Not now"
            }
        }
    }

    var body: some View {
        ZStack {
            tokens.bg.ignoresSafeArea()
            AmbientDepthField()

            VStack(spacing: 0) {
                Spacer(minLength: 40)

                Group {
                    switch page {
                    case 0: firstPage
                    case 1: secondPage
                    default: thirdPage
                    }
                }
                .frame(maxWidth: 520)
                .transition(
                    appearance.reduceMotion
                        ? AnyTransition.opacity
                        : .asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                          )
                )

                Spacer(minLength: 30)

                dots.padding(.bottom, 22)

                controls.padding(.bottom, 44)
            }
            .padding(.horizontal, appearance.density == .phone ? 28 : 56)
        }
        .animation(MemoraMotion.transition(appearance), value: page)
    }

    // MARK: Pages

    private var firstPage: some View {
        VStack(spacing: 18) {
            BrandMark(progress: 1)
                .frame(width: 68, height: 68)
                .padding(.bottom, 8)

            Text("Just write.")
                .memoraLargeTitle()
                .foregroundStyle(tokens.ink)
                .multilineTextAlignment(.center)

            Text("Memora is a notebook. Open it, put your Pencil down, and write. There's no filing, no tagging, and no page to set up first.")
                .memoraLede()
                .foregroundStyle(tokens.ink2)
                .multilineTextAlignment(.center)
                .measure(32)
        }
    }

    private var secondPage: some View {
        VStack(spacing: 18) {
            Glyph(.sparkle, size: 26)
                .foregroundStyle(tokens.ink2)
                .frame(width: 68, height: 68)
                .glassSurface(.g2, cornerRadius: 24)
                .padding(.bottom, 8)

            Text("It reads your handwriting, quietly.")
                .memoraLargeTitle()
                .foregroundStyle(tokens.ink)
                .multilineTextAlignment(.center)

            Text("A moment after you stop writing, Memora reads the page. Tasks, dates and names become searchable. Your handwriting is never replaced — it stays exactly as you wrote it.")
                .memoraLede()
                .foregroundStyle(tokens.ink2)
                .multilineTextAlignment(.center)
                .measure(34)
        }
    }

    private var thirdPage: some View {
        VStack(spacing: 22) {
            Text("Before we begin.")
                .memoraLargeTitle()
                .foregroundStyle(tokens.ink)
                .multilineTextAlignment(.center)

            Text("Two optional permissions. Skip either one and the notebook still works completely.")
                .font(MemoraFont.callout)
                .foregroundStyle(tokens.ink2)
                .multilineTextAlignment(.center)
                .measure(38)

            VStack(spacing: 0) {
                permissionRow(
                    icon: .calendar,
                    title: "Calendar",
                    detail: "So Memora can offer to add dates you write. It always asks first.",
                    state: calendarState
                ) {
                    _Concurrency.Task {
                        let granted = await calendarService.requestAccess()
                        calendarState = granted ? .granted : .declined
                    }
                }

                permissionRow(
                    icon: .bell,
                    title: "Notifications",
                    detail: "Only for reminders you've asked for yourself.",
                    state: notificationState,
                    showsSeparator: false
                ) {
                    _Concurrency.Task {
                        let granted = await notificationService.requestAccess()
                        notificationState = granted ? .granted : .declined
                    }
                }
            }
            .glassSurface(.text, cornerRadius: 18)

            HStack(spacing: 12) {
                Glyph(.pen, size: 16).foregroundStyle(tokens.ink3)
                Text("Apple Pencil works as soon as you pair it — no permission needed.")
                    .font(MemoraFont.caption)
                    .foregroundStyle(tokens.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }

    private func permissionRow(
        icon: MemoraIcon,
        title: String,
        detail: String,
        state: PermissionState,
        showsSeparator: Bool = true,
        request: @escaping () -> Void
    ) -> some View {
        SettingsRow(icon: icon, label: title, detail: detail, showsSeparator: showsSeparator) {
            Button(action: request) {
                Text(state.label)
                    .font(MemoraFont.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(state == .granted ? tokens.green : tokens.blue)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassCapsule(.g1, interactive: true)
            }
            .buttonStyle(ToolButtonStyle())
            .disabled(state == .granted)
            .accessibilityLabel("\(state.label) \(title)")
        }
    }

    // MARK: Chrome

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(index == page ? tokens.ink : tokens.ink4)
                    .frame(width: index == page ? 20 : 6, height: 6)
            }
        }
        .animation(MemoraMotion.spring(appearance), value: page)
        .accessibilityHidden(true)
    }

    private var controls: some View {
        VStack(spacing: 14) {
            Button {
                if page < 2 {
                    page += 1
                    Haptics.shared.selectionChanged()
                } else {
                    onFinish()
                }
            } label: {
                Text(page < 2 ? "Continue" : "Start writing")
                    .font(MemoraFont.body)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .frame(maxWidth: 380)
                    .padding(.vertical, 17)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .continuous).fill(tokens.blue)
                    )
            }
            .buttonStyle(ToolButtonStyle())

            if page < 2 {
                Button("Skip") { onFinish() }
                    .font(MemoraFont.foot)
                    .foregroundStyle(tokens.ink3)
            }
        }
    }
}
