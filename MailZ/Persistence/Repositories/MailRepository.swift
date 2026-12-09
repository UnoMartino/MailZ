import Foundation
import GRDB

nonisolated struct LinkedTicketRef: Codable, Hashable, Sendable, Identifiable {
    var id: UUID { ticket.id }
    var ticket: Ticket
    var label: String
}

nonisolated struct ThreadListItem: Codable, Hashable, Sendable, Identifiable {
    var id: UUID { thread.id }
    var thread: EmailThread
    var ticket: Ticket?
    var linkedTickets: [LinkedTicketRef] = []
    var accountDisplayName: String
    var accountEmail: String
    var isFlagged: Bool
    var labels: [MailLabel]
}

nonisolated struct ThreadAttachmentEntry: Identifiable, Hashable, Sendable {
    var id: UUID { attachment.id }
    var attachment: Attachment
    var message: EmailMessage
}

nonisolated final class MailRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchThreadListItems(
        folderId: UUID? = nil,
        accountId: UUID? = nil,
        labelId: UUID? = nil,
        unifiedInboxOnly: Bool = false,
        flaggedOnly: Bool = false,
        excludeTrash: Bool = false,
        searchQuery: String = "",
        filterSpec: ConversationFilterSpec? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) async throws -> [ThreadListItem] {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, limit)
        let safeOffset = max(0, offset)

        return try await dbManager.read { db in
            var sql = """
                SELECT
                    t.*,
                    a.displayName AS accountDisplayName,
                    a.emailAddress AS accountEmail,
                    EXISTS(
                        SELECT 1 FROM messages mf
                        WHERE mf.threadId = t.id AND mf.isFlagged = 1 AND mf.isDeduplicatedEcho = 0
                    ) AS isFlagged
                FROM threads t
                JOIN accounts a ON a.id = t.accountId
                """

            var whereConditions: [String] = []
            var arguments: [any DatabaseValueConvertible] = []

            var existsJoins: [String] = []
            var existsConditions: [String] = [
                "m.threadId = t.id",
                "m.isDeduplicatedEcho = 0"
            ]
            var existsArgs: [any DatabaseValueConvertible] = []

            if !trimmedQuery.isEmpty {
                let ftsQuery = Self.buildFTSQuery(trimmedQuery)
                if !ftsQuery.isEmpty {
                    existsConditions.append("""
                        (m.rowid IN (SELECT rowid FROM messages_fts WHERE messages_fts MATCH ?)
                         OR EXISTS (
                             SELECT 1 FROM attachments att
                             JOIN attachments_fts afts ON afts.rowid = att.rowid
                             WHERE att.messageId = m.id AND attachments_fts MATCH ?
                         ))
                        """)
                    existsArgs.append(ftsQuery)
                    existsArgs.append(ftsQuery)
                } else {
                    let pattern = "%\(trimmedQuery)%"
                    existsConditions.append("(m.subject LIKE ? OR m.bodyPlain LIKE ? OR m.fromEmail LIKE ? OR EXISTS (SELECT 1 FROM attachments att WHERE att.messageId = m.id AND (att.filename LIKE ? OR att.extractedText LIKE ?)))")
                    existsArgs.append(contentsOf: [pattern, pattern, pattern, pattern, pattern])
                }
            }

            if let folderId {
                existsConditions.append("m.folderId = ?")
                existsArgs.append(folderId)
            } else if unifiedInboxOnly {
                existsJoins.append("JOIN folders f ON f.id = m.folderId")
                existsConditions.append("f.role = ?")
                existsArgs.append(FolderRole.inbox.rawValue)
            } else if excludeTrash {
                existsJoins.append("JOIN folders f ON f.id = m.folderId")
                existsConditions.append("f.role != ?")
                existsArgs.append(FolderRole.trash.rawValue)
            }

            if flaggedOnly {
                existsConditions.append("m.isFlagged = 1")
            }

            let existsClause = "EXISTS (SELECT 1 FROM messages m "
                + existsJoins.joined(separator: " ")
                + " WHERE "
                + existsConditions.joined(separator: " AND ")
                + ")"
            whereConditions.append(existsClause)
            arguments.append(contentsOf: existsArgs)

            if let labelId {
                whereConditions.append("EXISTS (SELECT 1 FROM thread_labels tl WHERE tl.threadId = t.id AND tl.labelId = ?)")
                arguments.append(labelId)
            }

            if let accountId {
                whereConditions.append("t.accountId = ?")
                arguments.append(accountId)
            }

            if let filterSpec, let filterPred = Self.sqlFilterPredicate(for: filterSpec, threadAlias: "t") {
                whereConditions.append(filterPred.sql)
                arguments.append(contentsOf: filterPred.arguments)
            }

            let orderClause = Self.sqlOrderClause(
                sortField: filterSpec?.sortField ?? .date,
                ascending: filterSpec?.sortAscending ?? false,
                threadAlias: "t",
                ticketAlias: nil
            )

            sql += " WHERE " + whereConditions.joined(separator: " AND ")
            sql += " ORDER BY \(orderClause) LIMIT ? OFFSET ?"
            arguments.append(safeLimit)
            arguments.append(safeOffset)

            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            guard !rows.isEmpty else { return [] }

            var threads: [EmailThread] = []
            threads.reserveCapacity(rows.count)
            for row in rows {
                threads.append(try EmailThread(row: row))
            }

            let threadIds = threads.map(\.id)
            let ticketsByThread = try Self.fetchTicketsMap(db: db, threadIds: threadIds)
            let linkedTicketsByThread = try Self.fetchLinkedTicketsMap(db: db, threadIds: threadIds)
            let labelsByThread = try Self.fetchLabelsMap(db: db, threadIds: threadIds)

            var items: [ThreadListItem] = []
            items.reserveCapacity(rows.count)
            for (index, row) in rows.enumerated() {
                let thread = threads[index]
                let accountDisplayName: String = row["accountDisplayName"]
                let accountEmail: String = row["accountEmail"]
                let isFlaggedInt: Int = row["isFlagged"]
                items.append(ThreadListItem(
                    thread: thread,
                    ticket: ticketsByThread[thread.id],
                    linkedTickets: linkedTicketsByThread[thread.id] ?? [],
                    accountDisplayName: accountDisplayName,
                    accountEmail: accountEmail,
                    isFlagged: isFlaggedInt != 0,
                    labels: labelsByThread[thread.id] ?? []
                ))
            }
            return items
        }
    }

    func countThreads(matching filterSpec: ConversationFilterSpec) async throws -> Int {
        try await dbManager.read { db in
            var whereConditions: [String] = [
                """
                EXISTS (SELECT 1 FROM messages m JOIN folders f ON f.id = m.folderId
                WHERE m.threadId = t.id AND m.isDeduplicatedEcho = 0 AND f.role != ?)
                """
            ]
            var arguments: [any DatabaseValueConvertible] = [FolderRole.trash.rawValue]
            if let filterPred = Self.sqlFilterPredicate(for: filterSpec, threadAlias: "t") {
                whereConditions.append(filterPred.sql)
                arguments.append(contentsOf: filterPred.arguments)
            }
            let sql = "SELECT COUNT(*) FROM threads t WHERE " + whereConditions.joined(separator: " AND ")
            return try Int.fetchOne(db, sql: sql, arguments: StatementArguments(arguments)) ?? 0
        }
    }

    nonisolated static func sqlOrderClause(
        sortField: ConversationSortField,
        ascending: Bool,
        threadAlias: String = "t",
        ticketAlias: String? = nil
    ) -> String {
        let dir = ascending ? "ASC" : "DESC"
        switch sortField {
        case .date:
            return "\(threadAlias).lastMessageAt \(dir)"
        case .sender:
            return "LOWER(\(threadAlias).participantSummary) \(dir), \(threadAlias).lastMessageAt DESC"
        case .subject:
            return "LOWER(\(threadAlias).displaySubject) \(dir), \(threadAlias).lastMessageAt DESC"
        case .unread:
            return "(CASE WHEN \(threadAlias).unreadCount > 0 THEN 1 ELSE 0 END) \(dir), \(threadAlias).lastMessageAt DESC"
        case .attachments:
            return "(CASE WHEN EXISTS (SELECT 1 FROM attachments att JOIN messages am ON am.id = att.messageId WHERE am.threadId = \(threadAlias).id AND am.isDeduplicatedEcho = 0 AND att.isInline = 0) THEN 1 ELSE 0 END) \(dir), \(threadAlias).lastMessageAt DESC"
        case .priority:
            if let ticketAlias {
                return "CASE \(ticketAlias).priority WHEN 'urgent' THEN 4 WHEN 'high' THEN 3 WHEN 'normal' THEN 2 WHEN 'low' THEN 1 ELSE 0 END \(dir), \(threadAlias).lastMessageAt DESC"
            }
            return "COALESCE((SELECT CASE ptk.priority WHEN 'urgent' THEN 4 WHEN 'high' THEN 3 WHEN 'normal' THEN 2 WHEN 'low' THEN 1 ELSE 0 END FROM tickets ptk WHERE ptk.threadId = \(threadAlias).id LIMIT 1), 0) \(dir), \(threadAlias).lastMessageAt DESC"
        }
    }

    nonisolated static func sqlFilterPredicate(
        for spec: ConversationFilterSpec,
        threadAlias: String = "t"
    ) -> (sql: String, arguments: [any DatabaseValueConvertible])? {
        let active = spec.effectiveConditions
        guard !active.isEmpty else { return nil }

        var fragments: [String] = []
        var args: [any DatabaseValueConvertible] = []

        func textMatchClause(
            expr: String,
            op: FilterConditionOperator,
            needleLower: String
        ) -> (sql: String, arg: String) {
            switch op {
            case .equals, .notEquals:
                return ("LOWER(\(expr)) = ?", needleLower)
            case .startsWith:
                return ("LOWER(\(expr)) LIKE ?", "\(needleLower)%")
            case .endsWith:
                return ("LOWER(\(expr)) LIKE ?", "%\(needleLower)")
            default:
                return ("LOWER(\(expr)) LIKE ?", "%\(needleLower)%")
            }
        }

        for cond in active {
            switch cond.field {
            case .sender, .recipient, .subject, .body, .anyText:
                let needle = cond.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !needle.isEmpty else { continue }
                let isNegated = (cond.matchOperator == .notContains || cond.matchOperator == .notEquals)
                let prefix = isNegated ? "NOT " : ""

                switch cond.field {
                case .sender:
                    let e1 = textMatchClause(expr: "fm.fromEmail", op: cond.matchOperator, needleLower: needle)
                    let e2 = textMatchClause(expr: "COALESCE(fm.fromName, '')", op: cond.matchOperator, needleLower: needle)
                    fragments.append("\(prefix)EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND (\(e1.sql) OR \(e2.sql)))")
                    args.append(contentsOf: [e1.arg, e2.arg])

                case .recipient:
                    let e1 = textMatchClause(expr: "fm.toJson", op: cond.matchOperator, needleLower: needle)
                    let e2 = textMatchClause(expr: "fm.ccJson", op: cond.matchOperator, needleLower: needle)
                    fragments.append("\(prefix)EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND (\(e1.sql) OR \(e2.sql)))")
                    args.append(contentsOf: [e1.arg, e2.arg])

                case .subject:
                    let e1 = textMatchClause(expr: "\(threadAlias).displaySubject", op: cond.matchOperator, needleLower: needle)
                    let e2 = textMatchClause(expr: "fm.subject", op: cond.matchOperator, needleLower: needle)
                    if isNegated {
                        fragments.append("NOT (\(e1.sql) OR EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND \(e2.sql)))")
                    } else {
                        fragments.append("(\(e1.sql) OR EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND \(e2.sql)))")
                    }
                    args.append(contentsOf: [e1.arg, e2.arg])

                case .body:
                    let e1 = textMatchClause(expr: "fm.bodyPlain", op: cond.matchOperator, needleLower: needle)
                    let e2 = textMatchClause(expr: "COALESCE(fm.bodyHTML, '')", op: cond.matchOperator, needleLower: needle)
                    fragments.append("\(prefix)EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND (\(e1.sql) OR \(e2.sql)))")
                    args.append(contentsOf: [e1.arg, e2.arg])

                case .anyText:
                    let es = textMatchClause(expr: "\(threadAlias).displaySubject", op: cond.matchOperator, needleLower: needle)
                    let ef = textMatchClause(expr: "fm.fromEmail", op: cond.matchOperator, needleLower: needle)
                    let en = textMatchClause(expr: "COALESCE(fm.fromName, '')", op: cond.matchOperator, needleLower: needle)
                    let et = textMatchClause(expr: "fm.toJson", op: cond.matchOperator, needleLower: needle)
                    let ec = textMatchClause(expr: "fm.ccJson", op: cond.matchOperator, needleLower: needle)
                    let eb = textMatchClause(expr: "fm.bodyPlain", op: cond.matchOperator, needleLower: needle)
                    let eh = textMatchClause(expr: "COALESCE(fm.bodyHTML, '')", op: cond.matchOperator, needleLower: needle)
                    let msgSub = "EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND (\(ef.sql) OR \(en.sql) OR \(et.sql) OR \(ec.sql) OR \(eb.sql) OR \(eh.sql))"
                    if isNegated {
                        fragments.append("NOT (\(es.sql) OR \(msgSub))")
                    } else {
                        fragments.append("(\(es.sql) OR \(msgSub))")
                    }
                    args.append(contentsOf: [es.arg, ef.arg, en.arg, et.arg, ec.arg, eb.arg, eh.arg])

                default:
                    break
                }

            case .date:
                let cal = Calendar.current
                switch cond.matchOperator {
                case .inLastDays:
                    let days = max(0, cond.intValue)
                    let start = cal.date(byAdding: .day, value: -days, to: cal.startOfDay(for: Date())) ?? Date()
                    fragments.append("\(threadAlias).lastMessageAt >= ?")
                    args.append(start)
                case .after:
                    let start = cal.startOfDay(for: cond.dateValue)
                    fragments.append("\(threadAlias).lastMessageAt >= ?")
                    args.append(start)
                case .before:
                    let end = cal.date(byAdding: DateComponents(day: 1, second: -1), to: cal.startOfDay(for: cond.dateValue)) ?? cond.dateValue
                    fragments.append("\(threadAlias).lastMessageAt <= ?")
                    args.append(end)
                case .between:
                    let low = min(cond.dateValue, cond.dateEndValue)
                    let high = max(cond.dateValue, cond.dateEndValue)
                    let start = cal.startOfDay(for: low)
                    let end = cal.date(byAdding: DateComponents(day: 1, second: -1), to: cal.startOfDay(for: high)) ?? high
                    fragments.append("(\(threadAlias).lastMessageAt >= ? AND \(threadAlias).lastMessageAt <= ?)")
                    args.append(contentsOf: [start, end])
                default:
                    break
                }

            case .account:
                let isNeg = (cond.matchOperator == .isNot)
                fragments.append("\(threadAlias).accountId \(isNeg ? "!=" : "=") ?")
                args.append(cond.value)

            case .label:
                let isNeg = (cond.matchOperator == .isNot)
                fragments.append("\(isNeg ? "NOT " : "")EXISTS (SELECT 1 FROM thread_labels tl WHERE tl.threadId = \(threadAlias).id AND tl.labelId = ?)")
                args.append(cond.value)

            case .folderRole:
                let isNeg = (cond.matchOperator == .isNot)
                fragments.append("\(isNeg ? "NOT " : "")EXISTS (SELECT 1 FROM messages fm JOIN folders ff ON ff.id = fm.folderId WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND ff.role = ?)")
                args.append(cond.value)

            case .isUnread:
                let wantTrue = (cond.value != "false")
                fragments.append("\(threadAlias).unreadCount \(wantTrue ? "> 0" : "= 0")")

            case .isFlagged:
                let wantTrue = (cond.value != "false")
                fragments.append("\(wantTrue ? "" : "NOT ")EXISTS (SELECT 1 FROM messages fm WHERE fm.threadId = \(threadAlias).id AND fm.isFlagged = 1 AND fm.isDeduplicatedEcho = 0)")

            case .hasAttachments:
                let wantTrue = (cond.value != "false")
                fragments.append("\(wantTrue ? "" : "NOT ")EXISTS (SELECT 1 FROM attachments att JOIN messages fm ON fm.id = att.messageId WHERE fm.threadId = \(threadAlias).id AND fm.isDeduplicatedEcho = 0 AND att.isInline = 0)")

            case .hasTicket:
                let wantTrue = (cond.value != "false")
                fragments.append("\(wantTrue ? "" : "NOT ")EXISTS (SELECT 1 FROM tickets ftk WHERE ftk.threadId = \(threadAlias).id)")

            case .ticketStatus:
                let isNeg = (cond.matchOperator == .isNot)
                fragments.append("\(isNeg ? "NOT " : "")EXISTS (SELECT 1 FROM tickets ftk WHERE ftk.threadId = \(threadAlias).id AND ftk.status = ?)")
                args.append(cond.value)

            case .ticketPriority:
                let isNeg = (cond.matchOperator == .isNot)
                fragments.append("\(isNeg ? "NOT " : "")EXISTS (SELECT 1 FROM tickets ftk WHERE ftk.threadId = \(threadAlias).id AND ftk.priority = ?)")
                args.append(cond.value)

            case .ticketSerialNumber, .ticketPartNumber, .ticketCustomer, .ticketRMANumber:
                let col: String
                switch cond.field {
                case .ticketSerialNumber: col = "COALESCE(ftk.serialNumber, '')"
                case .ticketPartNumber: col = "COALESCE(ftk.partNumber, '')"
                case .ticketRMANumber: col = "COALESCE(ftk.rmaNumber, '')"
                default: col = "COALESCE(ftk.customerName, '')"
                }
                let needle = cond.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isNegOp = cond.matchOperator == .notContains || cond.matchOperator == .notEquals
                let clause = textMatchClause(expr: col, op: cond.matchOperator, needleLower: needle)
                if isNegOp {
                    fragments.append("(NOT EXISTS (SELECT 1 FROM tickets ftk WHERE ftk.threadId = \(threadAlias).id) OR EXISTS (SELECT 1 FROM tickets ftk WHERE ftk.threadId = \(threadAlias).id AND \(clause.sql)))")
                } else {
                    fragments.append("EXISTS (SELECT 1 FROM tickets ftk WHERE ftk.threadId = \(threadAlias).id AND \(clause.sql))")
                }
                args.append(clause.arg)
            }
        }

        guard !fragments.isEmpty else { return nil }
        let joiner = spec.matchMode == .all ? " AND " : " OR "
        return ("(" + fragments.joined(separator: joiner) + ")", args)
    }

    func fetchAllThreadsForPicker(
        excludingThreadId: UUID? = nil,
        searchQuery: String = "",
        limit: Int = 60
    ) async throws -> [ThreadListItem] {
        let fetchLimit = excludingThreadId == nil ? limit : limit + 1
        let items = try await fetchThreadListItems(searchQuery: searchQuery, limit: fetchLimit, offset: 0)
        if let excludingThreadId {
            return Array(items.filter { $0.thread.id != excludingThreadId }.prefix(limit))
        }
        return Array(items.prefix(limit))
    }

    func fetchThreads(forContactEmail email: String) async throws -> [EmailThread] {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return [] }
        let pattern = "%\(normalized)%"
        return try await dbManager.read { db in
            try EmailThread.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT t.* FROM threads t
                    JOIN messages m ON m.threadId = t.id
                    WHERE LOWER(m.fromEmail) = ? OR LOWER(m.toJson) LIKE ? OR LOWER(m.ccJson) LIKE ?
                    ORDER BY t.lastMessageAt DESC
                    LIMIT 25
                    """,
                arguments: [normalized, pattern, pattern]
            )
        }
    }

    func fetchThread(id: UUID) async throws -> EmailThread? {
        try await dbManager.read { db in
            try EmailThread.fetchOne(db, key: id)
        }
    }

    func setSuppressAutoTicket(threadId: UUID, suppress: Bool) async throws {
        try await dbManager.write { db in
            try db.execute(
                sql: "UPDATE threads SET suppressAutoTicket = ? WHERE id = ?",
                arguments: [suppress, threadId]
            )
        }
    }

    func fetchMessages(threadId: UUID, includeDeduplicatedEcho: Bool = false) async throws -> [EmailMessage] {
        try await dbManager.read { db in
            var request = EmailMessage
                .filter(Column("threadId") == threadId)
                .order(Column("date").asc)
            if !includeDeduplicatedEcho {
                request = request.filter(Column("isDeduplicatedEcho") == false)
            }
            return try request.fetchAll(db)
        }
    }

    func fetchMessagesForRuleScan() async throws -> [EmailMessage] {
        try await dbManager.read { db in
            try EmailMessage.fetchAll(
                db,
                sql: """
                    SELECT m.* FROM messages m
                    JOIN folders f ON f.id = m.folderId
                    WHERE m.isDraft = 0
                      AND m.isDeduplicatedEcho = 0
                      AND f.role != ?
                    ORDER BY m.date ASC
                    """,
                arguments: [FolderRole.trash.rawValue]
            )
        }
    }

    func fetchMessage(id: UUID) async throws -> EmailMessage? {
        try await dbManager.read { db in
            try EmailMessage.fetchOne(db, key: id)
        }
    }

    func findMessage(accountId: UUID? = nil, rfcMessageId: String) async throws -> EmailMessage? {
        guard let normalized = EmailMessage.normalizeMessageId(rfcMessageId) else { return nil }
        return try await dbManager.read { db in
            var request = EmailMessage.filter(Column("rfcMessageId") == normalized)
            if let accountId {
                request = request.filter(Column("accountId") == accountId)
            }
            return try request.fetchOne(db)
        }
    }

    func findMessage(byAnyRfcMessageId ids: [String], accountId: UUID? = nil) async throws -> EmailMessage? {
        let normalizedIds = ids.compactMap(EmailMessage.normalizeMessageId)
        guard !normalizedIds.isEmpty else { return nil }
        return try await dbManager.read { db in
            var request = EmailMessage.filter(normalizedIds.contains(Column("rfcMessageId")))
            if let accountId {
                request = request.filter(Column("accountId") == accountId)
            }
            return try request.order(Column("date").desc).fetchOne(db)
        }
    }

    func findThreadByNormalizedSubject(_ normalizedSubject: String, accountId: UUID) async throws -> EmailThread? {
        let trimmed = normalizedSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try await dbManager.read { db in
            try EmailThread
                .filter(Column("accountId") == accountId && Column("normalizedSubject") == trimmed)
                .order(Column("lastMessageAt").desc)
                .fetchOne(db)
        }
    }

    func fetchLatestMessageMeta(threadId: UUID) async throws -> (date: Date, isOutgoing: Bool)? {
        try await dbManager.read { db in
            let sql = """
                SELECT date, isOutgoing
                FROM messages
                WHERE threadId = ? AND isDeduplicatedEcho = 0
                ORDER BY date DESC
                LIMIT 1
                """
            guard let row = try Row.fetchOne(db, sql: sql, arguments: [threadId]) else {
                return nil
            }
            let date: Date = row["date"]
            let isOutgoing: Bool = row["isOutgoing"]
            return (date, isOutgoing)
        }
    }

    func fetchAttachments(messageId: UUID) async throws -> [Attachment] {
        try await dbManager.read { db in
            try Attachment
                .filter(Column("messageId") == messageId)
                .order(Column("isInline").asc, Column("filename").asc)
                .fetchAll(db)
        }
    }

    func fetchAttachmentsMap(messageIds: [UUID]) async throws -> [UUID: [Attachment]] {
        guard !messageIds.isEmpty else { return [:] }
        return try await dbManager.read { db in
            let all = try Attachment
                .filter(messageIds.contains(Column("messageId")))
                .order(Column("isInline").asc, Column("filename").asc)
                .fetchAll(db)
            return Dictionary(grouping: all, by: \.messageId)
        }
    }

    /// Returns all attachments in a thread ordered newest message on top, oldest message at the bottom.
    func fetchAllAttachmentsForThread(threadId: UUID) async throws -> [ThreadAttachmentEntry] {
        try await dbManager.read { db in
            let messages = try EmailMessage
                .filter(Column("threadId") == threadId && Column("isDeduplicatedEcho") == false)
                .order(Column("date").desc)
                .fetchAll(db)
            let messageMap = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
            let messageIds = messages.map(\.id)
            guard !messageIds.isEmpty else { return [] }

            let attachments = try Attachment
                .filter(messageIds.contains(Column("messageId")))
                .fetchAll(db)

            let sorted = attachments.compactMap { att -> ThreadAttachmentEntry? in
                guard let msg = messageMap[att.messageId] else { return nil }
                return ThreadAttachmentEntry(attachment: att, message: msg)
            }.sorted { lhs, rhs in
                if lhs.message.date != rhs.message.date {
                    return lhs.message.date > rhs.message.date
                }
                return lhs.attachment.filename.localizedCaseInsensitiveCompare(rhs.attachment.filename) == .orderedAscending
            }
            return sorted
        }
    }

    func updateAttachment(_ attachment: Attachment) async throws {
        try await dbManager.write { db in
            try attachment.save(db)
        }
    }

    func saveThreadAndMessage(
        thread: EmailThread,
        message: EmailMessage,
        attachments: [Attachment]
    ) async throws {
        try await dbManager.write { db in
            try thread.save(db)
            try message.save(db)
            for attachment in attachments {
                try attachment.save(db)
            }
            try Self.recalculateThreadStats(db: db, threadId: thread.id)
            try Self.recalculateFolderUnread(db: db, folderId: message.folderId)
        }
    }

    func applyRuleMutations(
        messageId: UUID,
        threadId: UUID,
        targetFolderId: UUID?,
        markRead: Bool
    ) async throws {
        try await dbManager.write { db in
            guard var msg = try EmailMessage.fetchOne(db, key: messageId) else { return }
            let oldFolderId = msg.folderId
            if let targetFolderId {
                msg.folderId = targetFolderId
            }
            if markRead {
                msg.isRead = true
            }
            try msg.update(db)
            try Self.recalculateThreadStats(db: db, threadId: threadId)
            try Self.recalculateFolderUnread(db: db, folderId: oldFolderId)
            if let targetFolderId, targetFolderId != oldFolderId {
                try Self.recalculateFolderUnread(db: db, folderId: targetFolderId)
            }
        }
    }

    func markMessageEchoMetadata(
        existingMessageId: UUID,
        remoteUID: Int64?,
        pop3UIDL: String?
    ) async throws {
        try await dbManager.write { db in
            if remoteUID != nil {
                try db.execute(
                    sql: "UPDATE messages SET remoteUID = COALESCE(remoteUID, ?) WHERE id = ?",
                    arguments: [remoteUID, existingMessageId]
                )
            }
            if pop3UIDL != nil {
                try db.execute(
                    sql: "UPDATE messages SET pop3UIDL = COALESCE(pop3UIDL, ?) WHERE id = ?",
                    arguments: [pop3UIDL, existingMessageId]
                )
            }
        }
    }

    func setThreadRead(threadId: UUID, isRead: Bool) async throws {
        try await dbManager.write { db in
            let affectedFolders = try UUID.fetchAll(
                db,
                sql: "SELECT DISTINCT folderId FROM messages WHERE threadId = ?",
                arguments: [threadId]
            )
            try db.execute(
                sql: "UPDATE messages SET isRead = ? WHERE threadId = ?",
                arguments: [isRead, threadId]
            )
            try Self.recalculateThreadStats(db: db, threadId: threadId)
            for folderId in affectedFolders {
                try Self.recalculateFolderUnread(db: db, folderId: folderId)
            }
        }
    }

    func setThreadsRead(threadIds: [UUID], isRead: Bool) async throws {
        guard !threadIds.isEmpty else { return }
        try await dbManager.write { db in
            var affectedFolders = Set<UUID>()
            let chunkSize = 400
            var idx = 0
            while idx < threadIds.count {
                let end = min(idx + chunkSize, threadIds.count)
                let chunk = Array(threadIds[idx..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let folders = try UUID.fetchAll(
                    db,
                    sql: "SELECT DISTINCT folderId FROM messages WHERE threadId IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                affectedFolders.formUnion(folders)

                try db.execute(
                    sql: "UPDATE messages SET isRead = ? WHERE threadId IN (\(placeholders))",
                    arguments: StatementArguments([isRead] + chunk.map { $0 as any DatabaseValueConvertible })
                )
                try db.execute(
                    sql: """
                        UPDATE threads
                        SET unreadCount = (
                            SELECT COUNT(*) FROM messages m
                            WHERE m.threadId = threads.id AND m.isRead = 0 AND m.isDeduplicatedEcho = 0
                        )
                        WHERE id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(chunk)
                )
                idx = end
            }
            for folderId in affectedFolders {
                try Self.recalculateFolderUnread(db: db, folderId: folderId)
            }
        }
    }

    func markAllRead(accountId: UUID) async throws -> (updatedCount: Int, affectedThreadIds: [UUID]) {
        try await dbManager.write { db in
            let unreadCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM messages WHERE accountId = ? AND isRead = 0 AND isDeduplicatedEcho = 0",
                arguments: [accountId]
            ) ?? 0
            let affectedThreads = try UUID.fetchAll(
                db,
                sql: "SELECT DISTINCT threadId FROM messages WHERE accountId = ? AND isRead = 0 AND isDeduplicatedEcho = 0",
                arguments: [accountId]
            )
            try db.execute(
                sql: "UPDATE messages SET isRead = 1 WHERE accountId = ? AND isRead = 0",
                arguments: [accountId]
            )
            try db.execute(
                sql: "UPDATE threads SET unreadCount = 0 WHERE accountId = ? AND unreadCount != 0",
                arguments: [accountId]
            )
            try db.execute(
                sql: "UPDATE folders SET unreadCount = 0 WHERE accountId = ? AND unreadCount != 0",
                arguments: [accountId]
            )
            return (unreadCount, affectedThreads)
        }
    }

    func markAllRead(folderId: UUID) async throws -> (updatedCount: Int, affectedThreadIds: [UUID]) {
        try await dbManager.write { db in
            let unreadCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM messages WHERE folderId = ? AND isRead = 0 AND isDeduplicatedEcho = 0",
                arguments: [folderId]
            ) ?? 0
            let affectedThreads = try UUID.fetchAll(
                db,
                sql: "SELECT DISTINCT threadId FROM messages WHERE folderId = ? AND isRead = 0",
                arguments: [folderId]
            )
            try db.execute(
                sql: "UPDATE messages SET isRead = 1 WHERE folderId = ? AND isRead = 0",
                arguments: [folderId]
            )
            let chunkSize = 400
            var idx = 0
            while idx < affectedThreads.count {
                let end = min(idx + chunkSize, affectedThreads.count)
                let chunk = Array(affectedThreads[idx..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                try db.execute(
                    sql: """
                        UPDATE threads
                        SET unreadCount = (
                            SELECT COUNT(*) FROM messages m
                            WHERE m.threadId = threads.id AND m.isRead = 0 AND m.isDeduplicatedEcho = 0
                        )
                        WHERE id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(chunk)
                )
                idx = end
            }
            try db.execute(
                sql: "UPDATE folders SET unreadCount = 0 WHERE id = ?",
                arguments: [folderId]
            )
            return (unreadCount, affectedThreads)
        }
    }

    func setThreadsFlagged(threadIds: [UUID], isFlagged: Bool) async throws {
        guard !threadIds.isEmpty else { return }
        try await dbManager.write { db in
            let chunkSize = 400
            var idx = 0
            while idx < threadIds.count {
                let end = min(idx + chunkSize, threadIds.count)
                let chunk = Array(threadIds[idx..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                try db.execute(
                    sql: "UPDATE messages SET isFlagged = ? WHERE threadId IN (\(placeholders))",
                    arguments: StatementArguments([isFlagged] + chunk.map { $0 as any DatabaseValueConvertible })
                )
                idx = end
            }
        }
    }

    func deleteThreads(threadIds: [UUID]) async throws {
        guard !threadIds.isEmpty else { return }
        try await dbManager.write { db in
            var affectedFolders = Set<UUID>()
            let chunkSize = 400
            var idx = 0
            while idx < threadIds.count {
                let end = min(idx + chunkSize, threadIds.count)
                let chunk = Array(threadIds[idx..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let folders = try UUID.fetchAll(
                    db,
                    sql: "SELECT DISTINCT folderId FROM messages WHERE threadId IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                affectedFolders.formUnion(folders)
                try db.execute(
                    sql: "DELETE FROM threads WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                idx = end
            }
            for folderId in affectedFolders {
                try Self.recalculateFolderUnread(db: db, folderId: folderId)
            }
        }
    }

    func toggleThreadFlag(threadId: UUID) async throws {
        try await dbManager.write { db in
            let currentlyFlagged = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS(SELECT 1 FROM messages WHERE threadId = ? AND isFlagged = 1)",
                arguments: [threadId]
            ) ?? false
            try db.execute(
                sql: "UPDATE messages SET isFlagged = ? WHERE threadId = ?",
                arguments: [!currentlyFlagged, threadId]
            )
        }
    }

    func deleteThread(threadId: UUID) async throws {
        try await dbManager.write { db in
            let affectedFolders = try UUID.fetchAll(
                db,
                sql: "SELECT DISTINCT folderId FROM messages WHERE threadId = ?",
                arguments: [threadId]
            )
            _ = try EmailThread.deleteOne(db, key: threadId)
            for folderId in affectedFolders {
                try Self.recalculateFolderUnread(db: db, folderId: folderId)
            }
        }
    }

    func fetchUnifiedInboxUnreadCount() async throws -> Int {
        try await dbManager.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM messages m
                    JOIN folders f ON f.id = m.folderId
                    WHERE f.role = ? AND m.isRead = 0 AND m.isDeduplicatedEcho = 0
                    """,
                arguments: [FolderRole.inbox.rawValue]
            ) ?? 0
        }
    }

    func fetchFlaggedThreadCount() async throws -> Int {
        try await dbManager.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(DISTINCT threadId) FROM messages
                    WHERE isFlagged = 1 AND isDeduplicatedEcho = 0
                    """
            ) ?? 0
        }
    }

    func performWrite(_ block: @Sendable (Database) throws -> Void) async throws {
        try await dbManager.write(block)
    }

    static func fetchLabelsForThread(db: Database, threadId: UUID) throws -> [MailLabel] {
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

    static func fetchLabelsMap(db: Database, threadIds: [UUID]) throws -> [UUID: [MailLabel]] {
        guard !threadIds.isEmpty else { return [:] }
        var result: [UUID: [MailLabel]] = [:]
        let chunkSize = 400
        var idx = 0
        while idx < threadIds.count {
            let end = min(idx + chunkSize, threadIds.count)
            let chunk = Array(threadIds[idx..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT tl.threadId AS linkThreadId, l.*
                    FROM labels l
                    JOIN thread_labels tl ON tl.labelId = l.id
                    WHERE tl.threadId IN (\(placeholders))
                    ORDER BY l.sortOrder ASC, l.name ASC
                    """,
                arguments: StatementArguments(chunk)
            )
            for row in rows {
                let tid: UUID = row["linkThreadId"]
                let label = try MailLabel(row: row)
                result[tid, default: []].append(label)
            }
            idx = end
        }
        return result
    }

    static func fetchTicketsMap(db: Database, threadIds: [UUID]) throws -> [UUID: Ticket] {
        guard !threadIds.isEmpty else { return [:] }
        var result: [UUID: Ticket] = [:]
        let chunkSize = 400
        var idx = 0
        while idx < threadIds.count {
            let end = min(idx + chunkSize, threadIds.count)
            let chunk = Array(threadIds[idx..<end])
            let tickets = try Ticket.filter(chunk.contains(Column("threadId"))).fetchAll(db)
            for ticket in tickets where result[ticket.threadId] == nil {
                result[ticket.threadId] = ticket
            }
            idx = end
        }
        return result
    }

    static func fetchLinkedTicketsMap(db: Database, threadIds: [UUID]) throws -> [UUID: [LinkedTicketRef]] {
        guard !threadIds.isEmpty else { return [:] }
        var result: [UUID: [LinkedTicketRef]] = [:]
        let chunkSize = 400
        var idx = 0
        while idx < threadIds.count {
            let end = min(idx + chunkSize, threadIds.count)
            let chunk = Array(threadIds[idx..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let sql = """
                SELECT tlt.threadId AS linkedThreadId, tlt.label AS linkLabel, tk.*
                FROM ticket_linked_threads tlt
                JOIN tickets tk ON tk.id = tlt.ticketId
                WHERE tlt.threadId IN (\(placeholders))
                ORDER BY tlt.createdAt ASC
                """
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(chunk))
            for row in rows {
                guard let linkedThreadId = UUID.fromDatabaseValue(row["linkedThreadId"]),
                      let linkLabel: String = row["linkLabel"] else {
                    continue
                }
                let ticket = try Ticket(row: row)
                result[linkedThreadId, default: []].append(LinkedTicketRef(ticket: ticket, label: linkLabel))
            }
            idx = end
        }
        return result
    }

    static func recalculateThreadStats(db: Database, threadId: UUID) throws {
        guard var thread = try EmailThread.fetchOne(db, key: threadId) else { return }
        let msgs = try EmailMessage
            .filter(Column("threadId") == threadId && Column("isDeduplicatedEcho") == false)
            .order(Column("date").asc)
            .fetchAll(db)
        guard !msgs.isEmpty else { return }

        thread.messageCount = msgs.count
        thread.unreadCount = msgs.filter { !$0.isRead }.count
        if let latest = msgs.last {
            thread.lastMessageAt = latest.date
            thread.snippet = latest.snippet
        }
        let messageIds = msgs.map(\.id)
        let attachmentCount = try Attachment
            .filter(messageIds.contains(Column("messageId")) && Column("isInline") == false)
            .fetchCount(db)
        thread.hasAttachments = attachmentCount > 0

        var seenParticipants: [String] = []
        var seenSet = Set<String>()
        for m in msgs {
            let display = m.fromAddress.displayNameOrEmail
            if seenSet.insert(display.lowercased()).inserted {
                seenParticipants.append(display)
            }
        }
        thread.participantSummary = seenParticipants.prefix(3).joined(separator: ", ")
        try thread.update(db)
    }

    static func recalculateFolderUnread(db: Database, folderId: UUID) throws {
        let count = try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM messages WHERE folderId = ? AND isRead = 0 AND isDeduplicatedEcho = 0",
            arguments: [folderId]
        ) ?? 0
        try db.execute(
            sql: "UPDATE folders SET unreadCount = ? WHERE id = ?",
            arguments: [count, folderId]
        )
    }

    static func buildFTSQuery(_ raw: String) -> String {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return "" }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }
}
