import Foundation

nonisolated struct ThreadMatchResult: Sendable {
    var existingThread: EmailThread?
    var existingTicket: Ticket?
    var matchedBy: TicketMatchSource?
    var normalizedSubject: String
}

nonisolated final class ThreadMatchingEngine: Sendable {
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository

    init(mailRepository: MailRepository, ticketRepository: TicketRepository) {
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
    }

    func match(
        parsed: ParsedEmail,
        account: Account,
        settings: AppSettingsData
    ) async throws -> ThreadMatchResult {
        let normSubject = SubjectNormalizer.normalize(parsed.subject, settings: settings)

        // Level 1: Technical header X-MailZ-Ticket-ID
        if let headerTicketCode = parsed.xMailZTicketId, !headerTicketCode.isEmpty {
            if let ticket = try await ticketRepository.fetchTicket(displayCode: headerTicketCode),
               let thread = try await mailRepository.fetchThread(id: ticket.threadId) {
                return ThreadMatchResult(
                    existingThread: thread,
                    existingTicket: ticket,
                    matchedBy: .xHeader,
                    normalizedSubject: normSubject
                )
            }
        }

        // Level 2: RFC Threading Headers (In-Reply-To + References)
        var candidateIds: [String] = []
        if let inReplyTo = parsed.inReplyTo {
            candidateIds.append(inReplyTo)
        }
        candidateIds.append(contentsOf: parsed.references.reversed())

        if let referencedMessage = try await mailRepository.findMessage(byAnyRfcMessageId: candidateIds, accountId: nil) {
            let thread = try await mailRepository.fetchThread(id: referencedMessage.threadId)
            let ticket = try await ticketRepository.fetchTicket(threadId: referencedMessage.threadId)
            return ThreadMatchResult(
                existingThread: thread,
                existingTicket: ticket,
                matchedBy: ticket != nil ? .rfcHeaders : nil,
                normalizedSubject: normSubject
            )
        }

        // Level 3: Subject Ticket Tag ([TICKET - XXX] or custom prefix)
        let subjectCodes = TicketNumberFormatter.extractTicketCodes(from: parsed.subject, settings: settings)
        for code in subjectCodes {
            if let ticket = try await ticketRepository.fetchTicket(displayCode: code),
               let thread = try await mailRepository.fetchThread(id: ticket.threadId) {
                return ThreadMatchResult(
                    existingThread: thread,
                    existingTicket: ticket,
                    matchedBy: .subjectTag,
                    normalizedSubject: normSubject
                )
            }
        }

        // Level 4: Normalized Subject Fallback (with participant overlap check)
        if normSubject != "(no subject)",
           let candidateThread = try await mailRepository.findThreadByNormalizedSubject(normSubject, accountId: account.id) {
            let existingMessages = try await mailRepository.fetchMessages(threadId: candidateThread.id)
            if hasParticipantOverlap(parsed: parsed, existingMessages: existingMessages, accountEmail: account.emailAddress) {
                let ticket = try await ticketRepository.fetchTicket(threadId: candidateThread.id)
                return ThreadMatchResult(
                    existingThread: candidateThread,
                    existingTicket: ticket,
                    matchedBy: ticket != nil ? .subjectFallback : nil,
                    normalizedSubject: normSubject
                )
            }
        }

        // Level 5: Body Content Analysis (quoted ticket code in body)
        let bodyCodes = TicketNumberFormatter.extractTicketCodes(from: parsed.bodyPlain, settings: settings)
        for code in bodyCodes {
            if let ticket = try await ticketRepository.fetchTicket(displayCode: code),
               let thread = try await mailRepository.fetchThread(id: ticket.threadId) {
                return ThreadMatchResult(
                    existingThread: thread,
                    existingTicket: ticket,
                    matchedBy: .bodyContext,
                    normalizedSubject: normSubject
                )
            }
        }

        // Level 6: Sender & Temporal Context Fallback
        let senderEmail = parsed.from.normalizedEmail
        if senderEmail != account.emailAddress.lowercased() {
            let recentTickets = try await ticketRepository.fetchRecentTicket(
                requesterEmail: senderEmail,
                accountId: account.id,
                withinDays: 30
            )
            for candidateTicket in recentTickets {
                let ticketNorm = SubjectNormalizer.normalize(candidateTicket.subject, settings: settings)
                if hasKeywordOverlap(normSubject, ticketNorm) || parsed.bodyPlain.localizedCaseInsensitiveContains(candidateTicket.displayCode) {
                    let thread = try await mailRepository.fetchThread(id: candidateTicket.threadId)
                    return ThreadMatchResult(
                        existingThread: thread,
                        existingTicket: candidateTicket,
                        matchedBy: .bodyContext,
                        normalizedSubject: normSubject
                    )
                }
            }
        }

        return ThreadMatchResult(
            existingThread: nil,
            existingTicket: nil,
            matchedBy: nil,
            normalizedSubject: normSubject
        )
    }

    private func hasParticipantOverlap(
        parsed: ParsedEmail,
        existingMessages: [EmailMessage],
        accountEmail: String
    ) -> Bool {
        let own = accountEmail.lowercased()
        var incomingEmails = Set([parsed.from.normalizedEmail] + parsed.to.map(\.normalizedEmail) + parsed.cc.map(\.normalizedEmail))
        incomingEmails.remove(own)

        var existingEmails = Set<String>()
        for msg in existingMessages {
            existingEmails.insert(msg.fromEmail.lowercased())
            for addr in msg.toAddresses { existingEmails.insert(addr.normalizedEmail) }
            for addr in msg.ccAddresses { existingEmails.insert(addr.normalizedEmail) }
        }
        existingEmails.remove(own)

        if incomingEmails.isEmpty || existingEmails.isEmpty {
            return true
        }
        return !incomingEmails.isDisjoint(with: existingEmails)
    }

    private func hasKeywordOverlap(_ a: String, _ b: String) -> Bool {
        let stopWords: Set<String> = ["the", "and", "for", "with", "from", "this", "that", "your", "our", "oraz", "dla", "jest", "nie"]
        let wordsA = Set(a.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 4 && !stopWords.contains($0) })
        let wordsB = Set(b.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 4 && !stopWords.contains($0) })
        return !wordsA.isDisjoint(with: wordsB)
    }
}
