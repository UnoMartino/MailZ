import Foundation
import GRDB

nonisolated struct TicketNote: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "ticket_notes"

    var id: UUID
    var ticketId: UUID
    var authorName: String
    var body: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        ticketId: UUID,
        authorName: String,
        body: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.ticketId = ticketId
        self.authorName = authorName
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
