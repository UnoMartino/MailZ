import Foundation

nonisolated struct TemplateContext: Sendable {
    var senderName: String = ""
    var senderEmail: String = ""
    var recipientName: String = ""
    var recipientEmail: String = ""
    var to: String = ""
    var cc: String = ""
    var date: Date = Date()
    var subject: String = ""
    var ticketId: String = ""
    var agentName: String = ""
    var serialNumber: String = ""
    var partNumber: String = ""
    var customerName: String = ""
    var rmaNumber: String = ""
    var trackingNumber: String = ""
}

nonisolated enum TemplateRenderer {
    private static let placeholderRegex = try! NSRegularExpression(
        pattern: "\\{\\{([a-zA-Z0-9_.-]+)\\}\\}",
        options: []
    )

    static let supportedVariables: [String] = [
        "{{sender_name}}",
        "{{sender_email}}",
        "{{recipient_name}}",
        "{{recipient_email}}",
        "{{to}}",
        "{{cc}}",
        "{{date}}",
        "{{subject}}",
        "{{ticket_id}}",
        "{{agent_name}}",
        "{{serial_number}}",
        "{{part_number}}",
        "{{customer}}",
        "{{rma_number}}",
        "{{tracking_number}}"
    ]

    static func renderHTML(_ templateHTML: String, context: TemplateContext) -> String {
        renderHTML(templateHTML, context: context, overrides: [:])
    }

    static func renderHTML(_ templateHTML: String, context: TemplateContext, overrides: [String: String]) -> String {
        var map = variableMap(for: context)
        for (key, value) in overrides {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            let token = trimmedKey.hasPrefix("{{") ? trimmedKey : "{{\(trimmedKey)}}"
            map[token] = value
        }
        var output = templateHTML
        for (token, value) in map {
            output = output.replacingOccurrences(of: token, with: AttributionBuilder.escapeHTML(value))
        }
        return output
    }

    static func renderPlain(_ templatePlain: String, context: TemplateContext) -> String {
        let map = variableMap(for: context)
        var output = templatePlain
        for (token, value) in map {
            output = output.replacingOccurrences(of: token, with: value)
        }
        return output
    }

    static func unresolvedVariables(in templateHTML: String, context: TemplateContext) -> [String] {
        guard !templateHTML.isEmpty else { return [] }
        let map = variableMap(for: context)
        let nsRange = NSRange(templateHTML.startIndex..<templateHTML.endIndex, in: templateHTML)
        let matches = placeholderRegex.matches(in: templateHTML, options: [], range: nsRange)

        var seen: Set<String> = []
        var result: [String] = []
        for match in matches {
            guard match.numberOfRanges > 1,
                  let keyRange = Range(match.range(at: 1), in: templateHTML) else {
                continue
            }
            let key = String(templateHTML[keyRange])
            let token = "{{\(key)}}"
            if let existing = map[token], !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            if seen.insert(token).inserted {
                result.append(token)
            }
        }
        return result
    }

    static func variableMap(for context: TemplateContext) -> [String: String] {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return [
            "{{sender_name}}": context.senderName,
            "{{sender_email}}": context.senderEmail,
            "{{recipient_name}}": context.recipientName,
            "{{recipient_email}}": context.recipientEmail,
            "{{to}}": context.to,
            "{{cc}}": context.cc,
            "{{date}}": formatter.string(from: context.date),
            "{{subject}}": context.subject,
            "{{ticket_id}}": context.ticketId,
            "{{agent_name}}": context.agentName,
            "{{serial_number}}": context.serialNumber,
            "{{sn}}": context.serialNumber,
            "{{custom.serial_number}}": context.serialNumber,
            "{{custom.sn}}": context.serialNumber,
            "{{part_number}}": context.partNumber,
            "{{pn}}": context.partNumber,
            "{{custom.part_number}}": context.partNumber,
            "{{custom.pn}}": context.partNumber,
            "{{customer}}": context.customerName,
            "{{customer_name}}": context.customerName,
            "{{custom.customer}}": context.customerName,
            "{{rma_number}}": context.rmaNumber,
            "{{rma}}": context.rmaNumber,
            "{{custom.rma_number}}": context.rmaNumber,
            "{{custom.rma}}": context.rmaNumber,
            "{{tracking_number}}": context.trackingNumber,
            "{{tracking}}": context.trackingNumber
        ]
    }
}
