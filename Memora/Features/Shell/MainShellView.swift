//
//  MainShellView.swift
//  Memora
//
//  The app shell: adaptive navigation, one screen at a time.
//
//  iPad gets the approved floating Liquid Glass sidebar. iPhone gets the
//  approved floating bottom bar — a deliberate mobile design, not a shrunken
//  sidebar: it has five items in a different order, it sits at thumb height,
//  and the notebook toolbar moves up to clear it.
//
//  Multitasking
//  ------------
//  Width drives everything. The sidebar collapses to icons in Split View and
//  hides behind an edge affordance in Slide Over, because a 375pt-wide window
//  cannot afford 96pt of permanent navigation. Nothing here overlaps: the
//  page's leading inset is derived from the same density value.
//

import SwiftUI

struct MainShellView: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator
    @Environment(\.toastCenter) private var toast
    @Environment(\.intelligence) private var intelligence

    var body: some View {
        ZStack {
            tokens.bg.ignoresSafeArea()
            AmbientDepthField()

            // One screen at a time, each with its own navigation stack.
            currentTab
                .ignoresSafeArea(edges: appearance.density == .phone ? [] : [])

            // Persistent navigation.
            if appearance.density == .phone {
                VStack {
                    Spacer()
                    GlassTabBar()
                }
                .ignoresSafeArea(.keyboard)
            } else {
                HStack {
                    GlassSidebar()
                    Spacer()
                }
                .padding(.leading, 18)
            }
        }
        .memoraToast(toast)
        // Intelligence failures surface here, once, quietly — and only ever
        // as reassurance that the handwriting is safe.
        .overlay(alignment: .bottom) {
            if let message = intelligence.lastUserFacingError {
                AIStatusBanner(message: message) {
                    intelligence.dismissError()
                }
                .padding(.bottom, appearance.density == .phone ? 156 : 92)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(MemoraMotion.transition(appearance), value: intelligence.lastUserFacingError)
    }

    @ViewBuilder
    private var currentTab: some View {
        switch navigator.selectedTab {
        case .home:
            NavigationStack(path: Binding(get: { navigator.homePath }, set: { navigator.homePath = $0 })) {
                HomeView().memoraDestinations()
            }
        case .notebook:
            // The Notebook is intentionally not inside a NavigationStack:
            // it is the whole screen, and a navigation bar would eat into the
            // page. Pushing a note from the notebook switches tabs instead.
            NotebookScreen()
        case .timeline:
            NavigationStack(path: Binding(get: { navigator.timelinePath }, set: { navigator.timelinePath = $0 })) {
                TimelineView().memoraDestinations()
            }
        case .search:
            NavigationStack(path: Binding(get: { navigator.searchPath }, set: { navigator.searchPath = $0 })) {
                SearchView().memoraDestinations()
            }
        case .calendar:
            NavigationStack(path: Binding(get: { navigator.calendarPath }, set: { navigator.calendarPath = $0 })) {
                CalendarScreen().memoraDestinations()
            }
        case .settings:
            NavigationStack(path: Binding(get: { navigator.settingsPath }, set: { navigator.settingsPath = $0 })) {
                SettingsView().memoraDestinations()
            }
        }
    }
}

// MARK: - Destination resolution
//
// One place where every pushed destination is resolved. `note(id:)` carries a
// real UUID, so this cannot resolve to the wrong note.

extension View {
    func memoraDestinations() -> some View {
        // `.toolbar(.hidden,)` has to be applied to the pushed view itself.
        // Attached to the result of `navigationDestination` it only hides the
        // bar on the screen that owns the stack, so every pushed destination
        // still drew SwiftUI's own blue back button next to the accent one
        // each of these views already provides.
        navigationDestination(for: AppDestination.self) { destination in
            Group {
                switch destination {
                case .note(let id):
                    NoteDetailView(noteID: id)
                case .calendar:
                    CalendarScreen()
                case .privacy:
                    PrivacyView()
                case .iCloud:
                    ICloudView()
                case .export:
                    ExportView()
                case .pencilSqueeze:
                    PencilActionPicker(kind: .squeeze)
                case .pencilDoubleTap:
                    PencilActionPicker(kind: .doubleTap)
                case .processing:
                    ProcessingView()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

// MARK: - Sidebar
//
// .sidebar — 60 wide, radius 26, padding 6, tier 3 glass, vertically centred
// at the left edge, 48pt items with a hairline divider before Settings.

struct GlassSidebar: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator
    @Environment(\.toolState) private var toolState

    /// Hidden while writing, and in immersive mode.
    private var isHidden: Bool {
        navigator.selectedTab == .notebook && (toolState.isChromeHidden || toolState.isImmersive)
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(AppTab.sidebarPrimary) { tab in
                item(tab)
            }

            Rectangle()
                .fill(tokens.sep)
                .frame(height: 1)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

            ForEach(AppTab.sidebarSecondary) { tab in
                item(tab)
            }
        }
        .padding(MemoraTokens.radiusPad)
        .frame(width: 60)
        .glassSurface(
            .g3,
            cornerRadius: MemoraTokens.radiusOuter,
            rim: .vertical,
            interactive: true
        )
        .offset(x: isHidden ? -92 : 0)
        .opacity(isHidden ? 0 : 1)
        .animation(MemoraMotion.spring(appearance), value: isHidden)
        // `.contain` makes the bar a named group around its buttons. Without
        // it the label was inherited by every button, and VoiceOver read all
        // six tabs as "Main navigation".
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main navigation")
    }

    private func item(_ tab: AppTab) -> some View {
        let isSelected = navigator.selectedTab == tab
        return Button {
            navigator.select(tab)
        } label: {
            Glyph(tab.icon, size: 20)
                .frame(width: 48, height: 48)
                .foregroundStyle(isSelected ? .white : tokens.ink2)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: MemoraTokens.radiusInner - 4, style: .continuous)
                            .fill(tokens.blue)
                            .shadow(color: tokens.blue.opacity(0.45), radius: 5, y: 2)
                    }
                }
        }
        .buttonStyle(ToolButtonStyle())
        .accessibilityLabel(tab.title)
        .accessibilityIdentifier("tab.\(tab.rawValue)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .help(tab.title)
    }
}

// MARK: - Tab bar
//
// .tabbar — inset 12, height 64, radius 26, tier 3 glass, five items.

struct GlassTabBar: View {

    @Environment(\.tokens) private var tokens
    @Environment(\.memoraAppearance) private var appearance
    @Environment(\.navigator) private var navigator
    @Environment(\.toolState) private var toolState

    private var isHidden: Bool {
        navigator.selectedTab == .notebook && toolState.isImmersive
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.phoneTabs) { tab in
                item(tab)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 64)
        .glassSurface(.g3, cornerRadius: 26, rim: .horizontal, interactive: true)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .offset(y: isHidden ? 110 : 0)
        .opacity(isHidden ? 0 : 1)
        .animation(MemoraMotion.spring(appearance), value: isHidden)
        // `.contain` makes the bar a named group around its buttons. Without
        // it the label was inherited by every button, and VoiceOver read all
        // six tabs as "Main navigation".
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main navigation")
    }

    private func item(_ tab: AppTab) -> some View {
        let isSelected = navigator.selectedTab == tab
        return Button {
            navigator.select(tab)
        } label: {
            VStack(spacing: 3) {
                Glyph(tab.icon, size: 16)
                Text(tab.title)
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(isSelected ? tokens.blue : tokens.ink3)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityIdentifier("tab.\(tab.rawValue)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - AI status banner

struct AIStatusBanner: View {
    let message: String
    let onDismiss: () -> Void

    @Environment(\.tokens) private var tokens

    var body: some View {
        HStack(spacing: 12) {
            Glyph(.sparkle, size: 16)
                .foregroundStyle(tokens.ink3)
            Text(message)
                .font(MemoraFont.foot)
                .foregroundStyle(tokens.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { onDismiss() } label: {
                Glyph(.clear, size: 16).foregroundStyle(tokens.ink3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .padding(-14)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: 460)
        .glassSurface(.text, cornerRadius: 20)
        .padding(.horizontal, 24)
    }
}
