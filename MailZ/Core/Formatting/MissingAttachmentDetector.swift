import Foundation

nonisolated enum MissingAttachmentDetector {
    private static let quoteStartRegex = try! NSRegularExpression(
        pattern: "(?is)<div\\b[^>]*(?:id\\s*=\\s*[\"']?(?:mailz-quote|mailz-signature)[\"']?|data-mailz-(?:quote|signature)\\s*=\\s*[\"']?true[\"']?)[^>]*>",
        options: []
    )

    private static let attachmentMentionRegex = try! NSRegularExpression(
        pattern: "(?iu)(?:\\bw\\s+załączniku\\b|\\bw\\s+załączeniu\\b|\\bzałączam\\b|\\bzałącznik(?:u|iem|i|ów)?\\b|\\bzałączon(?:y|a|e|ych)\\b|\\bzałączył(?:em|am)\\b|\\bdołączam\\s+plik|\\bprzesyłam\\s+(?:w\\s+)?(?:załączniku|plik)|\\bsee\\s+attached\\b|\\bfind\\s+attached\\b|\\battached\\b|\\battachment(?:s)?\\b|\\benclosed\\b)",
        options: []
    )

    static func extractAuthoredPlainText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        let authoredHTML: String
        if let firstMarker = quoteStartRegex.firstMatch(in: html, options: [], range: fullRange),
           let range = Range(firstMarker.range, in: html) {
            authoredHTML = String(html[..<range.lowerBound])
        } else {
            authoredHTML = html
        }
        return MIMEParser.stripHTMLTags(authoredHTML)
    }

    static func detectAttachmentMention(in plainText: String) -> String? {
        let trimmed = plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = attachmentMentionRegex.firstMatch(in: trimmed, options: [], range: nsRange),
              let range = Range(match.range, in: trimmed) else {
            return nil
        }
        return String(trimmed[range])
    }
}
