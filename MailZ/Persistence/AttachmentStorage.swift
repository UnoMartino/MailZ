import Foundation

nonisolated final class AttachmentStorage: Sendable {
    let baseDirectory: URL

    init(baseDirectory: URL? = nil) throws {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            self.baseDirectory = try Self.directoryURL(for: .production)
        }
        try FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    convenience init(profile: DatabaseProfile) throws {
        try self.init(baseDirectory: Self.directoryURL(for: profile))
    }

    static func directoryURL(for profile: DatabaseProfile) throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return appSupport
            .appendingPathComponent("MailZ", isDirectory: true)
            .appendingPathComponent(profile.attachmentsFolderName, isDirectory: true)
    }

    static func clearDemoDirectory() {
        guard let url = try? directoryURL(for: .demo),
              FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func saveAttachmentData(
        _ data: Data,
        accountId: UUID,
        messageId: UUID,
        attachmentId: UUID,
        filename: String
    ) throws -> String {
        let sanitized = Self.sanitizeFilename(filename)
        let relativePath = "\(accountId.uuidString)/\(messageId.uuidString)/\(attachmentId.uuidString)-\(sanitized)"
        let targetURL = baseDirectory.appendingPathComponent(relativePath, isDirectory: false)
        let parentURL = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        try data.write(to: targetURL, options: .atomic)
        return relativePath
    }

    func fileURL(forRelativePath relativePath: String) -> URL {
        baseDirectory.appendingPathComponent(relativePath, isDirectory: false)
    }

    func loadData(forRelativePath relativePath: String) throws -> Data {
        let url = fileURL(forRelativePath: relativePath)
        return try Data(contentsOf: url)
    }

    func fileExists(forRelativePath relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(forRelativePath: relativePath).path)
    }

    func deleteAttachments(forAccountId accountId: UUID) {
        let accountDir = baseDirectory.appendingPathComponent(accountId.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: accountDir)
    }

    func deleteAttachments(forAccountId accountId: UUID, messageId: UUID) {
        let msgDir = baseDirectory
            .appendingPathComponent(accountId.uuidString, isDirectory: true)
            .appendingPathComponent(messageId.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: msgDir)
    }

    func exportAttachment(relativePath: String, to destinationURL: URL) throws {
        let sourceURL = fileURL(forRelativePath: relativePath)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
    }

    func dragFileURL(for attachment: Attachment) -> URL? {
        guard attachment.downloadState == .downloaded,
              let rel = attachment.localRelativePath else {
            return nil
        }
        let sourceURL = fileURL(forRelativePath: rel)
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else { return nil }

        let dragDir = fm.temporaryDirectory
            .appendingPathComponent("MailZDrag", isDirectory: true)
            .appendingPathComponent(attachment.id.uuidString, isDirectory: true)
        try? fm.createDirectory(at: dragDir, withIntermediateDirectories: true)

        let cleanName = Self.sanitizeFilename(attachment.filename)
        let destURL = dragDir.appendingPathComponent(cleanName, isDirectory: false)
        if fm.fileExists(atPath: destURL.path) {
            return destURL
        }
        do {
            try fm.linkItem(at: sourceURL, to: destURL)
            return destURL
        } catch {
            do {
                try fm.copyItem(at: sourceURL, to: destURL)
                return destURL
            } catch {
                return nil
            }
        }
    }

    static func writeTemporaryTransferFile(filename: String, data: Data) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
            .appendingPathComponent("MailZTransfer", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(sanitizeFilename(filename), isDirectory: false)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func exportAttachments(
        _ items: [(filename: String, relativePath: String)],
        toDirectory directoryURL: URL
    ) throws -> Int {
        let access = directoryURL.startAccessingSecurityScopedResource()
        defer {
            if access {
                directoryURL.stopAccessingSecurityScopedResource()
            }
        }

        var exportedCount = 0
        var usedNames: Set<String> = []
        let fm = FileManager.default

        for item in items {
            let sourceURL = fileURL(forRelativePath: item.relativePath)
            guard fm.fileExists(atPath: sourceURL.path) else { continue }

            let cleanName = Self.sanitizeFilename(item.filename)
            let nsName = cleanName as NSString
            let stem = nsName.deletingPathExtension
            let ext = nsName.pathExtension

            var candidateName = cleanName
            var candidateURL = directoryURL.appendingPathComponent(candidateName, isDirectory: false)
            var suffix = 2
            while usedNames.contains(candidateName.lowercased()) || fm.fileExists(atPath: candidateURL.path) {
                candidateName = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
                candidateURL = directoryURL.appendingPathComponent(candidateName, isDirectory: false)
                suffix += 1
            }

            usedNames.insert(candidateName.lowercased())
            try fm.copyItem(at: sourceURL, to: candidateURL)
            exportedCount += 1
        }
        return exportedCount
    }

    static func sanitizeFilename(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidChars = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let parts = trimmed.components(separatedBy: invalidChars).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_")
        if joined.isEmpty || joined == "." || joined == ".." {
            return "attachment.bin"
        }
        if joined.count > 160 {
            return String(joined.prefix(160))
        }
        return joined
    }
}
