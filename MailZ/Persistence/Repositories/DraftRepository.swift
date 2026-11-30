import Foundation
import GRDB

nonisolated final class DraftRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchAll() async throws -> [EmailDraft] {
        try await dbManager.read { db in
            try EmailDraft.order(Column("updatedAt").desc).fetchAll(db)
        }
    }

    func fetchPage(searchQuery: String = "", limit: Int = 100, offset: Int = 0) async throws -> [EmailDraft] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, limit)
        let safeOffset = max(0, offset)
        return try await dbManager.read { db in
            var request = EmailDraft.order(Column("updatedAt").desc)
            if !trimmed.isEmpty {
                let pattern = "%\(trimmed)%"
                request = request.filter(
                    sql: "subject LIKE ? OR toJson LIKE ? OR bodyHTML LIKE ?",
                    arguments: [pattern, pattern, pattern]
                )
            }
            return try request.limit(safeLimit, offset: safeOffset).fetchAll(db)
        }
    }

    func fetch(id: UUID) async throws -> EmailDraft? {
        try await dbManager.read { db in
            try EmailDraft.fetchOne(db, key: id)
        }
    }

    func fetchCount() async throws -> Int {
        try await dbManager.read { db in
            try EmailDraft.fetchCount(db)
        }
    }

    func save(_ draft: EmailDraft) async throws {
        var copy = draft
        copy.updatedAt = Date()
        let snapshot = copy
        try await dbManager.write { db in
            try snapshot.save(db)
        }
    }

    func delete(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try EmailDraft.deleteOne(db, key: id)
        }
    }

    func deleteAll() async throws {
        try await dbManager.write { db in
            _ = try EmailDraft.deleteAll(db)
        }
    }
}
