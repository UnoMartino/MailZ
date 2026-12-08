import Foundation
import GRDB

nonisolated struct TicketListItem: Codable, Hashable, Sendable, Identifiable {
    var id: UUID { ticket.id }
    var ticket: Ticket
    var messageCount: Int
    var noteCount: Int
    var unreadCount: Int
    var lastSnippet: String
    var accountDisplayName: String
    var lastMessageDate: Date
    var lastMessageIsOutgoing: Bool
    var labels: [MailLabel]
}

nonisolated struct TicketCounts: Sendable, Equatable {
    var all: Int = 0
    var new: Int = 0
    var open: Int = 0
    var pending: Int = 0
    var closed: Int = 0
    var urgentOrHigh: Int = 0
    var slaBreached: Int = 0
}

nonisolated final class TicketRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchTicketListItems(
        statusFilter: TicketStatus? = nil,
        urgentOrHighOnly: Bool = false,
        slaBreachedOnly: Bool = false,
        defaultSLAMinutes: Int = 180,
        searchQuery: String = "",
        filterSpec: ConversationFilterSpec? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> [TicketListItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, limit)
        let safeOffset = max(0, offset)

        let items: [TicketListItem] = try await dbManager.read { db in
            var sql = """
                SELECT
                    tk.*,
                    t.messageCount AS messageCount,
                    t.unreadCount AS unreadCount,
                    t.snippet AS lastSnippet,
                    t.lastMessageAt AS lastMessageDate,
                    a.displayName AS accountDisplayName,
                    (SELECT COUNT(*) FROM ticket_notes tn WHERE tn.ticketId = tk.id) AS noteCount,
                    COALESCE((SELECT m.isOutgoing FROM messages m WHERE m.threadId = tk.threadId AND m.isDeduplicatedEcho = 0 ORDER BY m.date DESC LIMIT 1), 0) AS lastMessageIsOutgoing
                FROM tickets tk
                JOIN threads t ON t.id = tk.threadId
                JOIN accounts a ON a.id = tk.accountId
                """
            var conditions: [String] = []
            var arguments: [any DatabaseValueConvertible] = []

            if let statusFilter {
                conditions.append("tk.status = ?")
                arguments.append(statusFilter.rawValue)
            }
            if slaBreachedOnly {
                conditions.append("tk.status IN (?, ?)")
                arguments.append(TicketStatus.new.rawValue)
                arguments.append(TicketStatus.open.rawValue)
            }
            if urgentOrHighOnly {
                conditions.append("tk.priority IN (?, ?)")
                arguments.append(TicketPriority.high.rawValue)
                arguments.append(TicketPriority.urgent.rawValue)
            }
            if !trimmed.isEmpty {
                let ftsQuery = MailRepository.buildFTSQuery(trimmed)
                if !ftsQuery.isEmpty {
                    conditions.append("""
                        (tk.rowid IN (SELECT rowid FROM tickets_fts WHERE tickets_fts MATCH ?)
                         OR EXISTS (
                             SELECT 1 FROM messages m
                             JOIN messages_fts fts ON fts.rowid = m.rowid
                             WHERE m.threadId = tk.threadId AND m.isDeduplicatedEcho = 0 AND messages_fts MATCH ?
                         ))
                        """)
                    arguments.append(ftsQuery)
                    arguments.append(ftsQuery)
                } else {
                    let pattern = "%\(trimmed)%"
                    conditions.append("(tk.displayCode LIKE ? OR tk.subject LIKE ? OR tk.requesterName LIKE ? OR tk.requesterEmail LIKE ? OR t.snippet LIKE ?)")
                    for _ in 0..<5 { arguments.append(pattern) }
                }
            }

            if let filterSpec, let filterPred = MailRepository.sqlFilterPredicate(for: filterSpec, threadAlias: "t") {
                conditions.append(filterPred.sql)
                arguments.append(contentsOf: filterPred.arguments)
            }

            if !conditions.isEmpty {
                sql += " WHERE " + conditions.joined(separator: " AND ")
            }
            let orderClause: String
            if let filterSpec {
                orderClause = MailRepository.sqlOrderClause(
                    sortField: filterSpec.sortField,
                    ascending: filterSpec.sortAscending,
                    threadAlias: "t",
                    ticketAlias: "tk"
                )
            } else {
                orderClause = "tk.updatedAt DESC"
            }
            sql += " ORDER BY \(orderClause)"

            if !slaBreachedOnly {
                sql += " LIMIT ? OFFSET ?"
                arguments.append(safeLimit)
                arguments.append(safeOffset)
            }

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            guard !rows.isEmpty else { return [] }

            var tickets: [Ticket] = []
            tickets.reserveCapacity(rows.count)
            for row in rows {
                tickets.append(try Ticket(row: row))
            }

            let threadIds = tickets.map(\.threadId)
            let labelsMap = try MailRepository.fetchLabelsMap(db: db, threadIds: threadIds)

            return rows.enumerated().map { idx, row in
                let ticket = tickets[idx]
                let lastIsOutInt: Int = row["lastMessageIsOutgoing"]
                return TicketListItem(
                    ticket: ticket,
                    messageCount: row["messageCount"],
                    noteCount: row["noteCount"],
                    unreadCount: row["unreadCount"],
                    lastSnippet: row["lastSnippet"],
                    accountDisplayName: row["accountDisplayName"],
                    lastMessageDate: row["lastMessageDate"],
                    lastMessageIsOutgoing: lastIsOutInt != 0,
                    labels: labelsMap[ticket.threadId] ?? []
                )
            }
        }

        if slaBreachedOnly {
            let breached = items.filter { item in
                TicketSLAEvaluator.evaluate(
                    ticket: item.ticket,
                    lastMessageDate: item.lastMessageDate,
                    lastMessageIsOutgoing: item.lastMessageIsOutgoing,
                    defaultSLAMinutes: defaultSLAMinutes
                ).state == .breached
            }
            guard safeOffset < breached.count else { return [] }
            let end = min(safeOffset + safeLimit, breached.count)
            return Array(breached[safeOffset..<end])
        }
        return items
    }

    func fetchCounts(defaultSLAMinutes: Int = 180) async throws -> TicketCounts {
        let now = Date()
        return try await dbManager.read { db in
            var counts = TicketCounts()

            if let aggRow = try Row.fetchOne(db, sql: """
                SELECT
                    COUNT(*) AS totalCount,
                    COALESCE(SUM(CASE WHEN status = 'new' THEN 1 ELSE 0 END), 0) AS newCount,
                    COALESCE(SUM(CASE WHEN status = 'open' THEN 1 ELSE 0 END), 0) AS openCount,
                    COALESCE(SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END), 0) AS pendingCount,
                    COALESCE(SUM(CASE WHEN status = 'closed' THEN 1 ELSE 0 END), 0) AS closedCount,
                    COALESCE(SUM(CASE WHEN status != 'closed' AND priority IN ('high', 'urgent') THEN 1 ELSE 0 END), 0) AS urgentCount
                FROM tickets
                """) {
                counts.all = aggRow["totalCount"]
                counts.new = aggRow["newCount"]
                counts.open = aggRow["openCount"]
                counts.pending = aggRow["pendingCount"]
                counts.closed = aggRow["closedCount"]
                counts.urgentOrHigh = aggRow["urgentCount"]
            }

            let activeRows = try Row.fetchAll(db, sql: """
                SELECT
                    tk.slaThresholdMinutes AS slaThresholdMinutes,
                    t.lastMessageAt AS lastMessageAt,
                    COALESCE((
                        SELECT m.isOutgoing FROM messages m
                        WHERE m.threadId = tk.threadId AND m.isDeduplicatedEcho = 0
                        ORDER BY m.date DESC LIMIT 1
                    ), 0) AS lastMessageIsOutgoing
                FROM tickets tk
                JOIN threads t ON t.id = tk.threadId
                WHERE tk.status IN ('new', 'open')
                """)

            for row in activeRows {
                let isOutgoingInt: Int = row["lastMessageIsOutgoing"]
                guard isOutgoingInt == 0 else { continue }
                let customThreshold: Int? = row["slaThresholdMinutes"]
                let threshold = max(15, customThreshold ?? defaultSLAMinutes)
                let lastMessageAt: Date = row["lastMessageAt"]
                let elapsedMinutes = max(0, Int(now.timeIntervalSince(lastMessageAt) / 60.0))
                if elapsedMinutes >= threshold {
                    counts.slaBreached += 1
                }
            }

            return counts
        }
    }

    func fetchTicket(id: UUID) async throws -> Ticket? {
        try await dbManager.read { db in
            try Ticket.fetchOne(db, key: id)
        }
    }

    func fetchTicket(threadId: UUID) async throws -> Ticket? {
        try await dbManager.read { db in
            try Ticket.filter(Column("threadId") == threadId).fetchOne(db)
        }
    }

    func fetchTicket(displayCode: String) async throws -> Ticket? {
        let normalized = displayCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return try await dbManager.read { db in
            try Ticket
                .filter(sql: "UPPER(displayCode) = ?", arguments: [normalized])
                .fetchOne(db)
        }
    }

    func fetchRecentTicket(requesterEmail: String, accountId: UUID, withinDays: Int = 30) async throws -> [Ticket] {
        let normalized = requesterEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cutoff = Calendar.current.date(byAdding: .day, value: -withinDays, to: Date()) ?? Date.distantPast
        return try await dbManager.read { db in
            try Ticket
                .filter(
                    sql: "LOWER(requesterEmail) = ? AND accountId = ? AND updatedAt >= ?",
                    arguments: [normalized, accountId, cutoff]
                )
                .order(Column("updatedAt").desc)
                .fetchAll(db)
        }
    }

    func nextSequenceNumber() async throws -> Int {
        try await dbManager.read { db in
            let maxSeq = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sequenceNumber), 0) FROM tickets") ?? 0
            return maxSeq + 1
        }
    }

    func createTicketWithLink(_ ticket: Ticket, messageIds: [UUID], matchedBy: TicketMatchSource) async throws {
        try await dbManager.write { db in
            try ticket.insert(db)
            for messageId in messageIds {
                let link = TicketMessageLink(ticketId: ticket.id, messageId: messageId, matchedBy: matchedBy)
                try link.save(db)
            }
        }
    }

    func saveTicket(_ ticket: Ticket) async throws {
        try await dbManager.write { db in
            try ticket.save(db)
        }
    }

    func deleteTicket(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try Ticket.deleteOne(db, key: id)
        }
    }

    func linkMessage(ticketId: UUID, messageId: UUID, matchedBy: TicketMatchSource) async throws {
        try await dbManager.write { db in
            let exists = try TicketMessageLink
                .filter(Column("ticketId") == ticketId && Column("messageId") == messageId)
                .fetchOne(db)
            if exists == nil {
                let link = TicketMessageLink(ticketId: ticketId, messageId: messageId, matchedBy: matchedBy)
                try link.insert(db)
            }
        }
    }

    func fetchMessageLinks(ticketId: UUID) async throws -> [TicketMessageLink] {
        try await dbManager.read { db in
            try TicketMessageLink
                .filter(Column("ticketId") == ticketId)
                .order(Column("createdAt").asc)
                .fetchAll(db)
        }
    }

    func fetchNotes(ticketId: UUID) async throws -> [TicketNote] {
        try await dbManager.read { db in
            try TicketNote
                .filter(Column("ticketId") == ticketId)
                .order(Column("createdAt").asc)
                .fetchAll(db)
        }
    }

    func saveNote(_ note: TicketNote) async throws {
        try await dbManager.write { db in
            try note.save(db)
        }
    }

    func deleteNote(id: UUID) async throws {
        try await dbManager.write { db in
            _ = try TicketNote.deleteOne(db, key: id)
        }
    }

    // MARK: - Linked Threads

    func fetchLinkedThreads(ticketId: UUID) async throws -> [TicketLinkedThreadSummary] {
        try await dbManager.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT
                        l.*,
                        t.accountId AS t_accountId,
                        t.normalizedSubject AS t_normalizedSubject,
                        t.displaySubject AS t_displaySubject,
                        t.lastMessageAt AS t_lastMessageAt,
                        t.snippet AS t_snippet,
                        t.messageCount AS t_messageCount,
                        t.unreadCount AS t_unreadCount,
                        t.hasAttachments AS t_hasAttachments,
                        t.participantSummary AS t_participantSummary,
                        t.suppressAutoTicket AS t_suppressAutoTicket,
                        a.displayName AS accountDisplayName
                    FROM ticket_linked_threads l
                    JOIN threads t ON t.id = l.threadId
                    JOIN accounts a ON a.id = t.accountId
                    WHERE l.ticketId = ?
                    ORDER BY l.createdAt ASC
                    """,
                arguments: [ticketId]
            )
            return rows.map { row in
                let link = TicketLinkedThread(
                    id: row["id"],
                    ticketId: row["ticketId"],
                    threadId: row["threadId"],
                    label: row["label"],
                    createdAt: row["createdAt"]
                )
                let thread = EmailThread(
                    id: row["threadId"],
                    accountId: row["t_accountId"],
                    normalizedSubject: row["t_normalizedSubject"],
                    displaySubject: row["t_displaySubject"],
                    lastMessageAt: row["t_lastMessageAt"],
                    snippet: row["t_snippet"],
                    messageCount: row["t_messageCount"],
                    unreadCount: row["t_unreadCount"],
                    hasAttachments: (row["t_hasAttachments"] as Int) != 0,
                    participantSummary: row["t_participantSummary"],
                    suppressAutoTicket: (row["t_suppressAutoTicket"] as Int) != 0
                )
                let accName: String = row["accountDisplayName"]
                return TicketLinkedThreadSummary(link: link, thread: thread, accountDisplayName: accName)
            }
        }
    }

    func fetchTicketsLinkedTo(threadId: UUID) async throws -> [(ticket: Ticket, linkLabel: String)] {
        try await dbManager.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT tk.*, l.label AS linkLabel
                    FROM ticket_linked_threads l
                    JOIN tickets tk ON tk.id = l.ticketId
                    WHERE l.threadId = ?
                    ORDER BY l.createdAt ASC
                    """,
                arguments: [threadId]
            )
            return try rows.map { row in
                let ticket = try Ticket(row: row)
                let label: String = row["linkLabel"]
                return (ticket: ticket, linkLabel: label)
            }
        }
    }

    func linkThread(ticketId: UUID, threadId: UUID, label: String) async throws -> TicketLinkedThread {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = trimmedLabel.isEmpty ? "Linked" : trimmedLabel
        return try await dbManager.write { db in
            if var existing = try TicketLinkedThread
                .filter(Column("ticketId") == ticketId && Column("threadId") == threadId)
                .fetchOne(db) {
                existing.label = finalLabel
                try existing.save(db)
                return existing
            }
            let created = TicketLinkedThread(ticketId: ticketId, threadId: threadId, label: finalLabel)
            try created.insert(db)
            return created
        }
    }

    func updateLinkedThreadLabel(linkId: UUID, label: String) async throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await dbManager.write { db in
            if var existing = try TicketLinkedThread.fetchOne(db, key: linkId) {
                existing.label = trimmed
                try existing.save(db)
            }
        }
    }

    func unlinkThread(linkId: UUID) async throws {
        try await dbManager.write { db in
            _ = try TicketLinkedThread.deleteOne(db, key: linkId)
        }
    }
}
