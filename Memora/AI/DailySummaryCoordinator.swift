//
//  DailySummaryCoordinator.swift
//  Memora
//
//  Automatic Daily Summary scheduling and failure containment.
//
//  Invariant: writing/OCR never calls the cloud model. Note changes only
//  advance local SwiftData state. Cloud generation happens at a Daily Summary
//  opportunity and one whole local day becomes one request.
//

import Foundation
import Observation
import Network
import BackgroundTasks

@MainActor
@Observable
final class DailySummaryCoordinator {
    private(set) var lastUserFacingError: String?

    private let client: AIClient
    private let store: NotebookStore
    private let settings: AppSettings

    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.memora.daily-summary.connectivity", qos: .utility)
    private var hasReceivedPathUpdate = false
    private let generation = GenerationHandle()
    private var isGenerating = false

    private let preferredSummaryHour = 20
    private let catchUpLookbackDays = 7
    private let maxGenerationsPerOpportunity = 3

    /// How still writing has to be before the day summarises itself. A summary
    /// produced mid-sentence is both wrong and a wasted request against a free
    /// quota, so the timer measures the pause after the last thing written.
    private let quietPeriod: TimeInterval = 180

    /// Ceiling on automatic generations for one local day. The reader's own
    /// button is not subject to it; this exists so that a long writing session
    /// cannot turn into forty requests.
    private let maxAutomaticGenerationsPerDay = 8

    /// Restarted by every recognition pass, so it measures the pause since the
    /// *last* thing written rather than the first.
    private var automaticRefresh: _Concurrency.Task<Void, Never>?
    private var automaticGeneration: _Concurrency.Task<Void, Never>?

    init(client: AIClient, store: NotebookStore, settings: AppSettings = AppSettings()) {
        self.client = client
        self.store = store
        self.settings = settings

        registerBackgroundTask()

        pathMonitor.pathUpdateHandler = { [weak self] path in
            _Concurrency.Task { @MainActor [weak self] in
                guard let self else { return }
                let hadInitialPath = self.hasReceivedPathUpdate
                self.hasReceivedPathUpdate = true
                if hadInitialPath, path.status == .satisfied {
                    await self.connectivityRestored()
                }
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    deinit {
        pathMonitor.cancel()
        generation.cancel()
    }

    static var backgroundTaskIdentifier: String {
        "\(Bundle.main.bundleIdentifier ?? "com.memora.notebook").daily-summary"
    }

    private var isEnabled: Bool {
        // Preserve the frozen Settings semantics: the summaries switch remains
        // under the existing handwriting-recognition master preference.
        settings.recogniseHandwriting && settings.periodicSummaries
    }

    private func registerBackgroundTask() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.backgroundTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }

            _Concurrency.Task { @MainActor [weak self] in
                guard let self else {
                    refresh.setTaskCompleted(success: false)
                    return
                }
                await self.handleBackgroundRefresh(refresh)
            }
        }
    }

    // MARK: - Frozen frontend compatibility

    /// Called by the notebook after every recognition pass.
    ///
    /// It performs no network work of its own — nothing on the writing path
    /// ever does. It only restarts the quiet-period timer, and when writing
    /// has been still for long enough the day summarises itself. That is what
    /// makes the summary appear without anyone pressing anything; the
    /// "Summarise today now" button is a shortcut past the wait, not the only
    /// way in.
    func enqueue(noteID: UUID) async {
        _ = noteID
        scheduleAutomaticRefresh()
    }

    // MARK: - Automatic refresh

    private func scheduleAutomaticRefresh() {
        guard isEnabled else { return }
        // Only the *waiting* is restarted by new writing. The summary request
        // itself runs in its own task: it used to share this one, so writing
        // while a summary was being made cancelled the request mid-flight,
        // which was recorded as a failure, backed off for 15+ minutes and
        // showed "Memora will try the Daily Summary again later". A summary
        // that finishes after newer writing is discarded by the content-hash
        // check, and this timer asks again once the writing settles.
        automaticRefresh?.cancel()
        let wait = quietPeriod
        automaticRefresh = _Concurrency.Task { [weak self] in
            try? await _Concurrency.Task.sleep(for: .seconds(wait))
            guard !_Concurrency.Task.isCancelled else { return }
            await self?.startAutomaticGeneration()
        }
    }

