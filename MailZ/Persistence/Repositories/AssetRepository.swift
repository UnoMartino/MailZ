import Foundation
import GRDB

nonisolated final class AssetRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    // MARK: - Signatures

    func fetchAllSignatures() async throws -> [HTMLSignature] {
        try await dbManager.read { db in
            try HTMLSignature.order(Column("name").asc).fetchAll(db)
        }
    }

    func saveSignature(_ signature: HTMLSignature) async throws {
        try await dbManager.write { db in
            if signature.isDefaultForMail {
                if let accountId = signature.accountId {
                    try db.execute(
                        sql: "UPDATE signatures SET isDefaultForMail = 0 WHERE accountId = ? AND id != ?",
                        arguments: [accountId, signature.id]
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE signatures SET isDefaultForMail = 0 WHERE accountId IS NULL AND id != ?",
                        arguments: [signature.id]
                    )
                }
            }
            if signature.isDefaultForTicket {
                if let accountId = signature.accountId {
                    try db.execute(
                        sql: "UPDATE signatures SET isDefaultForTicket = 0 WHERE accountId = ? AND id != ?",
                        arguments: [accountId, signature.id]
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE signatures SET isDefaultForTicket = 0 WHERE accountId IS NULL AND id != ?",
                        arguments: [signature.id]
                    )
                }
            }
            try signature.save(db)
        }
    }

    func deleteSignature(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try HTMLSignature.deleteOne(db, key: id)
        }
    }

    func resolveDefaultSignature(for account: Account?, isTicket: Bool) async throws -> HTMLSignature? {
        let all = try await fetchAllSignatures()
        if let account {
            if isTicket, let explicitId = account.defaultTicketSignatureId,
               let match = all.first(where: { $0.id == explicitId }) {
                return match
            }
            if !isTicket, let explicitId = account.defaultMailSignatureId,
               let match = all.first(where: { $0.id == explicitId }) {
                return match
            }
            if let accountModuleDefault = all.first(where: {
                $0.accountId == account.id && (isTicket ? $0.isDefaultForTicket : $0.isDefaultForMail)
            }) {
                return accountModuleDefault
            }
        }
        if let moduleScopeDefault = all.first(where: {
            $0.scope == (isTicket ? .ticket : .mail) && (isTicket ? $0.isDefaultForTicket : $0.isDefaultForMail)
        }) {
            return moduleScopeDefault
        }
        if let account, let accountFallback = all.first(where: { $0.accountId == account.id }) {
            return accountFallback
        }
        if let globalDefault = all.first(where: {
            $0.scope == .global && (isTicket ? $0.isDefaultForTicket : $0.isDefaultForMail)
        }) {
            return globalDefault
        }
        return all.first(where: { isTicket ? $0.isDefaultForTicket : $0.isDefaultForMail })
    }

    // MARK: - Canned Responses

    func fetchAllCannedResponses() async throws -> [CannedResponse] {
        try await dbManager.read { db in
            try CannedResponse.order(Column("title").asc).fetchAll(db)
        }
    }

    func searchCannedResponses(prefix: String) async throws -> [CannedResponse] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await dbManager.read { db in
            if trimmed.isEmpty || trimmed == "/" {
                return try CannedResponse.order(Column("title").asc).fetchAll(db)
            }
            let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            let bare = String(normalized.dropFirst())
            return try CannedResponse
                .filter(
                    sql: "LOWER(shortcut) LIKE ? OR LOWER(title) LIKE ? OR LOWER(category) LIKE ?",
                    arguments: ["\(normalized)%", "%\(bare)%", "%\(bare)%"]
                )
                .order(Column("title").asc)
                .fetchAll(db)
        }
    }

    func saveCannedResponse(_ response: CannedResponse) async throws {
        try await dbManager.write { db in
            try response.save(db)
        }
    }

    func deleteCannedResponse(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try CannedResponse.deleteOne(db, key: id)
        }
    }
}
