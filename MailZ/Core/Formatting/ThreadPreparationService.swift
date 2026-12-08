import Foundation
import os

nonisolated enum DisplayThreadEntry: Identifiable, Hashable, Sendable {
    case real(EmailMessage)
    case quoted(ExtractedQuotedMessage)

    var id: String {
        switch self {
        case .real(let msg): return "real-\(msg.id.uuidString)"
        case .quoted(let q): return q.id
        }
    }

    var sortDate: Date {
        switch self {
        case .real(let msg): return msg.date
        case .quoted(let q): return q.sortDate
        }
    }

    var isQuoted: Bool {
        if case .quoted = self { return true }
        return false
    }
}

nonisolated struct ParentLinkedTicketRef: Identifiable, Hashable, Sendable {
    var ticket: Ticket
    var linkLabel: String

    var id: UUID { ticket.id }
}

nonisolated struct PreparedMessageData: Sendable {
    var fileAttachments: [Attachment]
    var cidMap: [String: CIDAttachmentResource]
    var quoteSplit: QuoteSplitResult
    var sanitizedVisibleHTML: String
    var sanitizedRawHTML: String
    var hasRemoteImagesVisible: Bool
    var hasRemoteImagesRaw: Bool
    var collapsedQuotePlain: String?
    var collapsedQuoteTurnCount: Int
    var isPurePlainText: Bool
    var visiblePlainText: String
    var contentFingerprint: String
}

nonisolated struct PreparedQuotedData: Sendable {
    var cidMap: [String: CIDAttachmentResource]
    var sanitizedHTML: String
    var hasRemoteImages: Bool
    var contentFingerprint: String
}

nonisolated struct PreparedThreadSnapshot: Sendable {
    var thread: EmailThread
    var account: Account?
    var ticket: Ticket?
    var assignedLabels: [MailLabel]
    var chronologicalMessages: [EmailMessage]
    var attachmentsByMessage: [UUID: [Attachment]]
    var foldersById: [UUID: Folder]
    var accountsById: [UUID: Account]
    var linkedThreads: [TicketLinkedThreadSummary]
    var parentLinkedTickets: [ParentLinkedTicketRef]
    var linkedMessagesByThreadId: [UUID: [EmailMessage]]
    var mainTimeline: [DisplayThreadEntry]
    var linkedTimelinesByThreadId: [UUID: [DisplayThreadEntry]]
    var quoteSplitsByMessage: [UUID: QuoteSplitResult]
    var extractedCountBySource: [UUID: Int]
    var quoteModificationsByMessage: [UUID: [QuotedHistoryModification]]
    var messageThreadIdMap: [UUID: UUID]
    var preparedMessagesById: [UUID: PreparedMessageData]
    var preparedQuotedById: [String: PreparedQuotedData]
    var cacheFingerprint: String
}

