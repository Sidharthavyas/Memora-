//
//  CalendarService.swift
//  Memora
//
//  EventKit, with the user in charge.
//
//  Two rules the approved design is explicit about:
//
//   1. Nothing reaches the user's calendar without an explicit tap. A detected
//      date is a suggestion in the margin, never a write.
//   2. Denying calendar access must never break the notebook. If permission is
//      refused, the notebook keeps working exactly as before and the app stops
//      offering calendar actions rather than nagging.
//
//  Permission is also requested *contextually* — when the user explicitly
//  opens/confirms an Add-to-Calendar action — not on launch or merely because
//  a date was detected. Asking before the feature is requested would be asking
//  them to trust a blank page.
//

import Foundation
import EventKit
import Observation

@MainActor
@Observable
final class CalendarService {

    enum Access: Equatable {
        case unknown
        case granted
        case denied
        case restricted
    }

    private(set) var access: Access = .unknown
    private let store = EKEventStore()

    init() {
        refreshAccess()
    }

    func refreshAccess() {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .notDetermined:
            access = .unknown
        case .restricted:
            access = .restricted
        case .denied:
            access = .denied
        case .fullAccess:
            access = .granted
        case .writeOnly:
            // Write-only cannot enumerate the user's calendars for the
            // confirmation picker, so treat it as insufficient and ask for
            // full access only when an Add flow is opened.
            access = .unknown
        case .authorized:
            access = .granted
        @unknown default:
            access = .unknown
        }
    }

    /// Requests access at the moment it becomes useful.
    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted: Bool
            if #available(iOS 17.0, *) {
                // Full access is requested only when the user explicitly opens
                // an Add-to-Calendar flow. Memora needs it to present the
                // writable-calendar picker required by the approved UX.
                granted = try await store.requestFullAccessToEvents()
            } else {
                granted = try await store.requestAccess(to: .event)
            }
            refreshAccess()
            return granted
        } catch {
            Log.error(Log.calendar, "calendar access request failed")
            refreshAccess()
            return false
        }
    }

    /// The calendars the user could file an event into.
    var writableCalendars: [EKCalendar] {
        guard access == .granted else { return [] }
        return store.calendars(for: .event).filter { $0.allowsContentModifications }
    }

    var defaultCalendar: EKCalendar? {
        store.defaultCalendarForNewEvents ?? writableCalendars.first
    }

    /// Adds a detected event. Returns the EventKit identifier so the caller can
    /// record it and never offer the same event twice.
    ///
    /// Errors are returned, not thrown into the notebook: the caller shows a
    /// toast and moves on.
    func add(
        title: String,
        start: Date,
        durationMinutes: Int,
        isAllDay: Bool,
        location: String?,
        notes: String?,
        alertMinutesBefore: Int? = nil,
        calendar: EKCalendar? = nil
    ) async -> Result<String, CalendarError> {

        if access == .unknown {
            let granted = await requestAccess()
            guard granted else { return .failure(.notPermitted) }
        }
        guard access == .granted else { return .failure(.notPermitted) }

        guard let target = calendar ?? defaultCalendar else {
            return .failure(.noWritableCalendar)
        }

        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.isAllDay = isAllDay
        event.endDate = isAllDay
            ? start.addingTimeInterval(60 * 60 * 24)
            : start.addingTimeInterval(TimeInterval(durationMinutes * 60))
        event.location = location
        event.notes = notes
        event.calendar = target

        // The alarm is the whole point of an alert: an event with no alarm is
        // a note in a grid the reader has to remember to look at. A negative
        // relative offset is EventKit's way of saying "before it starts".
        if let alertMinutesBefore {
            event.addAlarm(EKAlarm(relativeOffset: TimeInterval(-alertMinutesBefore * 60)))
        }

        do {
            try store.save(event, span: .thisEvent, commit: true)
            Haptics.shared.confirm()
            Log.info(Log.calendar, "event created")
            return .success(event.eventIdentifier ?? UUID().uuidString)
        } catch {
            Log.error(Log.calendar, "event save failed")
            return .failure(.saveFailed)
        }
    }

    enum CalendarError: Error, Equatable {
        case notPermitted
        case noWritableCalendar
        case saveFailed

        var message: String {
            switch self {
            case .notPermitted:
                return "Memora doesn't have calendar access. You can turn it on in Settings."
            case .noWritableCalendar:
                return "There's no calendar Memora can add to."
            case .saveFailed:
                return "That event couldn't be added. Your note is unchanged."
            }
        }
    }
}
