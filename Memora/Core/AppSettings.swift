//
//  AppSettings.swift
//  Memora
//
//  User preferences, backed by UserDefaults.
//
//  The appearance switches mirror the system accessibility settings rather
//  than replacing them: the app *also* respects Reduce Transparency, Increase
//  Contrast and Reduce Motion from iOS. These in-app toggles let someone try
//  the effect without changing their whole device, which is what the approved
//  Settings screen offers.
//

import SwiftUI
import Observation

@MainActor
@Observable
final class AppSettings {

    enum StorageKey {
        static let theme = "memora.appearance.theme"
        static let reduceTransparency = "memora.a11y.reduceTransparency"
        static let increaseContrast = "memora.a11y.increaseContrast"
        static let reduceMotion = "memora.a11y.reduceMotion"
        static let pencilOnly = "memora.pencil.onlyPencilDraws"
        static let trackpadWriting = "memora.input.trackpadWriting"
        static let barrelRoll = "memora.pencil.barrelRoll"
        static let squeezeAction = "memora.pencil.squeeze"
        static let doubleTapAction = "memora.pencil.doubleTap"
        static let recogniseHandwriting = "memora.ai.recognise"
        static let suggestEvents = "memora.ai.suggestEvents"
        static let periodicSummaries = "memora.ai.summaries"
        static let iCloudSync = "memora.sync.icloud"
        static let hasOnboarded = "memora.onboarding.complete"
        static let notebookDiagnostics = "memora.debug.notebookDiagnostics"
    }

    enum Theme: String, CaseIterable {
        case system, light, dark
    }

    /// App-level Pencil actions. System-level gesture disabling always wins;
    /// these values only decide what Memora does after iPadOS delivers the
    /// gesture to the app.
    enum PencilAction: String, CaseIterable, Sendable {
        case swap
        case eraser
        case palette
        case undo
        case none
    }

    var theme: Theme {
        didSet { defaults.set(theme.rawValue, forKey: StorageKey.theme) }
    }

    var reduceTransparency: Bool {
        didSet { defaults.set(reduceTransparency, forKey: StorageKey.reduceTransparency) }
    }

    var increaseContrast: Bool {
        didSet { defaults.set(increaseContrast, forKey: StorageKey.increaseContrast) }
    }

    var reduceMotion: Bool {
        didSet { defaults.set(reduceMotion, forKey: StorageKey.reduceMotion) }
    }

    var onlyPencilDraws: Bool {
        didSet { defaults.set(onlyPencilDraws, forKey: StorageKey.pencilOnly) }
    }

    /// Lets whatever is already under the reader's hands write on the page —
    /// a trackpad, a mouse, a fingertip — on a machine where there is no
    /// Apple Pencil to write with.
    ///
    /// It deliberately overrides "Only draw with Apple Pencil" rather than
    /// arguing with it. That preference is the right default on an iPad you
    /// also touch, but on an iPad with only a keyboard case, or in the
    /// Simulator, honouring it alone would leave the notebook unwritable —
    /// which is the one thing Memora must never be. The Pencil preference is
    /// left exactly as the reader set it for the iPad they write on.
    var trackpadWriting: Bool {
        didSet { defaults.set(trackpadWriting, forKey: StorageKey.trackpadWriting) }
    }

    var barrelRollEnabled: Bool {
        didSet { defaults.set(barrelRollEnabled, forKey: StorageKey.barrelRoll) }
    }

    var doubleTapAction: PencilAction {
        didSet { defaults.set(doubleTapAction.rawValue, forKey: StorageKey.doubleTapAction) }
    }

    var squeezeAction: PencilAction {
        didSet { defaults.set(squeezeAction.rawValue, forKey: StorageKey.squeezeAction) }
    }

    /// Intelligence switches. Turning recognition off stops the whole
    /// pipeline — no OCR, no requests, no margin glyphs. The notebook is
    /// completely unaffected.
    var recogniseHandwriting: Bool {
        didSet { defaults.set(recogniseHandwriting, forKey: StorageKey.recogniseHandwriting) }
    }

    var suggestCalendarEvents: Bool {
        didSet { defaults.set(suggestCalendarEvents, forKey: StorageKey.suggestEvents) }
    }

    var periodicSummaries: Bool {
        didSet { defaults.set(periodicSummaries, forKey: StorageKey.periodicSummaries) }
    }