nonisolated enum ThreadPreparationService {
    static func computeFingerprint(
        thread: EmailThread,
        ticket: Ticket?,
        assignedLabels: [MailLabel],
        messages: [EmailMessage],
        attachmentsByMessage: [UUID: [Attachment]],
        linkedThreads: [TicketLinkedThreadSummary],
        parentLinkedTickets: [ParentLinkedTicketRef],
        linkedMessagesByThreadId: [UUID: [EmailMessage]]
    ) -> String {
        var hasher = Hasher()
        hasher.combine(thread.id)
        hasher.combine(thread.messageCount)
        hasher.combine(thread.unreadCount)
        hasher.combine(thread.lastMessageAt)
        hasher.combine(thread.displaySubject)

        hasher.combine(ticket?.id)
        hasher.combine(ticket?.status)
        hasher.combine(ticket?.priority)
        hasher.combine(ticket?.updatedAt)

        for lbl in assignedLabels {
            hasher.combine(lbl.id)
            hasher.combine(lbl.name)
        }

        hasher.combine(messages.count)
        for msg in messages {
            hasher.combine(msg.id)
            hasher.combine(msg.isRead)
            hasher.combine(msg.isFlagged)
            hasher.combine(msg.date)
            hasher.combine(msg.bodyHTML?.count ?? 0)
            hasher.combine(msg.bodyPlain.count)
            if let atts = attachmentsByMessage[msg.id] {
                hasher.combine(atts.count)
                for att in atts {
                    hasher.combine(att.id)
                    hasher.combine(att.downloadState)
                    hasher.combine(att.localRelativePath)
                }
            }
        }

        hasher.combine(linkedThreads.count)
        for linked in linkedThreads {
            hasher.combine(linked.link.id)
            hasher.combine(linked.link.label)
            hasher.combine(linked.thread.id)
            hasher.combine(linked.thread.messageCount)
            hasher.combine(linked.thread.lastMessageAt)
            if let lMsgs = linkedMessagesByThreadId[linked.thread.id] {
                hasher.combine(lMsgs.count)
                for msg in lMsgs {
                    hasher.combine(msg.id)
                    hasher.combine(msg.date)
                    if let atts = attachmentsByMessage[msg.id] {
                        hasher.combine(atts.count)
                        for att in atts {
                            hasher.combine(att.id)
                            hasher.combine(att.downloadState)
                            hasher.combine(att.localRelativePath)
                        }
                    }
                }
            }
        }

        hasher.combine(parentLinkedTickets.count)
        for parent in parentLinkedTickets {
            hasher.combine(parent.ticket.id)
            hasher.combine(parent.ticket.status)
            hasher.combine(parent.linkLabel)
        }

        return String(hasher.finalize())
    }

    static func prepare(
        thread: EmailThread,
        account: Account?,
        ticket: Ticket?,
        assignedLabels: [MailLabel],
        messages: [EmailMessage],
        attachmentsByMessage: [UUID: [Attachment]],
        foldersById: [UUID: Folder],
        accountsById: [UUID: Account],
        linkedThreads: [TicketLinkedThreadSummary],
        parentLinkedTickets: [ParentLinkedTicketRef],
        linkedMessagesByThreadId: [UUID: [EmailMessage]],
        attachmentStorage: AttachmentStorage,
        cacheFingerprint: String
    ) throws -> PreparedThreadSnapshot {
        try Task.checkCancellation()

        var splitsByMessage: [UUID: QuoteSplitResult] = [:]
        var messageThreadIdMap: [UUID: UUID] = [:]
        var extractedCountBySource: [UUID: Int] = [:]
        var quoteModificationsByMessage: [UUID: [QuotedHistoryModification]] = [:]

        // 1. Main thread quote splitting (O(N) accumulated prior texts)
        var priorPlainTexts: [String] = []
        priorPlainTexts.reserveCapacity(messages.count * 2)
        for msg in messages {
            try Task.checkCancellation()
            messageThreadIdMap[msg.id] = thread.id
            let rawHTML = rawHTMLForMessage(msg)
            splitsByMessage[msg.id] = QuoteCollapseEngine.splitQuotedHistory(
                html: rawHTML,
                priorThreadPlainTexts: priorPlainTexts
            )
            priorPlainTexts.append(msg.bodyPlain)
            if let bodyHTML = msg.bodyHTML {
                priorPlainTexts.append(MIMEParser.stripHTMLTags(bodyHTML))
            }
        }

        try Task.checkCancellation()
        let mainQuoteAnalysis = QuoteCollapseEngine.buildExtractedQuotedMessages(
            for: messages,
            quoteSplits: splitsByMessage
        )
        for (k, v) in mainQuoteAnalysis.extractedCountBySource { extractedCountBySource[k] = v }
        for (k, v) in mainQuoteAnalysis.modificationsBySource { quoteModificationsByMessage[k] = v }

        var mainTimeline: [DisplayThreadEntry] = messages.map { .real($0) }
        mainTimeline.append(contentsOf: mainQuoteAnalysis.extractedMessages.map { .quoted($0) })
        mainTimeline.sort { lhs, rhs in
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate < rhs.sortDate
            }
            return lhs.isQuoted && !rhs.isQuoted
        }

        // 2. Linked threads quote splitting (O(N) per linked thread)
        var linkedTimelinesByThreadId: [UUID: [DisplayThreadEntry]] = [:]
        var allExtractedQuoted: [ExtractedQuotedMessage] = mainQuoteAnalysis.extractedMessages

        for linked in linkedThreads {
            try Task.checkCancellation()
            let lThread = linked.thread
            let lMsgs = linkedMessagesByThreadId[lThread.id] ?? []
            var localSplits: [UUID: QuoteSplitResult] = [:]
            var localPriorTexts: [String] = []
            localPriorTexts.reserveCapacity(lMsgs.count * 2)

            for msg in lMsgs {
                try Task.checkCancellation()
                messageThreadIdMap[msg.id] = lThread.id
                let rawHTML = rawHTMLForMessage(msg)
                let split = QuoteCollapseEngine.splitQuotedHistory(
                    html: rawHTML,
                    priorThreadPlainTexts: localPriorTexts
                )
                localSplits[msg.id] = split
                splitsByMessage[msg.id] = split

                localPriorTexts.append(msg.bodyPlain)
                if let bodyHTML = msg.bodyHTML {
                    localPriorTexts.append(MIMEParser.stripHTMLTags(bodyHTML))
                }
            }

            let lQuoteAnalysis = QuoteCollapseEngine.buildExtractedQuotedMessages(
                for: lMsgs,
                quoteSplits: localSplits
            )
            for (k, v) in lQuoteAnalysis.extractedCountBySource { extractedCountBySource[k] = v }
            for (k, v) in lQuoteAnalysis.modificationsBySource { quoteModificationsByMessage[k] = v }
            allExtractedQuoted.append(contentsOf: lQuoteAnalysis.extractedMessages)

            var lTimeline: [DisplayThreadEntry] = lMsgs.map { .real($0) }
            lTimeline.append(contentsOf: lQuoteAnalysis.extractedMessages.map { .quoted($0) })
            lTimeline.sort { lhs, rhs in
                if lhs.sortDate != rhs.sortDate {
                    return lhs.sortDate < rhs.sortDate
                }
                return lhs.isQuoted && !rhs.isQuoted
            }
            linkedTimelinesByThreadId[lThread.id] = lTimeline
        }

        try Task.checkCancellation()

        // 3. Build shared thread-level CID map once
        let threadCIDMap = buildCIDPairs(
            from: attachmentsByMessage.values.joined(),
            attachmentStorage: attachmentStorage
        )
        var perMessageCIDCache: [UUID: [String: CIDAttachmentResource]] = [:]
        func cidMap(for messageId: UUID) -> [String: CIDAttachmentResource] {
            if let cached = perMessageCIDCache[messageId] {
                return cached
            }
            let msgAtts = attachmentsByMessage[messageId] ?? []
            let msgCIDs = buildCIDPairs(from: msgAtts, attachmentStorage: attachmentStorage)
            let merged = msgCIDs.isEmpty ? threadCIDMap : threadCIDMap.merging(msgCIDs) { _, msgVal in msgVal }
            perMessageCIDCache[messageId] = merged
            return merged
        }

        // 4. Pre-prepare messages (file attachment filtering, HTML sanitization, quote plains/turn counts)
        let allMessages = messages + linkedThreads.flatMap { linkedMessagesByThreadId[$0.thread.id] ?? [] }
        var preparedMessagesById: [UUID: PreparedMessageData] = [:]
        preparedMessagesById.reserveCapacity(allMessages.count)

        for msg in allMessages {
            try Task.checkCancellation()
            let msgAttachments = attachmentsByMessage[msg.id] ?? []
            let fileAttachments = msgAttachments.filter {
                !Attachment.isEffectivelyInline($0, inHTML: msg.bodyHTML)
            }
            let rawHTML = rawHTMLForMessage(msg)
            let split = splitsByMessage[msg.id] ?? QuoteSplitResult(visibleHTML: rawHTML, collapsedQuoteHTML: nil)

            let sanitizedRawHTML = MessageHTMLRenderer.sanitizeAndRewriteCID(rawHTML)
            let sanitizedVisibleHTML = (split.collapsedQuoteHTML != nil)
                ? MessageHTMLRenderer.sanitizeAndRewriteCID(split.visibleHTML)
                : sanitizedRawHTML

            let hasRemoteRaw = MessageHTMLRenderer.containsRemoteImageReferences(in: rawHTML)
            let hasRemoteVisible = (split.collapsedQuoteHTML != nil)
                ? MessageHTMLRenderer.containsRemoteImageReferences(in: split.visibleHTML)
                : hasRemoteRaw

            let collapsedPlain = split.collapsedQuoteHTML.map { MIMEParser.stripHTMLTags($0) }
            let collapsedTurnCount = split.collapsedQuoteHTML.map { QuoteCollapseEngine.countQuotedTurns(in: $0) } ?? 0

            let isPurePlain = (msg.bodyHTML == nil)
            let visiblePlain: String = {
                if !isPurePlain { return "" }
                if split.collapsedQuoteHTML != nil {
                    return MIMEParser.stripHTMLTags(split.visibleHTML)
                }
                return msg.bodyPlain
            }()

            let resolvedCIDMap = cidMap(for: msg.id)
            var fpHasher = Hasher()
            fpHasher.combine(msg.id)
            fpHasher.combine(rawHTML.count)
            fpHasher.combine(split.visibleHTML.count)
            fpHasher.combine(resolvedCIDMap.count)
            for (k, v) in resolvedCIDMap {
                fpHasher.combine(k)
                fpHasher.combine(v.url.path)
            }

            preparedMessagesById[msg.id] = PreparedMessageData(
                fileAttachments: fileAttachments,
                cidMap: resolvedCIDMap,
                quoteSplit: split,
                sanitizedVisibleHTML: sanitizedVisibleHTML,
                sanitizedRawHTML: sanitizedRawHTML,
                hasRemoteImagesVisible: hasRemoteVisible,
                hasRemoteImagesRaw: hasRemoteRaw,
                collapsedQuotePlain: collapsedPlain,
                collapsedQuoteTurnCount: collapsedTurnCount,
                isPurePlainText: isPurePlain,
                visiblePlainText: visiblePlain,
                contentFingerprint: "\(msg.id.uuidString)-\(fpHasher.finalize())"
            )
        }

        // 5. Pre-prepare extracted quoted messages
        var preparedQuotedById: [String: PreparedQuotedData] = [:]
        preparedQuotedById.reserveCapacity(allExtractedQuoted.count)
        for quoted in allExtractedQuoted {
            try Task.checkCancellation()
            let sanitizedHTML = MessageHTMLRenderer.sanitizeAndRewriteCID(quoted.bodyHTML)
            let hasRemote = MessageHTMLRenderer.containsRemoteImageReferences(in: quoted.bodyHTML)
            let resolvedCIDMap = cidMap(for: quoted.sourceMessageId)

            var qHasher = Hasher()
            qHasher.combine(quoted.id)
            qHasher.combine(sanitizedHTML.count)
            qHasher.combine(resolvedCIDMap.count)

            preparedQuotedById[quoted.id] = PreparedQuotedData(
                cidMap: resolvedCIDMap,
                sanitizedHTML: sanitizedHTML,
                hasRemoteImages: hasRemote,
                contentFingerprint: "\(quoted.id)-\(qHasher.finalize())"
            )
        }

        return PreparedThreadSnapshot(
            thread: thread,
            account: account,
            ticket: ticket,
            assignedLabels: assignedLabels,
            chronologicalMessages: messages,
            attachmentsByMessage: attachmentsByMessage,
            foldersById: foldersById,
            accountsById: accountsById,
            linkedThreads: linkedThreads,
            parentLinkedTickets: parentLinkedTickets,
            linkedMessagesByThreadId: linkedMessagesByThreadId,
            mainTimeline: mainTimeline,
            linkedTimelinesByThreadId: linkedTimelinesByThreadId,
            quoteSplitsByMessage: splitsByMessage,
            extractedCountBySource: extractedCountBySource,
            quoteModificationsByMessage: quoteModificationsByMessage,
            messageThreadIdMap: messageThreadIdMap,
            preparedMessagesById: preparedMessagesById,
            preparedQuotedById: preparedQuotedById,
            cacheFingerprint: cacheFingerprint
        )
    }

    private static func rawHTMLForMessage(_ message: EmailMessage) -> String {
        message.bodyHTML
            ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(message.bodyPlain))</pre>"
    }

    private static func buildCIDPairs<S: Sequence>(
        from attachments: S,
        attachmentStorage: AttachmentStorage
    ) -> [String: CIDAttachmentResource] where S.Element == Attachment {
        var map: [String: CIDAttachmentResource] = [:]
        for att in attachments {
            guard let rawCID = att.contentId,
                  let cid = Attachment.normalizeContentId(rawCID)?.lowercased(),
                  !cid.isEmpty,
                  let rel = att.localRelativePath else {
                continue
            }
            if map[cid] == nil {
                map[cid] = CIDAttachmentResource(
                    url: attachmentStorage.fileURL(forRelativePath: rel),
                    mimeType: att.mimeType,
                    filename: att.filename
                )
            }
        }
        return map
    }
}

