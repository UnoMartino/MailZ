import AppKit
import Foundation
import Observation

nonisolated enum AppWorkspaceModule: String, CaseIterable, Identifiable, Sendable {
    case mail
    case excelRMA

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .mail: return "Mail"
        case .excelRMA: return "Table"
        }
    }

    var systemImage: String {
        switch self {
        case .mail: return "envelope"
        case .excelRMA: return "tablecells"
        }
    }
}

nonisolated enum SidebarSelection: Hashable, Sendable {
    case unifiedInbox
    case accountInbox(UUID)
    case flagged
    case drafts
    case contacts
    case folder(UUID)
    case allTickets
    case ticketStatus(TicketStatus)
    case urgentTickets
    case slaBreached
    case label(UUID)
    case savedFilter(UUID)

    var isTicketMode: Bool {
        switch self {
        case .allTickets, .ticketStatus, .urgentTickets, .slaBreached:
            return true
        case .unifiedInbox, .accountInbox, .flagged, .drafts, .contacts, .folder, .label, .savedFilter:
            return false
        }
    }
}

nonisolated enum ComposerMode: String, Codable, Hashable, Sendable {
    case newEmail
    case reply
    case replyAll
    case forward
    case ticketReply
}

nonisolated struct ComposerDraftContext: Codable, Hashable, Sendable {
    var draftId: UUID
    var existingDraftId: UUID?
    var mode: ComposerMode
    var accountId: UUID?
    var threadId: UUID?
    var referenceMessageId: UUID?
    var ticketId: UUID?
    var initialBodyText: String?
    var initialBodyHTML: String?
    var includeFullThreadHistory: Bool
    var rebuildHistory: Bool
    var includeAttachments: Bool
    var initialAttachmentFilePaths: [String]

    init(
        draftId: UUID = UUID(),
        existingDraftId: UUID? = nil,
        mode: ComposerMode,
        accountId: UUID? = nil,
        threadId: UUID? = nil,
        referenceMessageId: UUID? = nil,
        ticketId: UUID? = nil,
        initialBodyText: String? = nil,
        initialBodyHTML: String? = nil,
        includeFullThreadHistory: Bool = false,
        rebuildHistory: Bool = false,
        includeAttachments: Bool = false,
        initialAttachmentFilePaths: [String] = []
    ) {
        self.draftId = draftId
        self.existingDraftId = existingDraftId
        self.mode = mode
        self.accountId = accountId
        self.threadId = threadId
        self.referenceMessageId = referenceMessageId
        self.ticketId = ticketId
        self.initialBodyText = initialBodyText
        self.initialBodyHTML = initialBodyHTML
        self.includeFullThreadHistory = includeFullThreadHistory
        self.rebuildHistory = rebuildHistory
        self.includeAttachments = includeAttachments
        self.initialAttachmentFilePaths = initialAttachmentFilePaths
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.draftId = try container.decode(UUID.self, forKey: .draftId)
        self.existingDraftId = try container.decodeIfPresent(UUID.self, forKey: .existingDraftId)
        self.mode = try container.decode(ComposerMode.self, forKey: .mode)
        self.accountId = try container.decodeIfPresent(UUID.self, forKey: .accountId)
        self.threadId = try container.decodeIfPresent(UUID.self, forKey: .threadId)
        self.referenceMessageId = try container.decodeIfPresent(UUID.self, forKey: .referenceMessageId)
        self.ticketId = try container.decodeIfPresent(UUID.self, forKey: .ticketId)
        self.initialBodyText = try container.decodeIfPresent(String.self, forKey: .initialBodyText)
        self.initialBodyHTML = try container.decodeIfPresent(String.self, forKey: .initialBodyHTML)
        self.includeFullThreadHistory = try container.decodeIfPresent(Bool.self, forKey: .includeFullThreadHistory) ?? false
        self.rebuildHistory = try container.decodeIfPresent(Bool.self, forKey: .rebuildHistory) ?? false
        self.includeAttachments = try container.decodeIfPresent(Bool.self, forKey: .includeAttachments) ?? false
        self.initialAttachmentFilePaths = try container.decodeIfPresent([String].self, forKey: .initialAttachmentFilePaths) ?? []
    }
}

nonisolated struct ThreadWindowContext: Codable, Hashable, Sendable {
    var threadId: UUID
    var ticketId: UUID?
}

