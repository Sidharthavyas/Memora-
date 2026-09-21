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
    ///
    /// `alertMinutesBefore` is how long before `due` the reminder should
    /// speak up. For a task the reader wrote a time against, that is normally
    /// nil — the time *is* the moment. For a meeting it is the whole point:
    /// being told about a noon meeting at noon is being told too late.
    func add(
        title: String,
        due: Date?,
        notes: String?,
        alertMinutesBefore: Int? = nil
    ) async -> Result<String, ReminderError> {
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
            let alarmDate = alertMinutesBefore
                .map { due.addingTimeInterval(TimeInterval(-$0 * 60)) } ?? due
            reminder.addAlarm(EKAlarm(absoluteDate: alarmDate))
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
