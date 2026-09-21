//
//  EventAlertLead.swift
//  Memora
//
//  How long before something starts the reader hears about it.
//
//  A model rather than a view concern: the lead time is stored on the note's
//  event, written to the calendar entry's alarm and to the reminder's, and
//  read back by anything that has to say what a date will actually do.
//

import Foundation

/// How long before an event the reader wants to hear about it.
///
/// Written as minutes because that is what both EventKit alarms and the
/// Reminders lead time take, and kept as a small closed list because an
/// arbitrary duration picker is a worse answer to "remind me" than six
/// choices that cover what people actually pick.
enum EventAlertLead: Int, CaseIterable, Identifiable, Sendable {
    case none = -1
    case atTime = 0
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60
    case twoHours = 120
    case oneDay = 1_440

    var id: Int { rawValue }

    /// Minutes before the start, or nil for no alert at all.
    var minutesBefore: Int? { self == .none ? nil : rawValue }

    init(minutesBefore: Int?) {
        guard let minutesBefore else { self = .none; return }
        self = EventAlertLead(rawValue: minutesBefore) ?? .thirtyMinutes
    }

    var label: String {
        switch self {
        case .none:           return "None"
        case .atTime:         return "At the time"
        case .fiveMinutes:    return "5 minutes before"
        case .fifteenMinutes: return "15 minutes before"
        case .thirtyMinutes:  return "30 minutes before"
        case .oneHour:        return "1 hour before"
        case .twoHours:       return "2 hours before"
        case .oneDay:         return "1 day before"
        }
    }

    /// What Memora offers before the reader has said anything.
    ///
    /// Half an hour is enough warning to travel or close what you were doing,
    /// and an all-day entry has no "before" worth speaking of in minutes, so
    /// it is offered the morning-of instead.
    static func suggested(isAllDay: Bool) -> EventAlertLead {
        isAllDay ? .atTime : .thirtyMinutes
    }
}
