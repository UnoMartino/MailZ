import Foundation
import GRDB

nonisolated enum TicketStatus: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case new
    case open
    case pending
    case closed

    var localizedTitle: String {
        switch self {
        case .new: return AppLocalization.string("ticket.status.new")
        case .open: return AppLocalization.string("ticket.status.open")
        case .pending: return AppLocalization.string("ticket.status.pending")
        case .closed: return AppLocalization.string("ticket.status.closed")
        }
    }

    var systemImage: String {
        switch self {
        case .new: return "sparkle"
        case .open: return "envelope.open"
        case .pending: return "clock.badge"
        case .closed: return "checkmark.seal"
        }
    }
}

nonisolated enum TicketPriority: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case low
    case normal
    case high
    case urgent

    var localizedTitle: String {
        switch self {
        case .low: return AppLocalization.string("ticket.priority.low")
        case .normal: return AppLocalization.string("ticket.priority.normal")
        case .high: return AppLocalization.string("ticket.priority.high")
        case .urgent: return AppLocalization.string("ticket.priority.urgent")
        }
    }

    var systemImage: String {
        switch self {
        case .low: return "arrow.down.circle"
        case .normal: return "minus.circle"
        case .high: return "exclamationmark.circle"
        case .urgent: return "flame.circle.fill"
        }
    }
}

nonisolated enum TicketMatchSource: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case xHeader
    case rfcHeaders
    case subjectTag
    case subjectFallback
    case bodyContext
    case manual
    case outboundReply
    case autoConvert
}

nonisolated struct Ticket: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "tickets"

    var id: UUID
    var displayCode: String
    var sequenceNumber: Int
    var accountId: UUID
    var threadId: UUID
    var status: TicketStatus
    var priority: TicketPriority
    var subject: String
    var requesterName: String?
    var requesterEmail: String
    var createdAt: Date
    var updatedAt: Date
    var closedAt: Date?
    var slaThresholdMinutes: Int?
    var serialNumber: String?
    var partNumber: String?
    var customerName: String?
    var rmaNumber: String?

    init(
        id: UUID = UUID(),
        displayCode: String,
        sequenceNumber: Int,
        accountId: UUID,
        threadId: UUID,
        status: TicketStatus = .new,
        priority: TicketPriority = .normal,
        subject: String,
        requesterName: String? = nil,
        requesterEmail: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        closedAt: Date? = nil,
        slaThresholdMinutes: Int? = nil,
        serialNumber: String? = nil,
        partNumber: String? = nil,
        customerName: String? = nil,
        rmaNumber: String? = nil
    ) {
        self.id = id
        self.displayCode = displayCode
        self.sequenceNumber = sequenceNumber
        self.accountId = accountId
        self.threadId = threadId
        self.status = status
        self.priority = priority
        self.subject = subject
        self.requesterName = requesterName
        self.requesterEmail = requesterEmail
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.closedAt = closedAt
        self.slaThresholdMinutes = slaThresholdMinutes
        self.serialNumber = serialNumber
        self.partNumber = partNumber
        self.customerName = customerName
        self.rmaNumber = rmaNumber
    }
}

nonisolated struct TicketMessageLink: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "ticket_messages"

    var id: UUID
    var ticketId: UUID
    var messageId: UUID
    var matchedBy: TicketMatchSource
    var createdAt: Date

    init(
        id: UUID = UUID(),
        ticketId: UUID,
        messageId: UUID,
        matchedBy: TicketMatchSource,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.ticketId = ticketId
        self.messageId = messageId
        self.matchedBy = matchedBy
        self.createdAt = createdAt
    }
}

nonisolated struct TicketLinkedThread: Identifiable, Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "ticket_linked_threads"

    var id: UUID
    var ticketId: UUID
    var threadId: UUID
    var label: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        ticketId: UUID,
        threadId: UUID,
        label: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.ticketId = ticketId
        self.threadId = threadId
        self.label = label
        self.createdAt = createdAt
    }
}

nonisolated struct TicketLinkedThreadSummary: Identifiable, Hashable, Sendable {
    var id: UUID { link.id }
    var link: TicketLinkedThread
    var thread: EmailThread
    var accountDisplayName: String
}
