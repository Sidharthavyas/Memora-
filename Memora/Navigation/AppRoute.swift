//
//  AppRoute.swift
//  Memora
//
//  Typed navigation.
//
//  There is no `go("note")` anywhere in this app. A destination that shows a
//  note *is* a note identity — the type system will not let you construct one
//  without a real `UUID`. That is what makes it impossible for two different
//  notes to open the same detail screen.
//

import Foundation

/// The five persistent places in the app.
enum AppTab: String, Hashable, CaseIterable, Identifiable {
    case home
    case notebook
    case timeline
    case search
    case calendar
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home:     return "Home"
        case .notebook: return "Notebook"
        case .timeline: return "Timeline"
        case .search:   return "Search"
        case .calendar: return "Calendar"
        case .settings: return "Settings"
        }
    }

    var icon: MemoraIcon {
        switch self {
        case .home:     return .home
        case .notebook: return .book
        case .timeline: return .clock
        case .search:   return .search
        case .calendar: return .calendar
        case .settings: return .gear
        }
    }

    /// The approved iPad sidebar order, with Settings below the divider.
    static let sidebarPrimary: [AppTab] = [.home, .notebook, .timeline, .search, .calendar]
    static let sidebarSecondary: [AppTab] = [.settings]

    /// The approved iPhone tab bar. Deliberately five items and deliberately
    /// not the same five as the sidebar — Calendar is reachable from Home on
    /// a phone, where a fifth tab would crowd the bar.
    static let phoneTabs: [AppTab] = [.home, .notebook, .timeline, .search, .settings]
}

/// Everything reachable by pushing.
enum AppDestination: Hashable {
    /// A specific note. The identity is required, not optional.
    case note(id: UUID)
    case calendar
    case privacy
    case iCloud
    case export
    case pencilSqueeze
    case pencilDoubleTap
    case processing
}

/// A request to move the notebook to a place. Carried as a value so the
/// Notebook screen can pick it up whether it is already on screen or is being
/// pushed into view for the first time.
enum NotebookIntent: Hashable {
    /// Restore the last place the user actually wrote.
    case continueWriting
    /// Go to a specific note's handwriting.
    case goToNote(id: UUID)
    /// Just open the notebook where the user left off looking.
    case resume
}
