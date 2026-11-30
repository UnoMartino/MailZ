import AppKit
import Foundation
@preconcurrency import UserNotifications

nonisolated struct IncomingNotificationItem: Sendable, Hashable {
    var messageId: UUID
    var threadId: UUID
    var ticketId: UUID?
    var ticketCode: String?
    var senderDisplay: String
    var subject: String
    var snippet: String
}

@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    var onOpenThreadRequested: ((UUID, UUID?) -> Void)?

    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    func notifyNewMessages(_ items: [IncomingNotificationItem], settings: AppSettingsData) async {
        guard settings.notificationsEnabled, !items.isEmpty else { return }
        guard await requestAuthorizationIfNeeded() else { return }

        if items.count <= 3 {
            for item in items {
                await postIndividualNotification(for: item)
            }
        } else {
            for item in items.prefix(2) {
                await postIndividualNotification(for: item)
            }
            let summaryContent = UNMutableNotificationContent()
            summaryContent.title = "MailZ"
            summaryContent.subtitle = "\(items.count) new messages received"
            summaryContent.body = items.prefix(3).map { $0.senderDisplay }.joined(separator: ", ")
            summaryContent.sound = .default
            if let first = items.first {
                summaryContent.userInfo = [
                    "threadId": first.threadId.uuidString,
                    "ticketId": first.ticketId?.uuidString ?? "",
                    "threadIds": Array(Set(items.map { $0.threadId.uuidString }))
                ]
            }
            let request = UNNotificationRequest(
                identifier: "mailz-batch-\(UUID().uuidString)",
                content: summaryContent,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    func removeDeliveredNotifications(forThreadIds threadIds: [UUID]) async {
        guard !threadIds.isEmpty else { return }
        let targetStrings = Set(threadIds.map(\.uuidString))
        let delivered = await center.deliveredNotifications()
        let matchingIds: [String] = delivered.compactMap { notification in
            let req = notification.request
            let content = req.content
            if targetStrings.contains(content.threadIdentifier) {
                return req.identifier
            }
            if let tid = content.userInfo["threadId"] as? String, targetStrings.contains(tid) {
                return req.identifier
            }
            if let tids = content.userInfo["threadIds"] as? [String],
               tids.contains(where: { targetStrings.contains($0) }) {
                return req.identifier
            }
            return nil
        }
        guard !matchingIds.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: matchingIds)
    }

    func removeDeliveredNotifications(forMessageIds messageIds: [UUID]) async {
        guard !messageIds.isEmpty else { return }
        let ids = messageIds.map { "mailz-msg-\($0.uuidString)" }
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removeAllDeliveredNotifications() async {
        center.removeAllDeliveredNotifications()
    }

    func sendTestNotification() async {
        let granted = await requestAuthorizationIfNeeded()
        guard granted else { return }

        let content = UNMutableNotificationContent()
        content.title = "MailZ"
        content.subtitle = "Powiadomienia systemowe są aktywne"
        content.body = "Nowe wiadomości e-mail i zgłoszenia pojawią się tutaj."
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "mailz-test-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    private func postIndividualNotification(for item: IncomingNotificationItem) async {
        let content = UNMutableNotificationContent()
        if let ticketCode = item.ticketCode, !ticketCode.isEmpty {
            content.title = "[\(ticketCode)] \(item.senderDisplay)"
        } else {
            content.title = item.senderDisplay
        }
        content.subtitle = item.subject
        content.body = item.snippet.isEmpty ? item.subject : item.snippet
        content.sound = .default
        content.threadIdentifier = item.threadId.uuidString
        content.userInfo = [
            "messageId": item.messageId.uuidString,
            "threadId": item.threadId.uuidString,
            "ticketId": item.ticketId?.uuidString ?? ""
        ]

        let request = UNNotificationRequest(
            identifier: "mailz-msg-\(item.messageId.uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let threadIdString = userInfo["threadId"] as? String
        let ticketIdString = userInfo["ticketId"] as? String

        guard let threadIdString, let threadId = UUID(uuidString: threadIdString) else {
            await MainActor.run {
                NSApp.activate(ignoringOtherApps: true)
            }
            return
        }
        let ticketId = ticketIdString.flatMap { $0.isEmpty ? nil : UUID(uuidString: $0) }

        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            self.onOpenThreadRequested?(threadId, ticketId)
        }
        await removeDeliveredNotifications(forThreadIds: [threadId])
    }
}
