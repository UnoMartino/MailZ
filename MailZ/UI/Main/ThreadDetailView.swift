import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ThreadDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    let threadId: UUID?
    let ticketId: UUID?
    var searchQuery: String = ""

    @State private var thread: EmailThread?
    @State private var ticket: Ticket?
    @State private var account: Account?
    @State private var chronologicalMessages: [EmailMessage] = []
    @State private var attachmentsByMessage: [UUID: [Attachment]] = [:]
    @State private var foldersById: [UUID: Folder] = [:]
    @State private var assignedLabels: [MailLabel] = []
    @State private var allLabels: [MailLabel] = []

    @State private var allowRemoteImagesForMessage: Set<UUID> = []
    @State private var originalColorsForMessage: Set<UUID> = []
    @State private var expandedQuoteMessages: Set<UUID> = []
    @State private var manuallyCollapsedQuoteMessages: Set<UUID> = []
    @State private var manuallyExpandedMessageIds: Set<UUID> = []
    @State private var expandAllMessagesInThread: Bool = false
    @State private var loadedThreadId: UUID?
    @State private var messageHeights: [UUID: CGFloat] = [:]
    @State private var quoteSplitsByMessage: [UUID: QuoteSplitResult] = [:]
    @State private var chronologicalTimeline: [DisplayThreadEntry] = []
    @State private var extractedCountBySource: [UUID: Int] = [:]
    @State private var quoteModificationsByMessage: [UUID: [QuotedHistoryModification]] = [:]
    @State private var quotedMessageHeights: [String: CGFloat] = [:]
    @State private var allowRemoteImagesForQuoted: Set<String> = []
    @State private var originalColorsForQuoted: Set<String> = []
    @State private var manuallyExpandedQuotedIds: Set<String> = []
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    @State private var isProcessingBulkAttachments: Bool = false

    @State private var showMergeSheet: Bool = false
    @State private var showExportSheet: Bool = false
    @State private var showRemoveTicketConfirm: Bool = false

    private enum DisplayThreadEntry: Identifiable {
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

    private static let messageDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "dd.MM.yyyy, HH:mm"
        return df
    }()

    private static let messageDateWithSecondsFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "dd.MM.yyyy, HH:mm:ss"
        return df
    }()

    private var displayedEntries: [DisplayThreadEntry] {
        let source = chronologicalTimeline.isEmpty
            ? chronologicalMessages.map { DisplayThreadEntry.real($0) }
            : chronologicalTimeline
        return env.settingsStore.data.threadSortNewestFirst
            ? Array(source.reversed())
            : source
    }

    private var latestMessage: EmailMessage? {
        chronologicalMessages.max(by: { $0.date < $1.date })
    }

    private var totalTimelineCount: Int {
        max(chronologicalTimeline.count, chronologicalMessages.count)
    }

    private var isLongThread: Bool {
        totalTimelineCount > 12
    }

    private var recentFiveEntryIds: Set<String> {
        let source = chronologicalTimeline.isEmpty
            ? chronologicalMessages.map { DisplayThreadEntry.real($0) }
            : chronologicalTimeline
        return Set(source.suffix(5).map(\.id))
    }

    private func isEntryExpanded(_ entry: DisplayThreadEntry) -> Bool {
        if !isLongThread || expandAllMessagesInThread {
            return true
        }
        if recentFiveEntryIds.contains(entry.id) {
            return true
        }
        switch entry {
        case .real(let message):
            if !message.isRead || manuallyExpandedMessageIds.contains(message.id) {
                return true
            }
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if SearchHighlighter.containsMatch(in: message.subject, query: searchQuery)
                    || SearchHighlighter.containsMatch(in: message.fromAddress.formatted, query: searchQuery)
                    || SearchHighlighter.containsMatch(in: message.bodyPlain, query: searchQuery) {
                    return true
                }
            }
            return false

        case .quoted(let quoted):
            if manuallyExpandedQuotedIds.contains(quoted.id) {
                return true
            }
            if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if SearchHighlighter.containsMatch(in: quoted.senderName, query: searchQuery)
                    || (quoted.senderEmail.map { SearchHighlighter.containsMatch(in: $0, query: searchQuery) } ?? false)
                    || SearchHighlighter.containsMatch(in: quoted.bodyPlain, query: searchQuery) {
                    return true
                }
            }
            return false
        }
    }

    var body: some View {
        Group {
            if let thread, !chronologicalMessages.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        threadHeader(thread)

                        if env.settingsStore.data.threadSortNewestFirst,
                           let account, let latestMessage {
                            QuickReplyBarView(
                                account: account,
                                thread: thread,
                                latestMessage: latestMessage,
                                ticket: ticket
                            )
                        }

                        ForEach(displayedEntries) { entry in
                            switch entry {
                            case .real(let message):
                                if isEntryExpanded(entry) {
                                    messageCard(message)
                                } else {
                                    collapsedMessageCard(message)
                                }
                            case .quoted(let quoted):
                                if isEntryExpanded(entry) {
                                    quotedMessageCard(quoted)
                                } else {
                                    collapsedQuotedCard(quoted)
                                }
                            }
                        }

                        if !env.settingsStore.data.threadSortNewestFirst,
                           let account, let latestMessage {
                            QuickReplyBarView(
                                account: account,
                                thread: thread,
                                latestMessage: latestMessage,
                                ticket: ticket
                            )
                        }
                    }
                    .padding(18)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                emptyDetailState
            }
        }
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .sheet(isPresented: $showMergeSheet) {
            if let thread {
                MergeThreadSheet(
                    sourceThreadId: thread.id,
                    sourceTitle: thread.displaySubject
                ) { targetThreadId in
                    env.selectedThreadId = targetThreadId
                }
                .environment(env)
            }
        }
        .sheet(isPresented: $showExportSheet) {
            if let thread {
                ExportThreadSheet(
                    thread: thread,
                    ticket: ticket,
                    messages: chronologicalMessages,
                    attachmentsByMessage: attachmentsByMessage
                )
                .environment(env)
            }
        }
        .confirmationDialog(
            "Remove Ticket Designation?",
            isPresented: $showRemoveTicketConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove Ticket Designation", role: .destructive) {
                if let ticket {
                    Task {
                        try? await env.ticketWorkflow.removeTicketDesignation(ticketId: ticket.id)
                        env.selectedTicketId = nil
                        env.statusBannerMessage = "Usunięto oznaczenie ticketu. Wątek pozostał w poczcie."
                        env.triggerRefresh()
                    }
                }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("The ticket record and its internal notes will be removed. The email thread stays in Mail and will not be auto-converted again.")
        }
        .task(id: "\(threadId?.uuidString ?? "none")-\(ticketId?.uuidString ?? "none")-\(env.threadRefreshToken.uuidString)") {
            await loadThread()
        }
    }

    @ViewBuilder
    private func threadHeader(_ thread: EmailThread) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(SearchHighlighter.highlighted(thread.displaySubject, query: searchQuery))
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)

                    HStack(spacing: 8) {
                        if let account {
                            Label(account.emailAddress, systemImage: account.incomingProtocol == .imap ? "server.rack" : "tray.and.arrow.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let ticket {
                            TicketStatusBadge(status: ticket.status, code: ticket.displayCode)
                            TicketPriorityBadge(priority: ticket.priority)
                            if let latest = latestMessage {
                                let sla = TicketSLAEvaluator.evaluate(
                                    ticket: ticket,
                                    lastMessageDate: latest.date,
                                    lastMessageIsOutgoing: latest.isOutgoing,
                                    defaultSLAMinutes: env.settingsStore.data.defaultSLAMinutes
                                )
                                SLABadge(evaluation: sla)
                            }
                        }
                        ForEach(assignedLabels) { lbl in
                            MailLabelPill(label: lbl) {
                                Task {
                                    try? await env.labelRepository.removeLabel(threadId: thread.id, labelId: lbl.id)
                                    await loadThread()
                                    env.triggerRefresh()
                                }
                            }
                        }
                    }
                }
                Spacer()

                HStack(spacing: 6) {
                    if isLongThread {
                        Button {
                            expandAllMessagesInThread.toggle()
                        } label: {
                            Label(
                                expandAllMessagesInThread ? "Collapse older" : "Expand all (\(totalTimelineCount))",
                                systemImage: expandAllMessagesInThread ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                            )
                            .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button {
                        env.settingsStore.data.threadSortNewestFirst.toggle()
                    } label: {
                        Label(
                            env.settingsStore.data.threadSortNewestFirst ? "Newest first" : "Oldest first",
                            systemImage: "arrow.up.arrow.down"
                        )
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Toggle message sort order")

                    Button {
                        openWindow(id: "thread-window", value: ThreadWindowContext(
                            threadId: thread.id,
                            ticketId: ticket?.id
                        ))
                    } label: {
                        Image(systemName: "macwindow.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Open Thread in New Window")

                    Menu {
                        Menu("Labels") {
                            ForEach(allLabels) { lbl in
                                let hasLbl = assignedLabels.contains(where: { $0.id == lbl.id })
                                Button {
                                    Task {
                                        if hasLbl {
                                            try? await env.labelRepository.removeLabel(threadId: thread.id, labelId: lbl.id)
                                        } else {
                                            try? await env.labelRepository.assignLabel(threadId: thread.id, labelId: lbl.id)
                                        }
                                        await loadThread()
                                        env.triggerRefresh()
                                    }
                                } label: {
                                    Label(lbl.name, systemImage: hasLbl ? "checkmark.circle.fill" : lbl.symbolName)
                                }
                            }
                        }
                        Button {
                            showMergeSheet = true
                        } label: {
                            Label("Merge with Thread...", systemImage: "arrow.triangle.merge")
                        }
                        Button {
                            showExportSheet = true
                        } label: {
                            Label("Export PDF / .eml...", systemImage: "square.and.arrow.up")
                        }
                        if ticket != nil {
                            Divider()
                            Button(role: .destructive) {
                                showRemoveTicketConfirm = true
                            } label: {
                                Label("Remove Ticket Designation", systemImage: "xmark.circle")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            HStack(spacing: 8) {
                if let latestMessage {
                    if let ticket {
                        Button {
                            openWindow(id: "composer", value: ComposerDraftContext(
                                mode: .ticketReply,
                                accountId: thread.accountId,
                                threadId: thread.id,
                                referenceMessageId: latestMessage.id,
                                ticketId: ticket.id
                            ))
                        } label: {
                            Label("action.reply_all", systemImage: "arrowshape.turn.up.left.2.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button {
                            openWindow(id: "composer", value: ComposerDraftContext(
                                mode: .reply,
                                accountId: thread.accountId,
                                threadId: thread.id,
                                referenceMessageId: latestMessage.id
                            ))
                        } label: {
                            Label("action.reply", systemImage: "arrowshape.turn.up.left")
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            openWindow(id: "composer", value: ComposerDraftContext(
                                mode: .replyAll,
                                accountId: thread.accountId,
                                threadId: thread.id,
                                referenceMessageId: latestMessage.id
                            ))
                        } label: {
                            Label("action.reply_all", systemImage: "arrowshape.turn.up.left.2")
                        }
                    }

                    Button {
                        openWindow(id: "composer", value: ComposerDraftContext(
                            mode: .forward,
                            accountId: thread.accountId,
                            threadId: thread.id,
                            referenceMessageId: latestMessage.id,
                            ticketId: ticket?.id
                        ))
                    } label: {
                        Label("action.forward", systemImage: "arrowshape.turn.up.right")
                    }
                }

                Spacer()

                if let ticket {
                    Button {
                        env.jumpToTicket(ticketId: ticket.id, threadId: thread.id)
                    } label: {
                        Label("action.open_ticket", systemImage: "ticket")
                    }
                } else if let account {
                    Button {
                        Task {
                            let created = try? await env.ticketWorkflow.convertThreadToTicketManually(
                                threadId: thread.id,
                                account: account,
                                settings: env.settingsStore.data
                            )
                            if let created {
                                env.selectedTicketId = created.id
                                env.showTicketInspector = true
                            }
                            env.triggerRefresh()
                        }
                    } label: {
                        Label("action.create_ticket", systemImage: "ticket")
                    }
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func collapsedMessageCard(_ message: EmailMessage) -> some View {
        let hasFileAttachments = (attachmentsByMessage[message.id] ?? []).contains { !$0.isInline && $0.contentId == nil }

        Button {
            manuallyExpandedMessageIds.insert(message.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: message.isOutgoing ? "arrow.up.right.circle" : "person.crop.circle")
                    .font(.body)
                    .foregroundStyle(message.isOutgoing ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(SearchHighlighter.highlighted(message.fromAddress.displayNameOrEmail, query: searchQuery))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(SearchHighlighter.highlighted(message.snippet, query: searchQuery))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if hasFileAttachments {
                    Image(systemName: "paperclip")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Text(verbatim: Self.messageDateFormatter.string(from: message.date))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(Self.messageDateWithSecondsFormatter.string(from: message.date))

                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func messageCard(_ message: EmailMessage) -> some View {
        let msgAttachments = attachmentsByMessage[message.id] ?? []
        let fileAttachments = msgAttachments.filter { !$0.isInline && $0.contentId == nil }
        let cidMap = buildCIDMap(preferredMessageId: message.id)

        let rawHTML = message.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(message.bodyPlain))</pre>"
        let quoteSplit: QuoteSplitResult = {
            if let cached = quoteSplitsByMessage[message.id] {
                return cached
            }
            let priorMessages: [EmailMessage] = {
                if let idx = chronologicalMessages.firstIndex(where: { $0.id == message.id }) {
                    return Array(chronologicalMessages.prefix(idx))
                }
                return chronologicalMessages.filter { $0.id != message.id && $0.date <= message.date }
            }()
            let priorTexts = priorMessages.flatMap { prior -> [String] in
                var texts = [prior.bodyPlain]
                if let priorHTML = prior.bodyHTML {
                    texts.append(MIMEParser.stripHTMLTags(priorHTML))
                }
                return texts
            }
            return QuoteCollapseEngine.splitQuotedHistory(html: rawHTML, priorThreadPlainTexts: priorTexts)
        }()
        let isQuoteExpanded = expandedQuoteMessages.contains(message.id)
        let htmlToRender = (quoteSplit.collapsedQuoteHTML != nil && !isQuoteExpanded) ? quoteSplit.visibleHTML : rawHTML

        let hasRemoteImages = MessageWebView.containsRemoteImageReferences(in: htmlToRender)
        let allowRemote = !env.settingsStore.data.blockRemoteImagesByDefault || allowRemoteImagesForMessage.contains(message.id)
        let forceOriginal = originalColorsForMessage.contains(message.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Image(systemName: message.isOutgoing ? "arrow.up.right.circle.fill" : "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(message.isOutgoing ? Color.accentColor : Color.secondary)
                    .symbolRenderingMode(.hierarchical)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(SearchHighlighter.highlighted(message.fromAddress.displayNameOrEmail, query: searchQuery))
                            .font(.subheadline.weight(.semibold))
                        Text(SearchHighlighter.highlighted("<\(message.fromEmail)>", query: searchQuery))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !message.toAddresses.isEmpty {
                        recipientLine(label: AppLocalization.string("composer.to"), addresses: message.toAddresses)
                    }
                    if !message.ccAddresses.isEmpty {
                        recipientLine(label: AppLocalization.string("composer.cc"), addresses: message.ccAddresses)
                    }
                    if message.isOutgoing && !message.bccAddresses.isEmpty {
                        recipientLine(label: AppLocalization.string("composer.bcc"), addresses: message.bccAddresses)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(verbatim: Self.messageDateFormatter.string(from: message.date))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.primary.opacity(0.8))
                                .lineLimit(1)
                        }
                        .help(Self.messageDateWithSecondsFormatter.string(from: message.date))

                        Button {
                            if forceOriginal {
                                originalColorsForMessage.remove(message.id)
                            } else {
                                originalColorsForMessage.insert(message.id)
                            }
                        } label: {
                            Image(systemName: forceOriginal ? "sun.max.fill" : "moon.stars")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help(forceOriginal ? "Use Adaptive Dark Mode" : "Show Original Email Colors")

                        Button {
                            openWindow(id: "message-window", value: MessageWindowContext(messageId: message.id))
                        } label: {
                            Image(systemName: "macwindow.badge.plus")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help("Open Message in New Window")

                        Menu {
                            if chronologicalMessages.count > 1 {
                                Button {
                                    Task {
                                        if let splitRes = try? await env.mergeSplitService.split(
                                            messageId: message.id,
                                            createTicket: ticket != nil,
                                            settings: env.settingsStore.data
                                        ) {
                                            env.selectedThreadId = splitRes.newThread.id
                                            env.selectedTicketId = splitRes.newTicket?.id
                                            env.statusBannerMessage = "Wydzielono wiadomość do nowego wątku."
                                            env.triggerRefresh()
                                        }
                                    }
                                } label: {
                                    Label("Split into New Thread", systemImage: "arrow.triangle.branch")
                                }
                            }
                            Button {
                                exportSingleMessageEML(message, attachments: msgAttachments)
                            } label: {
                                Label("Export .eml", systemImage: "square.and.arrow.up")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    if let folder = foldersById[message.folderId] {
                        Text(folder.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .layoutPriority(1)
            }

            if !fileAttachments.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Label("Attachments (\(fileAttachments.count))", systemImage: "paperclip")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isProcessingBulkAttachments {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Button {
                        Task { await previewAllAttachments(fileAttachments, message: message) }
                    } label: {
                        Label("Preview All", systemImage: "eye")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isProcessingBulkAttachments)

                    Button {
                        Task { await downloadAllAttachments(fileAttachments, message: message) }
                    } label: {
                        Label("Download All", systemImage: "arrow.down.to.line")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isProcessingBulkAttachments)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(fileAttachments) { att in
                            attachmentChip(att, message: message, allMessageFiles: fileAttachments)
                        }
                    }
                }
            }

            if hasRemoteImages && !allowRemote {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.orange)
                    Text("Remote images are blocked to protect privacy.")
                        .font(.caption)
                    Spacer()
                    Button("action.load_remote_images") {
                        allowRemoteImagesForMessage.insert(message.id)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            let modifications = quoteModificationsByMessage[message.id] ?? []
            if !modifications.isEmpty {
                quoteModificationsBanner(modifications, isQuoteExpanded: isQuoteExpanded)
            }

            Divider()

            MessageWebView(
                htmlBody: htmlToRender,
                attachmentsByCID: cidMap,
                allowRemoteImages: allowRemote,
                forceOriginalColors: forceOriginal,
                highlightQuery: searchQuery,
                contentHeight: Binding(
                    get: { messageHeights[message.id] ?? 140 },
                    set: { messageHeights[message.id] = $0 }
                )
            )
            .frame(height: messageHeights[message.id] ?? 140)

            if let collapsedHTML = quoteSplit.collapsedQuoteHTML {
                let extractedCount = extractedCountBySource[message.id, default: 0]
                let hasQuoteMatch = !isQuoteExpanded
                    && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && SearchHighlighter.containsMatch(in: MIMEParser.stripHTMLTags(collapsedHTML), query: searchQuery)
                let turnCount = QuoteCollapseEngine.countQuotedTurns(in: collapsedHTML)
                let collapsedTitle: String = {
                    if !modifications.isEmpty {
                        return "Show quoted history (zmiany w historii)"
                    }
                    if extractedCount > 0 {
                        return hasQuoteMatch ? "Show raw quoted (match found)" : "Show raw quoted"
                    }
                    if hasQuoteMatch {
                        return "Show quoted history (match found)"
                    }
                    return turnCount > 1 ? "Show quoted history (\(turnCount))" : "Show quoted history"
                }()
                let expandedTitle = extractedCount > 0 ? "Hide raw quoted" : "Hide quoted history"
                Button {
                    if isQuoteExpanded {
                        expandedQuoteMessages.remove(message.id)
                        manuallyCollapsedQuoteMessages.insert(message.id)
                    } else {
                        manuallyCollapsedQuoteMessages.remove(message.id)
                        expandedQuoteMessages.insert(message.id)
                    }
                } label: {
                    Label(
                        isQuoteExpanded ? expandedTitle : collapsedTitle,
                        systemImage: isQuoteExpanded
                            ? "chevron.up"
                            : (!modifications.isEmpty ? "exclamationmark.triangle" : "ellipsis.rectangle")
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(!modifications.isEmpty && !isQuoteExpanded ? .orange : nil)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func quoteModificationsBanner(_ modifications: [QuotedHistoryModification], isQuoteExpanded: Bool) -> some View {
        let totalAdded = modifications.reduce(0) { $0 + $1.addedWordCount }
        let totalRemoved = modifications.reduce(0) { $0 + $1.removedWordCount }
        let affectedNames = Array(Set(modifications.map(\.affectedSenderName))).sorted().joined(separator: ", ")

        let previewLines: [(prefix: String, text: String, isAddition: Bool)] = {
            var lines: [(String, String, Bool)] = []
            for mod in modifications {
                for snippet in mod.addedSnippets where lines.count < 3 {
                    lines.append(("+", snippet, true))
                }
                for snippet in mod.removedSnippets where lines.count < 3 {
                    lines.append(("-", snippet, false))
                }
            }
            return lines
        }()

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wykryto zmiany w cytowanej historii")
                        .font(.caption.weight(.semibold))
                    let deltaText: String = {
                        var parts: [String] = []
                        if !affectedNames.isEmpty { parts.append("w wypowiedzi: \(affectedNames)") }
                        if totalAdded > 0 { parts.append("+\(totalAdded) słów") }
                        if totalRemoved > 0 { parts.append("-\(totalRemoved) słów") }
                        return parts.joined(separator: " · ")
                    }()
                    Text("\(deltaText). \(isQuoteExpanded ? "Historia cytowania została automatycznie rozwinięta." : "Rozwiń cytowaną historię poniżej, aby zobaczyć szczegóły.")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            if !previewLines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(previewLines.enumerated()), id: \.offset) { _, line in
                        Text("\(line.prefix) \(line.text)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(line.isAddition ? Color.primary : Color.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func recipientLine(label: String, addresses: [EmailAddress]) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text("\(label):")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(SearchHighlighter.highlighted(addresses.map(\.formatted).joined(separator: ", "), query: searchQuery))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func quotedRecipientLine(label: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text("\(label):")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(SearchHighlighter.highlighted(text, query: searchQuery))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func collapsedQuotedCard(_ quoted: ExtractedQuotedMessage) -> some View {
        Button {
            manuallyExpandedQuotedIds.insert(quoted.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "quote.bubble")
                    .font(.body)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(SearchHighlighter.highlighted(quoted.senderName, query: searchQuery))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    let preview = quoted.bodyPlain.isEmpty ? "(HTML)" : quoted.bodyPlain
                    Text(SearchHighlighter.highlighted(preview, query: searchQuery))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let parsedDate = quoted.parsedDate {
                    Text(verbatim: Self.messageDateFormatter.string(from: parsedDate))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(quoted.rawDateText ?? Self.messageDateWithSecondsFormatter.string(from: parsedDate))
                } else if let rawDateText = quoted.rawDateText {
                    Text(verbatim: rawDateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.24), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func quotedMessageCard(_ quoted: ExtractedQuotedMessage) -> some View {
        let cidMap = buildCIDMap(preferredMessageId: quoted.sourceMessageId)
        let hasRemoteImages = MessageWebView.containsRemoteImageReferences(in: quoted.bodyHTML)
        let allowRemote = !env.settingsStore.data.blockRemoteImagesByDefault || allowRemoteImagesForQuoted.contains(quoted.id)
        let forceOriginal = originalColorsForQuoted.contains(quoted.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Image(systemName: "quote.bubble.fill")
                    .font(.title2)
                    .foregroundStyle(Color.secondary)
                    .symbolRenderingMode(.hierarchical)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(SearchHighlighter.highlighted(quoted.senderName, query: searchQuery))
                            .font(.subheadline.weight(.semibold))
                        if let email = quoted.senderEmail, !email.isEmpty,
                           email.caseInsensitiveCompare(quoted.senderName) != .orderedSame {
                            Text(SearchHighlighter.highlighted("<\(email)>", query: searchQuery))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let toText = quoted.toText, !toText.isEmpty {
                        quotedRecipientLine(label: AppLocalization.string("composer.to"), text: toText)
                    }
                    if let ccText = quoted.ccText, !ccText.isEmpty {
                        quotedRecipientLine(label: AppLocalization.string("composer.cc"), text: ccText)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 8) {
                        if let parsedDate = quoted.parsedDate {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: Self.messageDateFormatter.string(from: parsedDate))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .lineLimit(1)
                            }
                            .help(quoted.rawDateText ?? Self.messageDateWithSecondsFormatter.string(from: parsedDate))
                        } else if let rawDateText = quoted.rawDateText, !rawDateText.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: rawDateText)
                                    .font(.caption)
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .lineLimit(1)
                            }
                        }

                        Button {
                            if forceOriginal {
                                originalColorsForQuoted.remove(quoted.id)
                            } else {
                                originalColorsForQuoted.insert(quoted.id)
                            }
                        } label: {
                            Image(systemName: forceOriginal ? "sun.max.fill" : "moon.stars")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help(forceOriginal ? "Use Adaptive Dark Mode" : "Show Original Email Colors")
                    }

                    Label("Quoted", systemImage: "text.quote")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                .layoutPriority(1)
            }

            if hasRemoteImages && !allowRemote {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.orange)
                    Text("Remote images are blocked to protect privacy.")
                        .font(.caption)
                    Spacer()
                    Button("action.load_remote_images") {
                        allowRemoteImagesForQuoted.insert(quoted.id)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            MessageWebView(
                htmlBody: quoted.bodyHTML,
                attachmentsByCID: cidMap,
                allowRemoteImages: allowRemote,
                forceOriginalColors: forceOriginal,
                highlightQuery: searchQuery,
                contentHeight: Binding(
                    get: { quotedMessageHeights[quoted.id] ?? 120 },
                    set: { quotedMessageHeights[quoted.id] = $0 }
                )
            )
            .frame(height: quotedMessageHeights[quoted.id] ?? 120)
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.secondary.opacity(0.24), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func attachmentChip(_ attachment: Attachment, message: EmailMessage, allMessageFiles: [Attachment]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.isInline ? "photo" : "doc.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.filename)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: attachment.sizeBytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if attachment.downloadState == .downloaded, let rel = attachment.localRelativePath {
                Button {
                    let urls = allMessageFiles.compactMap { att -> URL? in
                        guard att.downloadState == .downloaded, let path = att.localRelativePath else { return nil }
                        return env.attachmentStorage.fileURL(forRelativePath: path)
                    }
                    let clickedURL = env.attachmentStorage.fileURL(forRelativePath: rel)
                    quickLookURLs = urls.isEmpty ? [clickedURL] : urls
                    quickLookURL = clickedURL
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.plain)
                .help("action.quick_look")

                Button {
                    saveAttachmentWithPanel(attachment, relativePath: rel)
                } label: {
                    Image(systemName: "arrow.down.to.line")
                }
                .buttonStyle(.plain)
                .help("action.save_as")
            } else {
                Button {
                    Task {
                        if let account, let folder = foldersById[message.folderId] {
                            _ = try? await env.syncCoordinator.downloadAttachment(
                                attachment,
                                account: account,
                                folder: folder,
                                message: message
                            )
                        }
                    }
                } label: {
                    Image(systemName: "icloud.and.arrow.down")
                }
                .buttonStyle(.plain)
                .help("action.download")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var emptyDetailState: some View {
        ContentUnavailableView {
            Label("MailZ", systemImage: "envelope.open.fill")
                .symbolRenderingMode(.hierarchical)
        } description: {
            Text("Select a conversation or ticket to view its thread, or load the demo workspace.")
        } actions: {
            Button {
                Task { await env.loadDemoWorkspace() }
            } label: {
                Label("action.load_demo", systemImage: "sparkles.rectangle.stack")
            }
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }

    private func saveAttachmentWithPanel(_ attachment: Attachment, relativePath: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? env.attachmentStorage.exportAttachment(relativePath: relativePath, to: url)
        }
    }

    private func ensureDownloaded(_ attachments: [Attachment], message: EmailMessage) async -> [Attachment] {
        var resolved: [Attachment] = []
        var didDownload = false
        for att in attachments {
            if att.downloadState == .downloaded, let rel = att.localRelativePath,
               env.attachmentStorage.fileExists(forRelativePath: rel) {
                resolved.append(att)
            } else if let account, let folder = foldersById[message.folderId],
                      let fetched = try? await env.syncCoordinator.downloadAttachment(
                          att,
                          account: account,
                          folder: folder,
                          message: message
                      ) {
                resolved.append(fetched)
                didDownload = true
            }
        }
        if didDownload {
            await loadThread()
        }
        return resolved
    }

    private func previewAllAttachments(_ attachments: [Attachment], message: EmailMessage) async {
        isProcessingBulkAttachments = true
        defer { isProcessingBulkAttachments = false }

        let downloaded = await ensureDownloaded(attachments, message: message)
        let urls = downloaded.compactMap { att -> URL? in
            guard let rel = att.localRelativePath else { return nil }
            return env.attachmentStorage.fileURL(forRelativePath: rel)
        }
        guard !urls.isEmpty else {
            env.statusBannerMessage = "Brak pobranych załączników do podglądu."
            return
        }
        quickLookURLs = urls
        quickLookURL = urls.first
    }

    private func downloadAllAttachments(_ attachments: [Attachment], message: EmailMessage) async {
        isProcessingBulkAttachments = true
        defer { isProcessingBulkAttachments = false }

        let downloaded = await ensureDownloaded(attachments, message: message)
        let items: [(filename: String, relativePath: String)] = downloaded.compactMap { att in
            guard let rel = att.localRelativePath else { return nil }
            return (att.filename, rel)
        }
        guard !items.isEmpty else {
            env.statusBannerMessage = "Brak załączników do zapisania."
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Save All"
        if panel.runModal() == .OK, let dirURL = panel.url {
            if let count = try? env.attachmentStorage.exportAttachments(items, toDirectory: dirURL) {
                env.statusBannerMessage = "Zapisano \(count) załączników do „\(dirURL.lastPathComponent)”."
            }
        }
    }

    private func exportSingleMessageEML(_ message: EmailMessage, attachments: [Attachment]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
        panel.nameFieldStringValue = "\(AttachmentStorage.sanitizeFilename(message.subject)).eml"
        if panel.runModal() == .OK, let url = panel.url {
            try? ThreadExportService.exportMessageToEML(
                message: message,
                attachments: attachments,
                attachmentStorage: env.attachmentStorage,
                to: url
            )
            env.statusBannerMessage = "Wyeksportowano wiadomość do \(url.lastPathComponent)."
        }
    }

    private func buildCIDMap(preferredMessageId: UUID) -> [String: CIDAttachmentResource] {
        let toPairs: ([Attachment]) -> [(String, CIDAttachmentResource)] = { items in
            items.compactMap { att in
                guard let rawCID = att.contentId,
                      let cid = Attachment.normalizeContentId(rawCID)?.lowercased(),
                      !cid.isEmpty,
                      let rel = att.localRelativePath else {
                    return nil
                }
                let resource = CIDAttachmentResource(
                    url: env.attachmentStorage.fileURL(forRelativePath: rel),
                    mimeType: att.mimeType,
                    filename: att.filename
                )
                return (cid, resource)
            }
        }

        let threadCIDMap = Dictionary(
            toPairs(Array(attachmentsByMessage.values.joined())),
            uniquingKeysWith: { first, _ in first }
        )
        let msgCIDMap = Dictionary(
            toPairs(attachmentsByMessage[preferredMessageId] ?? []),
            uniquingKeysWith: { first, _ in first }
        )
        return threadCIDMap.merging(msgCIDMap) { _, msgVal in msgVal }
    }

    private func loadThread() async {
        let fetchedAllLabels = (try? await env.labelRepository.fetchAll()) ?? []
        if fetchedAllLabels != allLabels { allLabels = fetchedAllLabels }

        let effectiveThreadId: UUID?
        if let threadId {
            effectiveThreadId = threadId
        } else if let ticketId, let t = try? await env.ticketRepository.fetchTicket(id: ticketId) {
            effectiveThreadId = t.threadId
        } else {
            effectiveThreadId = nil
        }

        guard let effectiveThreadId,
              let fetchedThread = try? await env.mailRepository.fetchThread(id: effectiveThreadId) else {
            if thread != nil { thread = nil }
            if ticket != nil { ticket = nil }
            if account != nil { account = nil }
            if !chronologicalMessages.isEmpty { chronologicalMessages = [] }
            if !attachmentsByMessage.isEmpty { attachmentsByMessage = [:] }
            if !assignedLabels.isEmpty { assignedLabels = [] }
            if !quoteSplitsByMessage.isEmpty { quoteSplitsByMessage = [:] }
            if !chronologicalTimeline.isEmpty { chronologicalTimeline = [] }
            if !extractedCountBySource.isEmpty { extractedCountBySource = [:] }
            if !quoteModificationsByMessage.isEmpty { quoteModificationsByMessage = [:] }
            return
        }

        if fetchedThread.id != loadedThreadId {
            loadedThreadId = fetchedThread.id
            manuallyExpandedMessageIds.removeAll()
            manuallyExpandedQuotedIds.removeAll()
            expandedQuoteMessages.removeAll()
            manuallyCollapsedQuoteMessages.removeAll()
            quotedMessageHeights.removeAll()
            originalColorsForQuoted.removeAll()
            allowRemoteImagesForQuoted.removeAll()
            expandAllMessagesInThread = false
        }

        let fetchedAccount = try? await env.accountRepository.fetchAccount(id: fetchedThread.accountId)
        let fetchedTicket = try? await env.ticketRepository.fetchTicket(threadId: fetchedThread.id)
        let fetchedLabels = (try? await env.labelRepository.fetchLabels(forThreadId: fetchedThread.id)) ?? []
        let fetchedMessages = (try? await env.mailRepository.fetchMessages(threadId: fetchedThread.id)) ?? []
        let fetchedAttachments = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: fetchedMessages.map(\.id))) ?? [:]

        var fetchedFolders: [UUID: Folder] = foldersById
        if let fetchedAccount {
            let folders = (try? await env.accountRepository.fetchFolders(accountId: fetchedAccount.id)) ?? []
            fetchedFolders = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        }

        var splitsByMessage: [UUID: QuoteSplitResult] = [:]
        for (idx, msg) in fetchedMessages.enumerated() {
            let priorMessages = fetchedMessages.prefix(idx)
            let priorTexts = priorMessages.flatMap { prior -> [String] in
                var texts = [prior.bodyPlain]
                if let priorHTML = prior.bodyHTML {
                    texts.append(MIMEParser.stripHTMLTags(priorHTML))
                }
                return texts
            }
            let rawHTML = msg.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(msg.bodyPlain))</pre>"
            splitsByMessage[msg.id] = QuoteCollapseEngine.splitQuotedHistory(
                html: rawHTML,
                priorThreadPlainTexts: priorTexts
            )
        }

        let quoteAnalysis = QuoteCollapseEngine.buildExtractedQuotedMessages(
            for: fetchedMessages,
            quoteSplits: splitsByMessage
        )
        var timelineEntries: [DisplayThreadEntry] = fetchedMessages.map { .real($0) }
        timelineEntries.append(contentsOf: quoteAnalysis.extractedMessages.map { .quoted($0) })
        timelineEntries.sort { lhs, rhs in
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate < rhs.sortDate
            }
            return lhs.isQuoted && !rhs.isQuoted
        }

        if fetchedThread != thread { thread = fetchedThread }
        if fetchedAccount != account { account = fetchedAccount }
        if fetchedTicket != ticket { ticket = fetchedTicket }
        if fetchedLabels != assignedLabels { assignedLabels = fetchedLabels }
        if fetchedMessages != chronologicalMessages { chronologicalMessages = fetchedMessages }
        if fetchedAttachments != attachmentsByMessage { attachmentsByMessage = fetchedAttachments }
        if fetchedFolders != foldersById { foldersById = fetchedFolders }
        quoteSplitsByMessage = splitsByMessage
        extractedCountBySource = quoteAnalysis.extractedCountBySource
        quoteModificationsByMessage = quoteAnalysis.modificationsBySource
        for messageId in quoteAnalysis.modificationsBySource.keys where !manuallyCollapsedQuoteMessages.contains(messageId) {
            expandedQuoteMessages.insert(messageId)
        }
        chronologicalTimeline = timelineEntries
    }
}
