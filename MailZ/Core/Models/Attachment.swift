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
    var extractedText: String?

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
        downloadState: AttachmentDownloadState = .pending,
        extractedText: String? = nil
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
        self.extractedText = extractedText
    }

    static func normalizeContentId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("<") { cleaned.removeFirst() }
        while cleaned.hasSuffix(">") { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func isCIDReferenced(_ rawContentId: String?, inHTML bodyHTML: String?) -> Bool {
        guard let cid = normalizeContentId(rawContentId)?.lowercased(),
              !cid.isEmpty,
              let bodyHTML,
              !bodyHTML.isEmpty else {
            return false
        }
        let lowerHTML = bodyHTML.lowercased()
        if lowerHTML.contains("cid:\(cid)") {
            return true
        }
        if let encoded = cid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?.lowercased(),
           encoded != cid,
           lowerHTML.contains("cid:\(encoded)") {
            return true
        }
        return false
    }

    static func isEffectivelyInline(_ attachment: Attachment, inHTML bodyHTML: String?) -> Bool {
        guard attachment.mimeType.lowercased().hasPrefix("image/") else {
            return false
        }
        return isCIDReferenced(attachment.contentId, inHTML: bodyHTML)
    }
}
