import SwiftUI

struct SidebarView: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selection: SidebarSelection?

    @State private var accounts: [Account] = []
    @State private var foldersByAccount: [UUID: [Folder]] = [:]
    @State private var expandedAccountIds: Set<UUID> = []
    @State private var unifiedUnread: Int = 0
    @State private var flaggedCount: Int = 0
    @State private var draftCount: Int = 0
    @State private var contactCount: Int = 0
    private struct SavedFilterCount: Identifiable, Equatable {
        let filter: SavedFilter
        let count: Int
        var id: UUID { filter.id }
    }

    @State private var labelSummaries: [LabelCountSummary] = []
    @State private var ticketCounts = TicketCounts()
    @State private var savedFilters: [SavedFilterCount] = []
    @State private var showNewFilterSheet: Bool = false
    @State private var editingSavedFilter: SavedFilter? = nil

    var body: some View {
        List(selection: $selection) {
            Section("sidebar.section.mail") {
                Label("sidebar.unified_inbox", systemImage: "tray.2")
                    .badge(unifiedUnread)
                    .tag(SidebarSelection.unifiedInbox)

                Label("sidebar.flagged", systemImage: "flag")
                    .badge(flaggedCount)
                    .tag(SidebarSelection.flagged)

                Label("folder.drafts", systemImage: "doc.text")
                    .badge(draftCount)
                    .tag(SidebarSelection.drafts)

                Label("Contacts", systemImage: "person.crop.rectangle.stack")
                    .badge(contactCount)
                    .tag(SidebarSelection.contacts)
            }

            if !accounts.isEmpty {
                Section("Inboxes") {
                    ForEach(accounts) { account in
                        let inboxFolder = foldersByAccount[account.id]?.first(where: { $0.role == .inbox })
                        Label {
                            Text(account.displayName)
                                .lineLimit(1)
                        } icon: {
                            Image(systemName: "tray")
                        }
                        .badge(inboxFolder?.unreadCount ?? 0)
                        .help(account.emailAddress)
                        .tag(SidebarSelection.accountInbox(account.id))
                        .contextMenu {
                            if let inboxFolder {
                                Button {
                                    Task {
                                        await env.markAllRead(
                                            folderId: inboxFolder.id,
                                            folderName: "\(account.displayName) — \(inboxFolder.displayName)"
                                        )
                                    }
                                } label: {
                                    Label("Mark Inbox as Read", systemImage: "envelope.open")
                                }
                            }
                            Button {
                                Task {
                                    await env.markAllRead(accountId: account.id, accountName: account.displayName)
                                }
                            } label: {
                                Label("Mark Entire Account as Read", systemImage: "envelope.open.fill")
                            }
                        }
                    }
                }
            }

            Section("sidebar.section.helpdesk") {
                Label("sidebar.all_tickets", systemImage: "ticket")
                    .badge(ticketCounts.all)
                    .tag(SidebarSelection.allTickets)

                Label("Needs Attention (SLA)", systemImage: "clock.badge.exclamationmark")
                    .badge(ticketCounts.slaBreached)
                    .tag(SidebarSelection.slaBreached)

                ForEach(TicketStatus.allCases, id: \.self) { status in
                    Label(status.localizedTitle, systemImage: status.systemImage)
                        .badge(count(for: status))
                        .tag(SidebarSelection.ticketStatus(status))
                }

                Label("High & Urgent", systemImage: "exclamationmark.triangle")
                    .badge(ticketCounts.urgentOrHigh)
                    .tag(SidebarSelection.urgentTickets)
            }

            if !labelSummaries.isEmpty {
                Section("Labels") {
                    ForEach(labelSummaries) { summary in
                        Label {
                            Text(summary.label.name)
                        } icon: {
                            Image(systemName: summary.label.symbolName)
                                .foregroundStyle(Color(hexString: summary.label.colorHex))
                        }
                        .badge(summary.threadCount)
                        .tag(SidebarSelection.label(summary.label.id))
                    }
                }
            }

            savedViewsSection

            Section("sidebar.section.accounts") {
                if accounts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No accounts configured")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await env.loadDemoWorkspace() }
                        } label: {
                            Label("action.load_demo", systemImage: "sparkles.rectangle.stack")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(accounts) { account in
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedAccountIds.contains(account.id) },
                            set: { isExpanded in
                                if isExpanded {
                                    expandedAccountIds.insert(account.id)
                                } else {
                                    expandedAccountIds.remove(account.id)
                                }
                            }
                        )) {
                            ForEach(foldersByAccount[account.id] ?? []) { folder in
                                Label(folder.displayName, systemImage: folder.role.systemImage)
                                    .badge(folder.unreadCount)
                                    .tag(SidebarSelection.folder(folder.id))
                                    .contextMenu {
                                        Button {
                                            Task {
                                                await env.markAllRead(
                                                    folderId: folder.id,
                                                    folderName: "\(account.displayName) — \(folder.displayName)"
                                                )
                                            }
                                        } label: {
                                            Label("Mark Folder as Read", systemImage: "envelope.open")
                                        }
                                    }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: account.incomingProtocol == .imap ? "server.rack" : "tray.and.arrow.down")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(account.displayName)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        if account.isDemo {
                                            Text("account.demo_badge")
                                                .font(.caption2)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                        }
                                    }
                                    Text(account.emailAddress)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .contextMenu {
                                Button {
                                    Task {
                                        await env.markAllRead(accountId: account.id, accountName: account.displayName)
                                    }
                                } label: {
                                    Label("Mark All as Read", systemImage: "envelope.open.fill")
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            sidebarStatusBar
        }
        .task(id: env.sidebarRefreshToken) {
            await reloadSidebar()
        }
        .sheet(isPresented: $showNewFilterSheet) {
            FilterBuilderSheet(
                initialSpec: ConversationFilterSpec(),
                editingSavedFilter: nil,
                defaultSaveAsView: true,
                onApply: { _ in },
                onSaved: { saved in
                    selection = .savedFilter(saved.id)
                }
            )
        }
        .sheet(item: $editingSavedFilter) { filter in
            FilterBuilderSheet(
                initialSpec: filter.filterSpec,
                editingSavedFilter: filter,
                defaultSaveAsView: true,
                onApply: { _ in },
                onSaved: { saved in
                    selection = .savedFilter(saved.id)
                }
            )
        }
    }

    @ViewBuilder
    private var savedViewsSection: some View {
        Section {
            ForEach(savedFilters) { entry in
                savedViewRow(entry)
            }
        } header: {
            HStack {
                Text("Saved Views")
                Spacer()
                Button {
                    showNewFilterSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .help("New Saved View")
            }
        }
    }

    @ViewBuilder
    private func savedViewRow(_ entry: SavedFilterCount) -> some View {
        Label {
            Text(entry.filter.name)
        } icon: {
            Image(systemName: entry.filter.iconName)
                .foregroundStyle(Color(hexString: entry.filter.colorHex))
        }
        .badge(entry.count)
        .tag(SidebarSelection.savedFilter(entry.filter.id))
        .contextMenu {
            Button("Edit View...") {
                editingSavedFilter = entry.filter
            }
            Divider()
            Button("Delete View", role: .destructive) {
                Task {
                    try? await env.savedFilterRepository.delete(id: entry.filter.id)
                    if case .savedFilter(entry.filter.id) = selection {
                        selection = .unifiedInbox
                    }
                    env.triggerRefresh([.sidebar])
                }
            }
        }
    }

    private var sidebarStatusBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                ZStack {
                    if !env.syncCoordinator.syncingAccountIds.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                    } else if env.syncCoordinator.lastGlobalSyncAt != nil {
                        Image(systemName: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Image(systemName: "envelope.badge")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)

                if !env.syncCoordinator.syncingAccountIds.isEmpty {
                    Text("Synchronizing...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let lastSync = env.syncCoordinator.lastGlobalSyncAt {
                    Text(lastSync, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("MailZ Ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if env.isDemoMode {
                    Label("DEMO", systemImage: "cylinder.split.1x2.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                        .help("Active database: mailz-demo.sqlite")
                }
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .help("Settings")
            }
            .frame(height: 30)
            .padding(.horizontal, 12)
        }
        .background(.bar)
    }

    private func count(for status: TicketStatus) -> Int {
        switch status {
        case .new: return ticketCounts.new
        case .open: return ticketCounts.open
        case .pending: return ticketCounts.pending
        case .closed: return ticketCounts.closed
        }
    }

    private func reloadSidebar() async {
        if selection == nil {
            selection = .unifiedInbox
        }
        let fetchedAccounts = (try? await env.accountRepository.fetchAll()) ?? []
        var map: [UUID: [Folder]] = [:]
        var updatedExpanded = expandedAccountIds
        for acc in fetchedAccounts {
            map[acc.id] = (try? await env.accountRepository.fetchFolders(accountId: acc.id)) ?? []
            if !accounts.contains(where: { $0.id == acc.id }) {
                updatedExpanded.insert(acc.id)
            }
        }
        let newUnifiedUnread = (try? await env.mailRepository.fetchUnifiedInboxUnreadCount()) ?? 0
        let newFlaggedCount = (try? await env.mailRepository.fetchFlaggedThreadCount()) ?? 0
        let newDraftCount = (try? await env.draftRepository.fetchCount()) ?? 0
        let newContactCount = (try? await env.contactRepository.fetchCount()) ?? 0
        let newLabelSummaries = (try? await env.labelRepository.fetchLabelCounts()) ?? []
        let newTicketCounts = (try? await env.ticketRepository.fetchCounts(
            defaultSLAMinutes: env.settingsStore.data.defaultSLAMinutes,
            businessHours: env.settingsStore.data.slaBusinessHoursConfig
        )) ?? TicketCounts()
        let rawFilters = (try? await env.savedFilterRepository.fetchAll()) ?? []
        var newSavedFilters: [SavedFilterCount] = []
        for sf in rawFilters {
            let cnt = (try? await env.mailRepository.countThreads(matching: sf.filterSpec)) ?? 0
            newSavedFilters.append(SavedFilterCount(filter: sf, count: cnt))
        }

        if expandedAccountIds != updatedExpanded { expandedAccountIds = updatedExpanded }
        if accounts != fetchedAccounts { accounts = fetchedAccounts }
        if foldersByAccount != map { foldersByAccount = map }
        if unifiedUnread != newUnifiedUnread { unifiedUnread = newUnifiedUnread }
        if flaggedCount != newFlaggedCount { flaggedCount = newFlaggedCount }
        if draftCount != newDraftCount { draftCount = newDraftCount }
        if contactCount != newContactCount { contactCount = newContactCount }
        if labelSummaries != newLabelSummaries { labelSummaries = newLabelSummaries }
        if ticketCounts != newTicketCounts { ticketCounts = newTicketCounts }
        if savedFilters != newSavedFilters { savedFilters = newSavedFilters }
    }
}