nonisolated struct MessageWindowContext: Codable, Hashable, Sendable {
    var messageId: UUID
}

nonisolated struct DispatchWindowContext: Codable, Hashable, Sendable {
    var clientName: String? = nil
    var preselectedRmaNumbers: [String] = []
    var preferredTicketId: UUID? = nil
    var preferredThreadId: UUID? = nil
}

nonisolated struct RefreshScope: OptionSet, Sendable {
    let rawValue: Int

    static let sidebar = RefreshScope(rawValue: 1 << 0)
    static let list = RefreshScope(rawValue: 1 << 1)
    static let thread = RefreshScope(rawValue: 1 << 2)
    static let inspector = RefreshScope(rawValue: 1 << 3)
    static let contacts = RefreshScope(rawValue: 1 << 4)
    static let all: RefreshScope = [.sidebar, .list, .thread, .inspector, .contacts]
}

@Observable
@MainActor
final class PendingUndoSend: Identifiable {
    let id = UUID()
    let request: OutgoingComposeRequest
    let draftIdToDelete: UUID?
    var remainingSeconds: Int
    @ObservationIgnored var timerTask: Task<Void, Never>?
    @ObservationIgnored var hasSettled: Bool = false
    var draftContextForReopen: ComposerDraftContext?

    init(
        request: OutgoingComposeRequest,
        draftIdToDelete: UUID?,
        remainingSeconds: Int,
        draftContextForReopen: ComposerDraftContext?
    ) {
        self.request = request
        self.draftIdToDelete = draftIdToDelete
        self.remainingSeconds = remainingSeconds
        self.draftContextForReopen = draftContextForReopen
    }
}

@Observable
@MainActor
final class AppEnvironment {
    private struct ServiceStack {
        let databaseManager: DatabaseManager
        let attachmentStorage: AttachmentStorage
        let accountRepository: AccountRepository
        let mailRepository: MailRepository
        let ticketRepository: TicketRepository
        let assetRepository: AssetRepository
        let pop3StateRepository: POP3StateRepository
        let contactRepository: ContactRepository
        let labelRepository: LabelRepository
        let draftRepository: DraftRepository
        let ruleRepository: RuleRepository
        let savedFilterRepository: SavedFilterRepository
        let matchingEngine: ThreadMatchingEngine
        let ticketWorkflow: TicketWorkflowService
        let mergeSplitService: ThreadMergeSplitService
        let ingestionService: MessageIngestionService
        let outgoingMailService: OutgoingMailService
        let syncCoordinator: SyncCoordinator
        let demoDataSeeder: DemoDataSeeder
        let demoTransportSimulator: DemoTransportSimulator
    }

    let keychainService: KeychainService
    let settingsStore: SettingsStore
    let notificationService: NotificationService
    let rmaBridge: RMABridgeClient

    private(set) var databaseManager: DatabaseManager
    private(set) var attachmentStorage: AttachmentStorage
    private(set) var accountRepository: AccountRepository
    private(set) var mailRepository: MailRepository
    private(set) var ticketRepository: TicketRepository
    private(set) var assetRepository: AssetRepository
    private(set) var pop3StateRepository: POP3StateRepository
    private(set) var contactRepository: ContactRepository
    private(set) var labelRepository: LabelRepository
    private(set) var draftRepository: DraftRepository
    private(set) var ruleRepository: RuleRepository
    private(set) var savedFilterRepository: SavedFilterRepository
    private(set) var matchingEngine: ThreadMatchingEngine
    private(set) var ticketWorkflow: TicketWorkflowService
    private(set) var mergeSplitService: ThreadMergeSplitService
    private(set) var ingestionService: MessageIngestionService
    private(set) var outgoingMailService: OutgoingMailService
    private(set) var syncCoordinator: SyncCoordinator
    private(set) var demoDataSeeder: DemoDataSeeder
    private(set) var demoTransportSimulator: DemoTransportSimulator

    private(set) var activeDatabaseProfile: DatabaseProfile
    private(set) var isSwitchingDatabase: Bool = false
    private(set) var isReloadingApp: Bool = false
    var uiReloadToken: UUID = UUID()

