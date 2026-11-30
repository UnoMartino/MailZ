import Foundation

nonisolated final class DemoTransportSimulator: Sendable {
    private let accountRepository: AccountRepository
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository
    private let ingestionService: MessageIngestionService

    init(
        accountRepository: AccountRepository,
        mailRepository: MailRepository,
        ticketRepository: TicketRepository,
        ingestionService: MessageIngestionService
    ) {
        self.accountRepository = accountRepository
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
        self.ingestionService = ingestionService
    }

    /// Simulates a customer replying to a closed ticket without a subject ticket tag (matched via In-Reply-To -> automatically reopened to Open).
    func simulateClientReplyToClosedTicket(settings: AppSettingsData) async throws -> String {
        let tickets = try await ticketRepository.fetchTicketListItems(statusFilter: .closed)
        let targetItem: TicketListItem?
        if let firstClosed = tickets.first {
            targetItem = firstClosed
        } else {
            targetItem = try await ticketRepository.fetchTicketListItems().first
        }
        guard let item = targetItem else {
            return "Brak ticketów demonstracyjnych do symulacji."
        }
        guard let account = try await accountRepository.fetchAccount(id: item.ticket.accountId) else {
            return "Nie znaleziono konta dla wybranego ticketu."
        }
        let folders = try await accountRepository.ensureDefaultFolders(for: account)
        let inbox = folders.first(where: { $0.role == .inbox }) ?? folders[0]
        let messages = try await mailRepository.fetchMessages(threadId: item.ticket.threadId)
        guard let lastMsg = messages.last else {
            return "Wątek nie zawiera wiadomości."
        }

        let built = MIMEBuilder.build(OutgoingEmailInput(
            from: EmailAddress(name: item.ticket.requesterName, email: item.ticket.requesterEmail),
            to: [account.senderAddress],
            cc: [],
            bcc: [],
            subject: "Re: \(item.ticket.subject)",
            bodyPlain: "Dzień dobry, niestety problem pojawił się ponownie po restarcie usługi. Proszę o ponowne otwarcie zgłoszenia.",
            bodyHTML: "<p>Dzień dobry,</p><p>Niestety problem pojawił się ponownie po restarcie usługi. Proszę o ponowne sprawdzenie zgłoszenia.</p>",
            inReplyTo: lastMsg.rfcMessageId,
            references: lastMsg.references + [lastMsg.rfcMessageId],
            xMailZTicketId: nil,
            attachments: []
        ))

        let result = try await ingestionService.ingest(
            rawData: built.rawData,
            account: account,
            folder: inbox,
            isRead: false,
            settings: settings
        )

        return "Odebrano odpowiedź klienta dla \(result.ticket?.displayCode ?? item.ticket.displayCode). Status ticketu: \(result.ticket?.status.localizedTitle ?? "-")."
    }

    /// Simulates an agent sending a reply from an external email client (Apple Mail on iPhone), synced via IMAP Sent folder.
    func simulateExternalClientReply(settings: AppSettingsData) async throws -> String {
        let openTickets = try await ticketRepository.fetchTicketListItems(statusFilter: .open)
        let targetItem: TicketListItem?
        if let firstOpen = openTickets.first {
            targetItem = firstOpen
        } else {
            targetItem = try await ticketRepository.fetchTicketListItems().first
        }
        guard let item = targetItem else {
            return "Brak ticketów demonstracyjnych do symulacji."
        }
        guard let account = try await accountRepository.fetchAccount(id: item.ticket.accountId) else {
            return "Nie znaleziono konta."
        }
        let folders = try await accountRepository.ensureDefaultFolders(for: account)
        let sentFolder = folders.first(where: { $0.role == .sent }) ?? folders[0]
        let messages = try await mailRepository.fetchMessages(threadId: item.ticket.threadId)
        guard let lastMsg = messages.last else {
            return "Wątek jest pusty."
        }

        let built = MIMEBuilder.build(OutgoingEmailInput(
            from: account.senderAddress,
            to: [EmailAddress(name: item.ticket.requesterName, email: item.ticket.requesterEmail)],
            cc: [],
            bcc: [],
            subject: "Re: \(item.ticket.subject)",
            bodyPlain: "Odpowiedź wysłana z Apple Mail na iPhonie: potwierdzam, poprawka została wdrożona produkcyjnie.",
            bodyHTML: "<p>Potwierdzam z telefonu — poprawka została wdrożona produkcyjnie.</p><p style=\"color:#666; font-size:12px;\">Wysłano z zewnętrznego klienta IMAP</p>",
            inReplyTo: lastMsg.rfcMessageId,
            references: lastMsg.references + [lastMsg.rfcMessageId],
            xMailZTicketId: nil,
            attachments: []
        ))

        let result = try await ingestionService.ingest(
            rawData: built.rawData,
            account: account,
            folder: sentFolder,
            isRead: true,
            settings: settings
        )

        return "Zsynchronizowano odpowiedź z zewnętrznego klienta i podpięto do ticketu \(result.ticket?.displayCode ?? item.ticket.displayCode)."
    }

    /// Simulates an Auto-CC echo message returning to INBOX with the exact same Message-ID as an existing outgoing message.
    func simulateAutoCCEcho(settings: AppSettingsData) async throws -> String {
        let tickets = try await ticketRepository.fetchTicketListItems()
        for item in tickets {
            let msgs = try await mailRepository.fetchMessages(threadId: item.ticket.threadId)
            if let outgoing = msgs.last(where: { $0.isOutgoing }),
               let account = try await accountRepository.fetchAccount(id: item.ticket.accountId) {
                let folders = try await accountRepository.ensureDefaultFolders(for: account)
                let inbox = folders.first(where: { $0.role == .inbox }) ?? folders[0]

                let built = MIMEBuilder.build(OutgoingEmailInput(
                    from: outgoing.fromAddress,
                    to: outgoing.toAddresses,
                    cc: outgoing.ccAddresses,
                    bcc: [],
                    subject: outgoing.subject,
                    bodyPlain: outgoing.bodyPlain,
                    bodyHTML: outgoing.bodyHTML ?? "<p>\(outgoing.bodyPlain)</p>",
                    inReplyTo: outgoing.inReplyTo,
                    references: outgoing.references,
                    xMailZTicketId: outgoing.xMailZTicketId,
                    attachments: [],
                    date: outgoing.date,
                    messageId: outgoing.rfcMessageId
                ))

                let result = try await ingestionService.ingest(
                    rawData: built.rawData,
                    account: account,
                    folder: inbox,
                    remoteUID: 9991,
                    isRead: false,
                    settings: settings
                )
                return result.wasDeduplicatedEcho
                    ? "Echo Auto-DW (\(outgoing.rfcMessageId)) zostało poprawnie zdeduplikowane — brak duplikatu i pętli."
                    : "Wiadomość została zaimportowana."
            }
        }
        return "Najpierw wyślij odpowiedź z ticketu lub użyj istniejącej wiadomości wychodzącej, aby przetestować echo Auto-DW."
    }
}
