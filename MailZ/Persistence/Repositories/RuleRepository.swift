import Foundation
import GRDB

nonisolated final class RuleRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchAll() async throws -> [AutomationRule] {
        try await dbManager.read { db in
            try AutomationRule.order(Column("priorityOrder").asc, Column("createdAt").asc).fetchAll(db)
        }
    }

    func save(_ rule: AutomationRule) async throws {
        try await dbManager.write { db in
            try rule.save(db)
        }
    }

    func delete(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try AutomationRule.deleteOne(db, key: id)
        }
    }
}