    /// Cloud sync is chosen before the SwiftData container is opened. Changing
    /// this preference therefore takes effect the next time the app launches;
    /// Settings communicates that explicitly instead of pretending an already
    /// open persistent store can be hot-swapped safely.
    var iCloudSync: Bool {
        didSet { defaults.set(iCloudSync, forKey: StorageKey.iCloudSync) }
    }

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: StorageKey.hasOnboarded) }
    }

    /// Draws the notebook's own machinery on top of the page: where one
    /// segment ends and the next begins, which canvases are live, and whether
    /// each is currently accepting the pen.
    ///
    /// It exists because "the page didn't take my writing there" is almost
    /// impossible to act on. The notebook is a virtualised stack of canvases
    /// and a region can refuse ink for reasons none of which are visible —
    /// its ink still loading, its canvas not yet live. With this on, a spot
    /// that will not take a stroke says why, at the moment it happens, and the
    /// report stops being a feeling.
    ///
    /// Off by default, and it changes nothing about how the notebook behaves.
    var showsNotebookDiagnostics: Bool {
        didSet { defaults.set(showsNotebookDiagnostics, forKey: StorageKey.notebookDiagnostics) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            StorageKey.pencilOnly: true,
            StorageKey.trackpadWriting: Self.defaultTrackpadWriting,
            StorageKey.barrelRoll: true,
            StorageKey.doubleTapAction: PencilAction.swap.rawValue,
            StorageKey.squeezeAction: PencilAction.palette.rawValue,
            StorageKey.recogniseHandwriting: true,
            StorageKey.suggestEvents: true,
            StorageKey.periodicSummaries: true,
            StorageKey.iCloudSync: true
        ])
        self.theme = Theme(rawValue: defaults.string(forKey: StorageKey.theme) ?? "") ?? .system
        self.reduceTransparency = defaults.bool(forKey: StorageKey.reduceTransparency)
        self.increaseContrast = defaults.bool(forKey: StorageKey.increaseContrast)
        self.reduceMotion = defaults.bool(forKey: StorageKey.reduceMotion)
        self.onlyPencilDraws = defaults.bool(forKey: StorageKey.pencilOnly)
        self.trackpadWriting = defaults.bool(forKey: StorageKey.trackpadWriting)
        self.barrelRollEnabled = defaults.bool(forKey: StorageKey.barrelRoll)
        self.doubleTapAction = PencilAction(rawValue: defaults.string(forKey: StorageKey.doubleTapAction) ?? "") ?? .swap
        self.squeezeAction = PencilAction(rawValue: defaults.string(forKey: StorageKey.squeezeAction) ?? "") ?? .palette
        self.recogniseHandwriting = defaults.bool(forKey: StorageKey.recogniseHandwriting)
        self.suggestCalendarEvents = defaults.bool(forKey: StorageKey.suggestEvents)
        self.periodicSummaries = defaults.bool(forKey: StorageKey.periodicSummaries)
        self.iCloudSync = defaults.bool(forKey: StorageKey.iCloudSync)
        self.hasCompletedOnboarding = defaults.bool(forKey: StorageKey.hasOnboarded)
        self.showsNotebookDiagnostics = defaults.bool(forKey: StorageKey.notebookDiagnostics)
    }

    /// On by default only where an Apple Pencil cannot exist: the Simulator
    /// is a Mac with a trackpad, and a notebook that cannot be written in is
    /// not a notebook. On real hardware the reader turns it on themselves,
    /// from the notebook toolbar or from Settings.
    private static var defaultTrackpadWriting: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// Used before an `AppSettings` instance exists, while the SwiftData
    /// container is being configured. A build without iCloud sync answers
    /// no whatever the stored preference says.
    nonisolated static func cloudSyncPreference(
        defaults: UserDefaults = .standard,
        buildAllowsSync: Bool = AppConfig.isCloudSyncAvailable
    ) -> Bool {
        guard buildAllowsSync else { return false }
        defaults.register(defaults: [StorageKey.iCloudSync: true])
        return defaults.bool(forKey: StorageKey.iCloudSync)
    }

    /// Combines the app's preferences with the system's own accessibility
    /// state and the current layout width into one resolved appearance.
    func appearance(
        colorScheme: ColorScheme,
        systemReduceTransparency: Bool,
        systemIncreaseContrast: Bool,
        systemReduceMotion: Bool,
        density: MemoraAppearance.Density
    ) -> MemoraAppearance {
        let isDark: Bool
        switch theme {
        case .system: isDark = colorScheme == .dark
        case .light:  isDark = false
        case .dark:   isDark = true
        }
        return MemoraAppearance(
            isDark: isDark,
            reduceTransparency: reduceTransparency || systemReduceTransparency,
            increaseContrast: increaseContrast || systemIncreaseContrast,
            reduceMotion: reduceMotion || systemReduceMotion,
            density: density
        )
    }
}
