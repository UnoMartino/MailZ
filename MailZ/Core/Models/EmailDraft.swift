import Foundation
import GRDB

nonisolated struct EmailDraft: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "drafts"

    var id: UUID
    var accountId: UUID?
    var mode: String
    var threadId: UUID?
    var referenceMessageId: UUID?
    var ticketId: UUID?
    var toJson: String
    var ccJson: String
    var bccJson: String
    var subject: String
    var bodyHTML: String
    var signatureId: UUID?
    var nextTicketStatus: TicketStatus
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        accountId: UUID? = nil,
        mode: ComposerMode = .newEmail,
        threadId: UUID? = nil,
        referenceMessageId: UUID? = nil,
        ticketId: UUID? = nil,
        to: [EmailAddress] = [],
        cc: [EmailAddress] = [],
        bcc: [EmailAddress] = [],
        subject: String = "",
        bodyHTML: String = "",
        signatureId: UUID? = nil,
        nextTicketStatus: TicketStatus = .open,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.accountId = accountId
        self.mode = mode.rawValue
        self.threadId = threadId
        self.referenceMessageId = referenceMessageId
        self.ticketId = ticketId
        self.toJson = Self.encode(to)
        self.ccJson = Self.encode(cc)
        self.bccJson = Self.encode(bcc)
        self.subject = subject
        self.bodyHTML = bodyHTML
        self.signatureId = signatureId
        self.nextTicketStatus = nextTicketStatus
        self.updatedAt = updatedAt
    }

    var composerMode: ComposerMode {
        ComposerMode(rawValue: mode) ?? .newEmail
    }

    var toAddresses: [EmailAddress] {
        get { Self.decode(toJson) }
        set { toJson = Self.encode(newValue) }
    }

    var ccAddresses: [EmailAddress] {
        get { Self.decode(ccJson) }
        set { ccJson = Self.encode(newValue) }
    }

    var bccAddresses: [EmailAddress] {
        get { Self.decode(bccJson) }
        set { bccJson = Self.encode(newValue) }
    }

    private static func encode(_ list: [EmailAddress]) -> String {
        guard let data = try? JSONEncoder().encode(list),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private static func decode(_ json: String) -> [EmailAddress] {
        guard let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([EmailAddress].self, from: data) else {
            return []
        }
        return list
    }
}
