import Foundation
import GRDB

nonisolated struct CannedResponse: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "canned_responses"

    var id: UUID
    var title: String
    var shortcut: String
    var category: String
    var htmlContent: String
    var plainFallback: String
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        shortcut: String,
        category: String = "General",
        htmlContent: String,
        plainFallback: String = "",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        let cleaned = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortcut = cleaned.hasPrefix("/") ? cleaned : "/\(cleaned)"
        self.category = category
        self.htmlContent = htmlContent
        self.plainFallback = plainFallback
        self.updatedAt = updatedAt
    }
}
