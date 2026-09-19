//
//  ReminderService.swift
//  Memora
//
//  Reminders, via EventKit — the same consent model as Calendar.
//
//  A task written in the notebook stays in the notebook unless the user asks
//  for it somewhere else. "Set a reminder" is a single explicit tap, and a
//  refusal changes nothing about the notebook.
//

import Foundation
import EventKit
import Observation

@MainActor
@Observable
final class ReminderService {

    private(set) var isAuthorized = false
    private let store = EKEventStore()

    init() { refreshAccess() }

    func refreshAccess() {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        if #available(iOS 17.0, *) {
            isAuthorized = (status == .fullAccess)
        } else {
            isAuthorized = (status == .authorized)
        }
    }

    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted: Bool
            if #available(iOS 17.0, *) {
                granted = try await store.requestFullAccessToReminders()
            } else {
                granted = try await store.requestAccess(to: .reminder)
            }
            refreshAccess()
            return granted
        } catch {
            Log.error(Log.calendar, "reminders access request failed")
            refreshAccess()
            return false
        }
    }

    /// Creates a reminder. Returns its identifier so the task can record that
    /// it has already been filed.
    func add(title: String, due: Date?, notes: String?) async -> Result<String, ReminderError> {
        if !isAuthorized {
            let granted = await requestAccess()
            guard granted else { return .failure(.notPermitted) }
        }

        guard let calendar = store.defaultCalendarForNewReminders() else {
            return .failure(.noList)
        }

        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = notes
        reminder.calendar = calendar
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: due
            )
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }

        do {
            try store.save(reminder, commit: true)
            Haptics.shared.confirm()
            return .success(reminder.calendarItemIdentifier)
        } catch {
            Log.error(Log.calendar, "reminder save failed")
            return .failure(.saveFailed)
        }
    }

    enum ReminderError: Error, Equatable {
        case notPermitted
        case noList
        case saveFailed

        var message: String {
            switch self {
            case .notPermitted: return "Memora doesn't have access to Reminders."
            case .noList:       return "There's no reminders list Memora can add to."
            case .saveFailed:   return "That reminder couldn't be set. Your note is unchanged."
            }
        }
    }
}
