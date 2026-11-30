import Foundation
import GRDB

nonisolated struct EmailMessage: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "messages"

    var id: UUID
    var accountId: UUID
    var folderId: UUID
    var threadId: UUID
    var rfcMessageId: String
    var inReplyTo: String?
    var referencesJson: String
    var remoteUID: Int64?
    var pop3UIDL: String?
    var fromName: String?
    var fromEmail: String
    var toJson: String
    var ccJson: String
    var bccJson: String
    var replyToJson: String
    var subject: String
    var date: Date
    var receivedAt: Date
    var bodyPlain: String
    var bodyHTML: String?
    var snippet: String
    var isRead: Bool
    var isFlagged: Bool
    var isOutgoing: Bool
    var isDraft: Bool
    var isDeduplicatedEcho: Bool
    var xMailZTicketId: String?
    var rawHeaders: String
    var sizeBytes: Int64

    init(
        id: UUID = UUID(),
        accountId: UUID,
        folderId: UUID,
        threadId: UUID,
        rfcMessageId: String,
        inReplyTo: String? = nil,
        references: [String] = [],
        remoteUID: Int64? = nil,
        pop3UIDL: String? = nil,
        fromName: String? = nil,
        fromEmail: String,
        to: [EmailAddress] = [],
        cc: [EmailAddress] = [],
        bcc: [EmailAddress] = [],
        replyTo: [EmailAddress] = [],
        subject: String,
        date: Date = Date(),
        receivedAt: Date = Date(),
        bodyPlain: String = "",
        bodyHTML: String? = nil,
        snippet: String? = nil,
        isRead: Bool = false,
        isFlagged: Bool = false,
        isOutgoing: Bool = false,
        isDraft: Bool = false,
        isDeduplicatedEcho: Bool = false,
        xMailZTicketId: String? = nil,
        rawHeaders: String = "",
        sizeBytes: Int64 = 0
    ) {
        self.id = id
        self.accountId = accountId
        self.folderId = folderId
        self.threadId = threadId
        self.rfcMessageId = Self.normalizeMessageId(rfcMessageId) ?? rfcMessageId
        self.inReplyTo = Self.normalizeMessageId(inReplyTo)
        self.referencesJson = Self.encodeJSON(references.compactMap(Self.normalizeMessageId))
        self.remoteUID = remoteUID
        self.pop3UIDL = pop3UIDL
        self.fromName = fromName
        self.fromEmail = fromEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        self.toJson = Self.encodeJSON(to)
        self.ccJson = Self.encodeJSON(cc)
        self.bccJson = Self.encodeJSON(bcc)
        self.replyToJson = Self.encodeJSON(replyTo)
        self.subject = subject
        self.date = date
        self.receivedAt = receivedAt
        self.bodyPlain = bodyPlain
        self.bodyHTML = bodyHTML
        self.snippet = snippet ?? Self.makeSnippet(from: bodyPlain)
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.isOutgoing = isOutgoing
        self.isDraft = isDraft
        self.isDeduplicatedEcho = isDeduplicatedEcho
        self.xMailZTicketId = xMailZTicketId
        self.rawHeaders = rawHeaders
        self.sizeBytes = sizeBytes
    }

    var fromAddress: EmailAddress {
        EmailAddress(name: fromName, email: fromEmail)
    }

    var toAddresses: [EmailAddress] {
        Self.decodeJSON([EmailAddress].self, from: toJson) ?? []
    }

    var ccAddresses: [EmailAddress] {
        Self.decodeJSON([EmailAddress].self, from: ccJson) ?? []
    }

    var bccAddresses: [EmailAddress] {
        Self.decodeJSON([EmailAddress].self, from: bccJson) ?? []
    }

    var replyToAddresses: [EmailAddress] {
        Self.decodeJSON([EmailAddress].self, from: replyToJson) ?? []
    }

    var references: [String] {
        Self.decodeJSON([String].self, from: referencesJson) ?? []
    }

    static func normalizeMessageId(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("<") { cleaned.removeFirst() }
        while cleaned.hasSuffix(">") { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func makeSnippet(from plain: String, maxLength: Int = 180) -> String {
        let collapsed = plain
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if collapsed.count <= maxLength {
            return collapsed
        }
        return String(collapsed.prefix(maxLength)) + "..."
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return string
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
