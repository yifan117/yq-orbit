// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation
import os.log
import UserNotifications

enum Notifier {
    static let whatsAppOrganizerUndoActionIdentifier =
        "com.yqsoftware.utilities.notification.whatsapp-organizer.undo"
    private static let whatsAppOrganizerTransactionKey =
        "com.yqsoftware.utilities.notification.whatsapp-organizer.transaction"
    private static let whatsAppOrganizerCategoryIdentifier =
        "com.yqsoftware.utilities.notification.whatsapp-organizer"
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                    category: "notifications")

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            // A denied prompt is the user's call; a request that ERRORS means
            // notifications silently cannot work at all — leave a trace so
            // that state is diagnosable instead of invisible.
            if let error {
                log.error("notification authorization failed: \(error.localizedDescription, privacy: .public)")
            } else if !granted {
                log.notice("notification authorization not granted")
            }
        }
    }

    /// Reports on the main queue whether Notification Center accepted the request.
    static func post(title: String, body: String, completion: ((Bool) -> Void)? = nil) {
        post(title: title, body: body, categoryIdentifier: nil, userInfo: [:], completion: completion)
    }

    static func postWhatsAppOrganization(title: String,
                                         body: String,
                                         undoTitle: String,
                                         transactionID: UUID) {
        let center = UNUserNotificationCenter.current()
        let undo = UNNotificationAction(
            identifier: whatsAppOrganizerUndoActionIdentifier,
            title: undoTitle,
            options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: whatsAppOrganizerCategoryIdentifier,
                                   actions: [undo], intentIdentifiers: [], options: []),
        ])
        post(title: title, body: body,
             categoryIdentifier: whatsAppOrganizerCategoryIdentifier,
             userInfo: [whatsAppOrganizerTransactionKey: transactionID.uuidString])
    }

    static func whatsAppOrganizerTransactionID(from response: UNNotificationResponse) -> UUID? {
        guard response.actionIdentifier == whatsAppOrganizerUndoActionIdentifier,
              let raw = response.notification.request.content.userInfo[
                whatsAppOrganizerTransactionKey] as? String else { return nil }
        return UUID(uuidString: raw)
    }

    private static func post(title: String,
                             body: String,
                             categoryIdentifier: String?,
                             userInfo: [AnyHashable: Any],
                             completion: ((Bool) -> Void)? = nil) {
        func report(_ accepted: Bool) {
            if let completion {
                DispatchQueue.main.async { completion(accepted) }
            }
        }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            switch status {
            case .authorized, .provisional:
                let request = makeRequest(title: title, body: body, category: categoryIdentifier, info: userInfo)
                center.add(request) { error in
                    if let error {
                        log.error("notification delivery failed: \(error.localizedDescription, privacy: .public)")
                    }
                    report(error == nil)
                }
            default:
                log.notice("notification dropped: authorization status \(status.rawValue)")
                report(false)
            }
        }
    }

    private static func makeRequest(title: String, body: String, category: String?,
                                    info: [AnyHashable: Any]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let category { content.categoryIdentifier = category }
        content.userInfo = info
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    }
}
