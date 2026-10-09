//
//  AppEnvironment.swift
//  Memora
//
//  Dependency wiring.
//
//  Everything long-lived is created once, here, and reached through the
//  SwiftUI environment. Protocols are used where they earn their keep —
//  `AIClient` so the network can be replaced in tests — and not where they
//  would only add indirection.
//

import SwiftUI
import SwiftData
import Observation

@MainActor
@Observable
final class AppEnvironmentModel {

    let modelContainer: ModelContainer
    let store: NotebookStore
    let navigator: Navigator
    let toolState: NotebookToolState
    let settings: AppSettings
    let toastCenter: ToastCenter

    let recognition: RecognitionCoordinator
    let intelligence: AIAnalysisCoordinator
    let calendarService: CalendarService
    let reminderService: ReminderService
    let notificationService: NotificationService
    let weather: WeatherStore

    /// The single notebook.
    ///
    /// Non-optional, and built in `init`, because a screen that has to cope
    /// with "there is no notebook yet" is a screen with a state that can never
    /// legitimately be reached. The document id is deterministic, so nothing
    /// has to be awaited to construct this.
    let engine: NotebookEngine

    let documentID: UUID

    /// Convenience for the app: opens the on-disk store — or, under UI tests,
    /// a fresh in-memory one so every test starts from the same notebook.
    convenience init() {
        self.init(container: AppConfig.isUITesting
            ? PersistenceController.makeInMemoryContainer()
            : PersistenceController.makeContainer())
    }

    init(container: ModelContainer, aiClient: AIClient? = nil) {
        self.modelContainer = container
        let store = NotebookStore(modelContainer: container)
        self.store = store
        self.navigator = Navigator()
        self.toolState = NotebookToolState()
        self.settings = AppSettings()
        self.toastCenter = ToastCenter()
        self.recognition = RecognitionCoordinator()
        self.intelligence = AIAnalysisCoordinator(
            client: aiClient ?? HTTPAIClient(),
            store: store,
            settings: self.settings
        )
        self.calendarService = CalendarService()
        self.reminderService = ReminderService()
        self.notificationService = NotificationService()
        // Weather is the one service the app can simply do without, so the
        // provider is chosen by whether this build can actually reach one.
        // UI tests run without weather: its location prompt is a system alert
        // that would sit over whatever a test is trying to tap.
        self.weather = WeatherStore(provider: AppConfig.isUITesting
            ? UnavailableWeatherProvider()
            : AppConfig.current.weatherProvider)

        let documentID = NotebookStore.canonicalPrimaryDocumentID
        self.documentID = documentID
        self.engine = NotebookEngine(
            documentID: documentID,
            store: store,
            recognition: recognition,
            intelligence: self.intelligence,
            segmentation: NoteSegmentationService(),
            settings: self.settings,
            notificationService: self.notificationService
        )
    }

    private var hasBootstrapped = false

    /// Creates the notebook row if this is a first launch, seeds the sample
    /// notebook if there is nothing at all, and brings the engine up.
    /// Idempotent.
    func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        await store.ensurePrimaryDocument(id: documentID)
        // The approved sample notes are development/staging fixtures only.
        // Production always starts with the user's own empty notebook.
        let fixture = AppConfig.uiTestNote
        if AppConfig.current.showsDebugTools, fixture == nil {
            await SeedData.seedIfNeeded(store: store, documentID: documentID)
        }
        await engine.open()
        if let fixture, let firstPage = engine.segmentOrder.first {
            engine.typedTextChanged(inSegment: firstPage, text: fixture, style: .default)
        }
        await engine.requestRestoreLastViewed()
        await intelligence.connectivityRestored()
    }

    /// Called on background / termination. Flushes everything that owes a write.
    func flush() async {
        await engine.flush()
        Haptics.shared.releaseGenerators()
    }
}

// MARK: - Environment keys

private struct NotebookEngineKey: EnvironmentKey {
    @MainActor static var defaultValue: NotebookEngine {
        // A previews/tests fallback. Never used by the running app, which
        // always injects the real engine after bootstrap.
        let container = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: container)
        return NotebookEngine(
            documentID: UUID(),
            store: store,
            recognition: RecognitionCoordinator(),
            intelligence: AIAnalysisCoordinator(client: HTTPAIClient(), store: store),
            segmentation: NoteSegmentationService(),
            settings: AppSettings()
        )
    }
}

private struct ToolStateKey: EnvironmentKey {
    @MainActor static var defaultValue = NotebookToolState()
}

private struct NavigatorKey: EnvironmentKey {
    @MainActor static var defaultValue = Navigator()
}

private struct AppSettingsKey: EnvironmentKey {
    @MainActor static var defaultValue = AppSettings()
}

private struct ToastCenterKey: EnvironmentKey {
    @MainActor static var defaultValue = ToastCenter()
}

private struct NotebookStoreKey: EnvironmentKey {
    @MainActor static var defaultValue: NotebookStore {
        NotebookStore(modelContainer: PersistenceController.makeInMemoryContainer())
    }
}

private struct IntelligenceKey: EnvironmentKey {
    @MainActor static var defaultValue: AIAnalysisCoordinator {
        let container = PersistenceController.makeInMemoryContainer()
        let store = NotebookStore(modelContainer: container)
        return AIAnalysisCoordinator(client: HTTPAIClient(), store: store)
    }
}

private struct CalendarServiceKey: EnvironmentKey {
    @MainActor static var defaultValue = CalendarService()
}

private struct ReminderServiceKey: EnvironmentKey {
    @MainActor static var defaultValue = ReminderService()
}

private struct NotificationServiceKey: EnvironmentKey {
    @MainActor static var defaultValue = NotificationService()
}

private struct WeatherStoreKey: EnvironmentKey {
    @MainActor static var defaultValue = WeatherStore(provider: UnavailableWeatherProvider())
}

extension EnvironmentValues {
    var notebookEngine: NotebookEngine {
        get { self[NotebookEngineKey.self] }
        set { self[NotebookEngineKey.self] = newValue }
    }
    var toolState: NotebookToolState {
        get { self[ToolStateKey.self] }
        set { self[ToolStateKey.self] = newValue }
    }
    var navigator: Navigator {
        get { self[NavigatorKey.self] }
        set { self[NavigatorKey.self] = newValue }
    }
    var appSettings: AppSettings {
        get { self[AppSettingsKey.self] }
        set { self[AppSettingsKey.self] = newValue }
    }
    var toastCenter: ToastCenter {
        get { self[ToastCenterKey.self] }
        set { self[ToastCenterKey.self] = newValue }
    }
    var notebookStore: NotebookStore {
        get { self[NotebookStoreKey.self] }
        set { self[NotebookStoreKey.self] = newValue }
    }
    var intelligence: AIAnalysisCoordinator {
        get { self[IntelligenceKey.self] }
        set { self[IntelligenceKey.self] = newValue }
    }
    var calendarService: CalendarService {
        get { self[CalendarServiceKey.self] }
        set { self[CalendarServiceKey.self] = newValue }
    }
    var reminderService: ReminderService {
        get { self[ReminderServiceKey.self] }
        set { self[ReminderServiceKey.self] = newValue }
    }
    var notificationService: NotificationService {
        get { self[NotificationServiceKey.self] }
        set { self[NotificationServiceKey.self] = newValue }
    }
    var weatherStore: WeatherStore {
        get { self[WeatherStoreKey.self] }
        set { self[WeatherStoreKey.self] = newValue }
    }
}
