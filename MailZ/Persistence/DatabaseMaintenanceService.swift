import Foundation
import GRDB

nonisolated struct AccountStorageStat: Identifiable, Hashable, Sendable {
    var id: UUID
    var displayName: String
    var emailAddress: String
    var totalBytes: Int64
    var downloadedCount: Int
}

nonisolated struct StorageUsageSummary: Sendable {
    var databaseBytes: Int64
    var walBytes: Int64
    var attachmentsBytes: Int64
    var downloadedAttachmentCount: Int
    var unindexedAttachmentCount: Int
    var accountStats: [AccountStorageStat]
}

nonisolated enum DatabaseMaintenanceService {
    static func computeStorageSummary(
        dbManager: DatabaseManager,
        attachmentStorage: AttachmentStorage
    ) async throws -> StorageUsageSummary {
        let fm = FileManager.default
        let dbBytes = fileSize(at: dbManager.databaseURL)
        let walURL = dbManager.databaseURL.map { URL(fileURLWithPath: $0.path + "-wal") }
        let walBytes = fileSize(at: walURL)

        let dbStats = try await dbManager.read { db -> (accounts: [Account], countsByAccount: [UUID: Int], unindexed: Int, totalDownloaded: Int) in
            let accounts = try Account.order(Column("displayName").asc).fetchAll(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT m.accountId AS accountId, COUNT(*) AS cnt
                FROM attachments att
                JOIN messages m ON m.id = att.messageId
                WHERE att.downloadState = 'downloaded' AND att.localRelativePath IS NOT NULL
                GROUP BY m.accountId
                """)
            var countsByAccount: [UUID: Int] = [:]
            var totalDownloaded = 0
            for row in rows {
                if let accountId = UUID.fromDatabaseValue(row["accountId"]) {
                    let c: Int = row["cnt"]
                    countsByAccount[accountId] = c
                    totalDownloaded += c
                }
            }
            let unindexedCount = try Int.fetchOne(db, sql: """
                SELECT COUNT(*)
                FROM attachments
                WHERE downloadState = 'downloaded'
                  AND localRelativePath IS NOT NULL
                  AND (extractedText IS NULL OR extractedText = '')
                """) ?? 0
            return (accounts, countsByAccount, unindexedCount, totalDownloaded)
        }

        var accountStats: [AccountStorageStat] = []
        var totalAttBytes: Int64 = 0
        for account in dbStats.accounts {
            let accDir = attachmentStorage.baseDirectory.appendingPathComponent(account.id.uuidString, isDirectory: true)
            let dirBytes = directorySize(at: accDir, fileManager: fm)
            totalAttBytes += dirBytes
            accountStats.append(AccountStorageStat(
                id: account.id,
                displayName: account.displayName,
                emailAddress: account.emailAddress,
                totalBytes: dirBytes,
                downloadedCount: dbStats.countsByAccount[account.id] ?? 0
            ))
        }

        if totalAttBytes == 0 && fm.fileExists(atPath: attachmentStorage.baseDirectory.path) {
            totalAttBytes = directorySize(at: attachmentStorage.baseDirectory, fileManager: fm)
        }

        return StorageUsageSummary(
            databaseBytes: dbBytes,
            walBytes: walBytes,
            attachmentsBytes: totalAttBytes,
            downloadedAttachmentCount: dbStats.totalDownloaded,
            unindexedAttachmentCount: dbStats.unindexed,
            accountStats: accountStats
        )
    }

    static func compactDatabase(dbManager: DatabaseManager) async throws {
        try await dbManager.dbWriter.barrierWriteWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE);")
            try db.execute(sql: "VACUUM;")
        }
    }

    static func clearDownloadedAttachmentCache(
        dbManager: DatabaseManager,
        attachmentStorage: AttachmentStorage,
        olderThanDays: Int?
    ) async throws -> Int {
        let cutoffDate = olderThanDays.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: Date()) }

        let targets = try await dbManager.read { db -> [(id: UUID, relativePath: String)] in
            var sql = """
                SELECT att.id, att.localRelativePath
                FROM attachments att
                JOIN messages m ON m.id = att.messageId
                WHERE att.downloadState = 'downloaded'
                  AND att.localRelativePath IS NOT NULL
                  AND att.imapPartSpecifier IS NOT NULL
                """
            var args: [any DatabaseValueConvertible] = []
            if let cutoffDate {
                sql += " AND m.date < ?"
                args.append(cutoffDate)
            }
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.compactMap { row in
                guard let id = UUID.fromDatabaseValue(row["id"]),
                      let rel: String = row["localRelativePath"] else {
                    return nil
                }
                return (id, rel)
            }
        }

        guard !targets.isEmpty else { return 0 }
        let fm = FileManager.default
        var removedIds: [UUID] = []
        for item in targets {
            let fileURL = attachmentStorage.fileURL(forRelativePath: item.relativePath)
            if fm.fileExists(atPath: fileURL.path) {
                try? fm.removeItem(at: fileURL)
            }
            removedIds.append(item.id)
        }

        let idsToRemove = removedIds
        try await dbManager.write { db in
            let chunkSize = 400
            var idx = 0
            while idx < idsToRemove.count {
                let end = min(idx + chunkSize, idsToRemove.count)
                let chunk = Array(idsToRemove[idx..<end])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                try db.execute(
                    sql: """
                        UPDATE attachments
                        SET localRelativePath = NULL,
                            downloadState = 'pending',
                            extractedText = NULL
                        WHERE id IN (\(placeholders))
                        """,
                    arguments: StatementArguments(chunk)
                )
                idx = end
            }
        }
        return idsToRemove.count
    }

    static func reindexDownloadedAttachments(
        dbManager: DatabaseManager,
        attachmentStorage: AttachmentStorage
    ) async throws -> Int {
        let candidates = try await dbManager.read { db -> [Attachment] in
            try Attachment
                .filter(
                    Column("downloadState") == AttachmentDownloadState.downloaded.rawValue
                        && Column("localRelativePath") != nil
                        && (Column("extractedText") == nil || Column("extractedText") == "")
                )
                .fetchAll(db)
        }

        var updates: [(UUID, String)] = []
        for att in candidates {
            guard let rel = att.localRelativePath else { continue }
            guard AttachmentTextExtractor.isSupported(mimeType: att.mimeType, filename: att.filename) else {
                continue
            }
            let fileURL = attachmentStorage.fileURL(forRelativePath: rel)
            if let text = AttachmentTextExtractor.extractText(from: fileURL, mimeType: att.mimeType, filename: att.filename) {
                updates.append((att.id, text))
            }
        }

        guard !updates.isEmpty else { return 0 }
        try await dbManager.write { db in
            for (id, text) in updates {
                try db.execute(
                    sql: "UPDATE attachments SET extractedText = ? WHERE id = ?",
                    arguments: [text, id]
                )
            }
        }
        return updates.count
    }

    static func exportBackupArchive(
        dbManager: DatabaseManager,
        attachmentStorage: AttachmentStorage,
        to destinationZipURL: URL
    ) async throws {
        let access = destinationZipURL.startAccessingSecurityScopedResource()
        defer {
            if access { destinationZipURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("MailZBackupExport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let dbFilename = dbManager.profile.databaseFilename
        let stagedDBURL = stagingDir.appendingPathComponent(dbFilename, isDirectory: false)
        let backupQueue = try DatabaseQueue(path: stagedDBURL.path)
        try dbManager.dbWriter.backup(to: backupQueue)
        try backupQueue.close()

        let stagedAttachmentsURL = stagingDir.appendingPathComponent("Attachments", isDirectory: true)
        if fm.fileExists(atPath: attachmentStorage.baseDirectory.path) {
            try fm.copyItem(at: attachmentStorage.baseDirectory, to: stagedAttachmentsURL)
        } else {
            try fm.createDirectory(at: stagedAttachmentsURL, withIntermediateDirectories: true)
        }

        if fm.fileExists(atPath: destinationZipURL.path) {
            try fm.removeItem(at: destinationZipURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", stagingDir.path, destinationZipURL.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "MailZ.Backup",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Failed to package backup archive (exit \(process.terminationStatus))."]
            )
        }
    }

    static func restoreBackupArchive(
        from sourceZipURL: URL,
        profile: DatabaseProfile,
        attachmentsBaseURL: URL
    ) throws {
        let access = sourceZipURL.startAccessingSecurityScopedResource()
        defer {
            if access { sourceZipURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let unpackDir = fm.temporaryDirectory
            .appendingPathComponent("MailZBackupRestore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: unpackDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", sourceZipURL.path, unpackDir.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "MailZ.Backup",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Failed to unpack backup archive."]
            )
        }

        // Locate sqlite file at root or 1 level inside wrapper folder
        let candidateDB = findFile(named: profile.databaseFilename, under: unpackDir, fileManager: fm)
            ?? findAnySQLite(under: unpackDir, fileManager: fm)
        guard let sourceDBURL = candidateDB else {
            throw NSError(
                domain: "MailZ.Backup",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Backup archive does not contain a MailZ SQLite database."]
            )
        }

        let checkQueue = try DatabaseQueue(path: sourceDBURL.path)
        let integrity = try checkQueue.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check;")
        }
        try checkQueue.close()
        guard integrity?.lowercased() == "ok" else {
            throw NSError(
                domain: "MailZ.Backup",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: "SQLite integrity check failed on backup file."]
            )
        }

        let liveDBURL = try DatabaseManager.databaseURL(for: profile)
        let sidecars = [liveDBURL.path + "-wal", liveDBURL.path + "-shm"]
        for path in sidecars where fm.fileExists(atPath: path) {
            try? fm.removeItem(atPath: path)
        }
        if fm.fileExists(atPath: liveDBURL.path) {
            try fm.removeItem(at: liveDBURL)
        }
        try fm.copyItem(at: sourceDBURL, to: liveDBURL)

        let sourceAttachments = sourceDBURL.deletingLastPathComponent().appendingPathComponent("Attachments", isDirectory: true)
        if fm.fileExists(atPath: sourceAttachments.path) {
            if fm.fileExists(atPath: attachmentsBaseURL.path) {
                try? fm.removeItem(at: attachmentsBaseURL)
            }
            try fm.copyItem(at: sourceAttachments, to: attachmentsBaseURL)
        }
    }

    private static func findFile(named target: String, under root: URL, fileManager: FileManager) -> URL? {
        let direct = root.appendingPathComponent(target, isDirectory: false)
        if fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        if let children = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for child in children {
                let nested = child.appendingPathComponent(target, isDirectory: false)
                if fileManager.fileExists(atPath: nested.path) {
                    return nested
                }
            }
        }
        return nil
    }

    private static func findAnySQLite(under root: URL, fileManager: FileManager) -> URL? {
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return nil
        }
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "sqlite" {
            return url
        }
        return nil
    }

    private static func fileSize(at url: URL?) -> Int64 {
        guard let url,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return 0
        }
        return num.int64Value
    }

    private static func directorySize(at url: URL, fileManager: FileManager) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }
}
