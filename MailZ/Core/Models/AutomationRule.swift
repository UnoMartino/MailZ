import Foundation
import GRDB

nonisolated enum RuleMatchField: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case sender
    case recipient
    case subject
    case body
    case any

    var displayTitle: String {
        switch self {
        case .sender: return "Sender"
        case .recipient: return "Recipient (To / CC)"
        case .subject: return "Subject"
        case .body: return "Body"
        case .any: return "Any Field"
        }
    }
}

nonisolated enum RuleMatchOperator: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case contains
    case notContains
    case equals
    case notEquals
    case startsWith
    case endsWith

    var displayTitle: String {
        switch self {
        case .contains: return "contains"
        case .notContains: return "does not contain"
        case .equals: return "is"
        case .notEquals: return "is not"
        case .startsWith: return "begins with"
        case .endsWith: return "ends with"
        }
    }
}

nonisolated enum RuleMatchMode: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case all
    case any

    var displayTitle: String {
        switch self {
        case .all: return "All (AND)"
        case .any: return "Any (OR)"
        }
    }

    var shortTitle: String {
        switch self {
        case .all: return "all"
        case .any: return "any"
        }
    }
}

nonisolated struct RuleCondition: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var field: RuleMatchField
    var matchOperator: RuleMatchOperator
    var value: String

    init(
        id: UUID = UUID(),
        field: RuleMatchField = .subject,
        matchOperator: RuleMatchOperator = .contains,
        value: String = ""
    ) {
        self.id = id
        self.field = field
        self.matchOperator = matchOperator
        self.value = value
    }
}

nonisolated struct AutomationRule: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "automation_rules"

    var id: UUID
    var name: String
    var isEnabled: Bool
    var priorityOrder: Int
    var matchField: RuleMatchField
    var matchOperator: RuleMatchOperator
    var matchValue: String
    var matchMode: RuleMatchMode
    var conditionsJson: String?
    var actionCreateTicket: Bool
    var actionSetPriority: TicketPriority?
    var actionAssignLabelId: UUID?
    var actionMoveToFolderRole: FolderRole?
    var actionMarkRead: Bool
    var createdAt: Date

    var conditions: [RuleCondition] {
        get {
            if let conditionsJson,
               !conditionsJson.isEmpty,
               let data = conditionsJson.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([RuleCondition].self, from: data),
               !decoded.isEmpty {
                return decoded
            }
            return [RuleCondition(id: id, field: matchField, matchOperator: matchOperator, value: matchValue)]
        }
        set {
            let normalized = newValue.isEmpty
                ? [RuleCondition(id: id, field: matchField, matchOperator: matchOperator, value: "")]
                : newValue
            if let first = normalized.first {
                matchField = first.field
                matchOperator = first.matchOperator
                matchValue = first.value
            }
            if let data = try? JSONEncoder().encode(normalized),
               let json = String(data: data, encoding: .utf8) {
                conditionsJson = json
            }
        }
    }

    var summaryDescription: String {
        let items = conditions
        if items.count <= 1, let first = items.first {
            return "\(first.field.displayTitle): \(first.value)"
        }
        let joiner = matchMode == .all ? "AND" : "OR"
        let firstVal = items.first?.value ?? ""
        return "\(items.count) conditions (\(joiner)) · \(firstVal)"
    }

    init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        priorityOrder: Int = 0,
        matchField: RuleMatchField = .subject,
        matchOperator: RuleMatchOperator = .contains,
        matchValue: String,
        matchMode: RuleMatchMode = .all,
        conditionsJson: String? = nil,
        actionCreateTicket: Bool = false,
        actionSetPriority: TicketPriority? = nil,
        actionAssignLabelId: UUID? = nil,
        actionMoveToFolderRole: FolderRole? = nil,
        actionMarkRead: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.priorityOrder = priorityOrder
        self.matchField = matchField
        self.matchOperator = matchOperator
        self.matchValue = matchValue
        self.matchMode = matchMode
        self.conditionsJson = conditionsJson
        self.actionCreateTicket = actionCreateTicket
        self.actionSetPriority = actionSetPriority
        self.actionAssignLabelId = actionAssignLabelId
        self.actionMoveToFolderRole = actionMoveToFolderRole
        self.actionMarkRead = actionMarkRead
        self.createdAt = createdAt
    }
}
