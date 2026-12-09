import Foundation

nonisolated struct IngestedMessageResult: Sendable {
    var message: EmailMessage
    var thread: EmailThread
    var ticket: Ticket?
    var wasDeduplicatedEcho: Bool
}

nonisolated struct RetroactiveRuleScanResult: Sendable {
    var rulesEvaluated: Int = 0
    var messagesScanned: Int = 0
    var messagesMatched: Int = 0
    var labelsAssigned: Int = 0
    var messagesMoved: Int = 0
    var messagesMarkedRead: Int = 0
    var ticketsCreated: Int = 0
    var ticketsUpdated: Int = 0
    var markedReadThreadIds: [UUID] = []
}

nonisolated final class MessageIngestionService: Sendable {
    private let accountRepository: AccountRepository
    private let mailRepository: MailRepository
    private let ticketRepository: TicketRepository
    private let contactRepository: ContactRepository
    private let labelRepository: LabelRepository
    private let ruleRepository: RuleRepository
    private let attachmentStorage: AttachmentStorage
    private let matchingEngine: ThreadMatchingEngine
    private let ticketWorkflow: TicketWorkflowService

    init(
        accountRepository: AccountRepository,
        mailRepository: MailRepository,
        ticketRepository: TicketRepository,
        contactRepository: ContactRepository,
        labelRepository: LabelRepository,
        ruleRepository: RuleRepository,
        attachmentStorage: AttachmentStorage,
        matchingEngine: ThreadMatchingEngine,
        ticketWorkflow: TicketWorkflowService
    ) {
        self.accountRepository = accountRepository
        self.mailRepository = mailRepository
        self.ticketRepository = ticketRepository
        self.contactRepository = contactRepository
        self.labelRepository = labelRepository
        self.ruleRepository = ruleRepository
        self.attachmentStorage = attachmentStorage
        self.matchingEngine = matchingEngine
        self.ticketWorkflow = ticketWorkflow
    }

    func loadAutomationRules() async -> [AutomationRule] {
        (try? await ruleRepository.fetchAll()) ?? []
    }

    @discardableResult
    func ingest(
        rawData: Data,
        account: Account,
        folder: Folder,
        remoteUID: Int64? = nil,
        pop3UIDL: String? = nil,
        isRead: Bool = false,
        isFlagged: Bool = false,
        cachedRules: [AutomationRule]? = nil,
        settings: AppSettingsData
    ) async throws -> IngestedMessageResult {
        let parsed = MIMEParser.parse(rawData: rawData)

        // Self-echo deduplication (e.g., Auto-CC echo returning to INBOX with the same Message-ID)
        if let existing = try await mailRepository.findMessage(accountId: account.id, rfcMessageId: parsed.rfcMessageId) {
            try await mailRepository.markMessageEchoMetadata(
                existingMessageId: existing.id,
                remoteUID: remoteUID,
                pop3UIDL: pop3UIDL
            )
            let thread = try await mailRepository.fetchThread(id: existing.threadId)
                ?? EmailThread(
                    id: existing.threadId,
                    accountId: account.id,
                    normalizedSubject: SubjectNormalizer.normalize(existing.subject, settings: settings),
                    displaySubject: SubjectNormalizer.displaySubject(from: existing.subject)
                )
            let ticket = try await ticketRepository.fetchTicket(threadId: existing.threadId)
            return IngestedMessageResult(
                message: existing,
                thread: thread,
                ticket: ticket,
                wasDeduplicatedEcho: true
            )
        }

        let matchResult = try await matchingEngine.match(parsed: parsed, account: account, settings: settings)
        let isOutgoing = folder.role == .sent
            || parsed.from.normalizedEmail == account.emailAddress.lowercased()

        let thread: EmailThread
        if var existingThread = matchResult.existingThread {
            existingThread.lastMessageAt = max(existingThread.lastMessageAt, parsed.date)
            thread = existingThread
        } else {
            thread = EmailThread(
                accountId: account.id,
                normalizedSubject: matchResult.normalizedSubject,
                displaySubject: SubjectNormalizer.displaySubject(from: parsed.subject),
                lastMessageAt: parsed.date,
                snippet: EmailMessage.makeSnippet(from: parsed.bodyPlain)
            )
        }

        let messageId = UUID()
        var savedAttachments: [Attachment] = []
        for parsedAttachment in parsed.attachments {
            let attachmentId = UUID()
            var relativePath: String?
            var state: AttachmentDownloadState = .pending
            var extractedText: String?
            if !parsedAttachment.data.isEmpty {
                relativePath = try attachmentStorage.saveAttachmentData(
                    parsedAttachment.data,
                    accountId: account.id,
                    messageId: messageId,
                    attachmentId: attachmentId,
                    filename: parsedAttachment.filename
                )
                state = .downloaded
                if let relativePath {
                    let fileURL = attachmentStorage.fileURL(forRelativePath: relativePath)
                    extractedText = AttachmentTextExtractor.extractText(
                        from: fileURL,
                        mimeType: parsedAttachment.mimeType,
                        filename: parsedAttachment.filename
                    )
                }
            }
            savedAttachments.append(Attachment(
                id: attachmentId,
                messageId: messageId,
                filename: parsedAttachment.filename,
                mimeType: parsedAttachment.mimeType,
                contentId: parsedAttachment.contentId,
                isInline: parsedAttachment.isInline,
                sizeBytes: Int64(parsedAttachment.data.count),
                localRelativePath: relativePath,
                imapPartSpecifier: parsedAttachment.partSpecifier,
                downloadState: state,
                extractedText: extractedText
            ))
        }

        let resolvedTicketIdHeader = parsed.xMailZTicketId ?? matchResult.existingTicket?.displayCode
        let message = EmailMessage(
            id: messageId,
            accountId: account.id,
            folderId: folder.id,
            threadId: thread.id,
            rfcMessageId: parsed.rfcMessageId,
            inReplyTo: parsed.inReplyTo,
            references: parsed.references,
            remoteUID: remoteUID,
            pop3UIDL: pop3UIDL,
            fromName: parsed.from.name,
            fromEmail: parsed.from.email,
            to: parsed.to,
            cc: parsed.cc,
            bcc: parsed.bcc,
            replyTo: parsed.replyTo,
            subject: parsed.subject,
            date: parsed.date,
            receivedAt: Date(),
            bodyPlain: parsed.bodyPlain,
            bodyHTML: parsed.bodyHTML,
            isRead: isOutgoing ? true : isRead,
            isFlagged: isFlagged,
            isOutgoing: isOutgoing,
            isDraft: folder.role == .drafts,
            isDeduplicatedEcho: false,
            xMailZTicketId: resolvedTicketIdHeader,
            rawHeaders: parsed.rawHeaders,
            sizeBytes: parsed.sizeBytes
        )

        try await mailRepository.saveThreadAndMessage(
            thread: thread,
            message: message,
            attachments: savedAttachments
        )

        try? await contactRepository.upsertAutoCollected(
            addresses: [parsed.from] + parsed.to + parsed.cc,
            excludeEmails: [account.emailAddress.lowercased()]
        )

        let rules: [AutomationRule]
        if let cachedRules {
            rules = cachedRules
        } else {
            rules = (try? await ruleRepository.fetchAll()) ?? []
        }
        let ruleOutput = (folder.role != .drafts && folder.role != .trash)
            ? RuleEngine.evaluate(message: message, rules: rules)
            : RuleEvaluationOutput()

        if !ruleOutput.labelIds.isEmpty {
            for labelId in ruleOutput.labelIds {
                try? await labelRepository.assignLabel(threadId: thread.id, labelId: labelId)
            }
        }

        if !isOutgoing && (ruleOutput.markRead || ruleOutput.moveFolderRole != nil) {
            var targetFolderId: UUID?
            if let role = ruleOutput.moveFolderRole {
                targetFolderId = try? await accountRepository.fetchFolder(accountId: account.id, role: role)?.id
            }
            try? await mailRepository.applyRuleMutations(
                messageId: message.id,
                threadId: thread.id,
                targetFolderId: targetFolderId,
                markRead: ruleOutput.markRead
            )
        }

        let ticket = try await ticketWorkflow.processMessageForTicket(
            message: message,
            thread: thread,
            matchResult: matchResult,
            account: account,
            settings: settings,
            forceCreateFromRule: ruleOutput.shouldCreateTicket,
            rulePriority: ruleOutput.priority
        )

        if ticket == nil && settings.autoLinkBySerialNumberEnabled && folder.role != .drafts && folder.role != .trash {
            let attachmentTexts = savedAttachments.compactMap(\.extractedText).joined(separator: "\n")
            let searchableText = [message.subject, message.bodyPlain, attachmentTexts].joined(separator: "\n")
            let matchingTickets = (try? await ticketRepository.findTicketsMatchingSerialNumber(
                in: searchableText,
                excludingThreadId: thread.id
            )) ?? []
            if !matchingTickets.isEmpty {
                let defaultLabel = settings.linkedThreadLabelPresets.first(where: {
                    $0.caseInsensitiveCompare("RMA") == .orderedSame
                }) ?? settings.linkedThreadLabelPresets.first ?? "RMA"
                for targetTicket in matchingTickets {
                    _ = try? await ticketWorkflow.linkThreadToTicket(
                        ticketId: targetTicket.id,
                        threadId: thread.id,
                        label: defaultLabel
                    )
                }
            }
        }

        return IngestedMessageResult(
            message: message,
            thread: thread,
            ticket: ticket,
            wasDeduplicatedEcho: false
        )
    }

    func applyRulesToExistingMessages(settings: AppSettingsData) async throws -> RetroactiveRuleScanResult {
        struct AccountFolderRoleKey: Hashable {
            var accountId: UUID
            var role: FolderRole
        }

        let enabledRules = (try await ruleRepository.fetchAll()).filter(\.isEnabled)
        guard !enabledRules.isEmpty else {
            return RetroactiveRuleScanResult()
        }

        let accounts = try await accountRepository.fetchAll()
        let accountsById = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let messages = try await mailRepository.fetchMessagesForRuleScan()

        var folderIdCache: [AccountFolderRoleKey: UUID?] = [:]
        var result = RetroactiveRuleScanResult(
            rulesEvaluated: enabledRules.count,
            messagesScanned: messages.count
        )

        for message in messages {
            let output = RuleEngine.evaluate(message: message, rules: enabledRules)
            let hasAnyAction = output.shouldCreateTicket
                || output.priority != nil
                || !output.labelIds.isEmpty
                || output.moveFolderRole != nil
                || output.markRead
            guard hasAnyAction else { continue }

            result.messagesMatched += 1

            for labelId in output.labelIds {
                if (try? await labelRepository.assignLabelIfMissing(threadId: message.threadId, labelId: labelId)) == true {
                    result.labelsAssigned += 1
                }
            }

            var resolvedTargetFolderId: UUID?
            if !message.isOutgoing, let role = output.moveFolderRole {
                let cacheKey = AccountFolderRoleKey(accountId: message.accountId, role: role)
                let fetchedFolderId: UUID?
                if let cached = folderIdCache[cacheKey] {
                    fetchedFolderId = cached
                } else {
                    let folder = try? await accountRepository.fetchFolder(accountId: message.accountId, role: role)
                    fetchedFolderId = folder?.id
                    folderIdCache[cacheKey] = fetchedFolderId
                }
                if let fetchedFolderId, fetchedFolderId != message.folderId {
                    resolvedTargetFolderId = fetchedFolderId
                }
            }

            let shouldMarkRead = !message.isOutgoing && output.markRead && !message.isRead
            if resolvedTargetFolderId != nil || shouldMarkRead {
                try? await mailRepository.applyRuleMutations(
                    messageId: message.id,
                    threadId: message.threadId,
                    targetFolderId: resolvedTargetFolderId,
                    markRead: shouldMarkRead
                )
                if resolvedTargetFolderId != nil {
                    result.messagesMoved += 1
                }
                if shouldMarkRead {
                    result.messagesMarkedRead += 1
                    result.markedReadThreadIds.append(message.threadId)
                }
            }

            if output.shouldCreateTicket || output.priority != nil {
                if let existingTicket = try? await ticketRepository.fetchTicket(threadId: message.threadId) {
                    if let newPriority = output.priority, existingTicket.priority != newPriority {
                        _ = try? await ticketWorkflow.updatePriority(ticketId: existingTicket.id, to: newPriority)
                        result.ticketsUpdated += 1
                    }
                } else if output.shouldCreateTicket,
                          let thread = try? await mailRepository.fetchThread(id: message.threadId),
                          let account = accountsById[message.accountId],
                          !thread.suppressAutoTicket {
                    let matchResult = ThreadMatchResult(
                        existingThread: thread,
                        existingTicket: nil,
                        matchedBy: nil,
                        normalizedSubject: thread.normalizedSubject
                    )
                    if let created = try? await ticketWorkflow.processMessageForTicket(
                        message: message,
                        thread: thread,
                        matchResult: matchResult,
                        account: account,
                        settings: settings,
                        forceCreateFromRule: true,
                        rulePriority: output.priority
                    ), created != nil {
                        result.ticketsCreated += 1
                    }
                }
            }
        }

        return result
    }
}
