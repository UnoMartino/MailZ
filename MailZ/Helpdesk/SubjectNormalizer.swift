import Foundation

nonisolated enum SubjectNormalizer {
    private static let replyPrefixRegex = try? NSRegularExpression(
        pattern: "^(?:\\s*(?:re|fwd?|odp|pd|aw|sv|tr)(?:\\[\\d+\\])?\\s*:\\s*)+",
        options: [.caseInsensitive]
    )

    static func normalize(_ rawSubject: String, settings: AppSettingsData? = nil) -> String {
        var cleaned = rawSubject.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip known ticket tags [PREFIX - XXX] for base subject grouping
        let codes = TicketNumberFormatter.extractTicketCodes(from: cleaned, settings: settings)
        for code in codes {
            let escaped = NSRegularExpression.escapedPattern(for: code)
            cleaned = cleaned.replacingOccurrences(
                of: "\\[\\s*\(escaped)\\s*\\]",
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        cleaned = cleaned.replacingOccurrences(
            of: "\\[\\s*[A-Za-z0-9_-]{2,20}\\s*[-–#]\\s*\\d{1,8}\\s*\\]",
            with: "",
            options: [.regularExpression]
        )

        var previous: String
        repeat {
            previous = cleaned
            if let regex = replyPrefixRegex {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        } while cleaned != previous

        let collapsed = cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        return collapsed.isEmpty ? "(no subject)" : collapsed
    }

    static func displaySubject(from rawSubject: String) -> String {
        let trimmed = rawSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(No Subject)" : trimmed
    }
}
