import Foundation

nonisolated enum SLAState: String, Sendable, Hashable {
    case none
    case ok
    case warning
    case breached
}

nonisolated struct SLAEvaluation: Sendable, Hashable {
    var state: SLAState
    var waitingMinutes: Int
    var thresholdMinutes: Int
    var remainingMinutes: Int

    var formattedBadgeText: String {
        switch state {
        case .none:
            return ""
        case .breached:
            let over = max(1, waitingMinutes - thresholdMinutes)
            return "SLA +\(Self.formatDuration(minutes: over))"
        case .warning, .ok:
            return "SLA \(Self.formatDuration(minutes: max(0, remainingMinutes)))"
        }
    }

    static func formatDuration(minutes: Int) -> String {
        if minutes >= 60 {
            let h = minutes / 60
            let m = minutes % 60
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        return "\(minutes)m"
    }
}

nonisolated enum TicketSLAEvaluator {
    static func evaluate(
        ticket: Ticket,
        lastMessageDate: Date,
        lastMessageIsOutgoing: Bool,
        defaultSLAMinutes: Int,
        now: Date = Date()
    ) -> SLAEvaluation {
        let threshold = max(15, ticket.slaThresholdMinutes ?? defaultSLAMinutes)
        guard ticket.status == .new || ticket.status == .open, !lastMessageIsOutgoing else {
            return SLAEvaluation(state: .none, waitingMinutes: 0, thresholdMinutes: threshold, remainingMinutes: threshold)
        }
        let elapsedMinutes = max(0, Int(now.timeIntervalSince(lastMessageDate) / 60.0))
        let remaining = threshold - elapsedMinutes
        let state: SLAState
        if elapsedMinutes >= threshold {
            state = .breached
        } else if Double(elapsedMinutes) >= Double(threshold) * 0.75 {
            state = .warning
        } else {
            state = .ok
        }
        return SLAEvaluation(
            state: state,
            waitingMinutes: elapsedMinutes,
            thresholdMinutes: threshold,
            remainingMinutes: remaining
        )
    }
}
