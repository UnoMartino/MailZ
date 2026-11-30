import Foundation
import GRDB

nonisolated final class ThreadMergeSplitService: Sendable {
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository
    private let accountRepository: AccountRepository
    private let ticketWorkflow: TicketWorkflowService

    init(
        mailRepository: MailRepository,
        ticketRepository: TicketRepository,
        accountRepository: AccountRepository,
        ticketWorkflow: TicketWorkflowService
    ) {
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
        self.accountRepository = accountRepository
        self.ticketWorkflow = ticketWorkflow
    }

    func merge(sourceThreadId: UUID, into targetThreadId: UUID, agentName: String) async throws {
        guard sourceThreadId != targetThreadId else { return }

        let sourceTicket = try await ticketRepository.fetchTicket(threadId: sourceThreadId)
        let targetTicket = try await ticketRepository.fetchTicket(threadId: targetThreadId)

        try await mailRepository.performWrite { db in
            let affectedFolders = try UUID.fetchAll(
                db,
                sql: "SELECT DISTINCT folderId FROM messages WHERE threadId IN (?, ?)",
                arguments: [sourceThreadId, targetThreadId]
            )

            try db.execute(
                sql: "UPDATE messages SET threadId = ? WHERE threadId = ?",
                arguments: [targetThreadId, sourceThreadId]
            )

            if let sourceTicket, let targetTicket {
                let sourceLinks = try TicketMessageLink
                    .filter(Column("ticketId") == sourceTicket.id)
                    .fetchAll(db)
                for link in sourceLinks {
                    let exists = try TicketMessageLink
                        .filter(Column("ticketId") == targetTicket.id && Column("messageId") == link.messageId)
                        .fetchOne(db)
                    if exists == nil {
                        try TicketMessageLink(
                            ticketId: targetTicket.id,
                            messageId: link.messageId,
                            matchedBy: link.matchedBy,
                            createdAt: link.createdAt
                        ).insert(db)
                    }
                }

                try db.execute(
                    sql: "UPDATE ticket_notes SET ticketId = ? WHERE ticketId = ?",
                    arguments: [targetTicket.id, sourceTicket.id]
                )

                let mergeNote = TicketNote(
                    ticketId: targetTicket.id,
                    authorName: agentName,
                    body: "Merged ticket \(sourceTicket.displayCode) (\(sourceTicket.subject)) into \(targetTicket.displayCode)."
                )
                try mergeNote.insert(db)

                _ = try Ticket.deleteOne(db, key: sourceTicket.id)
                try db.execute(
                    sql: "UPDATE tickets SET updatedAt = ? WHERE id = ?",
                    arguments: [Date(), targetTicket.id]
                )
            } else if let targetTicket {
                let movedMessages = try EmailMessage
                    .filter(Column("threadId") == targetThreadId)
                    .fetchAll(db)
                for msg in movedMessages {
                    let exists = try TicketMessageLink
                        .filter(Column("ticketId") == targetTicket.id && Column("messageId") == msg.id)
                        .fetchOne(db)
                    if exists == nil {
                        try TicketMessageLink(ticketId: targetTicket.id, messageId: msg.id, matchedBy: .manual).insert(db)
                    }
                }
            } else if var sourceOnlyTicket = sourceTicket {
                sourceOnlyTicket.threadId = targetThreadId
                sourceOnlyTicket.updatedAt = Date()
                try sourceOnlyTicket.update(db)
            }

            let sourceLabels = try ThreadLabelLink.filter(Column("threadId") == sourceThreadId).fetchAll(db)
            for labelLink in sourceLabels {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO thread_labels (threadId, labelId) VALUES (?, ?)",
                    arguments: [targetThreadId, labelLink.labelId]
                )
            }

            _ = try EmailThread.deleteOne(db, key: sourceThreadId)
            try MailRepository.recalculateThreadStats(db: db, threadId: targetThreadId)
            for folderId in affectedFolders {
                try MailRepository.recalculateFolderUnread(db: db, folderId: folderId)
            }
        }
    }

    func split(
        messageId: UUID,
        createTicket: Bool,
        settings: AppSettingsData
    ) async throws -> (newThread: EmailThread, newTicket: Ticket?) {
        guard let message = try await mailRepository.fetchMessage(id: messageId) else {
            throw NSError(domain: "MailZ.MergeSplit", code: 404, userInfo: [NSLocalizedDescriptionKey: "Message not found"])
        }
        let originalThreadId = message.threadId
        let remainingCount = try await mailRepository.fetchMessages(threadId: originalThreadId).count
        guard remainingCount > 1 else {
            throw NSError(domain: "MailZ.MergeSplit", code: 400, userInfo: [NSLocalizedDescriptionKey: "Cannot split a single-message thread."])
        }

        let newThread = EmailThread(
            accountId: message.accountId,
            normalizedSubject: SubjectNormalizer.normalize(message.subject, settings: settings),
            displaySubject: SubjectNormalizer.displaySubject(from: message.subject),
            lastMessageAt: message.date,
            snippet: message.snippet
        )

        try await mailRepository.performWrite { db in
            try newThread.insert(db)
            try db.execute(
                sql: "UPDATE messages SET threadId = ? WHERE id = ?",
                arguments: [newThread.id, message.id]
            )
            try db.execute(
                sql: "DELETE FROM ticket_messages WHERE messageId = ?",
                arguments: [message.id]
            )
            try MailRepository.recalculateThreadStats(db: db, threadId: originalThreadId)
            try MailRepository.recalculateThreadStats(db: db, threadId: newThread.id)
        }

        var createdTicket: Ticket?
        if createTicket, let account = try await accountRepository.fetchAccount(id: message.accountId) {
            createdTicket = try await ticketWorkflow.convertThreadToTicketManually(
                threadId: newThread.id,
                account: account,
                settings: settings
            )
        }

        return (newThread, createdTicket)
    }
}