    private func startAutomaticGeneration() {
        automaticGeneration = _Concurrency.Task { [weak self] in
            await self?.refreshTodayIfSettled()
        }
    }

    /// Summarises today by itself, if today is worth summarising.
    func refreshTodayIfSettled(now: Date = .now, timeZone: TimeZone = .current) async {
        guard isEnabled, !isGenerating else { return }
        let progress = await store.dailySummaryProgress(for: now, timeZone: timeZone)
        guard shouldRefreshAutomatically(progress, now: now) else { return }
        guard await client.isReachable() else { return }

        isGenerating = true
        defer { isGenerating = false }

        guard let request = await store.dailySummaryRequest(for: now, timeZone: timeZone) else { return }
        _ = await generate(request, timeZone: timeZone, isAutomatic: true)
    }

    /// The whole automatic policy, in one readable place.
    func shouldRefreshAutomatically(
        _ progress: NotebookStore.DailySummaryProgress?,
        now: Date
    ) -> Bool {
        // No record means nothing meaningful has been written today.
        guard let progress else { return false }
        guard progress.hasUnsummarisedContent else { return false }
        guard progress.state != .generating else { return false }
        guard progress.generationCount < maxAutomaticGenerationsPerDay else { return false }
        // A day whose last change was seconds ago is still being written.
        if let changed = progress.lastContentChangeAt,
           now.timeIntervalSince(changed) < quietPeriod {
            return false
        }
        return true
    }

    /// The frozen Note Detail screen can contain a legacy per-note failure and
    /// a "Try again" button. Current releases do not restart note-level AI from
    /// that button; they only clear the obsolete local failure state.
    func retry(noteID: UUID) async {
        lastUserFacingError = nil
        await store.resetLegacyAnalysisFailure(noteID: noteID)
    }

    /// Existing recognition preference wiring calls this when handwriting
    /// recognition is disabled. Cancel Daily Summary cloud work as well because
    /// the frozen Settings UI disables summaries under that preference.
    func suspend() async {
        generation.cancel()
        automaticRefresh?.cancel()
        automaticRefresh = nil
        automaticGeneration?.cancel()
        automaticGeneration = nil
        isGenerating = false
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
        lastUserFacingError = nil
    }

    /// Existing app lifecycle wiring calls this on bootstrap/foreground and
    /// network restoration. It is now a Daily Summary opportunity, not a queue
    /// drain for individual notes.
    func connectivityRestored() async {
        scheduleNextBackgroundRefresh(after: .now)
        guard isEnabled, await client.isReachable() else { return }
        _ = await generateDueSummaries(now: .now)
    }

    func preferenceChanged(isEnabled enabled: Bool) async {
        guard enabled, settings.recogniseHandwriting else {
            await suspend()
            return
        }
        scheduleNextBackgroundRefresh(after: .now)
        guard await client.isReachable() else { return }
        _ = await generateDueSummaries(now: .now)
    }

    func dismissError() {
        lastUserFacingError = nil
    }

    // MARK: - On demand

    /// What happened when the reader asked for today's summary themselves.
    enum OnDemandOutcome: Sendable, Equatable {
        case updated
        case alreadyCurrent
        case nothingWritten
        case busy
        case unavailable(String)
    }

