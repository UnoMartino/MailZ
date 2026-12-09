import Foundation

nonisolated final class TicketWorkflowService: Sendable {
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository

    init(mailRepository: MailRepository, ticketRepository: TicketRepository) {
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
    }

    @discardableResult
    func processMessageForTicket(
        message: EmailMessage,
        thread: EmailThread,
        matchResult: ThreadMatchResult,
        account: Account,
        settings: AppSettingsData,
        forceCreateFromRule: Bool = false,
        rulePriority: TicketPriority? = nil
    ) async throws -> Ticket? {
        if var existingTicket = matchResult.existingTicket {
            let source = matchResult.matchedBy ?? .rfcHeaders
            try await ticketRepository.linkMessage(ticketId: existingTicket.id, messageId: message.id, matchedBy: source)

            existingTicket.updatedAt = max(existingTicket.updatedAt, message.date)

            if !message.isOutgoing {
                if existingTicket.status == .pending || existingTicket.status == .closed {
                    existingTicket.status = .open
                    existingTicket.closedAt = nil
                }
            } else {
                if existingTicket.status == .new {
                    existingTicket.status = .open
                }
            }

            if let rulePriority {
                existingTicket.priority = rulePriority
            }

            try await ticketRepository.saveTicket(existingTicket)
            return existingTicket
        }

        // Respect user suppression flag if they explicitly removed ticket designation from this thread
        if thread.suppressAutoTicket && !forceCreateFromRule {
            return nil
        }

        let shouldAutoCreate = !message.isDraft
            && (forceCreateFromRule || (account.autoConvertToTickets && !message.isOutgoing))

        if shouldAutoCreate {
            return try await createTicket(
                for: thread,
                account: account,
                initialMessages: [message],
                matchedBy: .autoConvert,
                priority: rulePriority ?? .normal,
                settings: settings
            )
        }

        return nil
    }

    func convertThreadToTicketManually(
        threadId: UUID,
        account: Account,
        settings: AppSettingsData
    ) async throws -> Ticket {
        if let existing = try await ticketRepository.fetchTicket(threadId: threadId) {
            return existing
        }
        guard let thread = try await mailRepository.fetchThread(id: threadId) else {
            throw NSError(domain: "MailZ.TicketWorkflow", code: 404, userInfo: [NSLocalizedDescriptionKey: "Thread not found"])
        }
        try await mailRepository.setSuppressAutoTicket(threadId: threadId, suppress: false)
        let messages = try await mailRepository.fetchMessages(threadId: threadId)
        return try await createTicket(
            for: thread,
            account: account,
            initialMessages: messages,
            matchedBy: .manual,
            priority: .normal,
            settings: settings
        )
    }

    func removeTicketDesignation(ticketId: UUID) async throws {
        guard let ticket = try await ticketRepository.fetchTicket(id: ticketId) else { return }
        try await mailRepository.setSuppressAutoTicket(threadId: ticket.threadId, suppress: true)
        try await ticketRepository.deleteTicket(id: ticketId)
    }

    func updateSLAThreshold(ticketId: UUID, minutes: Int?) async throws -> Ticket? {
        guard var ticket = try await ticketRepository.fetchTicket(id: ticketId) else { return nil }
        ticket.slaThresholdMinutes = minutes
        ticket.updatedAt = Date()
        try await ticketRepository.saveTicket(ticket)
        return ticket
    }

    private func createTicket(
        for thread: EmailThread,
        account: Account,
        initialMessages: [EmailMessage],
        matchedBy: TicketMatchSource,
        priority: TicketPriority,
        settings: AppSettingsData
    ) async throws -> Ticket {
        let sequence = try await ticketRepository.nextSequenceNumber()
        let displayCode = TicketNumberFormatter.formatDisplayCode(sequenceNumber: sequence, settings: settings)

        let requesterMessage = initialMessages.first(where: { !$0.isOutgoing }) ?? initialMessages.first
        let requesterName: String?
        let requesterEmail: String
        if let requesterMessage, requesterMessage.isOutgoing,
           let primaryRecipient = requesterMessage.toAddresses.first {
            requesterName = primaryRecipient.name
            requesterEmail = primaryRecipient.email
        } else {
            requesterName = requesterMessage?.fromName
            requesterEmail = requesterMessage?.fromEmail ?? account.emailAddress
        }

        let extracted = TicketCustomFieldsExtractor.extract(from: initialMessages, fallbackSubject: thread.displaySubject)

        let ticket = Ticket(
            displayCode: displayCode,
            sequenceNumber: sequence,
            accountId: account.id,
            threadId: thread.id,
            status: .new,
            priority: priority,
            subject: thread.displaySubject,
            requesterName: requesterName,
            requesterEmail: requesterEmail,
            createdAt: requesterMessage?.date ?? Date(),
            updatedAt: thread.lastMessageAt,
            closedAt: nil,
            serialNumber: extracted.serialNumber,
            partNumber: extracted.partNumber,
            customerName: extracted.customerName ?? requesterName,
            rmaNumber: extracted.rmaNumber
        )
        try await ticketRepository.createTicketWithLink(
            ticket,
            messageIds: initialMessages.map(\.id),
            matchedBy: matchedBy
        )
        return ticket
    }

    func updateStatus(ticketId: UUID, to newStatus: TicketStatus) async throws -> Ticket? {
        guard var ticket = try await ticketRepository.fetchTicket(id: ticketId) else { return nil }
        ticket.status = newStatus
        ticket.updatedAt = Date()
        if newStatus == .closed {
            ticket.closedAt = Date()
        } else {
            ticket.closedAt = nil
        }
        try await ticketRepository.saveTicket(ticket)
        return ticket
    }

    func updatePriority(ticketId: UUID, to newPriority: TicketPriority) async throws -> Ticket? {
        guard var ticket = try await ticketRepository.fetchTicket(id: ticketId) else { return nil }
        ticket.priority = newPriority
        ticket.updatedAt = Date()
        try await ticketRepository.saveTicket(ticket)
        return ticket
    }

    func recordOutgoingTicketReply(
        ticket: Ticket,
        sentMessageId: UUID,
        nextStatus: TicketStatus
    ) async throws -> Ticket {
        var updated = ticket
        try await ticketRepository.linkMessage(ticketId: ticket.id, messageId: sentMessageId, matchedBy: .outboundReply)
        updated.updatedAt = Date()
        if updated.status == .new && nextStatus == .new {
            updated.status = .open
        } else {
            updated.status = nextStatus
        }
        updated.closedAt = (updated.status == .closed) ? Date() : nil
        try await ticketRepository.saveTicket(updated)
        return updated
    }

    func addNote(ticketId: UUID, authorName: String, body: String) async throws -> TicketNote {
        let note = TicketNote(ticketId: ticketId, authorName: authorName, body: body)
        try await ticketRepository.saveNote(note)
        if var ticket = try await ticketRepository.fetchTicket(id: ticketId) {
            ticket.updatedAt = Date()
            try await ticketRepository.saveTicket(ticket)
        }
        return note
    }

    func updateNote(note: TicketNote, newBody: String) async throws -> TicketNote {
        var updated = note
        updated.body = newBody
        updated.updatedAt = Date()
        try await ticketRepository.saveNote(updated)
        if var ticket = try await ticketRepository.fetchTicket(id: note.ticketId) {
            ticket.updatedAt = Date()
            try await ticketRepository.saveTicket(ticket)
        }
        return updated
    }

    func deleteNote(id: UUID) async throws {
        try await ticketRepository.deleteNote(id: id)
    }

    func linkThreadToTicket(ticketId: UUID, threadId: UUID, label: String) async throws -> TicketLinkedThread {
        let link = try await ticketRepository.linkThread(ticketId: ticketId, threadId: threadId, label: label)
        if var ticket = try await ticketRepository.fetchTicket(id: ticketId) {
            ticket.updatedAt = Date()
            try await ticketRepository.saveTicket(ticket)
        }
        return link
    }

    func updateLinkedThreadLabel(linkId: UUID, ticketId: UUID, label: String) async throws {
        try await ticketRepository.updateLinkedThreadLabel(linkId: linkId, label: label)
        if var ticket = try await ticketRepository.fetchTicket(id: ticketId) {
            ticket.updatedAt = Date()
            try await ticketRepository.saveTicket(ticket)
        }
    }

    func unlinkThreadFromTicket(linkId: UUID, ticketId: UUID) async throws {
        try await ticketRepository.unlinkThread(linkId: linkId)
        if var ticket = try await ticketRepository.fetchTicket(id: ticketId) {
            ticket.updatedAt = Date()
            try await ticketRepository.saveTicket(ticket)
        }
    }

    func updateCustomFields(
        ticketId: UUID,
        serialNumber: String?,
        partNumber: String?,
        customerName: String?,
        rmaNumber: String?
    ) async throws -> Ticket? {
        try await ticketRepository.updateCustomFields(
            ticketId: ticketId,
            serialNumber: serialNumber,
            partNumber: partNumber,
            customerName: customerName,
            rmaNumber: rmaNumber
        )
    }
}
