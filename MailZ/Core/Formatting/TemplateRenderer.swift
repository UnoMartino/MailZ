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
}

nonisolated enum TemplateRenderer {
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
        "{{agent_name}}"
    ]

    static func renderHTML(_ templateHTML: String, context: TemplateContext) -> String {
        let map = variableMap(for: context)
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

    private static func variableMap(for context: TemplateContext) -> [String: String] {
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
            "{{agent_name}}": context.agentName
        ]
    }
}
