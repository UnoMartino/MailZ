import Foundation
import os

nonisolated struct QuoteSplitResult: Sendable {
    var visibleHTML: String
    var collapsedQuoteHTML: String?
}

nonisolated struct ExtractedQuotedMessage: Identifiable, Hashable, Sendable {
    var id: String
    var sourceMessageId: UUID
    var senderName: String
    var senderEmail: String?
    var toText: String?
    var ccText: String?
    var subject: String?
    var rawDateText: String?
    var parsedDate: Date?
    var sortDate: Date
    var bodyHTML: String
    var bodyPlain: String
}

nonisolated struct QuotedHistoryModification: Hashable, Sendable {
    var affectedSenderName: String
    var addedWordCount: Int
    var removedWordCount: Int
    var addedSnippets: [String]
    var removedSnippets: [String]
}

nonisolated struct ThreadQuoteAnalysis: Sendable {
    var extractedMessages: [ExtractedQuotedMessage]
    var extractedCountBySource: [UUID: Int]
    var modificationsBySource: [UUID: [QuotedHistoryModification]]
}

nonisolated enum QuoteCollapseEngine {
    private struct ContainerRule {
        var pattern: String
        var balancedTag: String?
    }

    private struct ParsedAttributionHeader {
        var senderName: String
        var senderEmail: String?
        var toText: String?
        var ccText: String?
        var subject: String?
        var rawDateText: String?
        var headerEndIndex: String.Index
    }

    private struct KnownMessageFingerprint {
        var rawPlain: String
        var normalizedPlain: String
        var senderEmail: String?
        var senderNameLower: String
        var date: Date?
    }

    private static let dateFormatterLock = OSAllocatedUnfairLock<[DateFormatter]>(initialState: {
        let formatsWithLocale: [(String, String)] = [
            ("EEEE, d MMMM yyyy HH:mm:ss", "pl_PL"),
            ("EEEE, d MMMM yyyy HH:mm", "pl_PL"),
            ("d MMMM yyyy HH:mm:ss", "pl_PL"),
            ("d MMMM yyyy HH:mm", "pl_PL"),
            ("d MMM yyyy HH:mm:ss", "pl_PL"),
            ("d MMM yyyy HH:mm", "pl_PL"),
            ("d MMM yyyy, HH:mm", "pl_PL"),
            ("dd.MM.yyyy HH:mm:ss", "pl_PL"),
            ("dd.MM.yyyy HH:mm", "pl_PL"),
            ("dd.MM.yyyy, HH:mm:ss", "pl_PL"),
            ("dd.MM.yyyy, HH:mm", "pl_PL"),
            ("d.MM.yyyy HH:mm", "pl_PL"),
            ("d.MM.yyyy, HH:mm", "pl_PL"),
            ("yyyy-MM-dd HH:mm:ss", "en_US_POSIX"),
            ("yyyy-MM-dd HH:mm", "en_US_POSIX"),
            ("EEEE, MMMM d, yyyy h:mm:ss a", "en_US_POSIX"),
            ("EEEE, MMMM d, yyyy h:mm a", "en_US_POSIX"),
            ("EEEE, MMMM d, yyyy HH:mm", "en_US_POSIX"),
            ("MMMM d, yyyy h:mm:ss a", "en_US_POSIX"),
            ("MMMM d, yyyy h:mm a", "en_US_POSIX"),
            ("MMMM d, yyyy, h:mm a", "en_US_POSIX"),
            ("MMM d, yyyy h:mm:ss a", "en_US_POSIX"),
            ("MMM d, yyyy h:mm a", "en_US_POSIX"),
            ("MMM d, yyyy, h:mm a", "en_US_POSIX"),
            ("d MMM yyyy HH:mm:ss", "en_US_POSIX"),
            ("d MMM yyyy HH:mm", "en_US_POSIX"),
            ("d MMM yyyy, HH:mm", "en_US_POSIX"),
            ("dd/MM/yyyy HH:mm:ss", "en_GB"),
            ("dd/MM/yyyy HH:mm", "en_GB"),
            ("dd/MM/yyyy, HH:mm", "en_GB"),
            ("MM/dd/yyyy h:mm a", "en_US_POSIX"),
            ("MM/dd/yyyy HH:mm", "en_US_POSIX"),
            ("EEE, d MMM yyyy HH:mm:ss Z", "en_US_POSIX"),
            ("d MMM yyyy HH:mm:ss Z", "en_US_POSIX")
        ]
        return formatsWithLocale.map { format, localeId in
            let df = DateFormatter()
            df.locale = Locale(identifier: localeId)
            df.dateFormat = format
            df.isLenient = true
            return df
        }
    }())

    /// Collapses trailing quoted history into a separate expandable HTML fragment, choosing the
    /// earliest valid quote/attribution boundary so nested multi-turn replies collapse cleanly together.
    static func splitQuotedHistory(
        html: String,
        priorThreadPlainTexts: [String]
    ) -> QuoteSplitResult {
        guard !html.isEmpty else {
            return QuoteSplitResult(visibleHTML: html, collapsedQuoteHTML: nil)
        }

        // 1. High-confidence quote containers, Outlook dividers, and explicit attributions
        let explicitRules: [ContainerRule] = [
            ContainerRule(
                pattern: "(?i)<div\\b[^>]*\\b(?:id\\s*=\\s*[\"']?mailz-quote[\"']?|data-mailz-quote\\s*=\\s*[\"']?true[\"']?)[^>]*>",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?i)<(?:div|blockquote)\\b[^>]*\\bclass\\s*=\\s*[\"'][^\"']*\\b(?:gmail_quote|protonmail_quote|yahoo_quoted)\\b[^\"']*[\"'][^>]*>",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?i)<div\\b[^>]*\\b(?:id\\s*=\\s*[\"']?(?:appendonsend|divRplyFwdMsg|mail-editor-reference-message-container|isForwardContent|isReplyContent|AppleOriginalContents)[\"']?|class\\s*=\\s*[\"'][^\"']*\\b(?:OutlookMessageHeader|moz-cite-prefix)\\b[^\"']*[\"'])[^>]*>",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?is)<(?:div|p|td|hr)\\b[^>]*style\\s*=\\s*[\"'][^\"']*(?:border-top\\s*:[^\"';>]*\\bsolid\\b|border-top-style\\s*:\\s*solid\\b)[^\"']*[\"'][^>]*>.{0,400}?(?:^|>|\\s)(?:From|Od|Von|De|Da|Van)\\s*:",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?is)<hr\\b[^>]*>.{0,400}?(?:(?:>|\\s)(?:From|Od|Von|De|Da|Van)\\s*:|(?:W\\s+dniu|Dnia|On|Am|Le|Il)\\s+.{4,160}?(?:napisał\\(a\\)|napisał|napisała|wrote|schrieb|a\\s+écrit|ha\\s+scritto)\\s*:)",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?_{5,}.{0,250}?(?:>|\\s)(?:From|Od|Von|De|Da|Van)\\s*:",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?i)(?:<(?:p|div)\\b[^>]*>\\s*)?(?:-{3,}\\s*(?:Original Message|Wiadomość oryginalna|Forwarded message|Przekazywana wiadomość|Ursprüngliche Nachricht|Message d'origine)\\s*-{0,}|(?:Begin forwarded message|Początek przekazywanej wiadomości)\\s*:)",
                balancedTag: nil
            ),
            ContainerRule(
                pattern: "(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?(?:W\\s+dniu|Dnia|On|Am|Le|Il)\\s+[^<\\n]{4,160}(?:<[^>]+>[^<\\n]{0,160}){0,6}\\s*(?:napisał\\(a\\)|napisał|napisała|wrote|schrieb|a\\s+écrit|ha\\s+scritto)\\s*:\\s*(?:</(?:p|div)>|<br\\s*/?>)?",
                balancedTag: nil
            )
        ]

        var bestExplicitIndex = findEarliestValidSplitIndex(
            in: html,
            rules: explicitRules,
            priorThreadPlainTexts: priorThreadPlainTexts,
            requireHistoryMatch: false
        )

        if let multiHeaderIndex = findEarliestMultiHeaderAttribution(
            in: html,
            priorThreadPlainTexts: priorThreadPlainTexts
        ) {
            if let existing = bestExplicitIndex {
                if multiHeaderIndex < existing {
                    bestExplicitIndex = multiHeaderIndex
                }
            } else {
                bestExplicitIndex = multiHeaderIndex
            }
        }

        if let splitIndex = bestExplicitIndex {
            return buildSplitResult(in: html, splitIndex: splitIndex)
        }

        // 2. Fallback bare <blockquote> verified against prior messages in the thread
        let fallbackRules: [ContainerRule] = [
            ContainerRule(
                pattern: "(?is)<blockquote\\b[^>]*>",
                balancedTag: "blockquote"
            )
        ]

        if let fallbackIndex = findEarliestValidSplitIndex(
            in: html,
            rules: fallbackRules,
            priorThreadPlainTexts: priorThreadPlainTexts,
            requireHistoryMatch: !priorThreadPlainTexts.isEmpty
        ) {
            return buildSplitResult(in: html, splitIndex: fallbackIndex)
        }

        return QuoteSplitResult(visibleHTML: html, collapsedQuoteHTML: nil)
    }

    /// Counts distinct quoted conversation turns inside collapsed quote HTML (minimum 1).
    static func countQuotedTurns(in collapsedHTML: String) -> Int {
        guard !collapsedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return 0
        }

        let turnPatterns = [
            "(?i)(?:<div\\b[^>]*>\\s*|<p\\b[^>]*>\\s*|<br\\s*/?>\\s*|\\n\\s*|^)(?:<(?:span|b|strong|font)\\b[^>]*>\\s*)*(?:From|Od|Von|De|Da|Van)\\s*:",
            "(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?(?:W\\s+dniu|Dnia|On|Am|Le|Il)\\s+[^<\\n]{4,160}(?:<[^>]+>[^<\\n]{0,160}){0,6}\\s*(?:napisał\\(a\\)|napisał|napisała|wrote|schrieb|a\\s+écrit|ha\\s+scritto)\\s*:",
            "(?i)(?:<(?:p|div)\\b[^>]*>\\s*)?(?:-{3,}\\s*(?:Original Message|Wiadomość oryginalna|Forwarded message|Przekazywana wiadomość|Ursprüngliche Nachricht|Message d'origine)\\s*-{0,}|(?:Begin forwarded message|Początek przekazywanej wiadomości)\\s*:)"
        ]

        let fullRange = NSRange(collapsedHTML.startIndex..<collapsedHTML.endIndex, in: collapsedHTML)
        var offsets: [Int] = []

        for pattern in turnPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            for match in regex.matches(in: collapsedHTML, range: fullRange) {
                offsets.append(match.range.location)
            }
        }

        guard !offsets.isEmpty else { return 1 }
        offsets.sort()

        var distinctCount = 0
        var lastOffset = -1000
        for offset in offsets {
            if offset - lastOffset >= 120 {
                distinctCount += 1
                lastOffset = offset
            }
        }
        return max(1, distinctCount)
    }

    private static func findEarliestMultiHeaderAttribution(
        in html: String,
        priorThreadPlainTexts: [String]
    ) -> String.Index? {
        let senderPattern = "(?i)(?:<div\\b[^>]*>\\s*|<p\\b[^>]*>\\s*|<br\\s*/?>\\s*|\\n\\s*|^)(?:<(?:span|b|strong|font)\\b[^>]*>\\s*)*(?:From|Od|Von|De|Da|Van)\\s*:"
        let companionPattern = "(?im)(?:^|\\s)(?:Sent|Wysłano|Wyslano|Date|Data|Gesendet|Envoyé|Envoye|Inviato|Verzonden|To|Do|An|À|A|Subject|Temat|Betreff|Objet|Oggetto|Onderwerp)\\s*:"
        guard let senderRegex = try? NSRegularExpression(pattern: senderPattern, options: []),
              let companionRegex = try? NSRegularExpression(pattern: companionPattern, options: []) else {
            return nil
        }

        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in senderRegex.matches(in: html, range: fullRange) {
            guard let matchRange = Range(match.range, in: html) else { continue }
            let lookaheadEnd = html.index(matchRange.lowerBound, offsetBy: 900, limitedBy: html.endIndex) ?? html.endIndex
            let snippetHTML = String(html[matchRange.lowerBound..<lookaheadEnd])
            let strippedSnippet = MIMEParser.stripHTMLTags(snippetHTML)
            let strippedRange = NSRange(strippedSnippet.startIndex..<strippedSnippet.endIndex, in: strippedSnippet)
            guard companionRegex.firstMatch(in: strippedSnippet, range: strippedRange) != nil else {
                continue
            }

            let adjustedStart = pullBackOverPrecedingSeparator(in: html, splitIndex: matchRange.lowerBound)
            let prefix = String(html[..<adjustedStart])
            let suffix = String(html[adjustedStart...])
            if isContiguousTrailingQuote(
                prefixHTML: prefix,
                quoteHTML: suffix,
                priorThreadPlainTexts: priorThreadPlainTexts,
                requireHistoryMatch: false
            ) {
                return adjustedStart
            }
        }
        return nil
    }

    private static func findEarliestValidSplitIndex(
        in html: String,
        rules: [ContainerRule],
        priorThreadPlainTexts: [String],
        requireHistoryMatch: Bool
    ) -> String.Index? {
        let fullRange = NSRange(html.startIndex..<html.endIndex, in: html)
        var bestSplitIndex: String.Index?

        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: []) else { continue }
            let matches = regex.matches(in: html, range: fullRange)
            for match in matches {
                guard let matchRange = Range(match.range, in: html) else { continue }
                if let tagName = rule.balancedTag,
                   hasSubstantialTrailingContentAfterContainer(
                       in: html,
                       containerStart: matchRange.lowerBound,
                       tagName: tagName
                   ) {
                    continue
                }

                let adjustedStart = pullBackOverPrecedingSeparator(in: html, splitIndex: matchRange.lowerBound)
                let prefix = String(html[..<adjustedStart])
                let suffix = String(html[adjustedStart...])

                if isContiguousTrailingQuote(
                    prefixHTML: prefix,
                    quoteHTML: suffix,
                    priorThreadPlainTexts: priorThreadPlainTexts,
                    requireHistoryMatch: requireHistoryMatch
                ) {
                    if let currentBest = bestSplitIndex {
                        if adjustedStart < currentBest {
                            bestSplitIndex = adjustedStart
                        }
                    } else {
                        bestSplitIndex = adjustedStart
                    }
                    break
                }
            }
        }

        return bestSplitIndex
    }

    private static func buildSplitResult(in html: String, splitIndex: String.Index) -> QuoteSplitResult {
        let rawPrefix = String(html[..<splitIndex])
        var suffix = String(html[splitIndex...])
        let (cleanedPrefix, reopenedPreCount) = cleanVisiblePrefix(rawPrefix)
        if reopenedPreCount > 0 {
            let reopenTags = String(repeating: "<pre style=\"white-space:pre-wrap; font-family:inherit;\">", count: reopenedPreCount)
            suffix = reopenTags + suffix
        }
        return QuoteSplitResult(visibleHTML: cleanedPrefix, collapsedQuoteHTML: suffix)
    }

    private static func pullBackOverPrecedingSeparator(in html: String, splitIndex: String.Index) -> String.Index {
        var cursor = splitIndex
        let lookbackPatterns = [
            "(?is)<div\\b[^>]*\\bclass\\s*=\\s*[\"'][^\"']*\\b(?:gmail_attr|moz-cite-prefix)\\b[^\"']*[\"'][^>]*>.*?</div>\\s*$",
            "(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?(?:W\\s+dniu|Dnia|On|Am|Le|Il)\\s+[^<\\n]{4,160}(?:<[^>]+>[^<\\n]{0,160}){0,6}\\s*(?:napisał\\(a\\)|napisał|napisała|wrote|schrieb|a\\s+écrit|ha\\s+scritto)\\s*:\\s*(?:</(?:p|div)>|<br\\s*/?>)?\\s*$",
            "(?is)<div\\b[^>]*style\\s*=\\s*[\"'][^\"']*(?:border-top\\s*:[^\"';>]*\\bsolid\\b|border-top-style\\s*:\\s*solid\\b)[^\"']*[\"'][^>]*>\\s*$",
            "(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?<hr\\b[^>]*>(?:\\s*</(?:p|div)>)?\\s*$",
            "(?is)<div\\b[^>]*\\bid\\s*=\\s*[\"']?appendonsend[\"']?[^>]*>(?:\\s|&nbsp;|<br\\s*/?>)*</div>\\s*$",
            "(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?_{5,}\\s*(?:</(?:p|div)>|<br\\s*/?>)?\\s*$"
        ]

        // Iteratively pull back across an attribution line, Outlook border-top wrapper, <hr>, or empty spacers
        for _ in 0..<5 {
            let windowStart = html.index(cursor, offsetBy: -700, limitedBy: html.startIndex) ?? html.startIndex
            var window = String(html[windowStart..<cursor])

            let spacerPattern = "(?is)(?:\\s|<br\\s*/?>|<(?:p|div|span)[^>]*>(?:\\s|<br\\s*/?>|&nbsp;)*</(?:p|div|span)>)+$"
            if let spacerRange = window.range(of: spacerPattern, options: .regularExpression) {
                window = String(window[..<spacerRange.lowerBound])
            }

            var pulled = false
            for pattern in lookbackPatterns {
                if let matchRange = window.range(of: pattern, options: .regularExpression) {
                    let offsetFromWindowStart = window.distance(from: window.startIndex, to: matchRange.lowerBound)
                    let candidateIndex = html.index(windowStart, offsetBy: offsetFromWindowStart)
                    let candidatePrefix = String(html[..<candidateIndex])
                    let candidatePlain = MIMEParser.stripHTMLTags(candidatePrefix).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !candidatePlain.isEmpty || containsImageTag(candidatePrefix) {
                        cursor = candidateIndex
                        pulled = true
                        break
                    }
                }
            }
            if !pulled { break }
        }

        return cursor
    }

    private static func hasSubstantialTrailingContentAfterContainer(
        in html: String,
        containerStart: String.Index,
        tagName: String
    ) -> Bool {
        let pattern = "(?i)<(/?)\(NSRegularExpression.escapedPattern(for: tagName))\\b[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return false
        }
        let searchRange = NSRange(containerStart..<html.endIndex, in: html)
        let matches = regex.matches(in: html, range: searchRange)
        var depth = 0

        for match in matches {
            guard let tagRange = Range(match.range, in: html),
                  let slashRange = Range(match.range(at: 1), in: html) else {
                continue
            }
            let isClosing = !slashRange.isEmpty
            let tagText = html[tagRange]
            let isSelfClosing = tagText.hasSuffix("/>")

            if isClosing {
                depth -= 1
                if depth <= 0 {
                    let remainder = String(html[tagRange.upperBound...])
                    if containsImageTag(remainder) {
                        return true
                    }
                    let trailingPlain = MIMEParser.stripHTMLTags(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
                    return trailingPlain.count >= 8
                }
            } else if !isSelfClosing {
                depth += 1
            }
        }

        return false
    }

    private static func cleanVisiblePrefix(_ rawPrefix: String) -> (html: String, unclosedPreCount: Int) {
        var trimmed = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trailingEmptyPattern = "(?is)(?:<br\\s*/?>|<hr\\b[^>]*>|<(?:p|div)[^>]*>(?:\\s|<br\\s*/?>|&nbsp;)*</(?:p|div)>)\\s*$"
        while let range = trimmed.range(of: trailingEmptyPattern, options: .regularExpression) {
            trimmed = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Close unclosed <pre> tags if split occurred inside a plain-text <pre> wrapper
        let openPres = countMatches(pattern: "(?i)<pre\\b", in: trimmed)
        let closePres = countMatches(pattern: "(?i)</pre\\s*>", in: trimmed)
        let unclosedPres = max(0, openPres - closePres)
        if unclosedPres > 0 {
            trimmed += String(repeating: "</pre>", count: unclosedPres)
        }

        // Close unclosed <table> tags if split occurred inside an HTML layout table
        let openTables = countMatches(pattern: "(?i)<table\\b", in: trimmed)
        let closeTables = countMatches(pattern: "(?i)</table\\s*>", in: trimmed)
        if openTables > closeTables {
            trimmed += String(repeating: "</table>", count: openTables - closeTables)
        }

        return (trimmed, unclosedPres)
    }

    private static func countMatches(pattern: String, in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func containsImageTag(_ html: String) -> Bool {
        html.range(of: "(?i)<img\\b", options: .regularExpression) != nil
    }

    private static func isContiguousTrailingQuote(
        prefixHTML: String,
        quoteHTML: String,
        priorThreadPlainTexts: [String],
        requireHistoryMatch: Bool
    ) -> Bool {
        let prefixPlain = MIMEParser.stripHTMLTags(prefixHTML).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefixPlain.isEmpty || containsImageTag(prefixHTML) else {
            return false
        }

        let quotePlain = MIMEParser.stripHTMLTags(quoteHTML).trimmingCharacters(in: .whitespacesAndNewlines)
        guard quotePlain.count >= 8 || containsImageTag(quoteHTML) else {
            return false
        }

        if !requireHistoryMatch {
            return true
        }

        let normalizedQuote = normalizeComparisonText(quotePlain)
        for prior in priorThreadPlainTexts {
            let normalizedPrior = normalizeComparisonText(prior)
            guard normalizedPrior.count >= 8 else { continue }

            var probes: [String] = []
            probes.append(String(normalizedPrior.prefix(40)))

            if normalizedPrior.count >= 60 {
                let startOffset = (normalizedPrior.count - 40) / 2
                let midStart = normalizedPrior.index(normalizedPrior.startIndex, offsetBy: startOffset)
                let midEnd = normalizedPrior.index(midStart, offsetBy: 40)
                probes.append(String(normalizedPrior[midStart..<midEnd]))
            }

            let lines = prior.components(separatedBy: .newlines)
            for line in lines {
                let normLine = normalizeComparisonText(line)
                if normLine.count >= 12 {
                    probes.append(String(normLine.prefix(60)))
                }
            }

            for probe in probes where !probe.isEmpty {
                if normalizedQuote.contains(probe) {
                    return true
                }
            }
        }
        return false
    }

    private static func normalizeComparisonText(_ input: String) -> String {
        input
            .replacingOccurrences(of: "(?i)\\[(?:cid|image):[^\\]]*\\]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\u{FFFC}", with: " ")
            .lowercased()
            .replacingOccurrences(of: ">", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    // MARK: - Extracted Quoted Messages & Modification Detection

    /// Extracts non-duplicate individual older turns and detects if any reply altered/edited quoted history.
    static func buildExtractedQuotedMessages(
        for chronologicalMessages: [EmailMessage],
        quoteSplits: [UUID: QuoteSplitResult]
    ) -> ThreadQuoteAnalysis {
        func makeRealFingerprint(for msg: EmailMessage) -> KnownMessageFingerprint {
            let visibleHTML = quoteSplits[msg.id]?.visibleHTML ?? msg.bodyHTML ?? msg.bodyPlain
            let strippedVisible = decodeHTMLEntities(MIMEParser.stripHTMLTags(visibleHTML))
            let rawPlain = strippedVisible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? msg.bodyPlain
                : strippedVisible
            return KnownMessageFingerprint(
                rawPlain: rawPlain,
                normalizedPlain: normalizeComparisonText(rawPlain),
                senderEmail: msg.fromEmail.lowercased(),
                senderNameLower: (msg.fromName ?? "").lowercased(),
                date: msg.date
            )
        }

        // Seed all real messages for duplicate-card prevention, while tracking chronological prior history separately for diffing.
        var allKnownForDedup: [KnownMessageFingerprint] = chronologicalMessages.map(makeRealFingerprint)
        var priorHistoryForDiff: [KnownMessageFingerprint] = []

        var extracted: [ExtractedQuotedMessage] = []
        var countBySource: [UUID: Int] = [:]
        var modificationsBySource: [UUID: [QuotedHistoryModification]] = [:]

        for message in chronologicalMessages {
            let currentFingerprint = makeRealFingerprint(for: message)
            defer {
                priorHistoryForDiff.append(currentFingerprint)
            }

            guard let collapsedHTML = quoteSplits[message.id]?.collapsedQuoteHTML,
                  !collapsedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }

            let candidates = extractQuotedMessages(
                from: collapsedHTML,
                sourceMessageId: message.id,
                parentDate: message.date
            )
            var keptCount = 0

            for candidate in candidates {
                let candidateFingerprint = KnownMessageFingerprint(
                    rawPlain: candidate.bodyPlain,
                    normalizedPlain: normalizeComparisonText(candidate.bodyPlain),
                    senderEmail: candidate.senderEmail?.lowercased(),
                    senderNameLower: candidate.senderName.lowercased(),
                    date: candidate.parsedDate ?? candidate.sortDate
                )

                if let matchedPrior = findMatchingPrior(candidate: candidate, in: priorHistoryForDiff) {
                    if let mod = detectModification(
                        originalPlain: matchedPrior.rawPlain,
                        quotedPlain: candidate.bodyPlain,
                        affectedSenderName: candidate.senderName
                    ) {
                        modificationsBySource[message.id, default: []].append(mod)
                        // Record the edited quoted state so subsequent replies quoting this version do not re-trigger the same alert.
                        priorHistoryForDiff.append(candidateFingerprint)
                        allKnownForDedup.append(candidateFingerprint)
                    }
                    continue
                }

                if isDuplicate(candidate: candidate, against: allKnownForDedup) {
                    continue
                }

                extracted.append(candidate)
                keptCount += 1
                allKnownForDedup.append(candidateFingerprint)
                priorHistoryForDiff.append(candidateFingerprint)
            }

            if keptCount > 0 {
                countBySource[message.id] = keptCount
            }
        }

        return ThreadQuoteAnalysis(
            extractedMessages: extracted,
            extractedCountBySource: countBySource,
            modificationsBySource: modificationsBySource
        )
    }

    private static func findMatchingPrior(
        candidate: ExtractedQuotedMessage,
        in priorEntries: [KnownMessageFingerprint]
    ) -> KnownMessageFingerprint? {
        let candNorm = normalizeComparisonText(candidate.bodyPlain)
        guard !candNorm.isEmpty else { return nil }

        let candEmail = candidate.senderEmail?.lowercased()
        let candName = candidate.senderName.lowercased()
        let candDate = candidate.parsedDate
        let candWordSet = meaningfulTokenSet(from: candNorm)

        // Check newest-first so if an earlier turn was already modified once, we match that baseline first.
        for prior in priorEntries.reversed() {
            let priorNorm = prior.normalizedPlain
            guard !priorNorm.isEmpty else { continue }

            if candNorm == priorNorm {
                return prior
            }

            let sameSender: Bool = {
                if let candEmail, let knownEmail = prior.senderEmail, !candEmail.isEmpty, !knownEmail.isEmpty {
                    return candEmail == knownEmail
                }
                if !candName.isEmpty && !prior.senderNameLower.isEmpty {
                    return candName == prior.senderNameLower
                }
                return false
            }()

            let closeTimestamp: Bool = {
                guard let candDate, let priorDate = prior.date else { return false }
                return abs(candDate.timeIntervalSince(priorDate)) <= 90
            }()

            if sameSender && closeTimestamp {
                return prior
            }

            // Content anchor probes (start, middle, end, or longer lines)
            if priorNorm.count >= 35 {
                var probes: [String] = [String(priorNorm.prefix(35)), String(priorNorm.suffix(35))]
                if priorNorm.count >= 70 {
                    let midOffset = (priorNorm.count - 35) / 2
                    let midStart = priorNorm.index(priorNorm.startIndex, offsetBy: midOffset)
                    let midEnd = priorNorm.index(midStart, offsetBy: 35)
                    probes.append(String(priorNorm[midStart..<midEnd]))
                }
                for line in prior.rawPlain.components(separatedBy: .newlines) {
                    let lineNorm = normalizeComparisonText(line)
                    if lineNorm.count >= 25 {
                        probes.append(String(lineNorm.prefix(35)))
                    }
                }
                if probes.contains(where: { !$0.isEmpty && candNorm.contains($0) }) {
                    return prior
                }
            }

            let priorWordSet = meaningfulTokenSet(from: priorNorm)
            if !candWordSet.isEmpty && !priorWordSet.isEmpty {
                let shared = candWordSet.intersection(priorWordSet).count
                let minCount = min(candWordSet.count, priorWordSet.count)
                let containment = Double(shared) / Double(minCount)
                let unionCount = candWordSet.union(priorWordSet).count
                let jaccard = Double(shared) / Double(max(1, unionCount))

                if sameSender && (containment >= 0.30 || shared >= 4) {
                    return prior
                }
                if minCount >= 6 && jaccard >= 0.45 && shared >= 5 {
                    return prior
                }
            }
        }

        return nil
    }

    private static func meaningfulTokenSet(from normalizedText: String) -> Set<String> {
        let digitOrCurrency = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "$€£%"))
        return Set(normalizedText.split(separator: " ").compactMap { sub -> String? in
            let token = String(sub).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]{}\"'"))
            guard token.count >= 3 || token.rangeOfCharacter(from: digitOrCurrency) != nil else {
                return nil
            }
            return token
        })
    }

    private static func detectModification(
        originalPlain: String,
        quotedPlain: String,
        affectedSenderName: String
    ) -> QuotedHistoryModification? {
        let origPairs = normalizeDiffTokens(originalPlain)
        let quotedPairs = normalizeDiffTokens(quotedPlain)

        let origNorm = origPairs.map(\.norm)
        let quotedNorm = quotedPairs.map(\.norm)

        if origNorm == quotedNorm {
            return nil
        }

        let diff = quotedNorm.difference(from: origNorm)
        let artifactTokens: Set<String> = ["mailto", "cid", "image", "http", "https"]

        var insertedOffsets: [Int] = []
        var removedOffsets: [Int] = []

        for change in diff {
            switch change {
            case .insert(let offset, let element, _):
                if !artifactTokens.contains(element) {
                    insertedOffsets.append(offset)
                }
            case .remove(let offset, let element, _):
                if !artifactTokens.contains(element) {
                    removedOffsets.append(offset)
                }
            }
        }

        guard !insertedOffsets.isEmpty || !removedOffsets.isEmpty else {
            return nil
        }

        let addedSnippets = buildDiffSnippets(offsets: insertedOffsets.sorted(), pairs: quotedPairs, maxSnippets: 3)
        let removedSnippets = buildDiffSnippets(offsets: removedOffsets.sorted(), pairs: origPairs, maxSnippets: 2)

        return QuotedHistoryModification(
            affectedSenderName: affectedSenderName,
            addedWordCount: insertedOffsets.count,
            removedWordCount: removedOffsets.count,
            addedSnippets: addedSnippets,
            removedSnippets: removedSnippets
        )
    }

    private static func normalizeDiffTokens(_ input: String) -> [(norm: String, display: String)] {
        let preprocessed = decodeHTMLEntities(input)
            .replacingOccurrences(of: "(?i)\\[(?:cid|image):[^\\]]*\\]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "[\u{FFFC}\u{200B}\u{200C}\u{200D}\u{FEFF}\u{00AD}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\[mailto:[^\\]]*\\]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\bmailto:", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?i)https?://", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[–—−]", with: "-", options: .regularExpression)
            .replacingOccurrences(of: ">", with: " ")

        let edgePunctuation = CharacterSet(charactersIn: ".,;:!?()[]{}\"'„”“`’‘*")
        let meaningfulChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "$€£%"))

        var result: [(norm: String, display: String)] = []
        for rawSub in preprocessed.split(whereSeparator: { $0.isWhitespace }) {
            let raw = String(rawSub)
            let strippedForNorm = raw
                .lowercased()
                .replacingOccurrences(of: "[\"'„”“`’‘]", with: "", options: .regularExpression)
                .trimmingCharacters(in: edgePunctuation)
            guard !strippedForNorm.isEmpty,
                  strippedForNorm.rangeOfCharacter(from: meaningfulChars) != nil else {
                continue
            }
            let display = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'„”“`"))
            result.append((norm: strippedForNorm, display: display.isEmpty ? raw : display))
        }
        return result
    }

    private static func buildDiffSnippets(
        offsets: [Int],
        pairs: [(norm: String, display: String)],
        maxSnippets: Int
    ) -> [String] {
        guard !offsets.isEmpty else { return [] }
        var snippets: [String] = []
        var currentGroup: [String] = []
        var prevOffset: Int?

        func flushGroup() {
            guard !currentGroup.isEmpty, snippets.count < maxSnippets else { return }
            let joined = currentGroup.joined(separator: " ")
            if joined.count > 120 {
                snippets.append(String(joined.prefix(117)) + "...")
            } else {
                snippets.append(joined)
            }
            currentGroup.removeAll()
        }

        for offset in offsets {
            guard pairs.indices.contains(offset) else { continue }
            if let prevOffset, offset != prevOffset + 1 {
                flushGroup()
                if snippets.count >= maxSnippets { break }
            }
            currentGroup.append(pairs[offset].display)
            prevOffset = offset
        }
        flushGroup()
        return snippets
    }

    static func extractQuotedMessages(
        from collapsedHTML: String,
        sourceMessageId: UUID,
        parentDate: Date
    ) -> [ExtractedQuotedMessage] {
        guard !collapsedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        var results: [ExtractedQuotedMessage] = []
        var remainingHTML = collapsedHTML
        var ceilingDate = parentDate.addingTimeInterval(-1)

        for turnIndex in 0..<25 {
            let trimmedBefore = remainingHTML.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBefore.isEmpty else { break }

            remainingHTML = stripLeadingQuoteWrappers(trimmedBefore)
            guard !remainingHTML.isEmpty else { break }

            let header = parseMultiHeaderBlock(atStartOf: remainingHTML)
                ?? parseSingleLineAttribution(atStartOf: remainingHTML)
            guard let header else { break }

            let afterHeader = String(remainingHTML[header.headerEndIndex...])
            let subSplit = splitQuotedHistory(html: afterHeader, priorThreadPlainTexts: [])

            let turnHTML = unwrapOuterBlockquoteIfNeeded(subSplit.visibleHTML)
            let strippedPlain = decodeHTMLEntities(MIMEParser.stripHTMLTags(turnHTML))
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if !strippedPlain.isEmpty || containsImageTag(turnHTML) {
                let parsedDate = header.rawDateText.flatMap { parseAttributionDate($0) }
                let sortDate = parsedDate.map { min($0, ceilingDate) } ?? ceilingDate.addingTimeInterval(-60)
                ceilingDate = sortDate.addingTimeInterval(-1)

                results.append(ExtractedQuotedMessage(
                    id: "\(sourceMessageId.uuidString)-q-\(turnIndex)",
                    sourceMessageId: sourceMessageId,
                    senderName: header.senderName,
                    senderEmail: header.senderEmail,
                    toText: header.toText,
                    ccText: header.ccText,
                    subject: header.subject,
                    rawDateText: header.rawDateText,
                    parsedDate: parsedDate,
                    sortDate: sortDate,
                    bodyHTML: turnHTML,
                    bodyPlain: strippedPlain
                ))
            }

            guard let nextCollapsed = subSplit.collapsedQuoteHTML,
                  nextCollapsed.count < remainingHTML.count else {
                break
            }
            remainingHTML = nextCollapsed
        }

        return results
    }

    private static func isDuplicate(
        candidate: ExtractedQuotedMessage,
        against knownEntries: [KnownMessageFingerprint]
    ) -> Bool {
        let candNorm = normalizeComparisonText(candidate.bodyPlain)
        if candNorm.isEmpty {
            return !containsImageTag(candidate.bodyHTML)
        }

        let candEmail = candidate.senderEmail?.lowercased()
        let candName = candidate.senderName.lowercased()
        let candDate = candidate.parsedDate

        for known in knownEntries {
            let knownNorm = known.normalizedPlain
            guard !knownNorm.isEmpty else { continue }

            if candNorm.count >= 12 && knownNorm.count >= 12 {
                if candNorm == knownNorm {
                    return true
                }
                if knownNorm.count >= 50 {
                    let probe = String(knownNorm.prefix(50))
                    if candNorm.contains(probe) {
                        return true
                    }
                }
                if candNorm.count >= 50 {
                    let probe = String(candNorm.prefix(50))
                    if knownNorm.contains(probe) {
                        return true
                    }
                }
            } else if candNorm == knownNorm {
                let sameSender: Bool = {
                    if let candEmail, let knownEmail = known.senderEmail, !candEmail.isEmpty, !knownEmail.isEmpty {
                        return candEmail == knownEmail
                    }
                    if !candName.isEmpty && !known.senderNameLower.isEmpty {
                        return candName == known.senderNameLower
                    }
                    return false
                }()
                let closeTime: Bool = {
                    guard let candDate, let knownDate = known.date else { return true }
                    return abs(candDate.timeIntervalSince(knownDate)) <= 120
                }()
                if sameSender && closeTime {
                    return true
                }
            }
        }
        return false
    }

    private static func stripLeadingQuoteWrappers(_ html: String) -> String {
        var current = html.trimmingCharacters(in: .whitespacesAndNewlines)
        let leadingPatterns = [
            "^(?is)<br\\s*/?>",
            "^(?is)<hr\\b[^>]*>",
            "^(?is)<(p|div|span)\\b[^>]*>(?:\\s|&nbsp;|<br\\s*/?>)*</\\1>",
            "^(?is)</(?:div|p|blockquote|font|span|pre|table|tbody|tr|td)>",
            "^(?is)<pre\\b[^>]*>",
            "^(?is)<div\\b[^>]*\\b(?:id\\s*=\\s*[\"']?(?:mailz-quote|appendonsend|divRplyFwdMsg|mail-editor-reference-message-container|isForwardContent|isReplyContent|AppleOriginalContents)[\"']?|data-mailz-quote\\s*=\\s*[\"']?true[\"']?|class\\s*=\\s*[\"'][^\"']*\\b(?:gmail_quote|protonmail_quote|yahoo_quoted|OutlookMessageHeader)\\b[^\"']*[\"'])[^>]*>",
            "^(?is)<div\\b[^>]*style\\s*=\\s*[\"'][^\"']*(?:border-top\\s*:[^\"';>]*\\bsolid\\b|border-top-style\\s*:\\s*solid\\b)[^\"']*[\"'][^>]*>",
            "^(?is)<blockquote\\b[^>]*>",
            "^(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?_{5,}\\s*(?:</(?:p|div)>|<br\\s*/?>)?",
            "^(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?-{3,}\\s*(?:Original Message|Wiadomość oryginalna|Forwarded message|Przekazywana wiadomość|Ursprüngliche Nachricht|Message d'origine)\\s*-{0,}\\s*(?:</(?:p|div)>|<br\\s*/?>)?",
            "^(?is)(?:<(?:p|div)\\b[^>]*>\\s*)?(?:Begin forwarded message|Początek przekazywanej wiadomości)\\s*:\\s*(?:</(?:p|div)>|<br\\s*/?>)?"
        ]

        for _ in 0..<18 {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            var matchedAny = false
            for pattern in leadingPatterns {
                if let range = trimmed.range(of: pattern, options: .regularExpression) {
                    current = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    matchedAny = true
                    break
                }
            }
            if !matchedAny {
                return trimmed
            }
        }

        return current.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unwrapOuterBlockquoteIfNeeded(_ html: String) -> String {
        var current = html.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<2 {
            let openPattern = "^(?is)<blockquote\\b[^>]*>"
            let closePattern = "(?is)</blockquote>\\s*$"
            if let openRange = current.range(of: openPattern, options: .regularExpression),
               let closeRange = current.range(of: closePattern, options: .regularExpression),
               openRange.upperBound <= closeRange.lowerBound {
                current = String(current[openRange.upperBound..<closeRange.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        return current
    }

    private enum HeaderFieldKey {
        case from
        case date
        case to
        case cc
        case subject
        case replyTo
    }

    private static func parseMultiHeaderBlock(atStartOf html: String) -> ParsedAttributionHeader? {
        let senderLeadPattern = "^(?is)(?:<(?:div|p|span|b|strong|font|td|tr|tbody|table)\\b[^>]*>\\s*)*(?:From|Od|Von|De|Da|Van)\\s*:"
        guard html.range(of: senderLeadPattern, options: .regularExpression) != nil else {
            return nil
        }

        let scanLimit = html.index(html.startIndex, offsetBy: 2800, limitedBy: html.endIndex) ?? html.endIndex
        let scanSlice = String(html[..<scanLimit])
        let breakPattern = "(?is)(?:</(?:p|div|li|tr|h[1-6])\\s*>|<br\\s*/?>|\\r?\\n)"
        guard let breakRegex = try? NSRegularExpression(pattern: breakPattern, options: []) else {
            return nil
        }

        let fullScanNSRange = NSRange(scanSlice.startIndex..<scanSlice.endIndex, in: scanSlice)
        let breakMatches = breakRegex.matches(in: scanSlice, range: fullScanNSRange)

        var segmentStart = html.startIndex
        var fromRaw: String?
        var dateRaw: String?
        var toRaw: String?
        var ccRaw: String?
        var subjectRaw: String?
        var lastHeaderEnd = html.startIndex
        var blankStreak = 0

        for idx in 0...breakMatches.count {
            if idx >= 12 { break }
            let segmentEnd: String.Index
            let contentEnd: String.Index
            if idx < breakMatches.count, let bRange = Range(breakMatches[idx].range, in: scanSlice) {
                let startOff = scanSlice.distance(from: scanSlice.startIndex, to: bRange.lowerBound)
                let endOff = scanSlice.distance(from: scanSlice.startIndex, to: bRange.upperBound)
                contentEnd = html.index(html.startIndex, offsetBy: startOff)
                segmentEnd = html.index(html.startIndex, offsetBy: endOff)
            } else {
                contentEnd = scanLimit
                segmentEnd = scanLimit
            }

            let rawSegment = String(html[segmentStart..<contentEnd])
            let cleanLine = decodeHTMLEntities(
                MIMEParser.stripHTMLTags(rawSegment)
                    .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            if cleanLine.isEmpty {
                blankStreak += 1
                if fromRaw != nil && blankStreak >= 2 { break }
                segmentStart = segmentEnd
                continue
            }
            blankStreak = 0

            if let (key, value) = matchHeaderKeyValue(in: cleanLine) {
                var stopOnDuplicateFrom = false
                switch key {
                case .from:
                    if fromRaw != nil {
                        stopOnDuplicateFrom = true
                    } else {
                        fromRaw = value
                    }
                case .date:
                    if dateRaw == nil { dateRaw = value }
                case .to:
                    if toRaw == nil { toRaw = value }
                case .cc:
                    if ccRaw == nil { ccRaw = value }
                case .subject:
                    if subjectRaw == nil { subjectRaw = value }
                case .replyTo:
                    break
                }
                if stopOnDuplicateFrom { break }
                lastHeaderEnd = segmentEnd
                segmentStart = segmentEnd
            } else {
                break
            }
        }

        guard let fromRaw,
              (dateRaw != nil || toRaw != nil || subjectRaw != nil),
              lastHeaderEnd > html.startIndex else {
            return nil
        }

        // Advance past immediate orphan closing tags (e.g. Outlook's header wrapper </div> or </table>)
        var finalEnd = lastHeaderEnd
        while finalEnd < html.endIndex {
            let tail = String(html[finalEnd...])
            if let closeRange = tail.range(of: "^(?is)(?:\\s|</(?:div|p|span|b|strong|font|tbody|table)>|<br\\s*/?>)+", options: .regularExpression) {
                let step = tail.distance(from: tail.startIndex, to: closeRange.upperBound)
                finalEnd = html.index(finalEnd, offsetBy: step)
            } else {
                break
            }
        }

        let (senderName, senderEmail) = parseSenderIdentity(fromRaw)
        return ParsedAttributionHeader(
            senderName: senderName.isEmpty ? (senderEmail ?? fromRaw) : senderName,
            senderEmail: senderEmail,
            toText: toRaw?.isEmpty == true ? nil : toRaw,
            ccText: ccRaw?.isEmpty == true ? nil : ccRaw,
            subject: subjectRaw?.isEmpty == true ? nil : subjectRaw,
            rawDateText: dateRaw?.isEmpty == true ? nil : dateRaw,
            headerEndIndex: finalEnd
        )
    }

    private static func matchHeaderKeyValue(in line: String) -> (HeaderFieldKey, String)? {
        let pattern = "^(?i)(From|Od|Von|De|Da|Van|Sent|Wysłano|Wyslano|Date|Data|Gesendet|Envoyé|Envoye|Inviato|Verzonden|To|Do|An|À|A|Cc|DW|Kopia|Subject|Temat|Betreff|Objet|Oggetto|Onderwerp|Reply-To|Odpowiedz\\s+do)\\s*:\\s*(.*)$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: nsRange),
              let keyRange = Range(match.range(at: 1), in: line),
              let valRange = Range(match.range(at: 2), in: line) else {
            return nil
        }

        let rawKey = line[keyRange].lowercased()
        let value = String(line[valRange]).trimmingCharacters(in: .whitespacesAndNewlines)

        let fieldKey: HeaderFieldKey
        switch rawKey {
        case "from", "od", "von", "de", "da", "van":
            fieldKey = .from
        case "sent", "wysłano", "wyslano", "date", "data", "gesendet", "envoyé", "envoye", "inviato", "verzonden":
            fieldKey = .date
        case "to", "do", "an", "à", "a":
            fieldKey = .to
        case "cc", "dw", "kopia":
            fieldKey = .cc
        case "subject", "temat", "betreff", "objet", "oggetto", "onderwerp":
            fieldKey = .subject
        default:
            fieldKey = .replyTo
        }
        return (fieldKey, value)
    }

    private static func parseSingleLineAttribution(atStartOf html: String) -> ParsedAttributionHeader? {
        let containerPattern = "^(?is)<div\\b[^>]*\\bclass\\s*=\\s*[\"'][^\"']*\\b(?:gmail_attr|moz-cite-prefix)\\b[^\"']*[\"'][^>]*>(.*?)</div>(?:\\s|<br\\s*/?>)*"
        let inlinePattern = "^(?is)(?:<(?:div|p|span|font|b|strong)\\b[^>]*>\\s*)*(?:W\\s+dniu|Dnia|On|Am|Le|Il)\\s+[^<\\n]{4,180}(?:<[^>]+>[^<\\n]{0,160}){0,6}\\s*(?:napisał\\(a\\)|napisał|napisała|wrote|schrieb|a\\s+écrit|ha\\s+scritto)\\s*:(?:\\s*</(?:div|p|span|font|b|strong)>|\\s*<br\\s*/?>|\\r?\\n)*"

        let matchedRange: Range<String.Index>
        let rawLineHTML: String

        if let r = html.range(of: containerPattern, options: .regularExpression) {
            matchedRange = r
            rawLineHTML = String(html[r])
        } else if let r = html.range(of: inlinePattern, options: .regularExpression) {
            matchedRange = r
            rawLineHTML = String(html[r])
        } else {
            return nil
        }

        let cleanText = decodeHTMLEntities(
            MIMEParser.stripHTMLTags(rawLineHTML)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        let extractPattern = "^(?i)(?:W\\s+dniu|Dnia|On|Am|Le|Il)\\s+(.+?)\\s*(?:napisał\\(a\\)|napisał|napisała|wrote|schrieb|a\\s+écrit|ha\\s+scritto)\\s*:?$"
        guard let regex = try? NSRegularExpression(pattern: extractPattern, options: []) else { return nil }
        let nsRange = NSRange(cleanText.startIndex..<cleanText.endIndex, in: cleanText)
        guard let match = regex.firstMatch(in: cleanText, range: nsRange),
              let midRange = Range(match.range(at: 1), in: cleanText) else {
            return nil
        }

        let middle = String(cleanText[midRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let (rawDate, rawSender) = splitSingleLineDateAndSender(middle)
        let (senderName, senderEmail) = parseSenderIdentity(rawSender)
        let finalName = senderName.isEmpty ? (senderEmail ?? rawSender) : senderName
        guard !finalName.isEmpty else { return nil }

        return ParsedAttributionHeader(
            senderName: finalName,
            senderEmail: senderEmail,
            toText: nil,
            ccText: nil,
            subject: nil,
            rawDateText: rawDate.isEmpty ? nil : rawDate,
            headerEndIndex: matchedRange.upperBound
        )
    }

    private static func splitSingleLineDateAndSender(_ middle: String) -> (dateText: String, senderText: String) {
        // 1. Comma right after a time expression ("30 lis 2026, 10:15, Jan Kowalski <...>" or "30 lis 2026 o godz. 10:15, Jan Kowalski")
        if let commaAfterTime = middle.range(
            of: "\\b\\d{1,2}:\\d{2}(?::\\d{2})?(?:\\s*(?:AM|PM))?\\s*,\\s*",
            options: [.regularExpression, .caseInsensitive]
        ) {
            let datePart = String(middle[..<commaAfterTime.upperBound])
                .trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespacesAndNewlines))
            let senderPart = String(middle[commaAfterTime.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !senderPart.isEmpty {
                return (datePart, senderPart)
            }
        }

        // 2. Gmail style: time followed immediately by whitespace and sender ("Mon, Nov 30, 2026 at 10:15 AM Jan Kowalski <...>")
        if let timeRange = middle.range(
            of: "\\b\\d{1,2}:\\d{2}(?::\\d{2})?(?:\\s*(?:AM|PM))?\\s+(?=\\S)",
            options: [.regularExpression, .caseInsensitive]
        ) {
            let datePart = String(middle[..<timeRange.lowerBound]) + String(middle[timeRange.lowerBound..<timeRange.upperBound])
            let cleanedDate = datePart.trimmingCharacters(in: CharacterSet(charactersIn: ", ").union(.whitespacesAndNewlines))
            let senderPart = String(middle[timeRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !senderPart.isEmpty {
                return (cleanedDate, senderPart)
            }
        }

        // 3. Fallback: split on the last ", " before any "<email>"
        let searchLimit = middle.firstIndex(of: "<") ?? middle.endIndex
        if let commaRange = middle[..<searchLimit].range(of: ",", options: .backwards) {
            let datePart = String(middle[..<commaRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let senderPart = String(middle[commaRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !senderPart.isEmpty {
                return (datePart, senderPart)
            }
        }

        return ("", middle)
    }

    private static func parseSenderIdentity(_ raw: String) -> (name: String, email: String?) {
        let trimmed = decodeHTMLEntities(raw)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Support "Name [mailto:email]" (plain-text Outlook style)
        if let mailtoRange = trimmed.range(of: "\\[mailto:([^\\]]+)\\]", options: [.regularExpression, .caseInsensitive]) {
            let inner = String(trimmed[mailtoRange])
            let email = inner
                .replacingOccurrences(of: "(?i)^\\[mailto:|\\]$", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = String(trimmed[..<mailtoRange.lowerBound])
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespacesAndNewlines))
            return (name.isEmpty ? email : name, email.isEmpty ? nil : email)
        }

        // Support "Name <email@domain>"
        if let lt = trimmed.lastIndex(of: "<"),
           let gt = trimmed[lt...].firstIndex(of: ">") {
            let email = String(trimmed[trimmed.index(after: lt)..<gt])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = String(trimmed[..<lt])
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespacesAndNewlines))
            return (name.isEmpty ? email : name, email.isEmpty ? nil : email)
        }

        // Support bare email address anywhere in token
        if let emailRange = trimmed.range(of: "[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}", options: [.regularExpression, .caseInsensitive]) {
            let email = String(trimmed[emailRange])
            let remaining = trimmed.replacingCharacters(in: emailRange, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'<>()[] ").union(.whitespacesAndNewlines))
            return (remaining.isEmpty ? email : remaining, email)
        }

        return (trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")), nil)
    }

    private static func parseAttributionDate(_ rawDateText: String) -> Date? {
        var cleaned = decodeHTMLEntities(rawDateText)
            .replacingOccurrences(of: "(?i)\\bo\\s+godz\\.", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "(?i)\\s+(?:o|at|um)\\s+(?=\\d{1,2}:)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return nil }

        // Also prepare a version with a leading weekday name stripped (e.g. "pon., 30 lis 2026" or "Monday, Nov 30, 2026")
        let withoutWeekday = cleaned.replacingOccurrences(
            of: "^(?i)(?:poniedziałek|wtorek|środa|czwartek|piątek|sobota|niedziela|pon\\.?|wt\\.?|śr\\.?|czw\\.?|pt\\.?|sob\\.?|niedz\\.?|monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tue|wed|thu|fri|sat|sun)\\s*,\\s*",
            with: "",
            options: .regularExpression
        )

        let candidates = withoutWeekday == cleaned ? [cleaned] : [cleaned, withoutWeekday]

        return dateFormatterLock.withLock { formatters in
            for candidate in candidates {
                for df in formatters {
                    if let d = df.date(from: candidate) {
                        return d
                    }
                }
            }
            return nil
        }
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var decoded = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")

        guard decoded.contains("&#"),
              let numRegex = try? NSRegularExpression(pattern: "&#(?:x([0-9a-fA-F]+)|(\\d+));", options: []) else {
            return decoded
        }

        let nsStr = decoded as NSString
        let matches = numRegex.matches(in: decoded, range: NSRange(location: 0, length: nsStr.length))
        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: decoded) else { continue }
            var scalarValue: UInt32?
            if match.range(at: 1).location != NSNotFound,
               let hexRange = Range(match.range(at: 1), in: decoded) {
                scalarValue = UInt32(decoded[hexRange], radix: 16)
            } else if match.range(at: 2).location != NSNotFound,
                      let decRange = Range(match.range(at: 2), in: decoded) {
                scalarValue = UInt32(decoded[decRange], radix: 10)
            }
            if let scalarValue, let scalar = UnicodeScalar(scalarValue) {
                decoded.replaceSubrange(fullRange, with: String(scalar))
            }
        }
        return decoded
    }
}
