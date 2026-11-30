import SwiftUI

struct TicketStatusBadge: View {
    let status: TicketStatus
    let code: String?
    var compact: Bool = false
    var highlightQuery: String = ""

    init(status: TicketStatus, code: String? = nil, compact: Bool = false, highlightQuery: String = "") {
        self.status = status
        self.code = code
        self.compact = compact
        self.highlightQuery = highlightQuery
    }

    var body: some View {
        let labelText: String = {
            if let code, !code.isEmpty {
                return compact ? code : "\(code) · \(status.localizedTitle)"
            }
            return status.localizedTitle
        }()

        HStack(spacing: 4) {
            Image(systemName: status.systemImage)
                .font(.caption2.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
            Text(SearchHighlighter.highlighted(labelText, query: highlightQuery))
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(statusColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(statusColor.opacity(0.13), in: Capsule())
    }

    private var statusColor: Color {
        switch status {
        case .new: return .blue
        case .open: return .orange
        case .pending: return .purple
        case .closed: return .green
        }
    }
}

struct TicketPriorityBadge: View {
    let priority: TicketPriority

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: priority.systemImage)
                .font(.caption2.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
            Text(priority.localizedTitle)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(priorityColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(priorityColor.opacity(0.12), in: Capsule())
    }

    private var priorityColor: Color {
        switch priority {
        case .low: return .secondary
        case .normal: return .teal
        case .high: return .orange
        case .urgent: return .red
        }
    }
}

struct SLABadge: View {
    let evaluation: SLAEvaluation

    var body: some View {
        if evaluation.state != .none {
            HStack(spacing: 3) {
                Image(systemName: evaluation.state == .breached ? "clock.badge.exclamationmark.fill" : "clock")
                    .font(.caption2.weight(.semibold))
                Text(evaluation.formattedBadgeText)
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.13), in: Capsule())
        }
    }

    private var color: Color {
        switch evaluation.state {
        case .breached: return .red
        case .warning: return .orange
        case .ok: return .green
        case .none: return .secondary
        }
    }
}

struct MailLabelPill: View {
    let label: MailLabel
    var onRemove: (() -> Void)? = nil

    var body: some View {
        let color = Color(hexString: label.colorHex)
        HStack(spacing: 4) {
            Image(systemName: label.symbolName)
                .font(.caption2)
            Text(label.name)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: Capsule())
    }
}