    var isDemoMode: Bool { activeDatabaseProfile == .demo }
    var activeDatabaseFilename: String { activeDatabaseProfile.databaseFilename }
    var activeDatabasePath: String { databaseManager.databaseURL?.path ?? activeDatabaseProfile.databaseFilename }

    // Navigation & Reactive UI State
    var refreshToken: UUID = UUID()
    var sidebarRefreshToken: UUID = UUID()
    var listRefreshToken: UUID = UUID()
    var threadRefreshToken: UUID = UUID()
    var inspectorRefreshToken: UUID = UUID()
    var contactsRefreshToken: UUID = UUID()
    var activeModule: AppWorkspaceModule = .mail
    var sidebarSelection: SidebarSelection? = .unifiedInbox
    var selectedThreadId: UUID?
    var selectedTicketId: UUID?
    var searchQuery: String = "" {
        didSet {
            scheduleSearchDebounce()
        }
    }
    var debouncedSearchQuery: String = ""
    @ObservationIgnored private var searchDebounceTask: Task<Void, Never>?
    var showTicketInspector: Bool = true
    var showCommandPalette: Bool = false
    var isApplyingRules: Bool = false

    // Auto-dismissing banner
    var statusBannerMessage: String? {
        didSet {
            scheduleBannerDismiss()
        }
    }
    private var bannerDismissTask: Task<Void, Never>?

    // Undo Send queue
    var pendingUndoSend: PendingUndoSend?
    var pendingQuickReplyAttachmentURLs: [URL] = []
    var activeExcelTrackingNumber: String = ""
    @ObservationIgnored var rmaBridgeRecordsCache: [UUID: [RMABridgeRecord]] = [:]
    let excelRMAController = ExcelRMATableController()

    @ObservationIgnored private var hasBootstrapped: Bool = false
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?

    init() {
        let kc = KeychainService()
        let settings = SettingsStore()
        let notifications = NotificationService()
        let initialProfile: DatabaseProfile = settings.data.isDemoModeEnabled ? .demo : .production
        let stack = Self.makeStack(profile: initialProfile, keychainService: kc, settingsStore: settings)

        self.keychainService = kc
        self.settingsStore = settings
        self.notificationService = notifications
        self.rmaBridge = RMABridgeClient(keychainService: kc)
        self.activeDatabaseProfile = initialProfile

        self.databaseManager = stack.databaseManager
        self.attachmentStorage = stack.attachmentStorage
        self.accountRepository = stack.accountRepository
        self.mailRepository = stack.mailRepository
        self.ticketRepository = stack.ticketRepository
        self.assetRepository = stack.assetRepository
        self.pop3StateRepository = stack.pop3StateRepository
        self.contactRepository = stack.contactRepository
        self.labelRepository = stack.labelRepository
        self.draftRepository = stack.draftRepository
        self.ruleRepository = stack.ruleRepository
        self.savedFilterRepository = stack.savedFilterRepository
        self.matchingEngine = stack.matchingEngine
        self.ticketWorkflow = stack.ticketWorkflow
        self.mergeSplitService = stack.mergeSplitService
        self.ingestionService = stack.ingestionService
        self.outgoingMailService = stack.outgoingMailService
        self.syncCoordinator = stack.syncCoordinator
        self.demoDataSeeder = stack.demoDataSeeder
        self.demoTransportSimulator = stack.demoTransportSimulator

        bindCoordinatorCallbacks(stack.syncCoordinator)

        notifications.onOpenThreadRequested = { [weak self] threadId, ticketId in
            guard let self else { return }
            if let ticketId {
                self.jumpToTicket(ticketId: ticketId, threadId: threadId)
            } else {
                self.jumpToMailThread(threadId: threadId)
            }
            Task { @MainActor in
                await self.setThreadsRead([threadId], isRead: true)
            }
        }
    }

