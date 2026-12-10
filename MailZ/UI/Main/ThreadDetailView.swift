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
    @State private var lastAppliedFingerprint: String?
    @State private var chronologicalTimeline: [DisplayThreadEntry] = []
    @State private var extractedCountBySource: [UUID: Int] = [:]
    @State private var quoteModificationsByMessage: [UUID: [QuotedHistoryModification]] = [:]
    @State private var preparedMessagesById: [UUID: PreparedMessageData] = [:]
    @State private var preparedQuotedById: [String: PreparedQuotedData] = [:]
    @State private var allowRemoteImagesForQuoted: Set<String> = []
    @State private var originalColorsForQuoted: Set<String> = []
    @State private var manuallyExpandedQuotedIds: Set<String> = []
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    @State private var isProcessingBulkAttachments: Bool = false

    @State private var showMergeSheet: Bool = false
    @State private var showExportSheet: Bool = false
    @State private var showRemoveTicketConfirm: Bool = false
    @State private var showLinkThreadSheet: Bool = false

    @State private var linkedThreads: [TicketLinkedThreadSummary] = []
    @State private var parentLinkedTickets: [ParentLinkedTicketRef] = []
    @State private var accountsById: [UUID: Account] = [:]
    @State private var linkedMessagesByThreadId: [UUID: [EmailMessage]] = [:]
    @State private var linkedTimelinesByThreadId: [UUID: [DisplayThreadEntry]] = [:]
    @State private var messageThreadIdMap: [UUID: UUID] = [:]
    @State private var activeThreadTab: ThreadDetailTab = .allCombined

    private enum ThreadDetailTab: Hashable {
        case allCombined
        case main
        case linked(UUID)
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

    private var mainChronologicalTimeline: [DisplayThreadEntry] {
        chronologicalTimeline.isEmpty
            ? chronologicalMessages.map { DisplayThreadEntry.real($0) }
            : chronologicalTimeline
    }

    private var activeChronologicalTimeline: [DisplayThreadEntry] {
        if linkedThreads.isEmpty {
            return mainChronologicalTimeline
        }
        switch activeThreadTab {
        case .main:
            return mainChronologicalTimeline
        case .linked(let lid):
            return linkedTimelinesByThreadId[lid] ?? []
        case .allCombined:
            var combined = mainChronologicalTimeline
            for linked in linkedThreads {
                if let entries = linkedTimelinesByThreadId[linked.thread.id] {
                    combined.append(contentsOf: entries)
                }
            }
            combined.sort { lhs, rhs in
                if lhs.sortDate != rhs.sortDate {
                    return lhs.sortDate < rhs.sortDate
                }
                return lhs.isQuoted && !rhs.isQuoted
            }
            return combined
        }
    }

    private var displayedEntries: [DisplayThreadEntry] {
        let source = activeChronologicalTimeline
        return env.settingsStore.data.threadSortNewestFirst
            ? Array(source.reversed())
            : source
    }

    private var latestMessage: EmailMessage? {
        chronologicalMessages.max(by: { $0.date < $1.date })
    }

    private var activeReplyThread: EmailThread? {
        if case .linked(let lid) = activeThreadTab,
           let matched = linkedThreads.first(where: { $0.thread.id == lid }) {
            return matched.thread
        }
        return thread
    }

    private var activeReplyAccount: Account? {
        if let t = activeReplyThread {
            return accountsById[t.accountId] ?? account
        }
        return account
    }

    private var activeReplyLatestMessage: EmailMessage? {
        if case .linked(let lid) = activeThreadTab {
            return linkedMessagesByThreadId[lid]?.max(by: { $0.date < $1.date })
        }
        return latestMessage
    }

    private var activeReplyTicket: Ticket? {
        if case .linked = activeThreadTab {
            return nil
        }
        return ticket
    }

    private var totalTimelineCount: Int {
        activeChronologicalTimeline.count
    }

    private var isLongThread: Bool {
        totalTimelineCount > 12
    }

    private var recentFiveEntryIds: Set<String> {
        Set(activeChronologicalTimeline.suffix(5).map(\.id))
    }

    private func originBadgeInfo(forThreadId targetThreadId: UUID) -> (text: String, isLinked: Bool)? {
        guard !linkedThreads.isEmpty, activeThreadTab == .allCombined else { return nil }
        if targetThreadId == thread?.id {
            return ("Main", false)
        }
        if let entry = linkedThreads.first(where: { $0.thread.id == targetThreadId }) {
            return (entry.link.label, true)
        }
        return nil
    }

    @ViewBuilder
    private func originBadgePill(_ info: (text: String, isLinked: Bool)) -> some View {
        Text(info.text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                (info.isLinked ? Color.indigo : Color.secondary).opacity(0.14),
                in: Capsule()
            )
            .foregroundStyle(info.isLinked ? Color.indigo : Color.secondary)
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

                        if ticket != nil && !linkedThreads.isEmpty {
                            linkedThreadsTabBar
                        }

                        if env.settingsStore.data.threadSortNewestFirst,
                           let replyAccount = activeReplyAccount,
                           let replyThread = activeReplyThread,
                           let replyLatest = activeReplyLatestMessage {
                            QuickReplyBarView(
                                account: replyAccount,
                                thread: replyThread,
                                latestMessage: replyLatest,
                                ticket: activeReplyTicket
                            )
                            .id("quickreply-top-\(replyThread.id.uuidString)-\(replyLatest.id.uuidString)")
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
                           let replyAccount = activeReplyAccount,
                           let replyThread = activeReplyThread,
                           let replyLatest = activeReplyLatestMessage {
                            QuickReplyBarView(
                                account: replyAccount,
                                thread: replyThread,
                                latestMessage: replyLatest,
                                ticket: activeReplyTicket
                            )
                            .id("quickreply-bottom-\(replyThread.id.uuidString)-\(replyLatest.id.uuidString)")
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
        .sheet(isPresented: $showLinkThreadSheet) {
            if let ticket {
                LinkThreadToTicketSheet(
                    ticket: ticket,
                    existingLinkedThreadIds: Set(linkedThreads.map(\.link.threadId))
                ) { _ in
                    Task {
                        await loadThread()
                        env.triggerRefresh([.list, .thread, .inspector])
                    }
                }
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
        .toolbar {
            if let thread, !chronologicalMessages.isEmpty {
                ToolbarItemGroup(placement: .automatic) {
                    if let replyThread = activeReplyThread,
                       let replyLatest = activeReplyLatestMessage {
                        let replyTicket = activeReplyTicket
                        if let replyTicket {
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .ticketReply,
                                    accountId: replyThread.accountId,
                                    threadId: replyThread.id,
                                    referenceMessageId: replyLatest.id,
                                    ticketId: replyTicket.id
                                ))
                            } label: {
                                Label("action.reply_all", systemImage: "arrowshape.turn.up.left.2.fill")
                            }
                            .help("action.reply_all")
                        } else {
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .reply,
                                    accountId: replyThread.accountId,
                                    threadId: replyThread.id,
                                    referenceMessageId: replyLatest.id
                                ))
                            } label: {
                                Label("action.reply", systemImage: "arrowshape.turn.up.left")
                            }
                            .help("action.reply")

                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .replyAll,
                                    accountId: replyThread.accountId,
                                    threadId: replyThread.id,
                                    referenceMessageId: replyLatest.id
                                ))
                            } label: {
                                Label("action.reply_all", systemImage: "arrowshape.turn.up.left.2")
                            }
                            .help("action.reply_all")
                        }

                        let latestHasFileAttachments = (attachmentsByMessage[replyLatest.id] ?? []).contains {
                            !Attachment.isEffectivelyInline($0, inHTML: replyLatest.bodyHTML)
                        }
                        Menu {
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .forward,
                                    accountId: replyThread.accountId,
                                    threadId: replyThread.id,
                                    referenceMessageId: replyLatest.id,
                                    ticketId: replyTicket?.id
                                ))
                            } label: {
                                Label("action.forward", systemImage: "arrowshape.turn.up.right")
                            }

                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .forward,
                                    accountId: replyThread.accountId,
                                    threadId: replyThread.id,
                                    referenceMessageId: replyLatest.id,
                                    ticketId: replyTicket?.id,
                                    includeAttachments: true
                                ))
                            } label: {
                                Label("Forward with Attachments", systemImage: "paperclip")
                            }
                            .disabled(!latestHasFileAttachments)
                        } label: {
                            Label("action.forward", systemImage: "arrowshape.turn.up.right")
                        } primaryAction: {
                            openWindow(id: "composer", value: ComposerDraftContext(
                                mode: .forward,
                                accountId: replyThread.accountId,
                                threadId: replyThread.id,
                                referenceMessageId: replyLatest.id,
                                ticketId: replyTicket?.id
                            ))
                        }
                        .help("action.forward")
                    }

                    if let ticket {
                        Button {
                            env.jumpToTicket(ticketId: ticket.id, threadId: thread.id)
                        } label: {
                            Label("action.open_ticket", systemImage: "ticket.fill")
                        }
                        .help("action.open_ticket")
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
                        .help("action.create_ticket")
                    }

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

                        if isLongThread {
                            Button {
                                expandAllMessagesInThread.toggle()
                            } label: {
                                Label(
                                    expandAllMessagesInThread ? "Collapse older" : "Expand all (\(totalTimelineCount))",
                                    systemImage: expandAllMessagesInThread ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                                )
                            }
                        }

                        Button {
                            env.settingsStore.data.threadSortNewestFirst.toggle()
                        } label: {
                            Label(
                                env.settingsStore.data.threadSortNewestFirst ? "Sort: Oldest first" : "Sort: Newest first",
                                systemImage: "arrow.up.arrow.down"
                            )
                        }

                        Button {
                            openWindow(id: "thread-window", value: ThreadWindowContext(
                                threadId: thread.id,
                                ticketId: ticket?.id
                            ))
                        } label: {
                            Label("Open Thread in New Window", systemImage: "macwindow.badge.plus")
                        }

                        Divider()

                        Button {
                            showMergeSheet = true
                        } label: {
                            Label("Merge with Thread...", systemImage: "arrow.triangle.merge")
                        }

                        if ticket != nil {
                            Button {
                                showLinkThreadSheet = true
                            } label: {
                                Label("Link Thread...", systemImage: "link.badge.plus")
                            }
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
                        Label("More", systemImage: "ellipsis.circle")
                    }
                    .help("Thread options")
                }
            }
        }
    }

    @ViewBuilder
    private func threadHeader(_ thread: EmailThread) -> some View {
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
                            defaultSLAMinutes: env.settingsStore.data.defaultSLAMinutes,
                            businessHours: env.settingsStore.data.slaBusinessHoursConfig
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
                if ticket == nil && !parentLinkedTickets.isEmpty {
                    ForEach(parentLinkedTickets) { parent in
                        Button {
                            env.jumpToTicket(ticketId: parent.ticket.id, threadId: parent.ticket.threadId)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "link")
                                    .font(.caption2)
                                Text("Linked to \(parent.ticket.displayCode) (\(parent.linkLabel))")
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.indigo.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.indigo)
                        }
                        .buttonStyle(.plain)
                        .help("Open ticket \(parent.ticket.displayCode)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var linkedThreadsTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let totalMessagesCount = chronologicalMessages.count + linkedMessagesByThreadId.values.reduce(0) { $0 + $1.count }
                tabButton(
                    title: "All (Combined)",
                    count: totalMessagesCount,
                    systemImage: "square.stack.3d.up",
                    isSelected: activeThreadTab == .allCombined
                ) {
                    activeThreadTab = .allCombined
                }

                tabButton(
                    title: "Main",
                    count: chronologicalMessages.count,
                    systemImage: "envelope",
                    isSelected: activeThreadTab == .main
                ) {
                    activeThreadTab = .main
                }

                ForEach(linkedThreads) { entry in
                    tabButton(
                        title: entry.link.label,
                        count: entry.thread.messageCount,
                        systemImage: "link",
                        isSelected: activeThreadTab == .linked(entry.thread.id),
                        tooltip: "\(entry.thread.displaySubject) — \(entry.thread.participantSummary)"
                    ) {
                        activeThreadTab = .linked(entry.thread.id)
                    }
                }

                Button {
                    showLinkThreadSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Link Thread to Ticket")
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder
    private func tabButton(
        title: String,
        count: Int,
        systemImage: String,
        isSelected: Bool,
        tooltip: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption2)
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(isSelected ? .accentColor : .secondary)
        .help(tooltip ?? title)
    }

    @ViewBuilder
    private func collapsedMessageCard(_ message: EmailMessage) -> some View {
        let hasFileAttachments: Bool = {
            if let prepared = preparedMessagesById[message.id] {
                return !prepared.fileAttachments.isEmpty
            }
            return (attachmentsByMessage[message.id] ?? []).contains {
                !Attachment.isEffectivelyInline($0, inHTML: message.bodyHTML)
            }
        }()

        Button {
            manuallyExpandedMessageIds.insert(message.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: message.isOutgoing ? "arrow.up.right.circle" : "person.crop.circle")
                    .font(.body)
                    .foregroundStyle(message.isOutgoing ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(SearchHighlighter.highlighted(message.fromAddress.displayNameOrEmail, query: searchQuery))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if let badge = originBadgeInfo(forThreadId: message.threadId) {
                            originBadgePill(badge)
                        }
                    }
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
        let prepared = preparedMessagesById[message.id]
        let fileAttachments = prepared?.fileAttachments ?? (attachmentsByMessage[message.id] ?? []).filter {
            !Attachment.isEffectivelyInline($0, inHTML: message.bodyHTML)
        }
        let cidMap = prepared?.cidMap ?? [:]
        let quoteSplit = prepared?.quoteSplit ?? QuoteSplitResult(
            visibleHTML: message.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(message.bodyPlain))</pre>",
            collapsedQuoteHTML: nil
        )
        let isQuoteExpanded = expandedQuoteMessages.contains(message.id)
        let hasCollapsedQuote = (quoteSplit.collapsedQuoteHTML != nil)

        let hasRemoteImages: Bool = {
            if let prepared {
                return (hasCollapsedQuote && !isQuoteExpanded) ? prepared.hasRemoteImagesVisible : prepared.hasRemoteImagesRaw
            }
            return false
        }()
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
                        if let badge = originBadgeInfo(forThreadId: message.threadId) {
                            originBadgePill(badge)
                        }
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
                            let msgTicketId: UUID? = (message.threadId == thread?.id) ? ticket?.id : nil
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: msgTicketId != nil ? .ticketReply : .reply,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: msgTicketId
                                ))
                            } label: {
                                Label("action.reply", systemImage: "arrowshape.turn.up.left")
                            }
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: msgTicketId != nil ? .ticketReply : .replyAll,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: msgTicketId
                                ))
                            } label: {
                                Label("action.reply_all", systemImage: "arrowshape.turn.up.left.2")
                            }
                            Divider()
                            Button {
                                openWindow(id: "composer", value: ComposerDraftContext(
                                    mode: .forward,
                                    accountId: message.accountId,
                                    threadId: message.threadId,
                                    referenceMessageId: message.id,
                                    ticketId: msgTicketId
                                ))
                            } label: {
                                Label("action.forward", systemImage: "arrowshape.turn.up.right")
                            }
                            if !fileAttachments.isEmpty {
                                Button {
                                    openWindow(id: "composer", value: ComposerDraftContext(
                                        mode: .forward,
                                        accountId: message.accountId,
                                        threadId: message.threadId,
                                        referenceMessageId: message.id,
                                        ticketId: msgTicketId,
                                        includeAttachments: true
                                    ))
                                } label: {
                                    Label("Forward with Attachments", systemImage: "paperclip")
                                }
                            }
                            Divider()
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
                                exportSingleMessageEML(message, attachments: attachmentsByMessage[message.id] ?? [])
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

            if let prepared,
               prepared.isPurePlainText,
               !forceOriginal,
               !(isQuoteExpanded && hasCollapsedQuote) {
                Text(SearchHighlighter.highlighted(prepared.visiblePlainText, query: searchQuery))
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            } else {
                let sanitizedBody: String = {
                    if let prepared {
                        return (hasCollapsedQuote && !isQuoteExpanded) ? prepared.sanitizedVisibleHTML : prepared.sanitizedRawHTML
                    }
                    let fallbackHTML = (hasCollapsedQuote && !isQuoteExpanded)
                        ? quoteSplit.visibleHTML
                        : (message.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(AttributionBuilder.escapeHTML(message.bodyPlain))</pre>")
                    return MessageHTMLRenderer.sanitizeAndRewriteCID(fallbackHTML)
                }()
                let renderedDoc = MessageHTMLRenderer.wrapHTMLDocument(
                    sanitizedBodyHTML: sanitizedBody,
                    forceOriginalColors: forceOriginal
                )
                let msgContentKey = "\(prepared?.contentFingerprint ?? message.id.uuidString)-\(isQuoteExpanded)-\(forceOriginal)"
                let heightCacheKey = "msg-\(message.id.uuidString)-\(isQuoteExpanded)-\(forceOriginal)"

                MessageBodyWebViewBox(
                    htmlBody: sanitizedBody,
                    preRenderedDocumentHTML: renderedDoc,
                    contentKey: msgContentKey,
                    attachmentsByCID: cidMap,
                    allowRemoteImages: allowRemote,
                    forceOriginalColors: forceOriginal,
                    highlightQuery: searchQuery,
                    cacheKey: heightCacheKey,
                    defaultHeight: 140
                )
            }

            if quoteSplit.collapsedQuoteHTML != nil {
                let extractedCount = extractedCountBySource[message.id, default: 0]
                let hasQuoteMatch = !isQuoteExpanded
                    && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && (prepared?.collapsedQuotePlain.map { SearchHighlighter.containsMatch(in: $0, query: searchQuery) } ?? false)
                let turnCount = prepared?.collapsedQuoteTurnCount ?? 1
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
                    HStack(spacing: 6) {
                        Text(SearchHighlighter.highlighted(quoted.senderName, query: searchQuery))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if let srcThreadId = messageThreadIdMap[quoted.sourceMessageId],
                           let badge = originBadgeInfo(forThreadId: srcThreadId) {
                            originBadgePill(badge)
                        }
                    }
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
        let prepared = preparedQuotedById[quoted.id]
        let cidMap = prepared?.cidMap ?? [:]
        let hasRemoteImages = prepared?.hasRemoteImages ?? false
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
                        if let srcThreadId = messageThreadIdMap[quoted.sourceMessageId],
                           let badge = originBadgeInfo(forThreadId: srcThreadId) {
                            originBadgePill(badge)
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

            let sanitizedQuotedBody = prepared?.sanitizedHTML ?? MessageHTMLRenderer.sanitizeAndRewriteCID(quoted.bodyHTML)
            let renderedQuotedDoc = MessageHTMLRenderer.wrapHTMLDocument(
                sanitizedBodyHTML: sanitizedQuotedBody,
                forceOriginalColors: forceOriginal
            )
            let qContentKey = "\(prepared?.contentFingerprint ?? quoted.id)-\(forceOriginal)"
            let qHeightCacheKey = "quoted-\(quoted.id)-\(forceOriginal)"

            MessageBodyWebViewBox(
                htmlBody: sanitizedQuotedBody,
                preRenderedDocumentHTML: renderedQuotedDoc,
                contentKey: qContentKey,
                attachmentsByCID: cidMap,
                allowRemoteImages: allowRemote,
                forceOriginalColors: forceOriginal,
                highlightQuery: searchQuery,
                cacheKey: qHeightCacheKey,
                defaultHeight: 120
            )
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
                        if let msgAccount = accountsById[message.accountId] ?? account,
                           let folder = foldersById[message.folderId] {
                            _ = try? await env.syncCoordinator.downloadAttachment(
                                attachment,
                                account: msgAccount,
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
        .onDrag {
            if let dragURL = env.attachmentStorage.dragFileURL(for: attachment) {
                return NSItemProvider(contentsOf: dragURL) ?? NSItemProvider()
            }
            return NSItemProvider()
        }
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
            } else if let msgAccount = accountsById[message.accountId] ?? account,
                      let folder = foldersById[message.folderId],
                      let fetched = try? await env.syncCoordinator.downloadAttachment(
                          att,
                          account: msgAccount,
                          folder: folder,
                          message: message
                      ) {
                resolved.append(fetched)
                didDownload = true
            }
        }
        if didDownload {
            if let tid = thread?.id {
                ThreadSnapshotCache.shared.invalidate(threadId: tid)
            }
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

    private func applyPreparedSnapshot(_ snapshot: PreparedThreadSnapshot, resetUIState: Bool) {
        if resetUIState {
            loadedThreadId = snapshot.thread.id
            activeThreadTab = .allCombined
            manuallyExpandedMessageIds.removeAll()
            manuallyExpandedQuotedIds.removeAll()
            expandedQuoteMessages.removeAll()
            manuallyCollapsedQuoteMessages.removeAll()
            originalColorsForQuoted.removeAll()
            allowRemoteImagesForQuoted.removeAll()
            expandAllMessagesInThread = false
        }

        if case .linked(let activeLinkedId) = activeThreadTab,
           !snapshot.linkedThreads.contains(where: { $0.thread.id == activeLinkedId }) {
            activeThreadTab = .allCombined
        }

        if snapshot.thread != thread { thread = snapshot.thread }
        if snapshot.account != account { account = snapshot.account }
        if snapshot.ticket != ticket { ticket = snapshot.ticket }
        if snapshot.assignedLabels != assignedLabels { assignedLabels = snapshot.assignedLabels }
        if snapshot.chronologicalMessages != chronologicalMessages { chronologicalMessages = snapshot.chronologicalMessages }
        if snapshot.attachmentsByMessage != attachmentsByMessage { attachmentsByMessage = snapshot.attachmentsByMessage }
        if snapshot.foldersById != foldersById { foldersById = snapshot.foldersById }
        accountsById = snapshot.accountsById
        linkedThreads = snapshot.linkedThreads
        parentLinkedTickets = snapshot.parentLinkedTickets
        linkedMessagesByThreadId = snapshot.linkedMessagesByThreadId
        linkedTimelinesByThreadId = snapshot.linkedTimelinesByThreadId
        messageThreadIdMap = snapshot.messageThreadIdMap
        preparedMessagesById = snapshot.preparedMessagesById
        preparedQuotedById = snapshot.preparedQuotedById
        extractedCountBySource = snapshot.extractedCountBySource
        quoteModificationsByMessage = snapshot.quoteModificationsByMessage
        for messageId in snapshot.quoteModificationsByMessage.keys where !manuallyCollapsedQuoteMessages.contains(messageId) {
            expandedQuoteMessages.insert(messageId)
        }
        chronologicalTimeline = snapshot.mainTimeline
        lastAppliedFingerprint = snapshot.cacheFingerprint
    }

    private func loadThread() async {
        // Immediate 0ms paint from in-memory LRU cache when switching threads
        if let requestedThreadId = threadId,
           requestedThreadId != loadedThreadId,
           let cached = ThreadSnapshotCache.shared.get(threadId: requestedThreadId) {
            applyPreparedSnapshot(cached, resetUIState: true)
        }

        let fetchedAllLabels = (try? await env.labelRepository.fetchAll()) ?? []
        if Task.isCancelled { return }
        if fetchedAllLabels != allLabels { allLabels = fetchedAllLabels }

        let effectiveThreadId: UUID?
        if let threadId {
            effectiveThreadId = threadId
        } else if let ticketId, let t = try? await env.ticketRepository.fetchTicket(id: ticketId) {
            effectiveThreadId = t.threadId
        } else {
            effectiveThreadId = nil
        }

        if Task.isCancelled { return }

        guard let effectiveThreadId,
              let fetchedThread = try? await env.mailRepository.fetchThread(id: effectiveThreadId) else {
            if Task.isCancelled { return }
            loadedThreadId = nil
            lastAppliedFingerprint = nil
            if thread != nil { thread = nil }
            if ticket != nil { ticket = nil }
            if account != nil { account = nil }
            if !chronologicalMessages.isEmpty { chronologicalMessages = [] }
            if !attachmentsByMessage.isEmpty { attachmentsByMessage = [:] }
            if !assignedLabels.isEmpty { assignedLabels = [] }
            if !chronologicalTimeline.isEmpty { chronologicalTimeline = [] }
            if !extractedCountBySource.isEmpty { extractedCountBySource = [:] }
            if !quoteModificationsByMessage.isEmpty { quoteModificationsByMessage = [:] }
            if !preparedMessagesById.isEmpty { preparedMessagesById = [:] }
            if !preparedQuotedById.isEmpty { preparedQuotedById = [:] }
            if !linkedThreads.isEmpty { linkedThreads = [] }
            if !parentLinkedTickets.isEmpty { parentLinkedTickets = [] }
            if !accountsById.isEmpty { accountsById = [:] }
            if !linkedMessagesByThreadId.isEmpty { linkedMessagesByThreadId = [:] }
            if !linkedTimelinesByThreadId.isEmpty { linkedTimelinesByThreadId = [:] }
            if !messageThreadIdMap.isEmpty { messageThreadIdMap = [:] }
            return
        }

        let isNewThreadSwitch = (fetchedThread.id != loadedThreadId)

        let fetchedAccount = try? await env.accountRepository.fetchAccount(id: fetchedThread.accountId)
        let fetchedTicket = try? await env.ticketRepository.fetchTicket(threadId: fetchedThread.id)
        let fetchedLabels = (try? await env.labelRepository.fetchLabels(forThreadId: fetchedThread.id)) ?? []
        let fetchedMessages = (try? await env.mailRepository.fetchMessages(threadId: fetchedThread.id)) ?? []
        var fetchedAttachments = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: fetchedMessages.map(\.id))) ?? [:]

        if Task.isCancelled { return }

        let fetchedLinked: [TicketLinkedThreadSummary]
        if let fetchedTicket {
            fetchedLinked = (try? await env.ticketRepository.fetchLinkedThreads(ticketId: fetchedTicket.id)) ?? []
        } else {
            fetchedLinked = []
        }

        let fetchedParentTickets: [ParentLinkedTicketRef]
        if fetchedTicket == nil {
            let rawParents = (try? await env.ticketRepository.fetchTicketsLinkedTo(threadId: fetchedThread.id)) ?? []
            fetchedParentTickets = rawParents.map { ParentLinkedTicketRef(ticket: $0.ticket, linkLabel: $0.linkLabel) }
        } else {
            fetchedParentTickets = []
        }

        var nextAccountsById: [UUID: Account] = [:]
        if let fetchedAccount {
            nextAccountsById[fetchedAccount.id] = fetchedAccount
        }
        var fetchedFolders: [UUID: Folder] = foldersById
        var loadedAccountIds = Set<UUID>()
        if let fetchedAccount {
            let folders = (try? await env.accountRepository.fetchFolders(accountId: fetchedAccount.id)) ?? []
            for f in folders { fetchedFolders[f.id] = f }
            loadedAccountIds.insert(fetchedAccount.id)
        }

        var nextLinkedMessages: [UUID: [EmailMessage]] = [:]
        for entry in fetchedLinked {
            if Task.isCancelled { return }
            let lThread = entry.thread
            if !loadedAccountIds.contains(lThread.accountId) {
                loadedAccountIds.insert(lThread.accountId)
                if let lAcc = try? await env.accountRepository.fetchAccount(id: lThread.accountId) {
                    nextAccountsById[lAcc.id] = lAcc
                }
                let lFolders = (try? await env.accountRepository.fetchFolders(accountId: lThread.accountId)) ?? []
                for f in lFolders { fetchedFolders[f.id] = f }
            }

            let lMsgs = (try? await env.mailRepository.fetchMessages(threadId: lThread.id)) ?? []
            nextLinkedMessages[lThread.id] = lMsgs
            let lAtts = (try? await env.mailRepository.fetchAttachmentsMap(messageIds: lMsgs.map(\.id))) ?? [:]
            for (mid, atts) in lAtts {
                fetchedAttachments[mid] = atts
            }
        }

        if Task.isCancelled { return }

        let fingerprint = ThreadPreparationService.computeFingerprint(
            thread: fetchedThread,
            ticket: fetchedTicket,
            assignedLabels: fetchedLabels,
            messages: fetchedMessages,
            attachmentsByMessage: fetchedAttachments,
            linkedThreads: fetchedLinked,
            parentLinkedTickets: fetchedParentTickets,
            linkedMessagesByThreadId: nextLinkedMessages
        )

        if !isNewThreadSwitch && fingerprint == lastAppliedFingerprint {
            return
        }

        if let cached = ThreadSnapshotCache.shared.get(threadId: fetchedThread.id),
           cached.cacheFingerprint == fingerprint {
            applyPreparedSnapshot(cached, resetUIState: isNewThreadSwitch)
            return
        }

        let storage = env.attachmentStorage
        let snapshot = try? await Task.detached(priority: .userInitiated) {
            try ThreadPreparationService.prepare(
                thread: fetchedThread,
                account: fetchedAccount,
                ticket: fetchedTicket,
                assignedLabels: fetchedLabels,
                messages: fetchedMessages,
                attachmentsByMessage: fetchedAttachments,
                foldersById: fetchedFolders,
                accountsById: nextAccountsById,
                linkedThreads: fetchedLinked,
                parentLinkedTickets: fetchedParentTickets,
                linkedMessagesByThreadId: nextLinkedMessages,
                attachmentStorage: storage,
                cacheFingerprint: fingerprint
            )
        }.value

        if Task.isCancelled { return }
        guard let snapshot else { return }

        ThreadSnapshotCache.shared.store(snapshot)
        applyPreparedSnapshot(snapshot, resetUIState: isNewThreadSwitch)
    }
}

@MainActor
final class MessageHeightCache {
    static let shared = MessageHeightCache()

    private var heights: [String: CGFloat] = [:]
    private var order: [String] = []
    private let capacity = 500

    func clear() {
        heights.removeAll()
        order.removeAll()
    }

    func height(for key: String, default fallback: CGFloat) -> CGFloat {
        heights[key] ?? fallback
    }

    func setHeight(_ value: CGFloat, for key: String) {
        heights[key] = value
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
        while order.count > capacity {
            let oldest = order.removeFirst()
            heights.removeValue(forKey: oldest)
        }
    }
}

private struct MessageBodyWebViewBox: View {
    let htmlBody: String
    let preRenderedDocumentHTML: String?
    let contentKey: String
    let attachmentsByCID: [String: CIDAttachmentResource]
    let allowRemoteImages: Bool
    let forceOriginalColors: Bool
    let highlightQuery: String
    let cacheKey: String
    let defaultHeight: CGFloat

    @State private var height: CGFloat

    init(
        htmlBody: String,
        preRenderedDocumentHTML: String?,
        contentKey: String,
        attachmentsByCID: [String: CIDAttachmentResource],
        allowRemoteImages: Bool,
        forceOriginalColors: Bool,
        highlightQuery: String,
        cacheKey: String,
        defaultHeight: CGFloat = 140
    ) {
        self.htmlBody = htmlBody
        self.preRenderedDocumentHTML = preRenderedDocumentHTML
        self.contentKey = contentKey
        self.attachmentsByCID = attachmentsByCID
        self.allowRemoteImages = allowRemoteImages
        self.forceOriginalColors = forceOriginalColors
        self.highlightQuery = highlightQuery
        self.cacheKey = cacheKey
        self.defaultHeight = defaultHeight
        _height = State(initialValue: MessageHeightCache.shared.height(for: cacheKey, default: defaultHeight))
    }

    var body: some View {
        MessageWebView(
            htmlBody: htmlBody,
            attachmentsByCID: attachmentsByCID,
            allowRemoteImages: allowRemoteImages,
            forceOriginalColors: forceOriginalColors,
            highlightQuery: highlightQuery,
            preRenderedDocumentHTML: preRenderedDocumentHTML,
            contentKey: contentKey,
            contentHeight: $height
        )
        .frame(height: height)
        .onChange(of: height) { _, newValue in
            MessageHeightCache.shared.setHeight(newValue, for: cacheKey)
        }
        .onChange(of: cacheKey) { _, newKey in
            height = MessageHeightCache.shared.height(for: newKey, default: defaultHeight)
        }
    }
}
