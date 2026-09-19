//
//  NotificationService.swift
//  Memora
//
//  Local notifications, only for reminders the user wrote themselves.
//
//  The approved onboarding is explicit about this: "Only for reminders you
//  wrote yourself. Nothing else." There are no engagement notifications, no
//  streaks and no re-activation prompts in Memora.
//

import Foundation
import UserNotifications
import Observation

@MainActor
@Observable
final class NotificationService {

    private(set) var isAuthorized = false

    func refreshAccess() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        isAuthorized = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
    }

    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
            isAuthorized = granted
            return granted
        } catch {
            Log.error(Log.lifecycle, "notification authorisation failed")
            return false
        }
    }

    /// Schedules a reminder the user asked for.
    func schedule(taskID: UUID, title: String, at date: Date) async -> Bool {
        if !isAuthorized {
            guard await requestAccess() else { return false }
        }
        guard date > .now else { return false }

        let content = UNMutableNotificationContent()
        content.title = title
        // Deliberately no note content in the body. A notification is visible
        // on a locked screen; the user's handwriting is not for the lock screen.
        content.body = "A reminder you wrote in \(Brand.appName)."
        content.sound = .default

        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(
            identifier: "memora.task.\(taskID.uuidString)",
            content: content,
            trigger: trigger
        )

        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            Log.error(Log.lifecycle, "notification scheduling failed")
            return false
        }
    }

    func cancel(taskID: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: ["memora.task.\(taskID.uuidString)"]
        )
    }
}
