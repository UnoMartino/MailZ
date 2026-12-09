import Foundation
import Observation

private struct SyncBatchResult {
    var didChangeData: Bool
    var touchedThreadIds: Set<UUID>
    var newlyArrived: [IncomingNotificationItem]
}

@Observable
@MainActor
final class SyncCoordinator {
    var syncingAccountIds: Set<UUID> = []
    var loadingOlderFolderIds: Set<UUID> = []
    var lastSyncErrorByAccount: [UUID: String] = [:]
    var lastGlobalSyncAt: Date?

    private let accountRepository: AccountRepository
    private let mailRepository: MailRepository
    private let pop3StateRepository: POP3StateRepository
    private let keychainService: KeychainService
    private let attachmentStorage: AttachmentStorage
    private let ingestionService: MessageIngestionService
    private let settingsStore: SettingsStore
    private var onDataChanged: (@MainActor (RefreshScope, Set<UUID>) async -> Void)?
    private var onNewIncomingMessages: (@MainActor ([IncomingNotificationItem]) async -> Void)?

    private var pop3TimerTasks: [UUID: Task<Void, Never>] = [:]
    private var imapIdleTasks: [UUID: Task<Void, Never>] = [:]

    init(
        accountRepository: AccountRepository,
        mailRepository: MailRepository,
        pop3StateRepository: POP3StateRepository,
        keychainService: KeychainService,
        attachmentStorage: AttachmentStorage,
        ingestionService: MessageIngestionService,
        settingsStore: SettingsStore
    ) {
        self.accountRepository = accountRepository
        self.mailRepository = mailRepository
        self.pop3StateRepository = pop3StateRepository
        self.keychainService = keychainService
        self.attachmentStorage = attachmentStorage
        self.ingestionService = ingestionService
        self.settingsStore = settingsStore
    }

    func setOnDataChanged(_ handler: @escaping @MainActor (RefreshScope, Set<UUID>) async -> Void) {
        self.onDataChanged = handler
    }

    func setOnNewIncomingMessages(_ handler: @escaping @MainActor ([IncomingNotificationItem]) async -> Void) {
        self.onNewIncomingMessages = handler
    }

    func configureSchedulers() async {
        let accounts = (try? await accountRepository.fetchAll()) ?? []
        reschedulePOP3Timers(accounts: accounts)
        configureIMAPIdleWatchers(accounts: accounts)
    }

    func stopAll() {
        for task in pop3TimerTasks.values {
            task.cancel()
        }
        pop3TimerTasks.removeAll()
        for task in imapIdleTasks.values {
            task.cancel()
        }
        imapIdleTasks.removeAll()
        syncingAccountIds.removeAll()
        loadingOlderFolderIds.removeAll()
    }

