import SwiftUI

struct ConversationListView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow

    let selection: SidebarSelection?
    @Binding var selectedThreadId: UUID?
    @Binding var selectedTicketId: UUID?
    let searchQuery: String

    @State private var threadItems: [ThreadListItem] = []
    @State private var ticketItems: [TicketListItem] = []
    @State private var drafts: [EmailDraft] = []
    @State private var headerTitle: String = AppLocalization.string("sidebar.unified_inbox")
    @State private var hasMoreItems: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var lastFilterKey: String = ""
    @State private var currentFolder: Folder?
    @State private var currentAccount: Account?
    @State private var allAccounts: [Account] = []
    @State private var availableLabels: [MailLabel] = []
    @State private var selectedThreadIds: Set<UUID> = []
    @State private var selectedTicketIds: Set<UUID> = []
    @State private var isSelectionMode: Bool = false
    @State private var activeFilterSpec = ConversationFilterSpec()
    @State private var activeSavedFilter: SavedFilter? = nil
    @State private var showFilterSheet: Bool = false
    private let pageSize: Int = 100

    private struct LoadTrigger: Equatable {
        let selection: SidebarSelection?
        let searchQuery: String
        let refreshToken: UUID
        let defaultSLAMinutes: Int
        let filterSpec: ConversationFilterSpec
    }

    private var hasActiveFilterOrSort: Bool {
        activeFilterSpec.hasActiveConditions || !activeFilterSpec.isDefaultSort
    }

    private var effectiveFilterSpecForQuery: ConversationFilterSpec? {
        if case .savedFilter = selection {
            return activeFilterSpec
        }
        return hasActiveFilterOrSort ? activeFilterSpec : nil
    }

    private var activeSelectionCount: Int {
        if selection?.isTicketMode == true {
            return selectedTicketIds.count
        }
        return selectedThreadIds.count
    }

    private var visibleItemCount: Int {
        if selection?.isTicketMode == true {
            return ticketItems.count
        }
        return threadItems.count
    }

    private var supportsMultiSelectAndMarkRead: Bool {
        selection != .drafts && selection != .contacts
    }

    var body: some View {
        Group {
            if selection == .drafts {
                draftsListContent
            } else if selection?.isTicketMode == true {
                ticketListContent
            } else {
                mailThreadListContent
            }
        }
        .navigationTitle(headerTitle)
        .toolbar {
            if supportsMultiSelectAndMarkRead {
                ToolbarItemGroup(placement: .automatic) {
                    filterToolbarButton
                    sortToolbarMenu
                    selectToolbarButton
                    markAllReadToolbarItem
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if supportsMultiSelectAndMarkRead && (isSelectionMode || activeSelectionCount > 1 || hasActiveFilterOrSort) {
                listTopContextStrip
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if supportsMultiSelectAndMarkRead && (isSelectionMode || activeSelectionCount > 1) {
                bulkActionBar
            }
        }
        .onChange(of: selection) { _, _ in
            isSelectionMode = false
            selectedThreadIds.removeAll()
            selectedTicketIds.removeAll()
            activeSavedFilter = nil
            activeFilterSpec = ConversationFilterSpec()
        }
        .task(id: LoadTrigger(
            selection: selection,
            searchQuery: searchQuery,
            refreshToken: env.listRefreshToken,
            defaultSLAMinutes: env.settingsStore.data.defaultSLAMinutes,
            filterSpec: activeFilterSpec
        )) {
            await loadList()
        }
        .sheet(isPresented: $showFilterSheet) {
            FilterBuilderSheet(
                initialSpec: activeFilterSpec,
                editingSavedFilter: activeSavedFilter,
                defaultSaveAsView: false,
                onApply: { newSpec in
                    activeFilterSpec = newSpec
                },
                onSaved: { saved in
                    activeSavedFilter = saved
                    activeFilterSpec = saved.filterSpec
                }
            )
        }
    }

    // MARK: - Drafts List Mode

    private var draftsListContent: some View {
        List {
            ForEach(drafts) { draft in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        openWindow(id: "composer", value: ComposerDraftContext(
                            existingDraftId: draft.id,
                            mode: draft.composerMode
                        ))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                let recipientsText = draft.toAddresses.isEmpty
                                    ? "(No Recipients)"
                                    : draft.toAddresses.map(\.displayNameOrEmail).joined(separator: ", ")
                                Text(SearchHighlighter.highlighted(recipientsText, query: searchQuery))
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(verbatim: AppLocalization.formatShortDateTime(draft.updatedAt))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            let draftSubject = draft.subject.isEmpty ? "(No Subject)" : draft.subject
                            Text(SearchHighlighter.highlighted(draftSubject, query: searchQuery))
                                .font(.callout)
                                .lineLimit(1)
                            Text(SearchHighlighter.highlighted(MIMEParser.stripHTMLTags(draft.bodyHTML), query: searchQuery))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        Task { await deleteDraft(draft) }
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Delete Draft")
                    .padding(.top, 4)
                }
                .contextMenu {
                    Button("Open Draft") {
                        openWindow(id: "composer", value: ComposerDraftContext(
                            existingDraftId: draft.id,
                            mode: draft.composerMode
                        ))
                    }
                    Button(role: .destructive) {
                        Task { await deleteDraft(draft) }
                    } label: {
                        Label("action.delete", systemImage: "trash")
                    }
                }
            }

            if hasMoreItems {
                loadMoreFooterRow
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !drafts.isEmpty {
                VStack(spacing: 0) {
                    HStack {
                        Text("\(drafts.count) drafts")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(role: .destructive) {
                            Task { await deleteAllDrafts() }
                        } label: {
                            Label("Delete All", systemImage: "trash")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.bar)
                    Divider()
                }
            }
        }
        .overlay {
            if drafts.isEmpty {
                ContentUnavailableView(
                    "No Drafts",
                    systemImage: "doc.text",
                    description: Text("Drafts auto-save while composing messages.")
                )
            }
        }
    }

    private func deleteDraft(_ draft: EmailDraft) async {
        drafts.removeAll { $0.id == draft.id }
        try? await env.draftRepository.delete(id: draft.id)
        env.triggerRefresh([.sidebar, .list])
    }

    private func deleteAllDrafts() async {
        drafts.removeAll()
        hasMoreItems = false
        try? await env.draftRepository.deleteAll()
        env.triggerRefresh([.sidebar, .list])
    }

    // MARK: - Top Toolbar Controls & Contextual Selection/Filter Strip

    private var filterToolbarButton: some View {
        let count = activeFilterSpec.conditions.count
        return Button {
            showFilterSheet = true
        } label: {
            Label(
                count > 0 ? "Filter (\(count))" : "Filter",
                systemImage: count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
            )
            .foregroundStyle(count > 0 ? Color.accentColor : Color.primary)
        }
        .help("Filter & save view")
    }

    private var sortToolbarMenu: some View {
        Menu {
            ForEach(ConversationSortField.allCases) { field in
                Button {
                    if activeFilterSpec.sortField == field {
                        activeFilterSpec.sortAscending.toggle()
                    } else {
                        activeFilterSpec.sortField = field
                        activeFilterSpec.sortAscending = false
                    }
                } label: {
                    HStack {
                        Text(field.displayTitle)
                        if activeFilterSpec.sortField == field {
                            Spacer()
                            Image(systemName: activeFilterSpec.sortAscending ? "arrow.up" : "arrow.down")
                        }
                    }
                }
            }
            Divider()
            Button {
                activeFilterSpec.sortAscending.toggle()
            } label: {
                Label(
                    activeFilterSpec.sortAscending ? "Ascending" : "Descending",
                    systemImage: activeFilterSpec.sortAscending ? "arrow.up" : "arrow.down"
                )
            }
        } label: {
            Label(
                activeFilterSpec.isDefaultSort ? "Sort" : activeFilterSpec.sortField.displayTitle,
                systemImage: "arrow.up.arrow.down"
            )
        }
        .help("Sort conversations")
    }

    private var selectToolbarButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                isSelectionMode.toggle()
                if !isSelectionMode && activeSelectionCount <= 1 {
                    if selection?.isTicketMode == true {
                        selectedTicketIds = selectedTicketId.map { [$0] } ?? []
                    } else {
                        selectedThreadIds = selectedThreadId.map { [$0] } ?? []
                    }
                }
            }
        } label: {
            Label(
                isSelectionMode ? "Done" : "Select",
                systemImage: isSelectionMode ? "checkmark.circle.fill" : "checkmark.circle"
            )
            .foregroundStyle(isSelectionMode ? Color.accentColor : Color.primary)
        }
        .help(isSelectionMode ? "Exit selection mode" : "Select multiple conversations")
    }

    @ViewBuilder
    private var markAllReadToolbarItem: some View {
        switch selection {
        case .accountInbox:
            if let acc = currentAccount {
                Menu {
                    if let folder = currentFolder {
                        Button {
                            Task {
                                await env.markAllRead(
                                    folderId: folder.id,
                                    folderName: "\(acc.displayName) — \(folder.displayName)"
                                )
                            }
                        } label: {
                            Label("Mark Inbox as Read", systemImage: "envelope.open")
                        }
                    }
                    Button {
                        Task {
                            await env.markAllRead(accountId: acc.id, accountName: acc.displayName)
                        }
                    } label: {
                        Label("Mark Entire Account as Read", systemImage: "envelope.open.fill")
                    }
                } label: {
                    Label("Mark All Read", systemImage: "envelope.open")
                }
                .help("Mark all messages as read for \(acc.displayName)")
            }
        case .folder:
            if let folder = currentFolder {
                let prefix = currentAccount.map { "\($0.displayName) — " } ?? ""
                Button {
                    Task {
                        await env.markAllRead(folderId: folder.id, folderName: "\(prefix)\(folder.displayName)")
                    }
                } label: {
                    Label("Mark All Read", systemImage: "envelope.open")
                }
                .help("Mark all messages in \(folder.displayName) as read")
            }
        default:
            if !allAccounts.isEmpty {
                Menu {
                    ForEach(allAccounts) { account in
                        Button {
                            Task {
                                await env.markAllRead(accountId: account.id, accountName: account.displayName)
                            }
                        } label: {
                            Label(account.displayName, systemImage: "envelope.open")
                        }
                    }
                } label: {
                    Label("Mark All Read", systemImage: "envelope.open")
                }
                .help("Mark all as read per mailbox")
            }
        }
    }

    private var listTopContextStrip: some View {
        VStack(spacing: 0) {
            if isSelectionMode || activeSelectionCount > 1 {
                HStack(spacing: 8) {
                    if visibleItemCount > 0 {
                        Button(activeSelectionCount == visibleItemCount ? "None" : "All") {
                            if activeSelectionCount == visibleItemCount {
                                clearMultiSelection()
                            } else {
                                selectAllVisible()
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                    }

                    Text("\(activeSelectionCount) selected")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button("Done") {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isSelectionMode = false
                            if activeSelectionCount <= 1 {
                                if selection?.isTicketMode == true {
                                    selectedTicketIds = selectedTicketId.map { [$0] } ?? []
                                } else {
                                    selectedThreadIds = selectedThreadId.map { [$0] } ?? []
                                }
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.bar)
            }

            if hasActiveFilterOrSort {
                if isSelectionMode || activeSelectionCount > 1 {
                    Divider()
                }
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let sf = activeSavedFilter {
                        Text(sf.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    if activeFilterSpec.hasActiveConditions {
                        let opText = activeFilterSpec.matchMode == .all ? "AND" : "OR"
                        Text("\(activeFilterSpec.conditions.count) filter\(activeFilterSpec.conditions.count == 1 ? "" : "s") (\(opText))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !activeFilterSpec.isDefaultSort {
                        Text("\(activeFilterSpec.sortField.displayTitle) \(activeFilterSpec.sortAscending ? "Asc" : "Desc")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Edit") {
                        showFilterSheet = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    Button("Clear") {
                        activeFilterSpec = ConversationFilterSpec()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.bar.opacity(0.6))
            }

            Divider()
        }
    }

    private var bulkActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if selection?.isTicketMode == true {
                        let targetIds = Array(selectedTicketIds)
                        let targetTickets = ticketItems.filter { selectedTicketIds.contains($0.ticket.id) }
                        let targetThreadIds = Array(Set(targetTickets.map(\.ticket.threadId)))

                        Button {
                            Task {
                                await env.setThreadsRead(targetThreadIds, isRead: true)
                            }
                        } label: {
                            Label("Read", systemImage: "envelope.open")
                        }
                        .disabled(targetThreadIds.isEmpty)

                        Button {
                            Task {
                                await env.setThreadsRead(targetThreadIds, isRead: false)
                            }
                        } label: {
                            Label("Unread", systemImage: "envelope.badge")
                        }
                        .disabled(targetThreadIds.isEmpty)

                        Menu {
                            ForEach(TicketStatus.allCases, id: \.self) { status in
                                Button {
                                    Task {
                                        for id in targetIds {
                                            _ = try? await env.ticketWorkflow.updateStatus(ticketId: id, to: status)
                                        }
                                        env.triggerRefresh()
                                    }
                                } label: {
                                    Label(status.localizedTitle, systemImage: status.systemImage)
                                }
                            }
                        } label: {
                            Label("Status", systemImage: "checklist")
                        }
                        .disabled(targetIds.isEmpty)

                        Menu {
                            ForEach(TicketPriority.allCases, id: \.self) { priority in
                                Button {
                                    Task {
                                        for id in targetIds {
                                            _ = try? await env.ticketWorkflow.updatePriority(ticketId: id, to: priority)
                                        }
                                        env.triggerRefresh()
                                    }
                                } label: {
                                    Label(priority.localizedTitle, systemImage: priority.systemImage)
                                }
                            }
                        } label: {
                            Label("Priority", systemImage: "exclamationmark.circle")
                        }
                        .disabled(targetIds.isEmpty)

                        if !availableLabels.isEmpty {
                            bulkLabelsMenu(forThreadIds: targetThreadIds)
                                .disabled(targetThreadIds.isEmpty)
                        }

                        Button(role: .destructive) {
                            Task {
                                for id in targetIds {
                                    try? await env.ticketWorkflow.removeTicketDesignation(ticketId: id)
                                }
                                if let currentTicket = selectedTicketId, selectedTicketIds.contains(currentTicket) {
                                    selectedTicketId = nil
                                }
                                selectedTicketIds.removeAll()
                                env.statusBannerMessage = "Usunięto oznaczenie ticketu dla \(targetIds.count) wątków."
                                env.triggerRefresh()
                            }
                        } label: {
                            Label("Unticket", systemImage: "xmark.circle")
                        }
                        .disabled(targetIds.isEmpty)
                    } else {
                        let targetIds = Array(selectedThreadIds)

                        Button {
                            Task {
                                await env.setThreadsRead(targetIds, isRead: true)
                            }
                        } label: {
                            Label("Read", systemImage: "envelope.open")
                        }
                        .disabled(targetIds.isEmpty)

                        Button {
                            Task {
                                await env.setThreadsRead(targetIds, isRead: false)
                            }
                        } label: {
                            Label("Unread", systemImage: "envelope.badge")
                        }
                        .disabled(targetIds.isEmpty)

                        Button {
                            Task {
                                let selectedItems = threadItems.filter { selectedThreadIds.contains($0.thread.id) }
                                let anyUnflagged = selectedItems.contains(where: { !$0.isFlagged })
                                try? await env.mailRepository.setThreadsFlagged(threadIds: targetIds, isFlagged: anyUnflagged)
                                env.triggerRefresh([.sidebar, .list, .thread])
                            }
                        } label: {
                            Label("Flag", systemImage: "flag")
                        }
                        .disabled(targetIds.isEmpty)

                        if !availableLabels.isEmpty {
                            bulkLabelsMenu(forThreadIds: targetIds)
                                .disabled(targetIds.isEmpty)
                        }

                        Button(role: .destructive) {
                            Task {
                                try? await env.mailRepository.deleteThreads(threadIds: targetIds)
                                if let current = selectedThreadId, selectedThreadIds.contains(current) {
                                    selectedThreadId = nil
                                    selectedTicketId = nil
                                }
                                selectedThreadIds.removeAll()
                                env.triggerRefresh()
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .disabled(targetIds.isEmpty)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(.bar)
        }
    }

    @ViewBuilder
    private func bulkLabelsMenu(forThreadIds threadIds: [UUID]) -> some View {
        Menu {
            ForEach(availableLabels) { label in
                Button {
                    Task {
                        for threadId in threadIds {
                            try? await env.labelRepository.assignLabel(threadId: threadId, labelId: label.id)
                        }
                        await loadList()
                        env.triggerRefresh([.sidebar, .list, .thread, .inspector])
                    }
                } label: {
                    Label("Add \(label.name)", systemImage: label.symbolName)
                }
            }
            Divider()
            ForEach(availableLabels) { label in
                Button(role: .destructive) {
                    Task {
                        for threadId in threadIds {
                            try? await env.labelRepository.removeLabel(threadId: threadId, labelId: label.id)
                        }
                        await loadList()
                        env.triggerRefresh([.sidebar, .list, .thread, .inspector])
                    }
                } label: {
                    Label("Remove \(label.name)", systemImage: "minus.circle")
                }
            }
        } label: {
            Label("Labels", systemImage: "tag")
        }
    }

    @ViewBuilder
    private func singleThreadLabelsMenu(threadId: UUID, currentLabels: [MailLabel]) -> some View {
        Menu {
            if availableLabels.isEmpty {
                Text("No labels created")
            } else {
                ForEach(availableLabels) { label in
                    let isAssigned = currentLabels.contains(where: { $0.id == label.id })
                    Button {
                        Task {
                            if isAssigned {
                                try? await env.labelRepository.removeLabel(threadId: threadId, labelId: label.id)
                            } else {
                                try? await env.labelRepository.assignLabel(threadId: threadId, labelId: label.id)
                            }
                            await loadList()
                            env.triggerRefresh([.sidebar, .list, .thread, .inspector])
                        }
                    } label: {
                        Label(label.name, systemImage: isAssigned ? "checkmark.circle.fill" : label.symbolName)
                    }
                }
            }
        } label: {
            Label("Labels", systemImage: "tag")
        }
    }

    private func rowRenderSignature(for item: ThreadListItem) -> String {
        let labelIds = item.labels.map(\.id.uuidString).joined(separator: ",")
        let ticketId = item.ticket?.id.uuidString ?? "-"
        let ticketStatus = item.ticket?.status.rawValue ?? "-"
        let linkedSig = item.linkedTickets.map { "\($0.ticket.id.uuidString):\($0.label)" }.joined(separator: ",")
        return "\(item.thread.id.uuidString)|\(labelIds)|\(ticketId)|\(ticketStatus)|\(linkedSig)|\(item.isFlagged)|\(item.thread.unreadCount)"
    }

    private func ticketRowRenderSignature(for item: TicketListItem) -> String {
        let labelIds = item.labels.map(\.id.uuidString).joined(separator: ",")
        return "\(item.ticket.id.uuidString)|\(labelIds)|\(item.ticket.status.rawValue)|\(item.ticket.priority.rawValue)|\(item.unreadCount)"
    }

    private func selectAllVisible() {
        if selection?.isTicketMode == true {
            selectedTicketIds = Set(ticketItems.map(\.ticket.id))
        } else {
            selectedThreadIds = Set(threadItems.map(\.thread.id))
        }
    }

    private func clearMultiSelection() {
        selectedThreadIds.removeAll()
        selectedTicketIds.removeAll()
    }

    private func toggleThreadSelection(_ threadId: UUID) {
        if selectedThreadIds.contains(threadId) {
            selectedThreadIds.remove(threadId)
        } else {
            selectedThreadIds.insert(threadId)
        }
    }

    private func toggleTicketSelection(_ ticketId: UUID) {
        if selectedTicketIds.contains(ticketId) {
            selectedTicketIds.remove(ticketId)
        } else {
            selectedTicketIds.insert(ticketId)
        }
    }

    // MARK: - Mail List Mode

    private var mailThreadListContent: some View {
        List(selection: $selectedThreadIds) {
            ForEach(threadItems) { item in
                MailThreadRow(
                    item: item,
                    searchQuery: searchQuery,
                    isSelectionMode: isSelectionMode,
                    isChecked: selectedThreadIds.contains(item.thread.id),
                    onToggleCheck: { toggleThreadSelection(item.thread.id) },
                    onOpenTicket: { ticket in
                        env.jumpToTicket(ticketId: ticket.id, threadId: ticket.threadId)
                    }
                )
                .id(rowRenderSignature(for: item))
                .tag(item.thread.id)
                .contextMenu {
                    mailContextMenu(for: item)
                }
            }

            if hasMoreItems {
                loadMoreFooterRow
            }

            if let folder = currentFolder,
               isSingleFolderOrAccountInbox,
               (folder.lowestSyncedUID ?? 0) > 1,
               !hasMoreItems {
                HStack {
                    Spacer()
                    if env.syncCoordinator.loadingOlderFolderIds.contains(folder.id) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Loading older messages...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button {
                            Task { await env.syncCoordinator.loadOlderIMAPMessages(folderId: folder.id) }
                        } label: {
                            Label("Load older messages from server", systemImage: "icloud.and.arrow.down")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                }
                .padding(.vertical, 8)
            }
        }
        .listStyle(.inset)
        .overlay {
            if threadItems.isEmpty {
                ContentUnavailableView(
                    "No Conversations",
                    systemImage: "tray",
                    description: Text(searchQuery.isEmpty ? "No messages in this view." : "No messages match your search.")
                )
            }
        }
        .onChange(of: selectedThreadIds) { _, newSelection in
            if newSelection.isEmpty {
                selectedThreadId = nil
                selectedTicketId = nil
            } else if newSelection.count == 1, let onlyId = newSelection.first {
                selectedThreadId = onlyId
                if let matchingItem = threadItems.first(where: { $0.thread.id == onlyId }) {
                    selectedTicketId = matchingItem.ticket?.id
                    if !isSelectionMode && matchingItem.thread.unreadCount > 0 {
                        Task {
                            await env.setThreadsRead([onlyId], isRead: true, refreshScopes: [.sidebar, .list])
                        }
                    }
                }
            }
        }
        .onChange(of: selectedThreadId) { _, newValue in
            guard !isSelectionMode && selectedThreadIds.count <= 1 else { return }
            if let newValue {
                if selectedThreadIds != [newValue] {
                    selectedThreadIds = [newValue]
                }
            } else if !selectedThreadIds.isEmpty {
                selectedThreadIds = []
            }
        }
    }

    private var isSingleFolderOrAccountInbox: Bool {
        switch selection {
        case .folder, .accountInbox:
            return true
        default:
            return false
        }
    }

    // MARK: - Ticket List Mode

    private var ticketListContent: some View {
        List(selection: $selectedTicketIds) {
            ForEach(ticketItems) { item in
                TicketRow(
                    item: item,
                    defaultSLAMinutes: env.settingsStore.data.defaultSLAMinutes,
                    businessHours: env.settingsStore.data.slaBusinessHoursConfig,
                    searchQuery: searchQuery,
                    isSelectionMode: isSelectionMode,
                    isChecked: selectedTicketIds.contains(item.ticket.id),
                    onToggleCheck: { toggleTicketSelection(item.ticket.id) }
                )
                .id(ticketRowRenderSignature(for: item))
                .tag(item.ticket.id)
                .contextMenu {
                    ticketContextMenu(for: item)
                }
            }

            if hasMoreItems {
                loadMoreFooterRow
            }
        }
        .listStyle(.inset)
        .overlay {
            if ticketItems.isEmpty {
                ContentUnavailableView(
                    "No Tickets",
                    systemImage: "ticket",
                    description: Text(searchQuery.isEmpty ? "No helpdesk tickets match this filter." : "No tickets match your search.")
                )
            }
        }
        .onChange(of: selectedTicketIds) { _, newSelection in
            if newSelection.isEmpty {
                selectedTicketId = nil
            } else if newSelection.count == 1,
                      let onlyTicketId = newSelection.first,
                      let item = ticketItems.first(where: { $0.ticket.id == onlyTicketId }) {
                selectedTicketId = onlyTicketId
                selectedThreadId = item.ticket.threadId
                if !isSelectionMode && item.unreadCount > 0 {
                    Task {
                        await env.setThreadsRead([item.ticket.threadId], isRead: true, refreshScopes: [.sidebar, .list])
                    }
                }
            }
        }
        .onChange(of: selectedTicketId) { _, newValue in
            guard !isSelectionMode && selectedTicketIds.count <= 1 else { return }
            if let newValue {
                if selectedTicketIds != [newValue] {
                    selectedTicketIds = [newValue]
                }
            } else if !selectedTicketIds.isEmpty {
                selectedTicketIds = []
            }
        }
    }

    private var loadMoreFooterRow: some View {
        HStack {
            Spacer()
            if isLoadingMore {
                ProgressView().controlSize(.small)
            } else {
                Button("Load More") {
                    Task { await loadMore() }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .onAppear {
            Task { await loadMore() }
        }
    }

    @ViewBuilder
    private func mailContextMenu(for item: ThreadListItem) -> some View {
        let isMulti = selectedThreadIds.contains(item.thread.id) && selectedThreadIds.count > 1
        if isMulti {
            let targetIds = Array(selectedThreadIds)
            let selectedItems = threadItems.filter { selectedThreadIds.contains($0.thread.id) }
            let anyUnflagged = selectedItems.contains(where: { !$0.isFlagged })

            Button {
                Task {
                    await env.setThreadsRead(targetIds, isRead: true)
                }
            } label: {
                Label("Mark \(targetIds.count) as Read", systemImage: "envelope.open")
            }

            Button {
                Task {
                    await env.setThreadsRead(targetIds, isRead: false)
                }
            } label: {
                Label("Mark \(targetIds.count) as Unread", systemImage: "envelope.badge")
            }

            Button {
                Task {
                    try? await env.mailRepository.setThreadsFlagged(threadIds: targetIds, isFlagged: anyUnflagged)
                    env.triggerRefresh([.sidebar, .list, .thread])
                }
            } label: {
                Label(anyUnflagged ? "Flag \(targetIds.count)" : "Unflag \(targetIds.count)", systemImage: anyUnflagged ? "flag" : "flag.slash")
            }

            if !availableLabels.isEmpty {
                bulkLabelsMenu(forThreadIds: targetIds)
            }

            Divider()

            Button(role: .destructive) {
                Task {
                    try? await env.mailRepository.deleteThreads(threadIds: targetIds)
                    if let current = selectedThreadId, selectedThreadIds.contains(current) {
                        selectedThreadId = nil
                        selectedTicketId = nil
                    }
                    selectedThreadIds.removeAll()
                    env.triggerRefresh()
                }
            } label: {
                Label("Delete \(targetIds.count)", systemImage: "trash")
            }
        } else {
            Button {
                openWindow(id: "thread-window", value: ThreadWindowContext(
                    threadId: item.thread.id,
                    ticketId: item.ticket?.id
                ))
            } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }

            Divider()

            Button {
                Task {
                    await env.setThreadsRead([item.thread.id], isRead: item.thread.unreadCount > 0, refreshScopes: [.sidebar, .list])
                }
            } label: {
                Label(
                    item.thread.unreadCount > 0 ? "action.mark_read" : "action.mark_unread",
                    systemImage: item.thread.unreadCount > 0 ? "envelope.open" : "envelope.badge"
                )
            }

            Button {
                Task {
                    try? await env.mailRepository.toggleThreadFlag(threadId: item.thread.id)
                    env.triggerRefresh([.sidebar, .list])
                }
            } label: {
                Label("action.toggle_flag", systemImage: item.isFlagged ? "flag.slash" : "flag")
            }

            singleThreadLabelsMenu(threadId: item.thread.id, currentLabels: item.labels)

            Divider()

            if let ticket = item.ticket {
                Button {
                    env.jumpToTicket(ticketId: ticket.id, threadId: item.thread.id)
                } label: {
                    Label("action.open_ticket", systemImage: "ticket")
                }
                Button(role: .destructive) {
                    Task {
                        try? await env.ticketWorkflow.removeTicketDesignation(ticketId: ticket.id)
                        if selectedTicketId == ticket.id { selectedTicketId = nil }
                        env.statusBannerMessage = "Usunięto oznaczenie ticketu."
                        env.triggerRefresh()
                    }
                } label: {
                    Label("Remove Ticket Designation", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    Task {
                        if let acc = try? await env.accountRepository.fetchAccount(id: item.thread.accountId) {
                            let ticket = try? await env.ticketWorkflow.convertThreadToTicketManually(
                                threadId: item.thread.id,
                                account: acc,
                                settings: env.settingsStore.data
                            )
                            if let ticket {
                                env.jumpToTicket(ticketId: ticket.id, threadId: item.thread.id)
                            }
                            env.triggerRefresh()
                        }
                    }
                } label: {
                    Label("action.create_ticket", systemImage: "ticket")
                }
            }

            Divider()

            Button(role: .destructive) {
                Task {
                    try? await env.mailRepository.deleteThread(threadId: item.thread.id)
                    if selectedThreadId == item.thread.id {
                        selectedThreadId = nil
                        selectedTicketId = nil
                    }
                    selectedThreadIds.remove(item.thread.id)
                    env.triggerRefresh()
                }
            } label: {
                Label("action.delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func ticketContextMenu(for item: TicketListItem) -> some View {
        let isMulti = selectedTicketIds.contains(item.ticket.id) && selectedTicketIds.count > 1
        if isMulti {
            let targetIds = Array(selectedTicketIds)
            let targetTickets = ticketItems.filter { selectedTicketIds.contains($0.ticket.id) }
            let targetThreadIds = Array(Set(targetTickets.map(\.ticket.threadId)))

            Button {
                Task {
                    await env.setThreadsRead(targetThreadIds, isRead: true)
                }
            } label: {
                Label("Mark \(targetIds.count) as Read", systemImage: "envelope.open")
            }

            Button {
                Task {
                    await env.setThreadsRead(targetThreadIds, isRead: false)
                }
            } label: {
                Label("Mark \(targetIds.count) as Unread", systemImage: "envelope.badge")
            }

            Divider()

            Menu("Status (\(targetIds.count))") {
                ForEach(TicketStatus.allCases, id: \.self) { status in
                    Button {
                        Task {
                            for id in targetIds {
                                _ = try? await env.ticketWorkflow.updateStatus(ticketId: id, to: status)
                            }
                            env.triggerRefresh()
                        }
                    } label: {
                        Label(status.localizedTitle, systemImage: status.systemImage)
                    }
                }
            }

            Menu("Priority (\(targetIds.count))") {
                ForEach(TicketPriority.allCases, id: \.self) { priority in
                    Button {
                        Task {
                            for id in targetIds {
                                _ = try? await env.ticketWorkflow.updatePriority(ticketId: id, to: priority)
                            }
                            env.triggerRefresh()
                        }
                    } label: {
                        Label(priority.localizedTitle, systemImage: priority.systemImage)
                    }
                }
            }

            if !availableLabels.isEmpty {
                bulkLabelsMenu(forThreadIds: targetThreadIds)
            }

            Divider()

            Button(role: .destructive) {
                Task {
                    for id in targetIds {
                        try? await env.ticketWorkflow.removeTicketDesignation(ticketId: id)
                    }
                    if let currentTicket = selectedTicketId, selectedTicketIds.contains(currentTicket) {
                        selectedTicketId = nil
                    }
                    selectedTicketIds.removeAll()
                    env.statusBannerMessage = "Usunięto oznaczenie ticketu dla \(targetIds.count) wątków."
                    env.triggerRefresh()
                }
            } label: {
                Label("Remove Ticket Designation (\(targetIds.count))", systemImage: "xmark.circle")
            }
        } else {
            Button {
                openWindow(id: "thread-window", value: ThreadWindowContext(
                    threadId: item.ticket.threadId,
                    ticketId: item.ticket.id
                ))
            } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }

            Divider()

            Menu("Status") {
                ForEach(TicketStatus.allCases, id: \.self) { status in
                    Button {
                        Task {
                            _ = try? await env.ticketWorkflow.updateStatus(ticketId: item.ticket.id, to: status)
                            env.triggerRefresh()
                        }
                    } label: {
                        Label(status.localizedTitle, systemImage: status.systemImage)
                    }
                }
            }
            Menu("Priority") {
                ForEach(TicketPriority.allCases, id: \.self) { priority in
                    Button {
                        Task {
                            _ = try? await env.ticketWorkflow.updatePriority(ticketId: item.ticket.id, to: priority)
                            env.triggerRefresh()
                        }
                    } label: {
                        Label(priority.localizedTitle, systemImage: priority.systemImage)
                    }
                }
            }

            singleThreadLabelsMenu(threadId: item.ticket.threadId, currentLabels: item.labels)

            Divider()

            Button(role: .destructive) {
                Task {
                    try? await env.ticketWorkflow.removeTicketDesignation(ticketId: item.ticket.id)
                    if selectedTicketId == item.ticket.id { selectedTicketId = nil }
                    selectedTicketIds.remove(item.ticket.id)
                    env.statusBannerMessage = "Usunięto oznaczenie ticketu."
                    env.triggerRefresh()
                }
            } label: {
                Label("Remove Ticket Designation", systemImage: "xmark.circle")
            }
        }
    }

    private func loadList() async {
        let activeSelection = selection ?? .unifiedInbox
        let defaultSLA = env.settingsStore.data.defaultSLAMinutes
        var specToRun = effectiveFilterSpecForQuery
        let filterKey = "\(String(describing: activeSelection))-\(searchQuery)-\(String(describing: activeFilterSpec))"
        let filterChanged = (filterKey != lastFilterKey)
        lastFilterKey = filterKey

        let fetchedAccounts = (try? await env.accountRepository.fetchAll()) ?? []
        let fetchedLabels = (try? await env.labelRepository.fetchAll()) ?? []
        if fetchedAccounts != allAccounts { allAccounts = fetchedAccounts }
        if fetchedLabels != availableLabels { availableLabels = fetchedLabels }

        let currentCount: Int = {
            if activeSelection == .drafts { return drafts.count }
            if activeSelection.isTicketMode { return ticketItems.count }
            return threadItems.count
        }()
        let limit = filterChanged ? pageSize : min(1000, max(pageSize, currentCount))

        var resolvedHeaderTitle = headerTitle
        var resolvedFolder: Folder? = nil
        var resolvedAccount: Account? = nil
        var newHasMore = false
        var newThreads: [ThreadListItem]? = nil
        var newTickets: [TicketListItem]? = nil

        switch activeSelection {
        case .unifiedInbox:
            resolvedHeaderTitle = AppLocalization.string("sidebar.unified_inbox")
            let fetched = (try? await env.mailRepository.fetchThreadListItems(
                unifiedInboxOnly: true,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newThreads = Array(fetched.prefix(limit))

        case .accountInbox(let accountId):
            let account = fetchedAccounts.first(where: { $0.id == accountId })
            resolvedAccount = account
            let inboxFolder = try? await env.accountRepository.fetchFolder(accountId: accountId, role: .inbox)
            resolvedFolder = inboxFolder
            let inboxName = inboxFolder?.displayName ?? AppLocalization.string("folder.inbox")
            resolvedHeaderTitle = account.map { "\($0.displayName) — \(inboxName)" } ?? inboxName
            if let folderId = inboxFolder?.id {
                let fetched = (try? await env.mailRepository.fetchThreadListItems(
                    folderId: folderId,
                    searchQuery: searchQuery,
                    filterSpec: specToRun,
                    limit: limit + 1,
                    offset: 0
                )) ?? []
                newHasMore = fetched.count > limit
                newThreads = Array(fetched.prefix(limit))
            } else {
                newHasMore = false
                newThreads = []
            }

        case .flagged:
            resolvedHeaderTitle = AppLocalization.string("sidebar.flagged")
            let fetched = (try? await env.mailRepository.fetchThreadListItems(
                flaggedOnly: true,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newThreads = Array(fetched.prefix(limit))

        case .drafts:
            resolvedHeaderTitle = AppLocalization.string("folder.drafts")
            let fetched = (try? await env.draftRepository.fetchPage(
                searchQuery: searchQuery,
                limit: limit + 1,
                offset: 0
            )) ?? []
            let nextHasMore = fetched.count > limit
            let nextDrafts = Array(fetched.prefix(limit))
            if resolvedHeaderTitle != headerTitle { headerTitle = resolvedHeaderTitle }
            if currentFolder != nil { currentFolder = nil }
            if currentAccount != nil { currentAccount = nil }
            if hasMoreItems != nextHasMore { hasMoreItems = nextHasMore }
            if drafts != nextDrafts { drafts = nextDrafts }
            return

        case .contacts:
            if currentFolder != nil { currentFolder = nil }
            if currentAccount != nil { currentAccount = nil }
            if hasMoreItems { hasMoreItems = false }
            return

        case .folder(let folderId):
            if let folder = try? await env.accountRepository.fetchFolder(id: folderId) {
                resolvedHeaderTitle = folder.displayName
                resolvedFolder = folder
                resolvedAccount = fetchedAccounts.first(where: { $0.id == folder.accountId })
            } else {
                resolvedHeaderTitle = "Folder"
            }
            let fetched = (try? await env.mailRepository.fetchThreadListItems(
                folderId: folderId,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newThreads = Array(fetched.prefix(limit))

        case .label(let labelId):
            if let lbl = try? await env.labelRepository.fetchLabel(id: labelId) {
                resolvedHeaderTitle = lbl.name
            } else {
                resolvedHeaderTitle = "Label"
            }
            let fetched = (try? await env.mailRepository.fetchThreadListItems(
                labelId: labelId,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newThreads = Array(fetched.prefix(limit))

        case .savedFilter(let filterId):
            let sf = try? await env.savedFilterRepository.fetch(id: filterId)
            if activeSavedFilter?.id != sf?.id || (sf != nil && activeSavedFilter?.updatedAt != sf?.updatedAt) {
                activeSavedFilter = sf
                if let sf {
                    activeFilterSpec = sf.filterSpec
                    specToRun = sf.filterSpec
                }
            }
            resolvedHeaderTitle = sf?.name ?? "Saved View"
            let effective = specToRun ?? activeFilterSpec
            let fetched = (try? await env.mailRepository.fetchThreadListItems(
                excludeTrash: true,
                searchQuery: searchQuery,
                filterSpec: effective,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newThreads = Array(fetched.prefix(limit))

        case .allTickets:
            resolvedHeaderTitle = AppLocalization.string("sidebar.all_tickets")
            let fetched = (try? await env.ticketRepository.fetchTicketListItems(
                defaultSLAMinutes: defaultSLA,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newTickets = Array(fetched.prefix(limit))

        case .slaBreached:
            resolvedHeaderTitle = "Needs Attention (SLA)"
            let fetched = (try? await env.ticketRepository.fetchTicketListItems(
                slaBreachedOnly: true,
                defaultSLAMinutes: defaultSLA,
                businessHours: env.settingsStore.data.slaBusinessHoursConfig,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newTickets = Array(fetched.prefix(limit))

        case .ticketStatus(let status):
            resolvedHeaderTitle = status.localizedTitle
            let fetched = (try? await env.ticketRepository.fetchTicketListItems(
                statusFilter: status,
                defaultSLAMinutes: defaultSLA,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newTickets = Array(fetched.prefix(limit))

        case .urgentTickets:
            resolvedHeaderTitle = "High & Urgent"
            let fetched = (try? await env.ticketRepository.fetchTicketListItems(
                urgentOrHighOnly: true,
                defaultSLAMinutes: defaultSLA,
                searchQuery: searchQuery,
                filterSpec: specToRun,
                limit: limit + 1,
                offset: 0
            )) ?? []
            newHasMore = fetched.count > limit
            newTickets = Array(fetched.prefix(limit))
        }

        if resolvedHeaderTitle != headerTitle { headerTitle = resolvedHeaderTitle }
        if currentFolder != resolvedFolder { currentFolder = resolvedFolder }
        if currentAccount != resolvedAccount { currentAccount = resolvedAccount }
        if hasMoreItems != newHasMore { hasMoreItems = newHasMore }
        if let newThreads, newThreads != threadItems { threadItems = newThreads }
        if let newTickets, newTickets != ticketItems { ticketItems = newTickets }

        if activeSelection.isTicketMode {
            let visibleIds = Set(ticketItems.map(\.ticket.id))
            let pruned = selectedTicketIds.intersection(visibleIds)
            if pruned != selectedTicketIds { selectedTicketIds = pruned }
            if selectedTicketIds.count <= 1 && !isSelectionMode {
                if let currentId = selectedTicketId,
                   let match = ticketItems.first(where: { $0.ticket.id == currentId }) {
                    if selectedThreadId != match.ticket.threadId { selectedThreadId = match.ticket.threadId }
                    if selectedTicketIds != [match.ticket.id] { selectedTicketIds = [match.ticket.id] }
                } else {
                    let first = ticketItems.first
                    if selectedTicketId != first?.ticket.id { selectedTicketId = first?.ticket.id }
                    if selectedThreadId != first?.ticket.threadId { selectedThreadId = first?.ticket.threadId }
                    let nextSet = first.map { [$0.ticket.id] } ?? Set<UUID>()
                    if selectedTicketIds != nextSet { selectedTicketIds = nextSet }
                }
            }
        } else {
            let visibleIds = Set(threadItems.map(\.thread.id))
            let pruned = selectedThreadIds.intersection(visibleIds)
            if pruned != selectedThreadIds { selectedThreadIds = pruned }
            if selectedThreadIds.count <= 1 && !isSelectionMode {
                if let currentId = selectedThreadId,
                   let match = threadItems.first(where: { $0.thread.id == currentId }) {
                    if selectedTicketId != match.ticket?.id { selectedTicketId = match.ticket?.id }
                    if selectedThreadIds != [match.thread.id] { selectedThreadIds = [match.thread.id] }
                } else {
                    let first = threadItems.first
                    if selectedThreadId != first?.thread.id { selectedThreadId = first?.thread.id }
                    if selectedTicketId != first?.ticket?.id { selectedTicketId = first?.ticket?.id }
                    let nextSet = first.map { [$0.thread.id] } ?? Set<UUID>()
                    if selectedThreadIds != nextSet { selectedThreadIds = nextSet }
                }
            }
        }
    }

    private func loadMore() async {
        guard !isLoadingMore && hasMoreItems else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        let activeSelection = selection ?? .unifiedInbox
        let defaultSLA = env.settingsStore.data.defaultSLAMinutes

        switch activeSelection {
        case .drafts:
            let fetched = (try? await env.draftRepository.fetchPage(
                searchQuery: searchQuery,
                limit: pageSize + 1,
                offset: drafts.count
            )) ?? []
            hasMoreItems = fetched.count > pageSize
            let existing = Set(drafts.map(\.id))
            drafts.append(contentsOf: fetched.prefix(pageSize).filter { !existing.contains($0.id) })

        case .contacts:
            hasMoreItems = false

        case .unifiedInbox, .accountInbox, .flagged, .folder, .label, .savedFilter:
            let offset = threadItems.count
            let spec = effectiveFilterSpecForQuery
            let fetched: [ThreadListItem]
            switch activeSelection {
            case .unifiedInbox:
                fetched = (try? await env.mailRepository.fetchThreadListItems(unifiedInboxOnly: true, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .accountInbox:
                if let folderId = currentFolder?.id {
                    fetched = (try? await env.mailRepository.fetchThreadListItems(folderId: folderId, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
                } else {
                    fetched = []
                }
            case .flagged:
                fetched = (try? await env.mailRepository.fetchThreadListItems(flaggedOnly: true, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .folder(let folderId):
                fetched = (try? await env.mailRepository.fetchThreadListItems(folderId: folderId, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .label(let labelId):
                fetched = (try? await env.mailRepository.fetchThreadListItems(labelId: labelId, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .savedFilter:
                fetched = (try? await env.mailRepository.fetchThreadListItems(excludeTrash: true, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            default:
                fetched = []
            }
            hasMoreItems = fetched.count > pageSize
            let existing = Set(threadItems.map(\.id))
            threadItems.append(contentsOf: fetched.prefix(pageSize).filter { !existing.contains($0.id) })

        case .allTickets, .slaBreached, .ticketStatus, .urgentTickets:
            let offset = ticketItems.count
            let spec = effectiveFilterSpecForQuery
            let fetched: [TicketListItem]
            switch activeSelection {
            case .allTickets:
                fetched = (try? await env.ticketRepository.fetchTicketListItems(defaultSLAMinutes: defaultSLA, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .slaBreached:
                fetched = (try? await env.ticketRepository.fetchTicketListItems(slaBreachedOnly: true, defaultSLAMinutes: defaultSLA, businessHours: env.settingsStore.data.slaBusinessHoursConfig, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .ticketStatus(let status):
                fetched = (try? await env.ticketRepository.fetchTicketListItems(statusFilter: status, defaultSLAMinutes: defaultSLA, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            case .urgentTickets:
                fetched = (try? await env.ticketRepository.fetchTicketListItems(urgentOrHighOnly: true, defaultSLAMinutes: defaultSLA, searchQuery: searchQuery, filterSpec: spec, limit: pageSize + 1, offset: offset)) ?? []
            default:
                fetched = []
            }
            hasMoreItems = fetched.count > pageSize
            let existing = Set(ticketItems.map(\.id))
            ticketItems.append(contentsOf: fetched.prefix(pageSize).filter { !existing.contains($0.id) })
        }
    }
}

private struct MailThreadRow: View {
    @Environment(\.locale) private var locale
    let item: ThreadListItem
    let searchQuery: String
    let isSelectionMode: Bool
    let isChecked: Bool
    let onToggleCheck: () -> Void
    let onOpenTicket: (Ticket) -> Void

    var body: some View {
        let _ = locale
        HStack(alignment: .top, spacing: 8) {
            if isSelectionMode {
                Button(action: onToggleCheck) {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if item.thread.unreadCount > 0 {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                    }
                    let senderText = item.thread.participantSummary.isEmpty ? item.accountDisplayName : item.thread.participantSummary
                    Text(SearchHighlighter.highlighted(senderText, query: searchQuery))
                        .font(.subheadline.weight(item.thread.unreadCount > 0 ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer()
                    if item.isFlagged {
                        Image(systemName: "flag.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                    if item.thread.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: AppLocalization.formatShortDateTime(item.thread.lastMessageAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 6) {
                    Text(SearchHighlighter.highlighted(item.thread.displaySubject, query: searchQuery))
                        .font(.callout.weight(item.thread.unreadCount > 0 ? .semibold : .regular))
                        .lineLimit(1)
                    if item.thread.messageCount > 1 {
                        Text("\(item.thread.messageCount)")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }

                Text(SearchHighlighter.highlighted(item.thread.snippet, query: searchQuery))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if item.ticket != nil || !item.linkedTickets.isEmpty || !item.labels.isEmpty {
                    HStack(spacing: 6) {
                        if let ticket = item.ticket {
                            Button {
                                onOpenTicket(ticket)
                            } label: {
                                TicketStatusBadge(status: ticket.status, code: ticket.displayCode, highlightQuery: searchQuery)
                            }
                            .buttonStyle(.plain)
                            .help("Open in Helpdesk view")
                        }
                        ForEach(item.linkedTickets.prefix(2)) { ref in
                            Button {
                                onOpenTicket(ref.ticket)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "link")
                                        .font(.caption2)
                                    Text("Linked: \(ref.ticket.displayCode) (\(ref.label))")
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.indigo)
                            }
                            .buttonStyle(.plain)
                            .help("Linked to ticket \(ref.ticket.displayCode) (\(ref.label)) - click to open")
                        }
                        if item.linkedTickets.count > 2 {
                            Text("+\(item.linkedTickets.count - 2)")
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.indigo.opacity(0.10), in: Capsule())
                                .foregroundStyle(Color.indigo)
                        }
                        ForEach(item.labels.prefix(3)) { lbl in
                            MailLabelPill(label: lbl)
                        }
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct TicketRow: View {
    let item: TicketListItem
    let defaultSLAMinutes: Int
    let businessHours: SLABusinessHoursConfig
    let searchQuery: String
    let isSelectionMode: Bool
    let isChecked: Bool
    let onToggleCheck: () -> Void

    var body: some View {
        let sla = TicketSLAEvaluator.evaluate(
            ticket: item.ticket,
            lastMessageDate: item.lastMessageDate,
            lastMessageIsOutgoing: item.lastMessageIsOutgoing,
            defaultSLAMinutes: defaultSLAMinutes,
            businessHours: businessHours
        )

        HStack(alignment: .top, spacing: 8) {
            if isSelectionMode {
                Button(action: onToggleCheck) {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if item.unreadCount > 0 {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 8, height: 8)
                    }
                    TicketStatusBadge(status: item.ticket.status, code: item.ticket.displayCode, highlightQuery: searchQuery)
                    SLABadge(evaluation: sla)
                    Spacer()
                    TicketPriorityBadge(priority: item.ticket.priority)
                }

                Text(SearchHighlighter.highlighted(item.ticket.subject, query: searchQuery))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                HStack {
                    Label {
                        Text(SearchHighlighter.highlighted(item.ticket.requesterName ?? item.ticket.requesterEmail, query: searchQuery))
                    } icon: {
                        Image(systemName: "person")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    Spacer()
                    HStack(spacing: 8) {
                        Label("\(item.messageCount)", systemImage: "bubble.left.and.bubble.right")
                        if item.noteCount > 0 {
                            Label("\(item.noteCount)", systemImage: "note.text")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Text(SearchHighlighter.highlighted(item.lastSnippet, query: searchQuery))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if !item.labels.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(item.labels.prefix(3)) { lbl in
                            MailLabelPill(label: lbl)
                        }
                        Spacer()
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