    /// Generates today's summary now, rather than at the evening opportunity.
    ///
    /// It is the same single request the scheduler sends — same day, same
    /// content hash, same idempotency — so asking for it by hand cannot
    /// produce a second, different summary of the same writing. What it
    /// deliberately does not inherit is the failure back-off: a person
    /// pressing a button is not a retry loop, and being told "try later" by
    /// a button you just pressed is not an answer.
    ///
    /// Writing is untouched either way. This is the only path in the app
    /// where a cloud request is the point rather than a side effect.
    func generateNow(now: Date = .now, timeZone: TimeZone = .current) async -> OnDemandOutcome {
        guard settings.recogniseHandwriting else {
            return .unavailable("Handwriting recognition is turned off in Settings, so there is nothing to summarise.")
        }
        guard settings.periodicSummaries else {
            return .unavailable("Daily summaries are turned off in Settings.")
        }
        guard !isGenerating else { return .busy }

        isGenerating = true
        defer { isGenerating = false }

        let demand = await store.dailySummaryDemand(for: now, timeZone: timeZone)
        let request: DailySummaryRequest
        switch demand {
        case .nothingWritten: return .nothingWritten
        case .alreadyCurrent: return .alreadyCurrent
        case .ready(let value): request = value
        }

        switch await generate(request, timeZone: timeZone, isAutomatic: false) {
        case .success:
            return .updated
        case .staleContent:
            // The day's writing changed while the model was answering, so the
            // response no longer describes what is on the page.
            return .unavailable("Today's writing changed while Memora was reading it. Try again.")
        case .failed(let error):
            return .unavailable(onDemandMessage(for: error))
        }
    }

    private enum GenerationOutcome {
        case success
        case staleContent
        case failed(AIError)
    }

    /// The one place a Daily Summary request is actually sent. The scheduler,
    /// the quiet-period timer and the reader's button all come through here,
    /// so idempotency, failure marking and staleness behave identically
    /// however the request was triggered.
    private func generate(
        _ request: DailySummaryRequest,
        timeZone: TimeZone,
        isAutomatic: Bool
    ) async -> GenerationOutcome {
        await store.markDailySummaryGenerating(request)
        do {
            let response = try await client.generateDailySummary(request)
            let result = DailySummaryResult(response: response, request: request)
            guard await store.applyDailySummary(result, timeZone: timeZone) else {
                return .staleContent
            }
            lastUserFacingError = nil
            Log.info(Log.ai, "Daily Summary updated (\(isAutomatic ? "automatic" : "requested"))")
            return .success
        } catch AIError.cancelled {
            // Stopped, not failed: no back-off, no "try again later" banner.
            await store.markDailySummaryInterrupted(request)
            return .failed(.cancelled)
        } catch let error as AIError {
            await store.markDailySummaryFailed(request)
            Log.info(Log.ai, "Daily Summary failed: \(String(describing: error))")
            return .failed(error)
        } catch is CancellationError {
            await store.markDailySummaryInterrupted(request)
            return .failed(.cancelled)
        } catch {
            await store.markDailySummaryFailed(request)
            return .failed(.backendUnavailable)
        }
    }

    /// The scheduled path stays quiet about most failures on purpose. A button
    /// cannot: the reader is standing there waiting for an answer, so every
    /// case says what happened and what it means for their notebook.
    private func onDemandMessage(for error: AIError) -> String {
        let safe = "Your notebook is unaffected."
        switch error {
        case .offline:
            return "You're offline. \(safe)"
        case .backendMisconfigured:
            return "This build has no summary service configured. \(safe)"
        case .backendUnavailable, .server:
            return "Memora couldn't reach its summary service\(endpointHint). \(safe)"
        case .timedOut:
            return "The summary took too long to come back. Try again. \(safe)"
        case .rateLimited:
            return "The summary service is rate-limiting Memora. Try again shortly. \(safe)"
        case .requestTooLarge:
            return "Today's writing is too long to summarise in one request. \(safe)"
        case .contentFiltered:
            return "The summary service declined to summarise today's writing. \(safe)"
        case .modelUnavailable:
            return "The summary model is unavailable right now. \(safe)"
        case .malformedResponse, .unsupportedSchema, .contentHashMismatch, .invalidRequest:
            return "Memora couldn't read the summary that came back. \(safe)"
        case .emptyText, .emptyDay:
            return "There is nothing written today to summarise yet."
        case .cancelled:
            return "That summary was cancelled. \(safe)"
        }
    }

    /// Only in builds that already show developer affordances: which endpoint
    /// was actually tried. Testing a local Worker without this is guesswork.
    private var endpointHint: String {
        guard AppConfig.current.showsDebugTools else { return "" }
        return " at \(AppConfig.current.apiBaseURL.absoluteString)"
    }

    // MARK: - Background execution