    private static func makeStack(
        profile: DatabaseProfile,
        keychainService: KeychainService,
        settingsStore: SettingsStore
    ) -> ServiceStack {
        let db: DatabaseManager
        let storage: AttachmentStorage
        do {
            db = try DatabaseManager(profile: profile)
            storage = try AttachmentStorage(profile: profile)
        } catch {
            fatalError("Failed to initialize MailZ storage for \(profile.rawValue): \(error)")
        }

        let accRepo = AccountRepository(dbManager: db)
        let mRepo = MailRepository(dbManager: db)
        let tRepo = TicketRepository(dbManager: db)
        let aRepo = AssetRepository(dbManager: db)
        let pRepo = POP3StateRepository(dbManager: db)
        let cRepo = ContactRepository(dbManager: db)
        let lRepo = LabelRepository(dbManager: db)
        let dRepo = DraftRepository(dbManager: db)
        let rRepo = RuleRepository(dbManager: db)
        let sfRepo = SavedFilterRepository(dbManager: db)
        let matcher = ThreadMatchingEngine(mailRepository: mRepo, ticketRepository: tRepo)
        let workflow = TicketWorkflowService(mailRepository: mRepo, ticketRepository: tRepo)
        let mergeSplit = ThreadMergeSplitService(
            mailRepository: mRepo,
            ticketRepository: tRepo,
            accountRepository: accRepo,
            ticketWorkflow: workflow
        )
        let ingestion = MessageIngestionService(
            accountRepository: accRepo,
            mailRepository: mRepo,
            ticketRepository: tRepo,
            contactRepository: cRepo,
            labelRepository: lRepo,
            ruleRepository: rRepo,
            attachmentStorage: storage,
            matchingEngine: matcher,
            ticketWorkflow: workflow
        )
        let outgoing = OutgoingMailService(
            accountRepository: accRepo,
            mailRepository: mRepo,
            ticketRepository: tRepo,
            contactRepository: cRepo,
            labelRepository: lRepo,
            ruleRepository: rRepo,
            attachmentStorage: storage,
            keychainService: keychainService,
            ticketWorkflow: workflow
        )
        let coordinator = SyncCoordinator(
            accountRepository: accRepo,
            mailRepository: mRepo,
            pop3StateRepository: pRepo,
            keychainService: keychainService,
            attachmentStorage: storage,
            ingestionService: ingestion,
            settingsStore: settingsStore
        )
        let seeder = DemoDataSeeder(
            accountRepository: accRepo,
            mailRepository: mRepo,
            ticketRepository: tRepo,
            assetRepository: aRepo,
            contactRepository: cRepo,
            labelRepository: lRepo,
            ruleRepository: rRepo,
            attachmentStorage: storage
        )
        let simulator = DemoTransportSimulator(
            accountRepository: accRepo,
            mailRepository: mRepo,
            ticketRepository: tRepo,
            ingestionService: ingestion
        )

        return ServiceStack(
            databaseManager: db,
            attachmentStorage: storage,
            accountRepository: accRepo,
            mailRepository: mRepo,
            ticketRepository: tRepo,
            assetRepository: aRepo,
            pop3StateRepository: pRepo,
            contactRepository: cRepo,
            labelRepository: lRepo,
            draftRepository: dRepo,
            ruleRepository: rRepo,
            savedFilterRepository: sfRepo,
            matchingEngine: matcher,
            ticketWorkflow: workflow,
            mergeSplitService: mergeSplit,
            ingestionService: ingestion,
            outgoingMailService: outgoing,
            syncCoordinator: coordinator,
            demoDataSeeder: seeder,
            demoTransportSimulator: simulator
        )
    }

    private func applyStack(_ stack: ServiceStack) {
        self.databaseManager = stack.databaseManager
        self.attachmentStorage = stack.attachmentStorage
        self.accountRepository = stack.accountRepository
        self.mailRepository = stack.mailRepository
        self.ticketRepository = stack.ticketRepository
        self.assetRepository = stack.assetRepository
        self.pop3StateRepository = stack.pop3StateRepository
        self.contactRepository = stack.contactRepository
        self.labelRepository = stack.labelRepository
        self.draftRepository = stack.draftRepository
        self.ruleRepository = stack.ruleRepository
        self.savedFilterRepository = stack.savedFilterRepository
        self.matchingEngine = stack.matchingEngine
        self.ticketWorkflow = stack.ticketWorkflow
        self.mergeSplitService = stack.mergeSplitService
        self.ingestionService = stack.ingestionService
        self.outgoingMailService = stack.outgoingMailService
        self.syncCoordinator = stack.syncCoordinator
        self.demoDataSeeder = stack.demoDataSeeder
        self.demoTransportSimulator = stack.demoTransportSimulator

        bindCoordinatorCallbacks(stack.syncCoordinator)
    }

