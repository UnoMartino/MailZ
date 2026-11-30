import Foundation

nonisolated struct OutgoingAttachmentPayload: Sendable {
    var filename: String
    var mimeType: String
    var data: Data
}

nonisolated struct OutgoingInlineImagePayload: Sendable {
    var contentId: String
    var filename: String
    var mimeType: String
    var data: Data
}

nonisolated struct OutgoingEmailInput: Sendable {
    var from: EmailAddress
    var to: [EmailAddress]
    var cc: [EmailAddress]
    var bcc: [EmailAddress]
    var subject: String
    var bodyPlain: String
    var bodyHTML: String
    var inReplyTo: String?
    var references: [String]
    var xMailZTicketId: String?
    var attachments: [OutgoingAttachmentPayload]
    var date: Date = Date()
    var messageId: String?
}

nonisolated struct BuiltEmail: Sendable {
    var rfcMessageId: String
    var rawData: Data
    var rawHeaders: String
    var envelopeRecipients: [String]
    var processedHTML: String
    var inlineImages: [OutgoingInlineImagePayload]
}

nonisolated enum MIMEBuilder {
    static func build(_ input: OutgoingEmailInput) -> BuiltEmail {
        let domain = input.from.email.split(separator: "@").last.map(String.init) ?? "mailz.local"
        let messageId = EmailMessage.normalizeMessageId(input.messageId)
            ?? "\(UUID().uuidString)@\(domain)"

        let (processedHTML, inlineImages) = extractDataURLImages(from: input.bodyHTML, domain: domain)

        var headers: [String] = []
        headers.append("From: \(formatAddressHeader([input.from]))")
        if !input.to.isEmpty {
            headers.append("To: \(formatAddressHeader(input.to))")
        }
        if !input.cc.isEmpty {
            headers.append("Cc: \(formatAddressHeader(input.cc))")
        }
        // NOTE: BCC is intentionally NEVER emitted in RFC 5322 headers; it goes strictly to SMTP RCPT TO.
        headers.append("Subject: \(RFC2047Decoder.encodeUTF8Base64IfNeeded(input.subject))")
        headers.append("Date: \(formatRFC2822Date(input.date))")
        headers.append("Message-ID: <\(messageId)>")
        if let inReplyTo = EmailMessage.normalizeMessageId(input.inReplyTo) {
            headers.append("In-Reply-To: <\(inReplyTo)>")
        }
        let cleanedRefs = input.references.compactMap(EmailMessage.normalizeMessageId)
        if !cleanedRefs.isEmpty {
            let refHeader = cleanedRefs.map { "<\($0)>" }.joined(separator: " ")
            headers.append("References: \(refHeader)")
        }
        if let ticketId = input.xMailZTicketId, !ticketId.isEmpty {
            headers.append("X-MailZ-Ticket-ID: \(ticketId)")
        }
        headers.append("MIME-Version: 1.0")
        headers.append("X-Mailer: MailZ/1.0 (macOS)")

        let altBoundary = "mailz-alt-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let relBoundary = "mailz-rel-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let mixedBoundary = "mailz-mix-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"

        var bodyLines: [String] = []
        let altLines = buildAlternativePart(boundary: altBoundary, plain: input.bodyPlain, html: processedHTML)

        let contentLines: [String]
        let contentHeader: String
        if inlineImages.isEmpty {
            contentHeader = "Content-Type: multipart/alternative; boundary=\"\(altBoundary)\""
            contentLines = altLines
        } else {
            contentHeader = "Content-Type: multipart/related; boundary=\"\(relBoundary)\""
            var relLines: [String] = []
            relLines.append("--\(relBoundary)")
            relLines.append("Content-Type: multipart/alternative; boundary=\"\(altBoundary)\"")
            relLines.append("")
            relLines.append(contentsOf: altLines)
            for inlineImg in inlineImages {
                relLines.append("--\(relBoundary)")
                relLines.append("Content-Type: \(inlineImg.mimeType); name=\"\(inlineImg.filename)\"")
                relLines.append("Content-Transfer-Encoding: base64")
                relLines.append("Content-ID: <\(inlineImg.contentId)>")
                relLines.append("Content-Disposition: inline; filename=\"\(inlineImg.filename)\"")
                relLines.append("")
                relLines.append(wrapBase64(inlineImg.data))
            }
            relLines.append("--\(relBoundary)--")
            contentLines = relLines
        }

        if input.attachments.isEmpty {
            headers.append(contentHeader)
            bodyLines.append(contentsOf: contentLines)
        } else {
            headers.append("Content-Type: multipart/mixed; boundary=\"\(mixedBoundary)\"")
            bodyLines.append("--\(mixedBoundary)")
            bodyLines.append(contentHeader)
            bodyLines.append("")
            bodyLines.append(contentsOf: contentLines)

            for attachment in input.attachments {
                bodyLines.append("--\(mixedBoundary)")
                let encodedName = RFC2047Decoder.encodeUTF8Base64IfNeeded(attachment.filename)
                bodyLines.append("Content-Type: \(attachment.mimeType); name=\"\(encodedName)\"")
                bodyLines.append("Content-Transfer-Encoding: base64")
                bodyLines.append("Content-Disposition: attachment; filename=\"\(encodedName)\"")
                bodyLines.append("")
                bodyLines.append(wrapBase64(attachment.data))
            }
            bodyLines.append("--\(mixedBoundary)--")
        }

        let headerBlock = headers.joined(separator: "\r\n")
        let fullString = headerBlock + "\r\n\r\n" + bodyLines.joined(separator: "\r\n") + "\r\n"
        let rawData = Data(fullString.utf8)

        let envelope = EmailAddress.deduplicated(input.to + input.cc + input.bcc).map(\.email)

        return BuiltEmail(
            rfcMessageId: messageId,
            rawData: rawData,
            rawHeaders: headerBlock,
            envelopeRecipients: envelope,
            processedHTML: processedHTML,
            inlineImages: inlineImages
        )
    }

    private static func extractDataURLImages(from html: String, domain: String) -> (String, [OutgoingInlineImagePayload]) {
        let pattern = "src\\s*=\\s*([\"'])data:(image/[a-z0-9.+-]+)(?:;[^;,\"']*)*;base64,([A-Za-z0-9+/=\\s]+)\\1"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return (html, [])
        }
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else {
            return (html, [])
        }

        var result = html
        var extractedReversed: [OutgoingInlineImagePayload] = []
        var cidByData: [Data: String] = [:]

        for (idx, match) in matches.reversed().enumerated() {
            let quote = nsHTML.substring(with: match.range(at: 1))
            let mimeType = nsHTML.substring(with: match.range(at: 2)).lowercased()
            let b64Raw = nsHTML.substring(with: match.range(at: 3))
            guard let data = Data(base64Encoded: b64Raw, options: [.ignoreUnknownCharacters]), !data.isEmpty else { continue }

            let cid: String
            if let existingCid = cidByData[data] {
                cid = existingCid
            } else {
                let ext = fileExtension(forImageMIME: mimeType)
                cid = "inline-\(UUID().uuidString.prefix(8))-\(idx)@\(domain)"
                let filename = "pasted-image-\(matches.count - idx).\(ext)"
                cidByData[data] = cid
                extractedReversed.append(OutgoingInlineImagePayload(
                    contentId: cid,
                    filename: filename,
                    mimeType: mimeType,
                    data: data
                ))
            }

            let replacement = "src=\(quote)cid:\(cid)\(quote)"
            if let swiftRange = Range(match.range, in: result) {
                result.replaceSubrange(swiftRange, with: replacement)
            }
        }

        return (result, Array(extractedReversed.reversed()))
    }

    static func inlineCIDImagesAsDataURLs(
        in html: String,
        attachments: [Attachment],
        attachmentStorage: AttachmentStorage
    ) -> String {
        guard !html.isEmpty, !attachments.isEmpty else { return html }

        var byCID: [String: Attachment] = [:]
        for att in attachments {
            guard let rawCID = att.contentId,
                  att.localRelativePath != nil,
                  let normalized = Attachment.normalizeContentId(rawCID)?.lowercased() else {
                continue
            }
            if byCID[normalized] == nil {
                byCID[normalized] = att
            }
            if let decoded = normalized.removingPercentEncoding?.lowercased(), byCID[decoded] == nil {
                byCID[decoded] = att
            }
        }
        guard !byCID.isEmpty else { return html }

        let pattern = "(?i)src\\s*=\\s*([\"']?)cid:([^\"'\\s>]+)\\1"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return html
        }
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else { return html }

        var result = html
        for match in matches.reversed() {
            let rawMatchedCID = nsHTML.substring(with: match.range(at: 2))
            guard let normalized = Attachment.normalizeContentId(rawMatchedCID)?.lowercased() else { continue }
            let decoded = normalized.removingPercentEncoding.flatMap { Attachment.normalizeContentId($0)?.lowercased() }
            guard let att = byCID[normalized] ?? decoded.flatMap({ byCID[$0] }),
                  let relPath = att.localRelativePath else {
                continue
            }

            let fileURL = attachmentStorage.fileURL(forRelativePath: relPath)
            guard let data = try? Data(contentsOf: fileURL),
                  !data.isEmpty,
                  data.count <= 15_000_000 else {
                continue
            }

            let resolvedMIME: String
            if att.mimeType.lowercased().hasPrefix("image/") {
                resolvedMIME = att.mimeType.lowercased()
            } else {
                resolvedMIME = imageMIME(forExtension: (att.filename as NSString).pathExtension)
            }

            let replacement = "src=\"data:\(resolvedMIME);base64,\(data.base64EncodedString())\""
            if let swiftRange = Range(match.range, in: result) {
                result.replaceSubrange(swiftRange, with: replacement)
            }
        }
        return result
    }

    private static func fileExtension(forImageMIME mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/svg+xml": return "svg"
        case "image/bmp": return "bmp"
        case "image/tiff": return "tiff"
        case "image/x-icon", "image/vnd.microsoft.icon": return "ico"
        default: return "png"
        }
    }

    private static func imageMIME(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "tiff", "tif": return "image/tiff"
        case "ico": return "image/x-icon"
        default: return "image/png"
        }
    }

    private static func buildAlternativePart(boundary: String, plain: String, html: String) -> [String] {
        var lines: [String] = []
        lines.append("--\(boundary)")
        lines.append("Content-Type: text/plain; charset=\"UTF-8\"")
        lines.append("Content-Transfer-Encoding: base64")
        lines.append("")
        lines.append(wrapBase64(Data(plain.utf8)))

        lines.append("--\(boundary)")
        lines.append("Content-Type: text/html; charset=\"UTF-8\"")
        lines.append("Content-Transfer-Encoding: base64")
        lines.append("")
        lines.append(wrapBase64(Data(html.utf8)))
        lines.append("--\(boundary)--")
        return lines
    }

    private static func wrapBase64(_ data: Data) -> String {
        data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn])
    }

    private static func formatAddressHeader(_ addresses: [EmailAddress]) -> String {
        addresses.map { addr in
            if let name = addr.name, !name.isEmpty {
                let encoded = RFC2047Decoder.encodeUTF8Base64IfNeeded(name)
                if encoded.contains("=?") {
                    return "\(encoded) <\(addr.email)>"
                }
                let escaped = name.replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\" <\(addr.email)>"
            }
            return addr.email
        }.joined(separator: ", ")
    }

    private static func formatRFC2822Date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