    func reschedulePOP3Timers(accounts: [Account]) {
        for task in pop3TimerTasks.values {
            task.cancel()
        }
        pop3TimerTasks.removeAll()

        for account in accounts where account.isEnabled && account.incomingProtocol == .pop3 && account.pop3PollIntervalMinutes > 0 {
            let intervalMinutes = account.pop3PollIntervalMinutes
            let accountId = account.id
            let task = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(intervalMinutes * 60))
                    guard !Task.isCancelled else { break }
                    if let self, let latest = try? await self.accountRepository.fetchAccount(id: accountId) {
                        await self.syncAccount(latest)
                    }
                }
            }
            pop3TimerTasks[account.id] = task
        }
    }

    func configureIMAPIdleWatchers(accounts: [Account]) {
        for task in imapIdleTasks.values {
            task.cancel()
        }
        imapIdleTasks.removeAll()

        for account in accounts where account.isEnabled && !account.isDemo && account.incomingProtocol == .imap {
            let accountId = account.id
            let task = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { break }
                    let currentAccount = try? await self.accountRepository.fetchAccount(id: accountId)
                    guard let currentAccount, currentAccount.isEnabled, !currentAccount.isDemo else { break }

                    let password = (try? self.keychainService.loadPassword(accountId: currentAccount.id, kind: .incoming)) ?? ""
                    let creds = MailCredentials(
                        host: currentAccount.incomingHost,
                        port: currentAccount.incomingPort,
                        tlsMode: currentAccount.incomingTLS,
                        username: currentAccount.incomingUsername.isEmpty ? currentAccount.emailAddress : currentAccount.incomingUsername,
                        password: password
                    )
                    let client = IMAPClient(credentials: creds)
                    do {
                        try await client.connect()
                        try await client.login()
                        _ = try await client.select(mailbox: "INBOX")
                        let changed = try await client.idle(timeoutSeconds: 180)
                        await client.logout()
                        if changed {
                            await self.syncAccount(currentAccount)
                        }
                    } catch {
                        await client.logout()
                        try? await Task.sleep(for: .seconds(30))
                    }
                }
            }
            imapIdleTasks[account.id] = task
        }
    }

    func syncAllAccounts() async {
        let accounts = (try? await accountRepository.fetchAll()) ?? []
        for account in accounts where account.isEnabled {
            await syncAccount(account)
        }
        lastGlobalSyncAt = Date()
    }

    func syncAccount(_ account: Account) async {
        guard !syncingAccountIds.contains(account.id) else { return }
        syncingAccountIds.insert(account.id)
        lastSyncErrorByAccount[account.id] = nil
        defer {
            syncingAccountIds.remove(account.id)
        }

        do {
            if account.isDemo {
                try await accountRepository.updateSyncStatus(accountId: account.id, lastSyncAt: Date(), lastSyncError: nil)
                lastGlobalSyncAt = Date()
                return
            }

            let outcome: SyncBatchResult
            switch account.incomingProtocol {
            case .imap:
                outcome = try await syncIMAPAccount(account)
            case .pop3:
                outcome = try await syncPOP3Account(account)
            }

            try await accountRepository.updateSyncStatus(accountId: account.id, lastSyncAt: Date(), lastSyncError: nil)
            lastGlobalSyncAt = Date()
            if outcome.didChangeData {
                await onDataChanged?([.sidebar, .list, .thread, .inspector], outcome.touchedThreadIds)
            }
            if !outcome.newlyArrived.isEmpty {
                await onNewIncomingMessages?(outcome.newlyArrived)
            }
        } catch {
            let message = error.localizedDescription
            lastSyncErrorByAccount[account.id] = message
            try? await accountRepository.updateSyncStatus(accountId: account.id, lastSyncAt: account.lastSyncAt, lastSyncError: message)
        }
    }

    func downloadAttachment(
        _ attachment: Attachment,
        account: Account,
        folder: Folder,
        message: EmailMessage
    ) async throws -> Attachment {
        if let relativePath = attachment.localRelativePath,
           attachmentStorage.fileExists(forRelativePath: relativePath) {
            return attachment
        }
        guard account.incomingProtocol == .imap,
              !account.isDemo,
              let uid = message.remoteUID,
              let partSpec = attachment.imapPartSpecifier else {
            throw MailTransportError.protocolError("Attachment payload cannot be fetched on demand.")
        }

        var updated = attachment
        updated.downloadState = .downloading
        try await mailRepository.updateAttachment(updated)

        let password = (try? keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let creds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: password
        )
        let client = IMAPClient(credentials: creds)
        try await client.connect()
        do {
            try await client.login()
            _ = try await client.select(mailbox: folder.remotePath)
            let partData = try await client.uidFetchBodyPart(uid: uid, partSpecifier: partSpec)
            await client.logout()

            let relativePath = try attachmentStorage.saveAttachmentData(
                partData,
                accountId: account.id,
                messageId: message.id,
                attachmentId: attachment.id,
                filename: attachment.filename
            )
            updated.localRelativePath = relativePath
            updated.sizeBytes = Int64(partData.count)
            updated.downloadState = .downloaded
            let fileURL = attachmentStorage.fileURL(forRelativePath: relativePath)
            updated.extractedText = AttachmentTextExtractor.extractText(
                from: fileURL,
                mimeType: updated.mimeType,
                filename: updated.filename
            )
            try await mailRepository.updateAttachment(updated)
            await onDataChanged?([.thread, .inspector], [message.threadId])
            return updated
        } catch {
            await client.logout()
            updated.downloadState = .failed
            try? await mailRepository.updateAttachment(updated)
            throw error
        }
    }

    // MARK: - IMAP Incremental Sync (INBOX + Sent + Other Folders)

    private func syncIMAPAccount(_ account: Account) async throws -> SyncBatchResult {
        let password = (try? keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let creds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: password
        )
        let client = IMAPClient(credentials: creds)
        try await client.connect()
        do {
            try await client.login()
            let rawRemoteFolders = try await client.listFolders()
            let remoteFolders = Self.reconcileRemoteFolderRoles(rawRemoteFolders)
            var localFolders = try await accountRepository.fetchFolders(accountId: account.id)
            var didChangeData = false
            let remotePathSet = Set(remoteFolders.map(\.remotePath))

            for remote in remoteFolders {
                if let exactIndex = localFolders.firstIndex(where: {
                    $0.remotePath == remote.remotePath
                        || (remote.role == .inbox && $0.role == .inbox && $0.remotePath.caseInsensitiveCompare("INBOX") == .orderedSame)
                }) {
                    var existing = localFolders[exactIndex]
                    if existing.name != remote.name || existing.role != remote.role || existing.sortOrder != remote.role.defaultSortOrder {
                        existing.name = remote.name
                        existing.role = remote.role
                        existing.sortOrder = remote.role.defaultSortOrder
                        try await accountRepository.saveFolder(existing)
                        localFolders[exactIndex] = existing
                        didChangeData = true
                    }
                } else if remote.role != .custom,
                          let placeholderIndex = localFolders.firstIndex(where: {
                              $0.role == remote.role && !remotePathSet.contains($0.remotePath)
                          }) {
                    // Adopt placeholder folder (e.g. default "Sent" -> server's "INBOX.Sent")
                    var adopted = localFolders[placeholderIndex]
                    adopted.name = remote.name
                    adopted.remotePath = remote.remotePath
                    adopted.role = remote.role
                    adopted.sortOrder = remote.role.defaultSortOrder
                    try await accountRepository.saveFolder(adopted)
                    localFolders[placeholderIndex] = adopted
                    didChangeData = true
                } else {
                    let folder = Folder(
                        accountId: account.id,
                        name: remote.name,
                        remotePath: remote.remotePath,
                        role: remote.role
                    )
                    try await accountRepository.saveFolder(folder)
                    localFolders.append(folder)
                    didChangeData = true
                }
            }

            try? await accountRepository.cleanupAndNormalizeFolders(
                accountId: account.id,
                activeRemotePaths: remotePathSet
            )
            localFolders = try await accountRepository.fetchFolders(accountId: account.id)

            // Sync INBOX and Sent first so external client replies and incoming mails are matched promptly
            let orderedFolders = localFolders
                .filter { remotePathSet.contains($0.remotePath) }
                .sorted { lhs, rhs in
                    let lhsPriority = (lhs.role == .inbox ? 0 : (lhs.role == .sent ? 1 : 2))
                    let rhsPriority = (rhs.role == .inbox ? 0 : (rhs.role == .sent ? 1 : 2))
                    if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
                    return lhs.sortOrder < rhs.sortOrder
                }

            let settings = settingsStore.data
            let cachedRules = await ingestionService.loadAutomationRules()
            var ingestedSinceNotify = 0
            var lastProgressNotifyAt = Date()
            var touchedThreadIds: Set<UUID> = []
            var batchTouchedThreadIds: Set<UUID> = []
            var newlyArrived: [IncomingNotificationItem] = []

            for var folder in orderedFolders where folder.role != .trash && folder.role != .spam {
                let state = try await client.select(mailbox: folder.remotePath)
                let isIncremental = (folder.uidValidity == state.uidValidity && folder.uidNext != nil)
                let minUID: Int64? = isIncremental ? folder.uidNext : nil

                let uids = try await client.uidSearch(minUID: minUID)
                let batchUIDs = isIncremental ? uids : Array(uids.suffix(100))
                for uid in batchUIDs {
                    let fetched = try await client.uidFetchRawMessage(uid: uid)
                    let isRead = fetched.flags.contains("\\Seen")
                    let isFlagged = fetched.flags.contains("\\Flagged")
                    let result = try await ingestionService.ingest(
                        rawData: fetched.rawData,
                        account: account,
                        folder: folder,
                        remoteUID: uid,
                        pop3UIDL: nil,
                        isRead: isRead,
                        isFlagged: isFlagged,
                        cachedRules: cachedRules,
                        settings: settings
                    )
                    if !result.wasDeduplicatedEcho {
                        didChangeData = true
                        touchedThreadIds.insert(result.thread.id)
                        batchTouchedThreadIds.insert(result.thread.id)
                        ingestedSinceNotify += 1
                    }
                    if isIncremental,
                       folder.role == .inbox,
                       !result.wasDeduplicatedEcho,
                       !result.message.isOutgoing,
                       !result.message.isDraft,
                       !result.message.isRead {
                        newlyArrived.append(IncomingNotificationItem(
                            messageId: result.message.id,
                            threadId: result.thread.id,
                            ticketId: result.ticket?.id,
                            ticketCode: result.ticket?.displayCode,
                            senderDisplay: result.message.fromAddress.displayNameOrEmail,
                            subject: result.message.subject,
                            snippet: result.message.snippet
                        ))
                    }
                    if ingestedSinceNotify >= 25 && Date().timeIntervalSince(lastProgressNotifyAt) >= 1.5 {
                        ingestedSinceNotify = 0
                        lastProgressNotifyAt = Date()
                        await onDataChanged?([.sidebar, .list], batchTouchedThreadIds)
                        batchTouchedThreadIds.removeAll()
                    }
                }

                if !isIncremental {
                    folder.lowestSyncedUID = batchUIDs.min() ?? 1
                } else if folder.lowestSyncedUID == nil, let firstUID = batchUIDs.min() {
                    folder.lowestSyncedUID = firstUID
                }
                folder.uidValidity = state.uidValidity
                folder.uidNext = max(state.uidNext, (uids.max() ?? 0) + 1)
                try await accountRepository.saveFolder(folder)
            }

            await client.logout()
            return SyncBatchResult(
                didChangeData: didChangeData,
                touchedThreadIds: touchedThreadIds,
                newlyArrived: newlyArrived
            )
        } catch {
            await client.logout()
            throw error
        }
    }

    func loadOlderIMAPMessages(folderId: UUID, batchSize: Int = 100) async {
        guard !loadingOlderFolderIds.contains(folderId),
              var folder = try? await accountRepository.fetchFolder(id: folderId),
              let lowest = folder.lowestSyncedUID,
              lowest > 1,
              let account = try? await accountRepository.fetchAccount(id: folder.accountId),
              account.isEnabled,
              !account.isDemo,
              account.incomingProtocol == .imap else {
            return
        }

        loadingOlderFolderIds.insert(folderId)
        defer { loadingOlderFolderIds.remove(folderId) }

        let password = (try? keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let creds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: password
        )
        let client = IMAPClient(credentials: creds)
        let settings = settingsStore.data
        let cachedRules = await ingestionService.loadAutomationRules()

        do {
            try await client.connect()
            try await client.login()
            _ = try await client.select(mailbox: folder.remotePath)
            let olderUIDs = try await client.uidSearch(minUID: 1, maxUID: lowest - 1)
            let batch = Array(olderUIDs.suffix(max(1, batchSize)))

            if batch.isEmpty {
                folder.lowestSyncedUID = 1
                try? await accountRepository.saveFolder(folder)
                await client.logout()
                await onDataChanged?([.list], [])
                return
            }

            var ingestedSinceNotify = 0
            var lastProgressNotifyAt = Date()
            var didIngestAny = false
            var touchedThreadIds: Set<UUID> = []
            for uid in batch {
                let fetched = try await client.uidFetchRawMessage(uid: uid)
                let isRead = fetched.flags.contains("\\Seen")
                let isFlagged = fetched.flags.contains("\\Flagged")
                let result = try await ingestionService.ingest(
                    rawData: fetched.rawData,
                    account: account,
                    folder: folder,
                    remoteUID: uid,
                    pop3UIDL: nil,
                    isRead: isRead,
                    isFlagged: isFlagged,
                    cachedRules: cachedRules,
                    settings: settings
                )
                if !result.wasDeduplicatedEcho {
                    didIngestAny = true
                    touchedThreadIds.insert(result.thread.id)
                    ingestedSinceNotify += 1
                }
                if ingestedSinceNotify >= 25 && Date().timeIntervalSince(lastProgressNotifyAt) >= 1.5 {
                    ingestedSinceNotify = 0
                    lastProgressNotifyAt = Date()
                    await onDataChanged?([.sidebar, .list], touchedThreadIds)
                }
            }

            folder.lowestSyncedUID = batch.min() ?? 1
            try await accountRepository.saveFolder(folder)
            await client.logout()
            if didIngestAny {
                await onDataChanged?([.sidebar, .list, .thread], touchedThreadIds)
            } else {
                await onDataChanged?([.list], [])
            }
        } catch {
            await client.logout()
            lastSyncErrorByAccount[account.id] = error.localizedDescription
        }
    }

    // MARK: - POP3 Polling & Delete Policy

    private func syncPOP3Account(_ account: Account) async throws -> SyncBatchResult {
        let password = (try? keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let creds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: password
        )
        let folders = try await accountRepository.ensureDefaultFolders(for: account)
        let inboxFolder = folders.first(where: { $0.role == .inbox }) ?? folders[0]
        let settings = settingsStore.data
        let cachedRules = await ingestionService.loadAutomationRules()

        let client = POP3Client(credentials: creds)
        try await client.connect()
        do {
            try await client.authenticate()
            let entries = try await client.uidl()
            let knownUIDLs = try await pop3StateRepository.knownUIDLs(accountId: account.id)

            let hadKnownHistory = !knownUIDLs.isEmpty
            var newlyDeletedUIDLs: [String] = []
            var ingestedSinceNotify = 0
            var lastProgressNotifyAt = Date()
            var didChangeData = false
            var touchedThreadIds: Set<UUID> = []
            var batchTouchedThreadIds: Set<UUID> = []
            var newlyArrived: [IncomingNotificationItem] = []

            for entry in entries where !knownUIDLs.contains(entry.uidl) {
                let rawData = try await client.retr(number: entry.number)
                let result = try await ingestionService.ingest(
                    rawData: rawData,
                    account: account,
                    folder: inboxFolder,
                    remoteUID: nil,
                    pop3UIDL: entry.uidl,
                    isRead: false,
                    isFlagged: false,
                    cachedRules: cachedRules,
                    settings: settings
                )
                if !result.wasDeduplicatedEcho {
                    didChangeData = true
                    touchedThreadIds.insert(result.thread.id)
                    batchTouchedThreadIds.insert(result.thread.id)
                    ingestedSinceNotify += 1
                }
                if hadKnownHistory,
                   !result.wasDeduplicatedEcho,
                   !result.message.isOutgoing,
                   !result.message.isDraft,
                   !result.message.isRead {
                    newlyArrived.append(IncomingNotificationItem(
                        messageId: result.message.id,
                        threadId: result.thread.id,
                        ticketId: result.ticket?.id,
                        ticketCode: result.ticket?.displayCode,
                        senderDisplay: result.message.fromAddress.displayNameOrEmail,
                        subject: result.message.subject,
                        snippet: result.message.snippet
                    ))
                }
                if ingestedSinceNotify >= 25 && Date().timeIntervalSince(lastProgressNotifyAt) >= 1.5 {
                    ingestedSinceNotify = 0
                    lastProgressNotifyAt = Date()
                    await onDataChanged?([.sidebar, .list], batchTouchedThreadIds)
                    batchTouchedThreadIds.removeAll()
                }

                let deleteNow = account.pop3DeletePolicy == .immediately
                if deleteNow {
                    try await client.dele(number: entry.number)
                    newlyDeletedUIDLs.append(entry.uidl)
                }

                try await pop3StateRepository.recordFetched(
                    accountId: account.id,
                    uidl: entry.uidl,
                    rfcMessageId: result.message.rfcMessageId,
                    deletedImmediately: deleteNow
                )
            }

            if account.pop3DeletePolicy == .afterDays {
                let eligible = Set(try await pop3StateRepository.uidlsEligibleForDeletion(
                    accountId: account.id,
                    olderThanDays: max(1, account.pop3DeleteAfterDays)
                ))
                var deletedBatch: [String] = []
                for entry in entries where eligible.contains(entry.uidl) {
                    try await client.dele(number: entry.number)
                    deletedBatch.append(entry.uidl)
                }
                if !deletedBatch.isEmpty {
                    try await pop3StateRepository.markDeletedOnServer(accountId: account.id, uidls: deletedBatch)
                }
            }

            await client.quit()
            return SyncBatchResult(
                didChangeData: didChangeData,
                touchedThreadIds: touchedThreadIds,
                newlyArrived: newlyArrived
            )
        } catch {
            await client.quit()
            throw error
        }
    }

    func markRemoteIMAPFoldersSeen(accountId: UUID, folderIds: [UUID]?) async {
        guard let account = try? await accountRepository.fetchAccount(id: accountId),
              !account.isDemo,
              account.incomingProtocol == .imap else {
            return
        }
        let allFolders = (try? await accountRepository.fetchFolders(accountId: accountId)) ?? []
        let targets: [Folder]
        if let folderIds {
            let idSet = Set(folderIds)
            targets = allFolders.filter { idSet.contains($0.id) }
        } else {
            targets = allFolders
        }
        guard !targets.isEmpty else { return }

        let password = (try? keychainService.loadPassword(accountId: account.id, kind: .incoming)) ?? ""
        let creds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: password
        )
        let client = IMAPClient(credentials: creds)
        do {
            try await client.connect()
            try await client.login()
            for folder in targets {
                if let state = try? await client.select(mailbox: folder.remotePath), state.exists > 0 {
                    try? await client.storeAllSeen()
                }
            }
            await client.logout()
        } catch {
            await client.logout()
        }
    }

    static func testAccountConnection(
        account: Account,
        incomingPassword: String,
        smtpPassword: String
    ) async throws {
        if account.isDemo {
            return
        }

        let inCreds = MailCredentials(
            host: account.incomingHost,
            port: account.incomingPort,
            tlsMode: account.incomingTLS,
            username: account.incomingUsername.isEmpty ? account.emailAddress : account.incomingUsername,
            password: incomingPassword
        )
        switch account.incomingProtocol {
        case .imap:
            let imap = IMAPClient(credentials: inCreds)
            try await imap.testConnection()
        case .pop3:
            let pop3 = POP3Client(credentials: inCreds)
            try await pop3.testConnection()
        }

        let smtpCreds = MailCredentials(
            host: account.smtpHost,
            port: account.smtpPort,
            tlsMode: account.smtpTLS,
            username: account.smtpUsername.isEmpty ? account.emailAddress : account.smtpUsername,
            password: smtpPassword
        )
        let smtp = SMTPClient(credentials: smtpCreds)
        try await smtp.testConnection()
    }

    private static func reconcileRemoteFolderRoles(_ folders: [IMAPFolderInfo]) -> [IMAPFolderInfo] {
        var result = folders
        let specialRoles: [FolderRole] = [.inbox, .sent, .drafts, .archive, .spam, .trash]
        let preferredNamesByRole: [FolderRole: Set<String>] = [
            .inbox: ["inbox"],
            .sent: ["sent", "sent items", "wysłane", "wyslane"],
            .drafts: ["drafts", "draft", "szkice"],
            .archive: ["archive", "archiwum"],
            .spam: ["junk", "spam"],
            .trash: ["trash", "kosz", "deleted items", "deleted messages"]
        ]

        for role in specialRoles {
            let matchingIndices = result.indices.filter { result[$0].role == role }
            guard matchingIndices.count > 1 else { continue }

            let preferredNames = preferredNamesByRole[role] ?? []
            let keeperIndex = matchingIndices.max { lhsIdx, rhsIdx in
                let lhs = result[lhsIdx]
                let rhs = result[rhsIdx]
                if lhs.hasExplicitRoleAttribute != rhs.hasExplicitRoleAttribute {
                    return !lhs.hasExplicitRoleAttribute && rhs.hasExplicitRoleAttribute
                }
                let lhsPreferred = preferredNames.contains(lhs.name.lowercased())
                let rhsPreferred = preferredNames.contains(rhs.name.lowercased())
                if lhsPreferred != rhsPreferred {
                    return !lhsPreferred && rhsPreferred
                }
                return lhs.remotePath.count > rhs.remotePath.count
            }

            for idx in matchingIndices where idx != keeperIndex {
                result[idx].role = .custom
            }
        }
        return result
    }
}
