import Foundation
import GRDB

nonisolated struct POP3ServerState: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "pop3_server_state"

    var id: UUID
    var accountId: UUID
    var uidl: String
    var rfcMessageId: String?
    var fetchedAt: Date
    var deletedOnServerAt: Date?

    init(
        id: UUID = UUID(),
        accountId: UUID,
        uidl: String,
        rfcMessageId: String? = nil,
        fetchedAt: Date = Date(),
        deletedOnServerAt: Date? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.uidl = uidl
        self.rfcMessageId = rfcMessageId
        self.fetchedAt = fetchedAt
        self.deletedOnServerAt = deletedOnServerAt
    }
}
