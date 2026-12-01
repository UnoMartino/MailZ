import Foundation

nonisolated struct AttributionContext: Sendable {
    var senderName: String
    var senderEmail: String
    var toList: String
    var ccList: String
    var date: Date
    var subject: String
    var ticketId: String?

    init(from message: EmailMessage, ticketCode: String? = nil) {
        self.senderName = message.fromAddress.displayNameOrEmail
        self.senderEmail = message.fromEmail
        self.toList = message.toAddresses.map(\.formatted).joined(separator: ", ")
        self.ccList = message.ccAddresses.map(\.formatted).joined(separator: ", ")
        self.date = message.date
        self.subject = message.subject
        self.ticketId = ticketCode ?? message.xMailZTicketId
    }

    init(
        senderName: String,
        senderEmail: String,
        toList: String,
        ccList: String,
        date: Date,
        subject: String,
        ticketId: String? = nil
    ) {
        self.senderName = senderName
        self.senderEmail = senderEmail
        self.toList = toList
        self.ccList = ccList
        self.date = date
        self.subject = subject
        self.ticketId = ticketId
    }
}

nonisolated struct AttributionResult: Sendable {
    var html: String
    var plain: String
}

nonisolated enum AttributionBuilder {
    static func build(
        style: AttributionStyle,
        customTemplate: String,
        context: AttributionContext
    ) -> AttributionResult {
        let formatter = DateFormatter()
        formatter.locale = AppLocalization.currentLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let formattedDate = formatter.string(from: context.date)

        switch style {
        case .simple:
            let senderDisplay = context.senderName == context.senderEmail
                ? context.senderEmail
                : "\(context.senderName) <\(context.senderEmail)>"
            let format = AppLocalization.string("attribution.simple_format")
            let line = String(format: format, formattedDate, senderDisplay)
            let html = "<p>\(escapeHTML(line))</p>"
            return AttributionResult(html: html, plain: line)

        case .outlook:
            let fromLabel = AppLocalization.string("attribution.outlook.from")
            let sentLabel = AppLocalization.string("attribution.outlook.sent")
            let toLabel = AppLocalization.string("attribution.outlook.to")
            let ccLabel = AppLocalization.string("attribution.outlook.cc")
            let subjectLabel = AppLocalization.string("attribution.outlook.subject")

            let senderDisplay = context.senderName == context.senderEmail
                ? context.senderEmail
                : "\(context.senderName) <\(context.senderEmail)>"

            var plainLines: [String] = [
                "________________________________",
                "\(fromLabel) \(senderDisplay)",
                "\(sentLabel) \(formattedDate)",
                "\(toLabel) \(context.toList)"
            ]
            if !context.ccList.isEmpty {
                plainLines.append("\(ccLabel) \(context.ccList)")
            }
            plainLines.append("\(subjectLabel) \(context.subject)")

            var htmlRows = """
            <div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:6.0pt 0 0 0;margin-top:8.0pt;">
            <div><strong>\(escapeHTML(fromLabel))</strong> \(escapeHTML(senderDisplay))</div>
            <div><strong>\(escapeHTML(sentLabel))</strong> \(escapeHTML(formattedDate))</div>
            <div><strong>\(escapeHTML(toLabel))</strong> \(escapeHTML(context.toList))</div>
            """
            if !context.ccList.isEmpty {
                htmlRows += "<div><strong>\(escapeHTML(ccLabel))</strong> \(escapeHTML(context.ccList))</div>"
            }
            htmlRows += "<div><strong>\(escapeHTML(subjectLabel))</strong> \(escapeHTML(context.subject))</div></div>"

            return AttributionResult(html: htmlRows, plain: plainLines.joined(separator: "\n"))

        case .custom:
            let replacements: [String: String] = [
                "{{sender_name}}": context.senderName,
                "{{sender_email}}": context.senderEmail,
                "{{to}}": context.toList,
                "{{cc}}": context.ccList,
                "{{date}}": formattedDate,
                "{{subject}}": context.subject,
                "{{ticket_id}}": context.ticketId ?? ""
            ]
            var rendered = customTemplate
            for (token, value) in replacements {
                rendered = rendered.replacingOccurrences(of: token, with: value)
            }
            let html = "<p>\(escapeHTML(rendered))</p>"
            return AttributionResult(html: html, plain: rendered)
        }
    }

    private enum HistoryTurn {
        case real(EmailMessage, visibleHTML: String, plainBody: String)
        case quoted(ExtractedQuotedMessage)

        var sortDate: Date {
            switch self {
            case .real(let m, _, _): return m.date
            case .quoted(let q): return q.sortDate
            }
        }

        var isQuoted: Bool {
            if case .quoted = self { return true }
            return false
        }
    }

    static func buildFullThreadHistoryQuote(
        messages: [EmailMessage],
        attachmentsByMessage: [UUID: [Attachment]],
        attachmentStorage: AttachmentStorage,
        settings: AppSettingsData,
        ticketCode: String?
    ) -> AttributionResult {
        let chronological = messages.sorted { $0.date < $1.date }
        var splitsByMessage: [UUID: QuoteSplitResult] = [:]
        for (idx, msg) in chronological.enumerated() {
            let priorMessages = chronological.prefix(idx)
            let priorTexts = priorMessages.flatMap { prior -> [String] in
                var texts = [prior.bodyPlain]
                if let priorHTML = prior.bodyHTML {
                    texts.append(MIMEParser.stripHTMLTags(priorHTML))
                }
                return texts
            }
            let rawHTML = msg.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(escapeHTML(msg.bodyPlain))</pre>"
            splitsByMessage[msg.id] = QuoteCollapseEngine.splitQuotedHistory(
                html: rawHTML,
                priorThreadPlainTexts: priorTexts
            )
        }

        let analysis = QuoteCollapseEngine.buildExtractedQuotedMessages(
            for: chronological,
            quoteSplits: splitsByMessage
        )

        var turns: [HistoryTurn] = chronological.map { msg in
            let split = splitsByMessage[msg.id]
            let fallbackHTML = msg.bodyHTML ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(escapeHTML(msg.bodyPlain))</pre>"
            let visibleHTML = split?.visibleHTML ?? fallbackHTML
            let plainBody: String = {
                if split?.collapsedQuoteHTML != nil {
                    let stripped = MIMEParser.stripHTMLTags(visibleHTML).trimmingCharacters(in: .whitespacesAndNewlines)
                    return stripped.isEmpty ? msg.bodyPlain : stripped
                }
                return msg.bodyPlain
            }()
            return .real(msg, visibleHTML: visibleHTML, plainBody: plainBody)
        }
        turns.append(contentsOf: analysis.extractedMessages.map { .quoted($0) })

        turns.sort { lhs, rhs in
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate > rhs.sortDate
            }
            return !lhs.isQuoted && rhs.isQuoted
        }

        return renderHistoryTurns(
            turns,
            fallbackSubject: chronological.last?.subject ?? "",
            attachmentsByMessage: attachmentsByMessage,
            attachmentStorage: attachmentStorage,
            settings: settings,
            ticketCode: ticketCode
        )
    }

    static func buildRebuiltReferenceHistoryQuote(
        referenceMessage: EmailMessage,
        threadMessages: [EmailMessage],
        attachmentsByMessage: [UUID: [Attachment]],
        attachmentStorage: AttachmentStorage,
        settings: AppSettingsData,
        ticketCode: String?
    ) -> AttributionResult {
        let chronological = threadMessages.sorted { $0.date < $1.date }
        let priorMessages = chronological.filter { $0.id != referenceMessage.id && $0.date <= referenceMessage.date }
        let priorTexts = priorMessages.flatMap { prior -> [String] in
            var texts = [prior.bodyPlain]
            if let priorHTML = prior.bodyHTML {
                texts.append(MIMEParser.stripHTMLTags(priorHTML))
            }
            return texts
        }

        let rawRefHTML = referenceMessage.bodyHTML
            ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(escapeHTML(referenceMessage.bodyPlain))</pre>"
        let refSplit = QuoteCollapseEngine.splitQuotedHistory(
            html: rawRefHTML,
            priorThreadPlainTexts: priorTexts
        )
        let refVisibleHTML = refSplit.visibleHTML
        let refPlainBody: String = {
            if refSplit.collapsedQuoteHTML != nil {
                let stripped = MIMEParser.stripHTMLTags(refVisibleHTML).trimmingCharacters(in: .whitespacesAndNewlines)
                return stripped.isEmpty ? referenceMessage.bodyPlain : stripped
            }
            return referenceMessage.bodyPlain
        }()

        var turns: [HistoryTurn] = [
            .real(referenceMessage, visibleHTML: refVisibleHTML, plainBody: refPlainBody)
        ]
        var seenRealIds: Set<UUID> = [referenceMessage.id]
        var seenQuotedKeys: Set<String> = []

        if let collapsedHTML = refSplit.collapsedQuoteHTML,
           !collapsedHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let extractedTurns = QuoteCollapseEngine.extractQuotedMessages(
                from: collapsedHTML,
                sourceMessageId: referenceMessage.id,
                parentDate: referenceMessage.date
            )

            for quoted in extractedTurns {
                if let matched = matchRealMessage(for: quoted, candidates: priorMessages, excluding: seenRealIds) {
                    seenRealIds.insert(matched.id)
                    let earlierTexts = priorMessages
                        .filter { $0.id != matched.id && $0.date < matched.date }
                        .flatMap { msg -> [String] in
                            var items = [msg.bodyPlain]
                            if let html = msg.bodyHTML {
                                items.append(MIMEParser.stripHTMLTags(html))
                            }
                            return items
                        }
                    let rawMatchedHTML = matched.bodyHTML
                        ?? "<pre style=\"white-space:pre-wrap; font-family:inherit;\">\(escapeHTML(matched.bodyPlain))</pre>"
                    let matchedSplit = QuoteCollapseEngine.splitQuotedHistory(
                        html: rawMatchedHTML,
                        priorThreadPlainTexts: earlierTexts
                    )
                    let matchedVisibleHTML = matchedSplit.visibleHTML
                    let matchedPlain: String = {
                        if matchedSplit.collapsedQuoteHTML != nil {
                            let stripped = MIMEParser.stripHTMLTags(matchedVisibleHTML).trimmingCharacters(in: .whitespacesAndNewlines)
                            return stripped.isEmpty ? matched.bodyPlain : stripped
                        }
                        return matched.bodyPlain
                    }()
                    turns.append(.real(matched, visibleHTML: matchedVisibleHTML, plainBody: matchedPlain))
                } else {
                    let normKey = "\(quoted.senderEmail?.lowercased() ?? quoted.senderName.lowercased())|\(quoted.bodyPlain.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " "))"
                    guard seenQuotedKeys.insert(normKey).inserted else { continue }
                    turns.append(.quoted(quoted))
                }
            }
        }

        turns.sort { lhs, rhs in
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate > rhs.sortDate
            }
            return !lhs.isQuoted && rhs.isQuoted
        }

        return renderHistoryTurns(
            turns,
            fallbackSubject: referenceMessage.subject,
            attachmentsByMessage: attachmentsByMessage,
            attachmentStorage: attachmentStorage,
            settings: settings,
            ticketCode: ticketCode
        )
    }

    private static func matchRealMessage(
        for quoted: ExtractedQuotedMessage,
        candidates: [EmailMessage],
        excluding seenIds: Set<UUID>
    ) -> EmailMessage? {
        let qEmail = quoted.senderEmail?.lowercased()
        let qName = quoted.senderName.lowercased()
        let qNorm = quoted.bodyPlain
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        for candidate in candidates.reversed() where !seenIds.contains(candidate.id) {
            let cEmail = candidate.fromEmail.lowercased()
            let cName = (candidate.fromName ?? "").lowercased()
            let sameSender: Bool = {
                if let qEmail, !qEmail.isEmpty {
                    return qEmail == cEmail
                }
                if !qName.isEmpty && !cName.isEmpty {
                    return qName == cName
                }
                return false
            }()

            if sameSender, let parsedDate = quoted.parsedDate, abs(parsedDate.timeIntervalSince(candidate.date)) <= 90 {
                return candidate
            }

            if !qNorm.isEmpty {
                let cPlain = (candidate.bodyHTML.map(MIMEParser.stripHTMLTags) ?? candidate.bodyPlain)
                    .lowercased()
                    .split(whereSeparator: { $0.isWhitespace })
                    .joined(separator: " ")
                if cPlain == qNorm && (sameSender || qEmail == nil) {
                    return candidate
                }
            }
        }
        return nil
    }

    private static func renderHistoryTurns(
        _ turns: [HistoryTurn],
        fallbackSubject: String,
        attachmentsByMessage: [UUID: [Attachment]],
        attachmentStorage: AttachmentStorage,
        settings: AppSettingsData,
        ticketCode: String?
    ) -> AttributionResult {
        var htmlBlocks: [String] = []
        var plainBlocks: [String] = []

        for turn in turns {
            switch turn {
            case .real(let msg, let visibleHTML, let plainBody):
                let ctx = AttributionContext(from: msg, ticketCode: ticketCode)
                let attr = build(
                    style: settings.attributionStyle,
                    customTemplate: settings.customAttributionTemplate,
                    context: ctx
                )
                let ownAtts = attachmentsByMessage[msg.id] ?? []
                let otherAtts = attachmentsByMessage.filter { $0.key != msg.id }.values.joined()
                let inlinedHTML = MIMEBuilder.inlineCIDImagesAsDataURLs(
                    in: visibleHTML,
                    attachments: ownAtts + otherAtts,
                    attachmentStorage: attachmentStorage
                )
                htmlBlocks.append("\(attr.html)\n\(inlinedHTML)")
                plainBlocks.append("\(attr.plain)\n\(plainBody)")

            case .quoted(let quoted):
                let ctx = AttributionContext(
                    senderName: quoted.senderName,
                    senderEmail: quoted.senderEmail ?? quoted.senderName,
                    toList: quoted.toText ?? "",
                    ccList: quoted.ccText ?? "",
                    date: quoted.parsedDate ?? quoted.sortDate,
                    subject: quoted.subject ?? fallbackSubject,
                    ticketId: ticketCode
                )
                let attr = build(
                    style: settings.attributionStyle,
                    customTemplate: settings.customAttributionTemplate,
                    context: ctx
                )
                let sourceAtts = attachmentsByMessage[quoted.sourceMessageId] ?? []
                let otherAtts = attachmentsByMessage.filter { $0.key != quoted.sourceMessageId }.values.joined()
                let inlinedHTML = MIMEBuilder.inlineCIDImagesAsDataURLs(
                    in: quoted.bodyHTML,
                    attachments: sourceAtts + otherAtts,
                    attachmentStorage: attachmentStorage
                )
                htmlBlocks.append("\(attr.html)\n\(inlinedHTML)")
                plainBlocks.append("\(attr.plain)\n\(quoted.bodyPlain)")
            }
        }

        return AttributionResult(
            html: htmlBlocks.joined(separator: "\n<br/>\n"),
            plain: plainBlocks.joined(separator: "\n\n")
        )
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
