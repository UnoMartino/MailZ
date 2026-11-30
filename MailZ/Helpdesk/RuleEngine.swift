import Foundation

nonisolated struct RuleEvaluationOutput: Sendable {
    var shouldCreateTicket: Bool = false
    var priority: TicketPriority?
    var labelIds: [UUID] = []
    var moveFolderRole: FolderRole?
    var markRead: Bool = false
}

nonisolated enum RuleEngine {
    static func evaluate(message: EmailMessage, rules: [AutomationRule]) -> RuleEvaluationOutput {
        var output = RuleEvaluationOutput()
        for rule in rules where rule.isEnabled {
            guard matches(rule: rule, message: message) else { continue }
            if rule.actionCreateTicket { output.shouldCreateTicket = true }
            if let priority = rule.actionSetPriority { output.priority = priority }
            if let labelId = rule.actionAssignLabelId, !output.labelIds.contains(labelId) {
                output.labelIds.append(labelId)
            }
            if let folderRole = rule.actionMoveToFolderRole { output.moveFolderRole = folderRole }
            if rule.actionMarkRead { output.markRead = true }
        }
        return output
    }

    private static func matches(rule: AutomationRule, message: EmailMessage) -> Bool {
        let activeConditions = rule.conditions.filter {
            !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !activeConditions.isEmpty else { return false }

        switch rule.matchMode {
        case .all:
            return activeConditions.allSatisfy { matches(condition: $0, message: message) }
        case .any:
            return activeConditions.contains { matches(condition: $0, message: message) }
        }
    }

    private static func matches(condition: RuleCondition, message: EmailMessage) -> Bool {
        let needle = condition.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return false }

        let haystacks: [String]
        switch condition.field {
        case .sender:
            haystacks = [message.fromEmail.lowercased(), (message.fromName ?? "").lowercased()]
        case .recipient:
            let all = (message.toAddresses + message.ccAddresses).flatMap { [$0.normalizedEmail, ($0.name ?? "").lowercased()] }
            haystacks = all
        case .subject:
            haystacks = [message.subject.lowercased()]
        case .body:
            haystacks = [message.bodyPlain.lowercased()]
        case .any:
            haystacks = [
                message.fromEmail.lowercased(),
                (message.fromName ?? "").lowercased(),
                message.subject.lowercased(),
                message.bodyPlain.lowercased()
            ]
        }

        let nonEmpty = haystacks.filter { !$0.isEmpty }
        switch condition.matchOperator {
        case .contains:
            return nonEmpty.contains { $0.contains(needle) }
        case .notContains:
            return !nonEmpty.contains { $0.contains(needle) }
        case .equals:
            return nonEmpty.contains { $0 == needle }
        case .notEquals:
            return !nonEmpty.contains { $0 == needle }
        case .startsWith:
            return nonEmpty.contains { $0.hasPrefix(needle) }
        case .endsWith:
            return nonEmpty.contains { $0.hasSuffix(needle) }
        }
    }
}