    private func bindCoordinatorCallbacks(_ coordinator: SyncCoordinator) {
        coordinator.setOnDataChanged { [weak self] scopes, touchedThreadIds in
            self?.handleSyncDataChanged(scopes: scopes, touchedThreadIds: touchedThreadIds)
        }
        coordinator.setOnNewIncomingMessages { [weak self] items in
            guard let self else { return }
            await self.notificationService.notifyNewMessages(items, settings: self.settingsStore.data)
        }
    }

    private func handleSyncDataChanged(scopes: RefreshScope, touchedThreadIds: Set<UUID>) {
        var effectiveScopes = scopes
        if effectiveScopes.contains(.thread) && !touchedThreadIds.isEmpty {
            if let activeThread = selectedThreadId, touchedThreadIds.contains(activeThread) {
                // Active thread received new messages; keep .thread and .inspector
            } else {
                effectiveScopes.remove(.thread)
                effectiveScopes.remove(.inspector)
            }
        }
        if !effectiveScopes.isEmpty {
            triggerRefresh(effectiveScopes)
        }
    }

    func bootstrap() async {
        await refreshDockBadge()
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        if isDemoMode {
            try? await demoDataSeeder.seedIfEmpty(settings: settingsStore.data)
        }
        try? await accountRepository.cleanupAndNormalizeFolders()
        if settingsStore.data.notificationsEnabled {
            _ = await notificationService.requestAuthorizationIfNeeded()
        }
        await syncCoordinator.configureSchedulers()
        installWakeObserverIfNeeded()
        triggerRefresh(.all)
        Task { @MainActor [weak self] in
            await self?.syncCoordinator.syncAllAccounts()
            await self?.refreshDockBadge()
        }
    }

