import Foundation
import GRDB

nonisolated struct EmailThread: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "threads"

    var id: UUID
    var accountId: UUID
    var normalizedSubject: String
    var displaySubject: String
    var lastMessageAt: Date
    var snippet: String
    var messageCount: Int
    var unreadCount: Int
    var hasAttachments: Bool
    var participantSummary: String
    var suppressAutoTicket: Bool

    init(
        id: UUID = UUID(),
        accountId: UUID,
        normalizedSubject: String,
        displaySubject: String,
        lastMessageAt: Date = Date(),
        snippet: String = "",
        messageCount: Int = 0,
        unreadCount: Int = 0,
        hasAttachments: Bool = false,
        participantSummary: String = "",
        suppressAutoTicket: Bool = false
    ) {
        self.id = id
        self.accountId = accountId
        self.normalizedSubject = normalizedSubject
        self.displaySubject = displaySubject
        self.lastMessageAt = lastMessageAt
        self.snippet = snippet
        self.messageCount = messageCount
        self.unreadCount = unreadCount
        self.hasAttachments = hasAttachments
        self.participantSummary = participantSummary
        self.suppressAutoTicket = suppressAutoTicket
    }
}
