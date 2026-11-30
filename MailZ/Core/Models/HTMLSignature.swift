import Foundation
import GRDB

nonisolated enum SignatureScope: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case global
    case account
    case mail
    case ticket

    var localizedTitle: String {
        switch self {
        case .global: return AppLocalization.string("signature.scope.global")
        case .account: return AppLocalization.string("signature.scope.account")
        case .mail: return AppLocalization.string("signature.scope.mail")
        case .ticket: return AppLocalization.string("signature.scope.ticket")
        }
    }
}

nonisolated struct HTMLSignature: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "signatures"

    var id: UUID
    var name: String
    var htmlContent: String
    var scope: SignatureScope
    var accountId: UUID?
    var isDefaultForMail: Bool
    var isDefaultForTicket: Bool
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        htmlContent: String,
        scope: SignatureScope = .global,
        accountId: UUID? = nil,
        isDefaultForMail: Bool = false,
        isDefaultForTicket: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.htmlContent = htmlContent
        self.scope = scope
        self.accountId = accountId
        self.isDefaultForMail = isDefaultForMail
        self.isDefaultForTicket = isDefaultForTicket
        self.updatedAt = updatedAt
    }
}
