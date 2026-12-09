import Foundation
import GRDB

nonisolated enum ConversationSortField: String, Codable, CaseIterable, Identifiable, Sendable {
    case date
    case sender
    case subject
    case unread
    case attachments
    case priority

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .date: return "Date"
        case .sender: return "Sender"
        case .subject: return "Subject"
        case .unread: return "Unread"
        case .attachments: return "Attachments"
        case .priority: return "Priority"
        }
    }

    var systemImage: String {
        switch self {
        case .date: return "calendar"
        case .sender: return "person"
        case .subject: return "textformat"
        case .unread: return "envelope.badge"
        case .attachments: return "paperclip"
        case .priority: return "exclamationmark.circle"
        }
    }

    func defaultAscending() -> Bool {
        switch self {
        case .sender, .subject: return true
        case .date, .unread, .attachments, .priority: return false
        }
    }
}

nonisolated enum FilterConditionField: String, Codable, CaseIterable, Sendable {
    case sender
    case recipient
    case subject
    case body
    case anyText
    case date
    case account
    case label
    case folderRole
    case isUnread
    case isFlagged
    case hasAttachments
    case hasTicket
    case ticketStatus
    case ticketPriority
    case ticketSerialNumber
    case ticketPartNumber
    case ticketCustomer
    case ticketRMANumber

    var displayTitle: String {
        switch self {
        case .sender: return "Sender"
        case .recipient: return "Recipient (To / CC)"
        case .subject: return "Subject"
        case .body: return "Body"
        case .anyText: return "Any Text"
        case .date: return "Date"
        case .account: return "Account"
        case .label: return "Label"
        case .folderRole: return "Folder"
        case .isUnread: return "Unread"
        case .isFlagged: return "Flagged"
        case .hasAttachments: return "Has Attachments"
        case .hasTicket: return "Has Ticket"
        case .ticketStatus: return "Ticket Status"
        case .ticketPriority: return "Ticket Priority"
        case .ticketSerialNumber: return "Serial Number"
        case .ticketPartNumber: return "Part Number"
        case .ticketCustomer: return "Customer"
        case .ticketRMANumber: return "RMA Number"
        }
    }

    var valueKind: ValueKind {
        switch self {
        case .sender, .recipient, .subject, .body, .anyText, .ticketSerialNumber, .ticketPartNumber, .ticketCustomer, .ticketRMANumber:
            return .text
        case .date:
            return .date
        case .account:
            return .account
        case .label:
            return .label
        case .folderRole:
            return .folderRole
        case .isUnread, .isFlagged, .hasAttachments, .hasTicket:
            return .boolean
        case .ticketStatus:
            return .ticketStatus
        case .ticketPriority:
            return .ticketPriority
        }
    }

    enum ValueKind: Sendable {
        case text
        case date
        case account
        case label
        case folderRole
        case boolean
        case ticketStatus
        case ticketPriority
    }
}

nonisolated enum FilterConditionOperator: String, Codable, CaseIterable, Sendable {
    case contains
    case notContains
    case equals
    case notEquals
    case startsWith
    case endsWith
    case after
    case before
    case between
    case inLastDays
    case `is`
    case isNot

    var displayTitle: String {
        switch self {
        case .contains: return "contains"
        case .notContains: return "does not contain"
        case .equals: return "equals"
        case .notEquals: return "does not equal"
        case .startsWith: return "begins with"
        case .endsWith: return "ends with"
        case .after: return "is after"
        case .before: return "is before"
        case .between: return "is between"
        case .inLastDays: return "in the last (days)"
        case .is: return "is"
        case .isNot: return "is not"
        }
    }

    static func operators(for field: FilterConditionField) -> [FilterConditionOperator] {
        switch field.valueKind {
        case .text:
            return [.contains, .notContains, .equals, .notEquals, .startsWith, .endsWith]
        case .date:
            return [.inLastDays, .after, .before, .between]
        case .boolean:
            return [.is]
        case .account, .label, .folderRole, .ticketStatus, .ticketPriority:
            return [.is, .isNot]
        }
    }

    static func defaultOperator(for field: FilterConditionField) -> FilterConditionOperator {
        operators(for: field).first ?? .contains
    }
}

nonisolated struct FilterCondition: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var field: FilterConditionField
    var matchOperator: FilterConditionOperator
    var value: String
    var dateValue: Date
    var dateEndValue: Date
    var intValue: Int

    init(
        id: UUID = UUID(),
        field: FilterConditionField = .anyText,
        matchOperator: FilterConditionOperator? = nil,
        value: String = "",
        dateValue: Date = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date(),
        dateEndValue: Date = Date(),
        intValue: Int = 7
    ) {
        self.id = id
        self.field = field
        self.matchOperator = matchOperator ?? FilterConditionOperator.defaultOperator(for: field)
        self.value = value
        self.dateValue = dateValue
        self.dateEndValue = dateEndValue
        self.intValue = intValue
    }

    var isEffective: Bool {
        switch field.valueKind {
        case .text:
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .date:
            return true
        case .boolean:
            return true
        case .account, .label:
            return UUID(uuidString: value) != nil
        case .folderRole:
            return FolderRole(rawValue: value) != nil
        case .ticketStatus:
            return TicketStatus(rawValue: value) != nil
        case .ticketPriority:
            return TicketPriority(rawValue: value) != nil
        }
    }
}

nonisolated struct ConversationFilterSpec: Codable, Hashable, Sendable {
    var matchMode: RuleMatchMode = .all
    var conditions: [FilterCondition] = []
    var sortField: ConversationSortField = .date
    var sortAscending: Bool = false

    var effectiveConditions: [FilterCondition] {
        conditions.filter(\.isEffective)
    }

    var hasActiveConditions: Bool {
        !effectiveConditions.isEmpty
    }

    var isDefaultSort: Bool {
        sortField == .date && !sortAscending
    }
}

nonisolated struct SavedFilter: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "saved_filters"

    var id: UUID
    var name: String
    var iconName: String
    var colorHex: String
    var matchMode: RuleMatchMode
    var conditionsJson: String
    var sortField: ConversationSortField
    var sortAscending: Bool
    var sortOrder: Int
    var createdAt: Date
    var updatedAt: Date

    var conditions: [FilterCondition] {
        get {
            guard !conditionsJson.isEmpty,
                  let data = conditionsJson.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([FilterCondition].self, from: data) else {
                return []
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let json = String(data: data, encoding: .utf8) {
                conditionsJson = json
            }
        }
    }

    var filterSpec: ConversationFilterSpec {
        get {
            ConversationFilterSpec(
                matchMode: matchMode,
                conditions: conditions,
                sortField: sortField,
                sortAscending: sortAscending
            )
        }
        set {
            matchMode = newValue.matchMode
            conditions = newValue.conditions
            sortField = newValue.sortField
            sortAscending = newValue.sortAscending
            updatedAt = Date()
        }
    }

    init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "line.3.horizontal.decrease.circle",
        colorHex: String = "#2563EB",
        spec: ConversationFilterSpec = ConversationFilterSpec(),
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.colorHex = colorHex
        self.matchMode = spec.matchMode
        if let data = try? JSONEncoder().encode(spec.conditions),
           let json = String(data: data, encoding: .utf8) {
            self.conditionsJson = json
        } else {
            self.conditionsJson = "[]"
        }
        self.sortField = spec.sortField
        self.sortAscending = spec.sortAscending
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    static let availableIcons: [String] = [
        "line.3.horizontal.decrease.circle",
        "tray.full",
        "calendar",
        "clock",
        "paperclip",
        "flag",
        "ticket",
        "star",
        "bolt",
        "folder"
    ]
}
