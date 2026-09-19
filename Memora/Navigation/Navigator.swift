//
//  Navigator.swift
//  Memora
//
//  One navigation model for the whole app.
//
//  Each tab keeps its own path, so leaving Search and coming back finds the
//  same result you were reading — the behaviour people expect from a tab bar
//  and from an iPad sidebar alike.
//

import SwiftUI
import Observation

@MainActor
@Observable
final class Navigator {

    var selectedTab: AppTab = .home

    /// Development affordance: `-MemoraStartTab notebook` on the launch
    /// arguments opens the app on that tab, so one screen can be checked
    /// without tapping through the shell first. Gated to builds that already
    /// carry debug tools, so a shipped app always opens on Home.
    init() {
        guard AppConfig.current.showsDebugTools,
              let raw = UserDefaults.standard.string(forKey: "MemoraStartTab"),
              let tab = AppTab(rawValue: raw)
        else { return }
        selectedTab = tab
    }

    /// Independent stacks, one per tab.
    var homePath = NavigationPath()
    var notebookPath = NavigationPath()
    var timelinePath = NavigationPath()
    var searchPath = NavigationPath()
    var calendarPath = NavigationPath()
    var settingsPath = NavigationPath()

    /// A pending notebook move. Consumed by the Notebook screen once it is
    /// on screen and its engine has resolved the location.
    var notebookIntent: NotebookIntent?

    /// Whether the iPad sidebar is expanded. Collapsed automatically in
    /// constrained multitasking widths.
    var isSidebarExpanded = false

    // MARK: - Note navigation
    //
    // Every one of these carries the note's real identity. There is no path
    // through this file that opens "a note" without knowing which note.

    /// Home → Recent note → Note Detail
    func openNote(_ id: UUID, from tab: AppTab) {
        selectedTab = tab
        switch tab {
        case .home:     homePath.append(AppDestination.note(id: id))
        case .timeline: timelinePath.append(AppDestination.note(id: id))
        case .search:   searchPath.append(AppDestination.note(id: id))
        case .calendar: calendarPath.append(AppDestination.note(id: id))
        case .notebook: notebookPath.append(AppDestination.note(id: id))
        case .settings: settingsPath.append(AppDestination.note(id: id))
        }
        Log.debug(Log.navigation, "open note \(Log.tag(id)) from \(tab.rawValue)")
    }

    /// Note Detail → "Go to this note" → the exact handwriting.
    ///
    /// Switches to the Notebook tab and leaves an intent behind; the Notebook
    /// screen resolves the note's stable location and scrolls to it. The user's
    /// existing notebook state — zoom, tool, immersive mode — is preserved,
    /// because nothing here recreates the notebook.
    func goToNoteInNotebook(_ id: UUID) {
        notebookIntent = .goToNote(id: id)
        selectedTab = .notebook
        Log.debug(Log.navigation, "go to note \(Log.tag(id)) in notebook")
    }

    /// Home → "Continue writing" → the last writing position.
    func continueWriting() {
        notebookIntent = .continueWriting
        selectedTab = .notebook
    }

    /// Opening the Notebook tab normally resumes where the user was looking.
    func openNotebook() {
        if notebookIntent == nil { notebookIntent = .resume }
        selectedTab = .notebook
    }

    func consumeNotebookIntent() -> NotebookIntent? {
        defer { notebookIntent = nil }
        return notebookIntent
    }

    func push(_ destination: AppDestination) {
        switch selectedTab {
        case .home:     homePath.append(destination)
        case .notebook: notebookPath.append(destination)
        case .timeline: timelinePath.append(destination)
        case .search:   searchPath.append(destination)
        case .calendar: calendarPath.append(destination)
        case .settings: settingsPath.append(destination)
        }
    }

    /// Returns to the root of the current tab. Tapping the current tab again.
    func popToRoot() {
        switch selectedTab {
        case .home:     homePath = NavigationPath()
        case .notebook: notebookPath = NavigationPath()
        case .timeline: timelinePath = NavigationPath()
        case .search:   searchPath = NavigationPath()
        case .calendar: calendarPath = NavigationPath()
        case .settings: settingsPath = NavigationPath()
        }
    }

    func select(_ tab: AppTab) {
        if selectedTab == tab {
            popToRoot()
        } else {
            selectedTab = tab
            if tab == .notebook, notebookIntent == nil {
                notebookIntent = .resume
            }
        }
    }
}