nonisolated final class ThreadSnapshotCache: @unchecked Sendable {
    static let shared = ThreadSnapshotCache(capacity: 20)

    private struct Storage {
        var entries: [UUID: PreparedThreadSnapshot] = [:]
        var order: [UUID] = []
    }

    private let capacity: Int
    private let lock = OSAllocatedUnfairLock<Storage>(initialState: Storage())

    init(capacity: Int = 20) {
        self.capacity = max(1, capacity)
    }

    func get(threadId: UUID) -> PreparedThreadSnapshot? {
        lock.withLock { storage in
            guard let snap = storage.entries[threadId] else { return nil }
            if let idx = storage.order.firstIndex(of: threadId) {
                storage.order.remove(at: idx)
            }
            storage.order.append(threadId)
            return snap
        }
    }

    func store(_ snapshot: PreparedThreadSnapshot) {
        let id = snapshot.thread.id
        lock.withLock { storage in
            storage.entries[id] = snapshot
            if let idx = storage.order.firstIndex(of: id) {
                storage.order.remove(at: idx)
            }
            storage.order.append(id)
            while storage.order.count > capacity {
                let oldest = storage.order.removeFirst()
                storage.entries.removeValue(forKey: oldest)
            }
        }
    }

    func invalidate(threadId: UUID) {
        lock.withLock { storage in
            storage.entries.removeValue(forKey: threadId)
            if let idx = storage.order.firstIndex(of: threadId) {
                storage.order.remove(at: idx)
            }
        }
    }

    func invalidateAll() {
        lock.withLock { storage in
            storage.entries.removeAll()
            storage.order.removeAll()
        }
    }
}
