import Foundation
import GRDB

nonisolated final class SavedFilterRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchAll() async throws -> [SavedFilter] {
        try await dbManager.read { db in
            try SavedFilter
                .order(Column("sortOrder").asc, Column("createdAt").asc)
                .fetchAll(db)
        }
    }

    func fetch(id: UUID) async throws -> SavedFilter? {
        try await dbManager.read { db in
            try SavedFilter.fetchOne(db, key: id)
        }
    }

    func save(_ filter: SavedFilter) async throws {
        try await dbManager.write { db in
            try filter.save(db)
        }
    }

    func delete(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try SavedFilter.deleteOne(db, key: id)
        }
    }
}
