import Foundation
import GRDB

nonisolated final class ContactRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchCount() async throws -> Int {
        try await dbManager.read { db in
            try Contact.fetchCount(db)
        }
    }

    func fetchPage(
        query: String = "",
        vipOnly: Bool = false,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> [Contact] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, limit)
        let safeOffset = max(0, offset)

        return try await dbManager.read { db in
            var sql = "SELECT c.* FROM contacts c"
            var conditions: [String] = []
            var arguments: [any DatabaseValueConvertible] = []

            if !trimmed.isEmpty {
                let ftsQuery = MailRepository.buildFTSQuery(trimmed)
                if !ftsQuery.isEmpty {
                    sql += " JOIN contacts_fts fts ON fts.rowid = c.rowid"
                    conditions.append("contacts_fts MATCH ?")
                    arguments.append(ftsQuery)
                } else {
                    let pattern = "%\(trimmed)%"
                    conditions.append("(c.displayName LIKE ? OR c.firstName LIKE ? OR c.lastName LIKE ? OR c.email LIKE ? OR c.company LIKE ?)")
                    for _ in 0..<5 { arguments.append(pattern) }
                }
            }

            if vipOnly {
                conditions.append("c.isVIP = 1")
            }

            if !conditions.isEmpty {
                sql += " WHERE " + conditions.joined(separator: " AND ")
            }
            sql += " ORDER BY c.isVIP DESC, c.displayName ASC, c.email ASC LIMIT ? OFFSET ?"
            arguments.append(safeLimit)
            arguments.append(safeOffset)

            return try Contact.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
        }
    }

    func fetchAll(vipOnly: Bool = false) async throws -> [Contact] {
        try await dbManager.read { db in
            var request = Contact.order(Column("isVIP").desc, Column("displayName").asc, Column("email").asc)
            if vipOnly {
                request = request.filter(Column("isVIP") == true)
            }
            return try request.fetchAll(db)
        }
    }

    func search(query: String, limit: Int = 12) async throws -> [Contact] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await dbManager.read { db in
            if trimmed.isEmpty {
                return try Contact
                    .order(Column("isVIP").desc, Column("lastContactedAt").desc, Column("displayName").asc)
                    .limit(limit)
                    .fetchAll(db)
            }
            let ftsQuery = MailRepository.buildFTSQuery(trimmed)
            if !ftsQuery.isEmpty {
                return try Contact.fetchAll(
                    db,
                    sql: """
                        SELECT c.* FROM contacts c
                        JOIN contacts_fts fts ON fts.rowid = c.rowid
                        WHERE contacts_fts MATCH ?
                        ORDER BY c.isVIP DESC, c.lastContactedAt DESC, c.displayName ASC
                        LIMIT ?
                        """,
                    arguments: [ftsQuery, limit]
                )
            }
            let pattern = "%\(trimmed)%"
            return try Contact
                .filter(
                    sql: "displayName LIKE ? OR firstName LIKE ? OR lastName LIKE ? OR email LIKE ? OR company LIKE ?",
                    arguments: [pattern, pattern, pattern, pattern, pattern]
                )
                .order(Column("isVIP").desc, Column("lastContactedAt").desc, Column("displayName").asc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    func find(email: String) async throws -> Contact? {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return try await dbManager.read { db in
            try Contact.filter(sql: "LOWER(email) = ?", arguments: [normalized]).fetchOne(db)
        }
    }

    func save(_ contact: Contact) async throws {
        var copy = contact
        copy.updatedAt = Date()
        if copy.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let full = [copy.firstName, copy.lastName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            copy.displayName = full.isEmpty ? copy.email : full
        }
        try await dbManager.write { db in
            try copy.save(db)
        }
    }

    func delete(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try Contact.deleteOne(db, key: id)
        }
    }

    func upsertAutoCollected(addresses: [EmailAddress], excludeEmails: Set<String> = []) async throws {
        let clean = EmailAddress.deduplicated(addresses).filter { addr in
            !addr.normalizedEmail.isEmpty
                && !excludeEmails.contains(addr.normalizedEmail)
                && addr.normalizedEmail != "unknown@local"
        }
        guard !clean.isEmpty else { return }
        let now = Date()
        try await dbManager.write { db in
            for addr in clean {
                if var existing = try Contact
                    .filter(sql: "LOWER(email) = ?", arguments: [addr.normalizedEmail])
                    .fetchOne(db) {
                    existing.lastContactedAt = now
                    if existing.autoCollected,
                       let newName = addr.name, !newName.isEmpty,
                       existing.displayName == existing.email {
                        existing.displayName = newName
                        existing.updatedAt = now
                    }
                    try existing.update(db)
                } else {
                    let parts = (addr.name ?? "").split(separator: " ", maxSplits: 1).map(String.init)
                    let contact = Contact(
                        firstName: parts.first ?? "",
                        lastName: parts.count > 1 ? parts[1] : "",
                        displayName: addr.name ?? addr.email,
                        email: addr.email,
                        autoCollected: true,
                        lastContactedAt: now,
                        createdAt: now,
                        updatedAt: now
                    )
                    try contact.insert(db)
                }
            }
        }
    }
}
