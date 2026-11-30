import Foundation
import GRDB

nonisolated final class AccountRepository: Sendable {
    private let dbManager: DatabaseManager

    init(dbManager: DatabaseManager) {
        self.dbManager = dbManager
    }

    func fetchAll() async throws -> [Account] {
        try await dbManager.read { db in
            try Account.order(Column("createdAt").asc).fetchAll(db)
        }
    }

    func fetchAccount(id: UUID) async throws -> Account? {
        try await dbManager.read { db in
            try Account.fetchOne(db, key: id)
        }
    }

    func save(_ account: Account) async throws {
        try await dbManager.write { db in
            try account.save(db)
        }
    }

    func delete(accountId: UUID) async throws {
        try await dbManager.write { db in
            _ = try Account.deleteOne(db, key: accountId)
        }
    }

    func updateSyncStatus(accountId: UUID, lastSyncAt: Date?, lastSyncError: String?) async throws {
        try await dbManager.write { db in
            try db.execute(
                sql: "UPDATE accounts SET lastSyncAt = ?, lastSyncError = ? WHERE id = ?",
                arguments: [lastSyncAt, lastSyncError, accountId]
            )
        }
    }

    func fetchFolders(accountId: UUID) async throws -> [Folder] {
        try await dbManager.read { db in
            try Folder
                .filter(Column("accountId") == accountId)
                .order(Column("sortOrder").asc, Column("name").asc)
                .fetchAll(db)
        }
    }

    func fetchFolder(accountId: UUID, role: FolderRole) async throws -> Folder? {
        try await dbManager.read { db in
            try Folder
                .filter(Column("accountId") == accountId && Column("role") == role.rawValue)
                .fetchOne(db)
        }
    }

    func fetchFolder(id: UUID) async throws -> Folder? {
        try await dbManager.read { db in
            try Folder.fetchOne(db, key: id)
        }
    }

    func saveFolder(_ folder: Folder) async throws {
        try await dbManager.write { db in
            try folder.save(db)
        }
    }

    func ensureDefaultFolders(for account: Account) async throws -> [Folder] {
        try await dbManager.write { db in
            let existing = try Folder
                .filter(Column("accountId") == account.id)
                .fetchAll(db)
            if !existing.isEmpty {
                return existing.sorted { $0.sortOrder < $1.sortOrder }
            }
            let roles: [(FolderRole, String)] = account.incomingProtocol == .pop3
                ? [(.inbox, "INBOX"), (.sent, "Sent"), (.drafts, "Drafts"), (.trash, "Trash")]
                : [(.inbox, "INBOX"), (.sent, "Sent"), (.drafts, "Drafts"), (.archive, "Archive"), (.spam, "Junk"), (.trash, "Trash")]
            var created: [Folder] = []
            for (role, remotePath) in roles {
                let folder = Folder(
                    accountId: account.id,
                    name: role.localizedName,
                    remotePath: remotePath,
                    role: role
                )
                try folder.insert(db)
                created.append(folder)
            }
            return created
        }
    }

    func cleanupAndNormalizeFolders(accountId: UUID? = nil, activeRemotePaths: Set<String>? = nil) async throws {
        try await dbManager.write { db in
            let accounts: [Account]
            if let accountId {
                accounts = try Account.fetchOne(db, key: accountId).map { [$0] } ?? []
            } else {
                accounts = try Account.fetchAll(db)
            }

            let standardPlaceholderPaths: [FolderRole: Set<String>] = [
                .inbox: ["INBOX"],
                .sent: ["Sent"],
                .drafts: ["Drafts"],
                .archive: ["Archive"],
                .spam: ["Junk"],
                .trash: ["Trash"]
            ]

            for account in accounts {
                var folders = try Folder
                    .filter(Column("accountId") == account.id)
                    .order(Column("sortOrder").asc, Column("name").asc)
                    .fetchAll(db)
                guard !folders.isEmpty else { continue }

                var messageCounts: [UUID: Int] = [:]
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT folderId, COUNT(*) AS cnt FROM messages WHERE accountId = ? GROUP BY folderId",
                    arguments: [account.id]
                )
                for row in rows {
                    let fid: UUID = row["folderId"]
                    let cnt: Int = row["cnt"]
                    messageCounts[fid] = cnt
                }

                // 1. Decode Modified UTF-7 and strip INBOX. / INBOX/ prefix from display names
                for idx in folders.indices {
                    let cleaned = IMAPClient.cleanFolderDisplayName(remotePath: folders[idx].remotePath)
                    if folders[idx].role == .custom && folders[idx].name != cleaned {
                        folders[idx].name = cleaned
                        try folders[idx].update(db)
                    } else if folders[idx].role != .custom {
                        // Also keep cleaned server name stored in `name` so demoting a secondary role reveals real name
                        let desired = cleaned.isEmpty ? folders[idx].role.localizedName : cleaned
                        if folders[idx].name != desired {
                            folders[idx].name = desired
                            try folders[idx].update(db)
                        }
                    }
                }

                // 2. Deduplicate folders sharing the same non-custom FolderRole
                let specialRoles: [FolderRole] = [.inbox, .sent, .drafts, .archive, .spam, .trash]
                var deletedFolderIds: Set<UUID> = []

                for role in specialRoles {
                    let group = folders.filter { $0.role == role && !deletedFolderIds.contains($0.id) }
                    guard group.count > 1 else { continue }

                    let keeper = group.max { lhs, rhs in
                        Self.folderKeeperRank(
                            lhs,
                            msgCount: messageCounts[lhs.id] ?? 0,
                            account: account,
                            activeRemotePaths: activeRemotePaths,
                            standardPaths: standardPlaceholderPaths[role] ?? []
                        ) < Self.folderKeeperRank(
                            rhs,
                            msgCount: messageCounts[rhs.id] ?? 0,
                            account: account,
                            activeRemotePaths: activeRemotePaths,
                            standardPaths: standardPlaceholderPaths[role] ?? []
                        )
                    }!

                    for var dup in group where dup.id != keeper.id {
                        let dupMsgs = messageCounts[dup.id] ?? 0
                        let isPlaceholderPath = standardPlaceholderPaths[role]?.contains(dup.remotePath) == true
                        let isSyncedRealIMAPFolder = account.incomingProtocol == .imap
                            && !isPlaceholderPath
                            && (activeRemotePaths == nil
                                || activeRemotePaths?.contains(dup.remotePath) == true
                                || dup.uidValidity != nil
                                || dup.uidNext != nil)
                            && dup.remotePath.caseInsensitiveCompare(keeper.remotePath) != .orderedSame

                        if isSyncedRealIMAPFolder {
                            // Keep distinct server folder (e.g. Deleted Messages / Kosz), show its real name
                            let cleanName = IMAPClient.cleanFolderDisplayName(remotePath: dup.remotePath)
                            dup.role = .custom
                            dup.sortOrder = FolderRole.custom.defaultSortOrder
                            dup.name = cleanName
                            try dup.update(db)
                            if let idx = folders.firstIndex(where: { $0.id == dup.id }) {
                                folders[idx] = dup
                            }
                        } else {
                            if dupMsgs > 0 {
                                try db.execute(
                                    sql: "UPDATE messages SET folderId = ? WHERE folderId = ?",
                                    arguments: [keeper.id, dup.id]
                                )
                                messageCounts[keeper.id, default: 0] += dupMsgs
                                messageCounts[dup.id] = 0
                            }
                            _ = try Folder.deleteOne(db, key: dup.id)
                            deletedFolderIds.insert(dup.id)
                        }
                    }
                }

                // 3. Remove empty leftover folders from protocol switches or deleted remote folders
                for folder in folders where !deletedFolderIds.contains(folder.id) {
                    let msgCount = messageCounts[folder.id] ?? 0
                    guard msgCount == 0 else { continue }

                    if account.incomingProtocol == .pop3 {
                        if folder.role == .archive || folder.role == .spam || folder.role == .custom {
                            _ = try Folder.deleteOne(db, key: folder.id)
                            deletedFolderIds.insert(folder.id)
                        }
                    } else if account.incomingProtocol == .imap, let activeRemotePaths {
                        if !activeRemotePaths.contains(folder.remotePath) && folder.uidValidity == nil {
                            _ = try Folder.deleteOne(db, key: folder.id)
                            deletedFolderIds.insert(folder.id)
                        }
                    }
                }

                // 4. Recalculate unreadCount for remaining folders
                for folder in folders where !deletedFolderIds.contains(folder.id) {
                    try MailRepository.recalculateFolderUnread(db: db, folderId: folder.id)
                }
            }
        }
    }

    private nonisolated static func folderKeeperRank(
        _ folder: Folder,
        msgCount: Int,
        account: Account,
        activeRemotePaths: Set<String>?,
        standardPaths: Set<String>
    ) -> (Int, Int, Int, Int) {
        let inActiveRemote = activeRemotePaths?.contains(folder.remotePath) == true ? 1 : 0
        let hasSyncState = (folder.uidValidity != nil || folder.uidNext != nil) ? 1 : 0
        let matchesStandardPOP3 = (account.incomingProtocol == .pop3 && standardPaths.contains(folder.remotePath)) ? 1 : 0
        let hasRemotePrefix = (account.incomingProtocol == .imap && !standardPaths.contains(folder.remotePath)) ? 1 : 0
        return (
            account.incomingProtocol == .pop3 ? matchesStandardPOP3 : inActiveRemote,
            account.incomingProtocol == .imap ? hasSyncState : msgCount,
            msgCount,
            hasRemotePrefix
        )
    }
}
