//
//  Debouncer.swift
//  Memora
//
//  Cancellable, restartable delays for the recognition and intelligence
//  pipelines. Both must be debounced (the pen lifts many times inside one
//  thought), cancellable (the user starts writing again) and must never
//  block the writing surface.
//

import Foundation

/// A single-slot debouncer. Scheduling again replaces the pending work.
actor Debouncer {

    private var task: Task<Void, Never>?
    private let delay: Duration

    init(seconds: Double) {
        self.delay = .milliseconds(Int(seconds * 1000))
    }

    /// Schedules `operation`, cancelling anything already pending.
    func schedule(_ operation: @escaping @Sendable () async -> Void) {
        task?.cancel()
        task = Task { [delay] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return // cancelled during the pause — the user resumed writing
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    var isPending: Bool { task != nil && !(task?.isCancelled ?? true) }
}

/// Keyed debouncing, so per-note work never cancels another note's work.
actor KeyedDebouncer {

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let delay: Duration

    init(seconds: Double) {
        self.delay = .milliseconds(Int(seconds * 1000))
    }

    func schedule(key: UUID, _ operation: @escaping @Sendable () async -> Void) {
        tasks[key]?.cancel()
        tasks[key] = Task { [delay] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func cancel(key: UUID) {
        tasks[key]?.cancel()
        tasks[key] = nil
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
