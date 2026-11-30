import Foundation
import GRDB

nonisolated enum FolderRole: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case inbox
    case sent
    case drafts
    case trash
    case spam
    case archive
    case custom

    var localizedName: String {
        switch self {
        case .inbox: return AppLocalization.string("folder.inbox")
        case .sent: return AppLocalization.string("folder.sent")
        case .drafts: return AppLocalization.string("folder.drafts")
        case .trash: return AppLocalization.string("folder.trash")
        case .spam: return AppLocalization.string("folder.spam")
        case .archive: return AppLocalization.string("folder.archive")
        case .custom: return "Folder"
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: return "tray"
        case .sent: return "paperplane"
        case .drafts: return "doc.text"
        case .trash: return "trash"
        case .spam: return "exclamationmark.octagon"
        case .archive: return "archivebox"
        case .custom: return "folder"
        }
    }

    var defaultSortOrder: Int {
        switch self {
        case .inbox: return 0
        case .sent: return 1
        case .drafts: return 2
        case .archive: return 3
        case .spam: return 4
        case .trash: return 5
        case .custom: return 100
        }
    }
}

nonisolated struct Folder: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "folders"

    var id: UUID
    var accountId: UUID
    var name: String
    var remotePath: String
    var role: FolderRole
    var uidValidity: Int64?
    var uidNext: Int64?
    var lowestSyncedUID: Int64?
    var unreadCount: Int
    var sortOrder: Int

    init(
        id: UUID = UUID(),
        accountId: UUID,
        name: String,
        remotePath: String,
        role: FolderRole,
        uidValidity: Int64? = nil,
        uidNext: Int64? = nil,
        lowestSyncedUID: Int64? = nil,
        unreadCount: Int = 0,
        sortOrder: Int? = nil
    ) {
        self.id = id
        self.accountId = accountId
        self.name = name
        self.remotePath = remotePath
        self.role = role
        self.uidValidity = uidValidity
        self.uidNext = uidNext
        self.lowestSyncedUID = lowestSyncedUID
        self.unreadCount = unreadCount
        self.sortOrder = sortOrder ?? role.defaultSortOrder
    }

    var displayName: String {
        role == .custom ? name : role.localizedName
    }
}
