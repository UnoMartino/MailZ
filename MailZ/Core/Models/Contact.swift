import Foundation
import GRDB

nonisolated struct Contact: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "contacts"

    var id: UUID
    var firstName: String
    var lastName: String
    var displayName: String
    var email: String
    var company: String
    var phone: String
    var notes: String
    var isVIP: Bool
    var autoCollected: Bool
    var lastContactedAt: Date?
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        firstName: String = "",
        lastName: String = "",
        displayName: String = "",
        email: String,
        company: String = "",
        phone: String = "",
        notes: String = "",
        isVIP: Bool = false,
        autoCollected: Bool = false,
        lastContactedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.firstName = firstName
        self.lastName = lastName
        let resolvedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !resolvedDisplay.isEmpty {
            self.displayName = resolvedDisplay
        } else {
            let full = [firstName, lastName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            self.displayName = full.isEmpty ? email : full
        }
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.company = company
        self.phone = phone
        self.notes = notes
        self.isVIP = isVIP
        self.autoCollected = autoCollected
        self.lastContactedAt = lastContactedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var effectiveName: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let full = [firstName, lastName].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: " ")
        return full.isEmpty ? email : full
    }

    var emailAddress: EmailAddress {
        EmailAddress(name: effectiveName == email ? nil : effectiveName, email: email)
    }
}