    private func handleBackgroundRefresh(_ task: BGAppRefreshTask) async {
        scheduleNextBackgroundRefresh(after: .now)

        // Expiration must stop the work now, not after a hop onto the main
        // actor — the system is already reclaiming the background slot.
        task.expirationHandler = { [generation] in
            generation.cancel()
        }

        guard isEnabled else {
            task.setTaskCompleted(success: true)
            return
        }

        let work = _Concurrency.Task { @MainActor [weak self] in
            guard let self else { return false }
            guard await self.client.isReachable() else { return false }
            return await self.generateDueSummaries(now: .now)
        }
        generation.store(work)
        let success = await work.value
        generation.store(nil)
        task.setTaskCompleted(success: success)
    }

    private func scheduleNextBackgroundRefresh(after now: Date) {
        guard isEnabled else { return }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.startOfDay(for: now)
        guard let todayTarget = calendar.date(
            bySettingHour: preferredSummaryHour,
            minute: 0,
            second: 0,
            of: start
        ) else { return }

        let target: Date
        if todayTarget > now {
            target = todayTarget
        } else {
            target = calendar.date(byAdding: .day, value: 1, to: todayTarget)
                ?? now.addingTimeInterval(86_400)
        }

        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.earliestBeginDate = target
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Opportunistic only. Foreground activation remains the fallback.
            Log.debug(Log.ai, "Daily Summary background refresh could not be scheduled")
        }
    }

    // MARK: - Daily generation

    private func generateDueSummaries(now: Date) async -> Bool {
        guard !isGenerating else { return true }
        isGenerating = true
        defer { isGenerating = false }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let today = calendar.startOfDay(for: now)
        var dates: [Date] = []

        // Today is included in the evening as before, and also whenever the
        // day already holds writing that has settled and has never been
        // summarised. Opening the app after writing therefore produces the
        // summary without anyone asking for it.
        let progress = await store.dailySummaryProgress(for: today, timeZone: .current)
        if calendar.component(.hour, from: now) >= preferredSummaryHour
            || shouldRefreshAutomatically(progress, now: now) {
            dates.append(today)
        }
        for offset in 1...catchUpLookbackDays {
            if let previousDay = calendar.date(byAdding: .day, value: -offset, to: today) {
                dates.append(previousDay)
            }
        }

        var generationCount = 0
        for date in dates {
            guard generationCount < maxGenerationsPerOpportunity else { break }
            guard !_Concurrency.Task.isCancelled else { return false }
            guard let request = await store.dailySummaryRequest(for: date, timeZone: .current) else {
                continue
            }
            generationCount += 1

            switch await generate(request, timeZone: .current, isAutomatic: true) {
            case .success, .staleContent:
                continue
            case .failed(let error):
                if error == .cancelled || _Concurrency.Task.isCancelled { return false }
                // The scheduled path stays quiet about most failures: the
                // reader did not ask for anything, and the notebook is
                // unaffected either way.
                lastUserFacingError = dailySummaryMessage(for: error)
                Log.info(Log.ai, "Daily Summary deferred after \(String(describing: error))")
                return error.isRetryable
            }
        }

        return true
    }

    private func dailySummaryMessage(for error: AIError) -> String? {
        switch error {
        case .offline, .cancelled, .emptyDay:
            return nil
        case .rateLimited:
            return "Memora will try the Daily Summary again later. Your notebook is saved on this iPad."
        default:
            return "Memora couldn't refresh the Daily Summary right now. Your notebook is saved on this iPad."
        }
    }
}

/// Cancellation handle for the in-flight Daily Summary generation.
///
/// `deinit` and `BGAppRefreshTask.expirationHandler` are both nonisolated and
/// so cannot touch main-actor state, but either one going off must still stop
/// cloud work already in flight. A lock-guarded box is the one piece of this
/// coordinator's state that both the main actor and those callers may reach.
private final class GenerationHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: _Concurrency.Task<Bool, Never>?

    func store(_ newTask: _Concurrency.Task<Bool, Never>?) {
        lock.lock()
        task = newTask
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let current = task
        task = nil
        lock.unlock()
        current?.cancel()
    }
}
