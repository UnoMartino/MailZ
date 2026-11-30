import Foundation

nonisolated struct TicketNumberFormatter: Sendable {
    static func sanitizedPrefix(_ prefix: String) -> String {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "TICKET" : trimmed
    }

    static func formatDisplayCode(sequenceNumber: Int, settings: AppSettingsData) -> String {
        let prefix = sanitizedPrefix(settings.ticketTagPrefix)
        let digits = max(1, min(8, settings.ticketTagDigits))
        let padded = String(format: "%0\(digits)d", max(0, sequenceNumber))
        return "\(prefix)\(settings.ticketTagSeparator)\(padded)"
    }

    static func formatBracketedTag(displayCode: String) -> String {
        "[\(displayCode)]"
    }

    static func applyTagToSubject(
        _ subject: String,
        displayCode: String,
        settings: AppSettingsData
    ) -> String {
        guard settings.ticketTaggingEnabled else {
            return subject
        }
        let bracketed = formatBracketedTag(displayCode: displayCode)
        let existingCodes = extractTicketCodes(from: subject, settings: settings)
        if existingCodes.contains(where: { $0.caseInsensitiveCompare(displayCode) == .orderedSame }) {
            return subject
        }
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return bracketed
        }
        switch settings.ticketTagPosition {
        case .prefix:
            return "\(bracketed) \(trimmed)"
        case .suffix:
            return "\(trimmed) \(bracketed)"
        }
    }

    static func extractTicketCodes(from text: String, settings: AppSettingsData? = nil) -> [String] {
        guard !text.isEmpty else { return [] }
        var results: [String] = []
        var seen = Set<String>()

        if let settings {
            let escapedPrefix = NSRegularExpression.escapedPattern(for: sanitizedPrefix(settings.ticketTagPrefix))
            let escapedSep = NSRegularExpression.escapedPattern(for: settings.ticketTagSeparator)
            let customPattern = "\\[\\s*(\(escapedPrefix))(?:\(escapedSep)|\\s*[-#]\\s*)(\\d{1,8})\\s*\\]"
            if let regex = try? NSRegularExpression(pattern: customPattern, options: [.caseInsensitive]) {
                let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
                for match in regex.matches(in: text, range: nsRange) {
                    if let pRange = Range(match.range(at: 1), in: text),
                       let nRange = Range(match.range(at: 2), in: text) {
                        let code = "\(text[pRange])\(settings.ticketTagSeparator)\(text[nRange])"
                        if seen.insert(code.uppercased()).inserted {
                            results.append(code)
                        }
                    }
                }
            }
        }

        let genericPattern = "\\[\\s*([A-Za-z0-9_-]{2,20})\\s*([-–#])\\s*(\\d{1,8})\\s*\\]"
        if let regex = try? NSRegularExpression(pattern: genericPattern, options: []) {
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: nsRange) {
                if let pRange = Range(match.range(at: 1), in: text),
                   let nRange = Range(match.range(at: 3), in: text) {
                    let sep = settings?.ticketTagSeparator ?? " - "
                    let code = "\(text[pRange])\(sep)\(text[nRange])"
                    if seen.insert(code.uppercased()).inserted {
                        results.append(code)
                    }
                }
            }
        }

        return results
    }
}