    private func installWakeObserverIfNeeded() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.syncCoordinator.configureSchedulers()
                await self.syncCoordinator.syncAllAccounts()
                await self.refreshDockBadge()
            }
        }
    }

    func refreshDockBadge() async {
        let unreadCount = (try? await mailRepository.fetchUnifiedInboxUnreadCount()) ?? 0
        if unreadCount == 0 {
            await notificationService.removeAllDeliveredNotifications()
        }
        guard settingsStore.data.showDockUnreadBadge else {
            NSApp?.dockTile.badgeLabel = nil
            return
        }
        NSApp?.dockTile.badgeLabel = unreadCount > 0 ? "\(unreadCount)" : nil
    }

    func sendTestNotification() async {
        await notificationService.sendTestNotification()
        statusBannerMessage = "Wysłano testowe powiadomienie systemowe."
    }

    func setDemoMode(_ enabled: Bool) async {
        await switchDatabase(to: enabled ? .demo : .production, forceResetDemo: false)
    }

    func reloadApplication() async {
        guard !isReloadingApp && !isSwitchingDatabase else { return }
        isReloadingApp = true
        defer { isReloadingApp = false }

        syncCoordinator.stopAll()
        pendingUndoSend?.timerTask?.cancel()
        pendingUndoSend = nil

        ThreadSnapshotCache.shared.invalidateAll()
        MessageHeightCache.shared.clear()
        MessageWebView.clearCaches()

        databaseManager.close()
        let newStack = Self.makeStack(
            profile: activeDatabaseProfile,
            keychainService: keychainService,
            settingsStore: settingsStore
        )
        applyStack(newStack)

        if activeDatabaseProfile == .demo {
            try? await demoDataSeeder.seedIfEmpty(settings: settingsStore.data)
        }
        try? await accountRepository.cleanupAndNormalizeFolders()
        await syncCoordinator.configureSchedulers()
        await refreshDockBadge()

        uiReloadToken = UUID()
        triggerRefresh(.all)
        statusBannerMessage = "Przeładowano interfejs i logikę aplikacji."

        Task { @MainActor [weak self] in
            await self?.syncCoordinator.syncAllAccounts()
            await self?.refreshDockBadge()
        }
    }

    func restoreDatabaseBackup(from zipURL: URL) async throws {
        guard !isReloadingApp && !isSwitchingDatabase else { return }
        isReloadingApp = true
        defer { isReloadingApp = false }

        syncCoordinator.stopAll()
        pendingUndoSend?.timerTask?.cancel()
        pendingUndoSend = nil

        ThreadSnapshotCache.shared.invalidateAll()
        MessageHeightCache.shared.clear()
        MessageWebView.clearCaches()

        databaseManager.close()

        try DatabaseMaintenanceService.restoreBackupArchive(
            from: zipURL,
            profile: activeDatabaseProfile,
            attachmentsBaseURL: attachmentStorage.baseDirectory
        )

        let newStack = Self.makeStack(
            profile: activeDatabaseProfile,
            keychainService: keychainService,
            settingsStore: settingsStore
        )
        applyStack(newStack)

        try? await accountRepository.cleanupAndNormalizeFolders()
        await syncCoordinator.configureSchedulers()
        await refreshDockBadge()

        uiReloadToken = UUID()
        triggerRefresh(.all)
        statusBannerMessage = "Przywrócono kopię zapasową i przeładowano aplikację."
    }

    private func switchDatabase(to targetProfile: DatabaseProfile, forceResetDemo: Bool) async {
        guard !isSwitchingDatabase else { return }
        if !forceResetDemo && activeDatabaseProfile == targetProfile {
            return
        }

        isSwitchingDatabase = true
        defer { isSwitchingDatabase = false }

        syncCoordinator.stopAll()
        pendingUndoSend?.timerTask?.cancel()
        pendingUndoSend = nil

        databaseManager.close()

        if forceResetDemo && targetProfile == .demo {
            DatabaseManager.deleteDemoDatabaseFiles()
            AttachmentStorage.clearDemoDirectory()
        }

        let newStack = Self.makeStack(
            profile: targetProfile,
            keychainService: keychainService,
            settingsStore: settingsStore
        )
        applyStack(newStack)

        activeDatabaseProfile = targetProfile
        settingsStore.data.isDemoModeEnabled = (targetProfile == .demo)

        selectedThreadId = nil
        selectedTicketId = nil
        sidebarSelection = .unifiedInbox
        searchQuery = ""
        debouncedSearchQuery = ""

        if targetProfile == .demo {
            try? await demoDataSeeder.seedIfEmpty(settings: settingsStore.data)
        }
        try? await accountRepository.cleanupAndNormalizeFolders()
        await syncCoordinator.configureSchedulers()

        if forceResetDemo {
            statusBannerMessage = "Zresetowano bazę danych Demo (mailz-demo.sqlite)."
        } else if targetProfile == .demo {
            statusBannerMessage = "Tryb Demo włączony — aktywna baza: mailz-demo.sqlite."
        } else {
            statusBannerMessage = "Tryb produkcyjny — aktywna baza: mailz.sqlite."
        }
        triggerRefresh(.all)
    }

    func triggerRefresh(_ scopes: RefreshScope = .all) {
        if scopes == .all {
            refreshToken = UUID()
        }
        if scopes.contains(.sidebar) {
            sidebarRefreshToken = UUID()
            Task { @MainActor [weak self] in
                await self?.refreshDockBadge()
            }
        }
        if scopes.contains(.list) {
            listRefreshToken = UUID()
        }
        if scopes.contains(.thread) {
            threadRefreshToken = UUID()
        }
        if scopes.contains(.inspector) {
            inspectorRefreshToken = UUID()
        }
        if scopes.contains(.contacts) {
            contactsRefreshToken = UUID()
        }
    }

    private func scheduleSearchDebounce() {
        searchDebounceTask?.cancel()
        let currentQuery = searchQuery
        if currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            debouncedSearchQuery = ""
            return
        }
        searchDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.debouncedSearchQuery = currentQuery
        }
    }

    private func scheduleBannerDismiss() {
        bannerDismissTask?.cancel()
        guard let message = statusBannerMessage, !message.isEmpty else { return }
        bannerDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            if self?.statusBannerMessage == message {
                self?.statusBannerMessage = nil
            }
        }
    }

    func queueOutgoingMessage(
        request: OutgoingComposeRequest,
        draftIdToDelete: UUID?,
        reopenContext: ComposerDraftContext?
    ) async throws {
        let delay = settingsStore.data.undoSendDelaySeconds
        if delay <= 0 {
            _ = try await outgoingMailService.send(request, settings: settingsStore.data)
            if let draftIdToDelete {
                try? await draftRepository.delete(id: draftIdToDelete)
            }
            statusBannerMessage = AppLocalization.string("message.sent_banner")
            triggerRefresh()
            return
        }

        // Flush any already-pending send before queuing a new one
        if let existing = pendingUndoSend {
            await flushPendingSendNow(existing, cancelTimer: true)
        }

        let pending = PendingUndoSend(
            request: request,
            draftIdToDelete: draftIdToDelete,
            remainingSeconds: delay,
            draftContextForReopen: reopenContext
        )
        pendingUndoSend = pending

        pending.timerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled, !pending.hasSettled, self.pendingUndoSend?.id == pending.id, pending.remainingSeconds > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || pending.hasSettled { return }
                pending.remainingSeconds -= 1
            }
            if !Task.isCancelled, !pending.hasSettled, self.pendingUndoSend?.id == pending.id {
                await self.flushPendingSendNow(pending, cancelTimer: false)
            }
        }
        triggerRefresh()
    }

    private func flushPendingSendNow(_ pending: PendingUndoSend, cancelTimer: Bool = true) async {
        guard !pending.hasSettled else { return }
        pending.hasSettled = true
        if cancelTimer {
            pending.timerTask?.cancel()
        }
        pending.timerTask = nil
        if pendingUndoSend?.id == pending.id {
            pendingUndoSend = nil
        }
        do {
            _ = try await outgoingMailService.send(pending.request, settings: settingsStore.data)
            if let draftId = pending.draftIdToDelete {
                try? await draftRepository.delete(id: draftId)
            }
            statusBannerMessage = AppLocalization.string("message.sent_banner")
        } catch {
            statusBannerMessage = error.localizedDescription
        }
        triggerRefresh()
    }

    func undoPendingSend() -> ComposerDraftContext? {
        guard let pending = pendingUndoSend, !pending.hasSettled else { return nil }
        pending.hasSettled = true
        pending.timerTask?.cancel()
        pending.timerTask = nil
        pendingUndoSend = nil
        statusBannerMessage = AppLocalization.string("message.send_undone")
        triggerRefresh()
        return pending.draftContextForReopen
    }

    func loadDemoWorkspace() async {
        if !isDemoMode {
            await setDemoMode(true)
            return
        }
        do {
            try await demoDataSeeder.seedIfEmpty(settings: settingsStore.data)
            await syncCoordinator.configureSchedulers()
            statusBannerMessage = "Tryb Demo włączony — aktywna baza: mailz-demo.sqlite."
            triggerRefresh(.all)
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func resetDemoWorkspace() async {
        await switchDatabase(to: .demo, forceResetDemo: true)
    }

    func jumpToTicket(ticketId: UUID, threadId: UUID) {
        sidebarSelection = .allTickets
        selectedTicketId = ticketId
        selectedThreadId = threadId
        showTicketInspector = true
    }

    func jumpToMailThread(threadId: UUID) {
        sidebarSelection = .unifiedInbox
        selectedThreadId = threadId
    }

    func setThreadsRead(_ threadIds: [UUID], isRead: Bool, refreshScopes: RefreshScope = [.sidebar, .list, .thread]) async {
        guard !threadIds.isEmpty else { return }
        try? await mailRepository.setThreadsRead(threadIds: threadIds, isRead: isRead)
        if isRead {
            await notificationService.removeDeliveredNotifications(forThreadIds: threadIds)
        }
        triggerRefresh(refreshScopes)
    }

    func markAllRead(accountId: UUID, accountName: String) async {
        do {
            let (updated, affectedThreads) = try await mailRepository.markAllRead(accountId: accountId)
            if !affectedThreads.isEmpty {
                await notificationService.removeDeliveredNotifications(forThreadIds: affectedThreads)
            }
            triggerRefresh([.sidebar, .list, .thread])
            if updated > 0 {
                statusBannerMessage = "Oznaczono \(updated) wiadomości w „\(accountName)” jako przeczytane."
            } else {
                statusBannerMessage = "Wszystkie wiadomości w „\(accountName)” są już przeczytane."
            }
            let coordinator = syncCoordinator
            Task { @MainActor in
                await coordinator.markRemoteIMAPFoldersSeen(accountId: accountId, folderIds: nil)
            }
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func markAllRead(folderId: UUID, folderName: String) async {
        do {
            let folder = try? await accountRepository.fetchFolder(id: folderId)
            let (updated, affectedThreads) = try await mailRepository.markAllRead(folderId: folderId)
            if !affectedThreads.isEmpty {
                await notificationService.removeDeliveredNotifications(forThreadIds: affectedThreads)
            }
            triggerRefresh([.sidebar, .list, .thread])
            if updated > 0 {
                statusBannerMessage = "Oznaczono \(updated) wiadomości w „\(folderName)” jako przeczytane."
            } else {
                statusBannerMessage = "Wszystkie wiadomości w „\(folderName)” są już przeczytane."
            }
            if let accountId = folder?.accountId {
                let coordinator = syncCoordinator
                Task { @MainActor in
                    await coordinator.markRemoteIMAPFoldersSeen(accountId: accountId, folderIds: [folderId])
                }
            }
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func runRulesOnExistingEmails() async {
        guard !isApplyingRules else { return }
        isApplyingRules = true
        defer { isApplyingRules = false }

        statusBannerMessage = "Skanowanie wiadomości i aplikowanie reguł..."
        do {
            let res = try await ingestionService.applyRulesToExistingMessages(settings: settingsStore.data)
            if !res.markedReadThreadIds.isEmpty {
                await notificationService.removeDeliveredNotifications(forThreadIds: res.markedReadThreadIds)
            }
            triggerRefresh(.all)

            if res.rulesEvaluated == 0 {
                statusBannerMessage = "Brak aktywnych reguł automatyzacji do zastosowania."
            } else {
                var summaryParts: [String] = []
                if res.labelsAssigned > 0 { summaryParts.append("etykiety: \(res.labelsAssigned)") }
                if res.messagesMoved > 0 { summaryParts.append("przeniesiono: \(res.messagesMoved)") }
                if res.messagesMarkedRead > 0 { summaryParts.append("przeczytane: \(res.messagesMarkedRead)") }
                if res.ticketsCreated > 0 { summaryParts.append("nowe tickety: \(res.ticketsCreated)") }
                if res.ticketsUpdated > 0 { summaryParts.append("zaktualizowane tickety: \(res.ticketsUpdated)") }

                let details = summaryParts.isEmpty ? "brak nowych zmian" : summaryParts.joined(separator: ", ")
                statusBannerMessage = "Przeskanowano \(res.messagesScanned) wiadomości (dopasowano \(res.messagesMatched)): \(details)."
            }
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func runDemoClientReopen() async {
        do {
            let msg = try await demoTransportSimulator.simulateClientReplyToClosedTicket(settings: settingsStore.data)
            statusBannerMessage = msg
            triggerRefresh()
            if let latest = try? await mailRepository.fetchThreadListItems(limit: 1).first {
                await notificationService.notifyNewMessages([
                    IncomingNotificationItem(
                        messageId: UUID(),
                        threadId: latest.thread.id,
                        ticketId: latest.ticket?.id,
                        ticketCode: latest.ticket?.displayCode,
                        senderDisplay: latest.thread.participantSummary.isEmpty ? "Demo Client" : latest.thread.participantSummary,
                        subject: latest.thread.displaySubject,
                        snippet: latest.thread.snippet
                    )
                ], settings: settingsStore.data)
            }
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func runDemoExternalClientSync() async {
        do {
            let msg = try await demoTransportSimulator.simulateExternalClientReply(settings: settingsStore.data)
            statusBannerMessage = msg
            triggerRefresh()
            if let latest = try? await mailRepository.fetchThreadListItems(limit: 1).first {
                await notificationService.notifyNewMessages([
                    IncomingNotificationItem(
                        messageId: UUID(),
                        threadId: latest.thread.id,
                        ticketId: latest.ticket?.id,
                        ticketCode: latest.ticket?.displayCode,
                        senderDisplay: latest.thread.participantSummary.isEmpty ? "External Client" : latest.thread.participantSummary,
                        subject: latest.thread.displaySubject,
                        snippet: latest.thread.snippet
                    )
                ], settings: settingsStore.data)
            }
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    func runDemoAutoCCEcho() async {
        do {
            let msg = try await demoTransportSimulator.simulateAutoCCEcho(settings: settingsStore.data)
            statusBannerMessage = msg
            triggerRefresh()
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }
}
