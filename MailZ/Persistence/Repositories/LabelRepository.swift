import Foundation
import GRDB

nonisolated struct LabelCountSummary: Identifiable, Sendable, Hashable {
    var id: UUID { label.id }
    var label: MailLabel
    var threadCount: Int
}

nonisolated final class LabelRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchAll() async throws -> [MailLabel] {
        try await dbManager.read { db in
            try MailLabel.order(Column("sortOrder").asc, Column("name").asc).fetchAll(db)
        }
    }

    func fetchLabel(id: UUID) async throws -> MailLabel? {
        try await dbManager.read { db in
            try MailLabel.fetchOne(db, key: id)
        }
    }

    func save(_ label: MailLabel) async throws {
        try await dbManager.write { db in
            try label.save(db)
        }
    }

    func delete(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try MailLabel.deleteOne(db, key: id)
        }
    }

    func fetchLabels(forThreadId threadId: UUID) async throws -> [MailLabel] {
        try await dbManager.read { db in
            try MailLabel.fetchAll(
                db,
                sql: """
                    SELECT l.* FROM labels l
                    JOIN thread_labels tl ON tl.labelId = l.id
                    WHERE tl.threadId = ?
                    ORDER BY l.sortOrder ASC, l.name ASC
                    """,
                arguments: [threadId]
            )
        }
    }

    func assignLabel(threadId: UUID, labelId: UUID) async throws {
        try await dbManager.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO thread_labels (threadId, labelId) VALUES (?, ?)",
                arguments: [threadId, labelId]
            )
        }
    }

    func assignLabelIfMissing(threadId: UUID, labelId: UUID) async throws -> Bool {
        try await dbManager.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO thread_labels (threadId, labelId) VALUES (?, ?)",
                arguments: [threadId, labelId]
            )
            return db.changesCount > 0
        }
    }

    func removeLabel(threadId: UUID, labelId: UUID) async throws {
        try await dbManager.write { db in
            try db.execute(
                sql: "DELETE FROM thread_labels WHERE threadId = ? AND labelId = ?",
                arguments: [threadId, labelId]
            )
        }
    }

    func fetchLabelCounts() async throws -> [LabelCountSummary] {
        try await dbManager.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT l.*, COUNT(tl.threadId) AS threadCount
                    FROM labels l
                    LEFT JOIN thread_labels tl ON tl.labelId = l.id
                    GROUP BY l.id
                    ORDER BY l.sortOrder ASC, l.name ASC
                    """
            )
            return try rows.map { row in
                let label = try MailLabel(row: row)
                let count: Int = row["threadCount"]
                return LabelCountSummary(label: label, threadCount: count)
            }
        }
    }
}
