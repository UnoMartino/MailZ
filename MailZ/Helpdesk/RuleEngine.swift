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

    private static func normalizeForMatching(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "[\u{200B}\u{200C}\u{200D}\u{FEFF}\u{00AD}]", with: "", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    private static func bodyHaystacks(for message: EmailMessage) -> [String] {
        var candidates: [String] = []
        let plainNorm = normalizeForMatching(message.bodyPlain)
        if !plainNorm.isEmpty {
            candidates.append(plainNorm)
        }
        if let html = message.bodyHTML, !html.isEmpty {
            let strippedNorm = normalizeForMatching(MIMEParser.stripHTMLTags(html))
            if !strippedNorm.isEmpty && !candidates.contains(strippedNorm) {
                candidates.append(strippedNorm)
            }
        }
        return candidates
    }

    private static func matches(condition: RuleCondition, message: EmailMessage) -> Bool {
        let needle = normalizeForMatching(condition.value)
        guard !needle.isEmpty else { return false }

        let haystacks: [String]
        switch condition.field {
        case .sender:
            haystacks = [
                normalizeForMatching(message.fromEmail),
                normalizeForMatching(message.fromName ?? "")
            ]
        case .recipient:
            haystacks = (message.toAddresses + message.ccAddresses).flatMap {
                [normalizeForMatching($0.email), normalizeForMatching($0.name ?? "")]
            }
        case .subject:
            haystacks = [normalizeForMatching(message.subject)]
        case .body:
            haystacks = bodyHaystacks(for: message)
        case .any:
            var items: [String] = [
                normalizeForMatching(message.fromEmail),
                normalizeForMatching(message.fromName ?? ""),
                normalizeForMatching(message.subject)
            ]
            items.append(contentsOf: (message.toAddresses + message.ccAddresses).flatMap {
                [normalizeForMatching($0.email), normalizeForMatching($0.name ?? "")]
            })
            items.append(contentsOf: bodyHaystacks(for: message))
            haystacks = items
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
