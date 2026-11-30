import Foundation
import GRDB

nonisolated final class POP3StateRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func knownUIDLs(accountId: UUID) async throws -> Set<String> {
        try await dbManager.read { db in
            let uidls = try String.fetchAll(
                db,
                sql: "SELECT uidl FROM pop3_server_state WHERE accountId = ?",
                arguments: [accountId]
            )
            return Set(uidls)
        }
    }

    func recordFetched(accountId: UUID, uidl: String, rfcMessageId: String?, deletedImmediately: Bool) async throws {
        let state = POP3ServerState(
            accountId: accountId,
            uidl: uidl,
            rfcMessageId: rfcMessageId,
            fetchedAt: Date(),
            deletedOnServerAt: deletedImmediately ? Date() : nil
        )
        try await dbManager.write { db in
            try state.save(db)
        }
    }

    func uidlsEligibleForDeletion(accountId: UUID, olderThanDays: Int) async throws -> [String] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -olderThanDays, to: Date()) ?? Date.distantPast
        return try await dbManager.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT uidl FROM pop3_server_state
                    WHERE accountId = ? AND deletedOnServerAt IS NULL AND fetchedAt <= ?
                    """,
                arguments: [accountId, cutoff]
            )
        }
    }

    func markDeletedOnServer(accountId: UUID, uidls: [String]) async throws {
        guard !uidls.isEmpty else { return }
        let now = Date()
        try await dbManager.write { db in
            for uidl in uidls {
                try db.execute(
                    sql: "UPDATE pop3_server_state SET deletedOnServerAt = ? WHERE accountId = ? AND uidl = ?",
                    arguments: [now, accountId, uidl]
                )
            }
        }
    }
}
