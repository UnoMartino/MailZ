import Foundation
import GRDB

nonisolated enum AttachmentDownloadState: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case pending
    case downloading
    case downloaded
    case failed
}

nonisolated struct Attachment: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "attachments"

    var id: UUID
    var messageId: UUID
    var filename: String
    var mimeType: String
    var contentId: String?
    var isInline: Bool
    var sizeBytes: Int64
    var localRelativePath: String?
    var imapPartSpecifier: String?
    var downloadState: AttachmentDownloadState

    init(
        id: UUID = UUID(),
        messageId: UUID,
        filename: String,
        mimeType: String,
        contentId: String? = nil,
        isInline: Bool = false,
        sizeBytes: Int64 = 0,
        localRelativePath: String? = nil,
        imapPartSpecifier: String? = nil,
        downloadState: AttachmentDownloadState = .pending
    ) {
        self.id = id
        self.messageId = messageId
        self.filename = filename
        self.mimeType = mimeType
        self.contentId = Self.normalizeContentId(contentId)
        self.isInline = isInline
        self.sizeBytes = sizeBytes
        self.localRelativePath = localRelativePath
        self.imapPartSpecifier = imapPartSpecifier
        self.downloadState = downloadState
    }

    static func normalizeContentId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("<") { cleaned.removeFirst() }
        while cleaned.hasSuffix(">") { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
