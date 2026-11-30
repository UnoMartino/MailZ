import Foundation
import GRDB

nonisolated enum MailIncomingProtocol: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case imap
    case pop3

    var localizedTitle: String {
        switch self {
        case .imap: return AppLocalization.string("account.protocol.imap")
        case .pop3: return AppLocalization.string("account.protocol.pop3")
        }
    }
}

nonisolated enum TLSMode: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case implicitTLS
    case startTLS
    case none

    var localizedTitle: String {
        switch self {
        case .implicitTLS: return AppLocalization.string("account.tls.implicit")
        case .startTLS: return AppLocalization.string("account.tls.starttls")
        case .none: return AppLocalization.string("account.tls.none")
        }
    }
}

nonisolated enum POP3DeletePolicy: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case never
    case immediately
    case afterDays

    var localizedTitle: String {
        switch self {
        case .never: return AppLocalization.string("pop3.delete.never")
        case .immediately: return AppLocalization.string("pop3.delete.immediately")
        case .afterDays: return AppLocalization.string("pop3.delete.after_days")
        }
    }
}

nonisolated struct EmailAddress: Codable, Hashable, Sendable, Identifiable {
    var id: String { normalizedEmail }
    var name: String?
    var email: String

    init(name: String? = nil, email: String) {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = (trimmedName?.isEmpty == true) ? nil : trimmedName
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var displayNameOrEmail: String {
        if let name, !name.isEmpty {
            return name
        }
        return email
    }

    var formatted: String {
        if let name, !name.isEmpty {
            let escaped = name.replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\" <\(email)>"
        }
        return email
    }

    static func parseSingle(_ raw: String) -> EmailAddress? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let ltIndex = trimmed.lastIndex(of: "<"),
           let gtIndex = trimmed.lastIndex(of: ">"),
           ltIndex < gtIndex {
            let emailPart = String(trimmed[trimmed.index(after: ltIndex)..<gtIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !emailPart.isEmpty, emailPart.contains("@") else { return nil }
            var namePart = String(trimmed[..<ltIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if namePart.hasPrefix("\""), namePart.hasSuffix("\""), namePart.count >= 2 {
                namePart = String(namePart.dropFirst().dropLast())
            }
            namePart = namePart.replacingOccurrences(of: "\\\"", with: "\"")
            return EmailAddress(name: namePart.isEmpty ? nil : namePart, email: emailPart)
        }

        let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"' "))
        guard cleaned.contains("@") else { return nil }
        return EmailAddress(name: nil, email: cleaned)
    }

    static func parseList(_ raw: String) -> [EmailAddress] {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var segments: [String] = []
        var current = ""
        var inQuotes = false
        var angleDepth = 0
        var escapeNext = false

        for ch in raw {
            if escapeNext {
                current.append(ch)
                escapeNext = false
                continue
            }
            if ch == "\\" && inQuotes {
                current.append(ch)
                escapeNext = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
                continue
            }
            if !inQuotes {
                if ch == "<" { angleDepth += 1 }
                else if ch == ">", angleDepth > 0 { angleDepth -= 1 }
                else if (ch == "," || ch == ";") && angleDepth == 0 {
                    segments.append(current)
                    current = ""
                    continue
                }
            }
            current.append(ch)
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments.compactMap(parseSingle)
    }

    static func deduplicated(_ addresses: [EmailAddress]) -> [EmailAddress] {
        var seen = Set<String>()
        var result: [EmailAddress] = []
        for address in addresses {
            let key = address.normalizedEmail
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            result.append(address)
        }
        return result
    }
}

nonisolated struct Account: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "accounts"

    var id: UUID
    var displayName: String
    var emailAddress: String
    var incomingProtocol: MailIncomingProtocol
    var incomingHost: String
    var incomingPort: Int
    var incomingTLS: TLSMode
    var incomingUsername: String
    var smtpHost: String
    var smtpPort: Int
    var smtpTLS: TLSMode
    var smtpUsername: String
    var pop3PollIntervalMinutes: Int
    var pop3DeletePolicy: POP3DeletePolicy
    var pop3DeleteAfterDays: Int
    var autoConvertToTickets: Bool
    var defaultMailSignatureId: UUID?
    var defaultTicketSignatureId: UUID?
    var isEnabled: Bool
    var isDemo: Bool
    var lastSyncAt: Date?
    var lastSyncError: String?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        displayName: String,
        emailAddress: String,
        incomingProtocol: MailIncomingProtocol = .imap,
        incomingHost: String = "",
        incomingPort: Int = 993,
        incomingTLS: TLSMode = .implicitTLS,
        incomingUsername: String = "",
        smtpHost: String = "",
        smtpPort: Int = 465,
        smtpTLS: TLSMode = .implicitTLS,
        smtpUsername: String = "",
        pop3PollIntervalMinutes: Int = 5,
        pop3DeletePolicy: POP3DeletePolicy = .never,
        pop3DeleteAfterDays: Int = 14,
        autoConvertToTickets: Bool = false,
        defaultMailSignatureId: UUID? = nil,
        defaultTicketSignatureId: UUID? = nil,
        isEnabled: Bool = true,
        isDemo: Bool = false,
        lastSyncAt: Date? = nil,
        lastSyncError: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.emailAddress = emailAddress
        self.incomingProtocol = incomingProtocol
        self.incomingHost = incomingHost
        self.incomingPort = incomingPort
        self.incomingTLS = incomingTLS
        self.incomingUsername = incomingUsername
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpTLS = smtpTLS
        self.smtpUsername = smtpUsername
        self.pop3PollIntervalMinutes = pop3PollIntervalMinutes
        self.pop3DeletePolicy = pop3DeletePolicy
        self.pop3DeleteAfterDays = pop3DeleteAfterDays
        self.autoConvertToTickets = autoConvertToTickets
        self.defaultMailSignatureId = defaultMailSignatureId
        self.defaultTicketSignatureId = defaultTicketSignatureId
        self.isEnabled = isEnabled
        self.isDemo = isDemo
        self.lastSyncAt = lastSyncAt
        self.lastSyncError = lastSyncError
        self.createdAt = createdAt
    }

    var senderAddress: EmailAddress {
        EmailAddress(name: displayName, email: emailAddress)
    }
}
