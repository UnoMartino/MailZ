import Foundation

nonisolated struct OutgoingComposeRequest: Sendable {
    var account: Account
    var to: [EmailAddress]
    var cc: [EmailAddress]
    var bcc: [EmailAddress]
    var subject: String
    var bodyHTML: String
    var bodyPlain: String
    var inReplyTo: String?
    var references: [String]
    var existingThreadId: UUID?
    var ticket: Ticket?
    var targetTicketStatus: TicketStatus?
    var attachments: [OutgoingAttachmentPayload]
}

nonisolated final class OutgoingMailService: Sendable {
    private let accountRepository: AccountRepository
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository
    private let contactRepository: ContactRepository
    private let labelRepository: LabelRepository
    private let ruleRepository: RuleRepository
    private let attachmentStorage: AttachmentStorage
    private let keychainService: KeychainService
    private let ticketWorkflow: TicketWorkflowService

    init(
        accountRepository: AccountRepository,
        mailRepository: MailRepository,
        ticketRepository: TicketRepository,
        contactRepository: ContactRepository,
        labelRepository: LabelRepository,
        ruleRepository: RuleRepository,
        attachmentStorage: AttachmentStorage,
        keychainService: KeychainService,
        ticketWorkflow: TicketWorkflowService
    ) {
        self.accountRepository = accountRepository
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
        self.contactRepository = contactRepository
        self.labelRepository = labelRepository
        self.ruleRepository = ruleRepository
        self.attachmentStorage = attachmentStorage
        self.keychainService = keychainService
        self.ticketWorkflow = ticketWorkflow
    }

    @discardableResult
    func send(_ request: OutgoingComposeRequest, settings: AppSettingsData) async throws -> EmailMessage {
        var finalCC = request.cc
        var finalSubject = request.subject
        var ticketCode: String?

        if let ticket = request.ticket {
            ticketCode = ticket.displayCode
            if settings.autoCCEnabled {
                let trimmedAutoCC = settings.autoCCAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                if let autoAddress = EmailAddress.parseSingle(trimmedAutoCC) {
                    if !finalCC.contains(where: { $0.normalizedEmail == autoAddress.normalizedEmail }) {
                        finalCC.append(autoAddress)
                    }
                }
            }
            finalSubject = TicketNumberFormatter.applyTagToSubject(
                request.subject,
                displayCode: ticket.displayCode,
                settings: settings
            )
        }

        let cleanTo = EmailAddress.deduplicated(request.to)
        let cleanCC = EmailAddress.deduplicated(finalCC)
        let cleanBCC = EmailAddress.deduplicated(request.bcc)

        let built = MIMEBuilder.build(OutgoingEmailInput(
            from: request.account.senderAddress,
            to: cleanTo,
            cc: cleanCC,
            bcc: cleanBCC,
            subject: finalSubject,
            bodyPlain: request.bodyPlain,
            bodyHTML: request.bodyHTML,
            inReplyTo: request.inReplyTo,
            references: request.references,
            xMailZTicketId: ticketCode,
            attachments: request.attachments
        ))

        if !request.account.isDemo {
            let smtpPassword = (try? keychainService.loadPassword(accountId: request.account.id, kind: .smtp)) ?? ""
            let smtpCreds = MailCredentials(
                host: request.account.smtpHost,
                port: request.account.smtpPort,
                tlsMode: request.account.smtpTLS,
                username: request.account.smtpUsername.isEmpty ? request.account.emailAddress : request.account.smtpUsername,
                password: smtpPassword
            )
            let smtp = SMTPClient(credentials: smtpCreds)
            try await smtp.connect()
            do {
                try await smtp.authenticate()
                try await smtp.send(
                    from: request.account.emailAddress,
                    recipients: built.envelopeRecipients,
                    rawData: built.rawData
                )
                await smtp.quit()
            } catch {
                await smtp.quit()
                throw error
            }

            if request.account.incomingProtocol == .imap {
                try? await appendToRemoteSent(
                    account: request.account,
                    rawData: built.rawData
                )
            }
        }

        let folders = try await accountRepository.ensureDefaultFolders(for: request.account)
        let sentFolder = folders.first(where: { $0.role == .sent }) ?? folders[0]

        let thread: EmailThread
        if let threadId = request.existingThreadId,
           var existingThread = try await mailRepository.fetchThread(id: threadId) {
            existingThread.lastMessageAt = Date()
            thread = existingThread
        } else {
            thread = EmailThread(
                accountId: request.account.id,
                normalizedSubject: SubjectNormalizer.normalize(finalSubject, settings: settings),
                displaySubject: SubjectNormalizer.displaySubject(from: finalSubject),
                lastMessageAt: Date(),
                snippet: EmailMessage.makeSnippet(from: request.bodyPlain)
            )
        }

        let messageId = UUID()
        var savedAttachments: [Attachment] = []

        for inlineImg in built.inlineImages {
            let attId = UUID()
            let relPath = try attachmentStorage.saveAttachmentData(
                inlineImg.data,
                accountId: request.account.id,
                messageId: messageId,
                attachmentId: attId,
                filename: inlineImg.filename
            )
            savedAttachments.append(Attachment(
                id: attId,
                messageId: messageId,
                filename: inlineImg.filename,
                mimeType: inlineImg.mimeType,
                contentId: inlineImg.contentId,
                isInline: true,
                sizeBytes: Int64(inlineImg.data.count),
                localRelativePath: relPath,
                imapPartSpecifier: nil,
                downloadState: .downloaded
            ))
        }

        for payload in request.attachments {
            let attId = UUID()
            let relPath = try attachmentStorage.saveAttachmentData(
                payload.data,
                accountId: request.account.id,
                messageId: messageId,
                attachmentId: attId,
                filename: payload.filename
            )
            let fileURL = attachmentStorage.fileURL(forRelativePath: relPath)
            let extractedText = AttachmentTextExtractor.extractText(
                from: fileURL,
                mimeType: payload.mimeType,
                filename: payload.filename
            )
            savedAttachments.append(Attachment(
                id: attId,
                messageId: messageId,
                filename: payload.filename,
                mimeType: payload.mimeType,
                contentId: nil,
                isInline: false,
                sizeBytes: Int64(payload.data.count),
                localRelativePath: relPath,
                imapPartSpecifier: nil,
                downloadState: .downloaded,
                extractedText: extractedText
            ))
        }

        let message = EmailMessage(
            id: messageId,
            accountId: request.account.id,
            folderId: sentFolder.id,
            threadId: thread.id,
            rfcMessageId: built.rfcMessageId,
            inReplyTo: request.inReplyTo,
            references: request.references,
            fromName: request.account.displayName,
            fromEmail: request.account.emailAddress,
            to: cleanTo,
            cc: cleanCC,
            bcc: cleanBCC,
            subject: finalSubject,
            date: Date(),
            receivedAt: Date(),
            bodyPlain: request.bodyPlain,
            bodyHTML: built.processedHTML,
            isRead: true,
            isFlagged: false,
            isOutgoing: true,
            isDraft: false,
            isDeduplicatedEcho: false,
            xMailZTicketId: ticketCode,
            rawHeaders: built.rawHeaders,
            sizeBytes: Int64(built.rawData.count)
        )

        try await mailRepository.saveThreadAndMessage(
            thread: thread,
            message: message,
            attachments: savedAttachments
        )

        try? await contactRepository.upsertAutoCollected(
            addresses: cleanTo + cleanCC + cleanBCC,
            excludeEmails: [request.account.emailAddress.lowercased()]
        )

        if let ticket = request.ticket {
            let targetStatus = request.targetTicketStatus ?? settings.ticketReplyDefaultNextStatus
            _ = try await ticketWorkflow.recordOutgoingTicketReply(
                ticket: ticket,
                sentMessageId: message.id,
                nextStatus: targetStatus
            )
        }

        let rules = (try? await ruleRepository.fetchAll()) ?? []
        let ruleOutput = RuleEngine.evaluate(message: message, rules: rules)

        for labelId in ruleOutput.labelIds {
            _ = try? await labelRepository.assignLabelIfMissing(threadId: thread.id, labelId: labelId)
        }

        if request.ticket == nil && (ruleOutput.shouldCreateTicket || ruleOutput.priority != nil) {
            if let existingTicket = try? await ticketRepository.fetchTicket(threadId: thread.id) {
                if let newPriority = ruleOutput.priority, existingTicket.priority != newPriority {
                    _ = try? await ticketWorkflow.updatePriority(ticketId: existingTicket.id, to: newPriority)
                }
            } else if ruleOutput.shouldCreateTicket && !thread.suppressAutoTicket {
                let matchResult = ThreadMatchResult(
                    existingThread: thread,
                    existingTicket: nil,
                    matchedBy: nil,
                    normalizedSubject: thread.normalizedSubject
                )
                _ = try? await ticketWorkflow.processMessageForTicket(
                    message: message,
                    thread: thread,
                    matchResult: matchResult,
                    account: request.account,
                    settings: settings,
                    forceCreateFromRule: true,
                    rulePriority: ruleOutput.priority
                )
            }
        }

        return message
    }

    private func appendToRemoteSent(account: Account, rawData: Data) async throws {
        let password = (try? keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let creds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: password
        )
        let imap = IMAPClient(credentials: creds)
        try await imap.connect()
        do {
            try await imap.login()
            let folders = try await imap.listFolders()
            let sentRemotePath = folders.first(where: { $0.role == .sent })?.remotePath ?? "Sent"
            try await imap.append(mailbox: sentRemotePath, rawData: rawData, flags: ["\\Seen"])
            await imap.logout()
        } catch {
            await imap.logout()
            throw error
        }
    }
}
