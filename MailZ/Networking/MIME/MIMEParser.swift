import Foundation

nonisolated struct ParsedAttachment: Sendable {
    var filename: String
    var mimeType: String
    var contentId: String?
    var isInline: Bool
    var data: Data
    var partSpecifier: String?
}

nonisolated struct ParsedEmail: Sendable {
    var rfcMessageId: String
    var inReplyTo: String?
    var references: [String]
    var xMailZTicketId: String?
    var from: EmailAddress
    var to: [EmailAddress]
    var cc: [EmailAddress]
    var bcc: [EmailAddress]
    var replyTo: [EmailAddress]
    var subject: String
    var date: Date
    var bodyPlain: String
    var bodyHTML: String?
    var attachments: [ParsedAttachment]
    var rawHeaders: String
    var sizeBytes: Int64
}

nonisolated enum MIMEParser {
    static func parse(rawData: Data, fallbackMessageId: String? = nil) -> ParsedEmail {
        let (headerText, bodyData) = splitHeadersAndBody(rawData)
        let headers = parseHeaders(headerText)

        let rawMessageId = headerValue("message-id", in: headers)
        let rfcMessageId = EmailMessage.normalizeMessageId(rawMessageId)
            ?? fallbackMessageId
            ?? "\(UUID().uuidString)@mailz.local"

        let inReplyTo = EmailMessage.normalizeMessageId(headerValue("in-reply-to", in: headers))
        let references = parseReferences(headerValue("references", in: headers))
        let xTicketId = headerValue("x-mailz-ticket-id", in: headers)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let fromRaw = RFC2047Decoder.decode(headerValue("from", in: headers) ?? "")
        let from = EmailAddress.parseList(fromRaw).first ?? EmailAddress(name: nil, email: "unknown@local")

        let to = EmailAddress.parseList(RFC2047Decoder.decode(headerValue("to", in: headers) ?? ""))
        let cc = EmailAddress.parseList(RFC2047Decoder.decode(headerValue("cc", in: headers) ?? ""))
        let bcc = EmailAddress.parseList(RFC2047Decoder.decode(headerValue("bcc", in: headers) ?? ""))
        let replyTo = EmailAddress.parseList(RFC2047Decoder.decode(headerValue("reply-to", in: headers) ?? ""))

        let subject = RFC2047Decoder.decode(headerValue("subject", in: headers) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let date = parseDate(headerValue("date", in: headers)) ?? Date()

        var plainParts: [String] = []
        var htmlParts: [String] = []
        var attachments: [ParsedAttachment] = []

        parsePart(
            headers: headers,
            bodyData: bodyData,
            partSpecifier: "1",
            plainParts: &plainParts,
            htmlParts: &htmlParts,
            attachments: &attachments
        )

        let bodyHTML = htmlParts.isEmpty ? nil : htmlParts.joined(separator: "\n")
        for idx in attachments.indices {
            let lowerMIME = attachments[idx].mimeType.lowercased()
            if !lowerMIME.hasPrefix("image/") {
                attachments[idx].isInline = false
            } else {
                attachments[idx].isInline = Attachment.isCIDReferenced(attachments[idx].contentId, inHTML: bodyHTML)
            }
        }
        let bodyPlain: String
        if !plainParts.isEmpty {
            bodyPlain = plainParts.joined(separator: "\n")
        } else if let bodyHTML {
            bodyPlain = stripHTMLTags(bodyHTML)
        } else {
            bodyPlain = ""
        }

        return ParsedEmail(
            rfcMessageId: rfcMessageId,
            inReplyTo: inReplyTo,
            references: references,
            xMailZTicketId: (xTicketId?.isEmpty == true) ? nil : xTicketId,
            from: from,
            to: to,
            cc: cc,
            bcc: bcc,
            replyTo: replyTo,
            subject: subject,
            date: date,
            bodyPlain: bodyPlain,
            bodyHTML: bodyHTML,
            attachments: attachments,
            rawHeaders: headerText,
            sizeBytes: Int64(rawData.count)
        )
    }

    // MARK: - Recursive Part Parsing

    private static func parsePart(
        headers: [(name: String, value: String)],
        bodyData: Data,
        partSpecifier: String,
        plainParts: inout [String],
        htmlParts: inout [String],
        attachments: inout [ParsedAttachment]
    ) {
        let contentTypeRaw = headerValue("content-type", in: headers) ?? "text/plain; charset=utf-8"
        let (mimeType, ctParams) = parseParameterizedHeader(contentTypeRaw)
        let lowerMime = mimeType.lowercased()

        if lowerMime.hasPrefix("multipart/"), let boundary = ctParams["boundary"], !boundary.isEmpty {
            let subParts = splitMultipartBody(bodyData, boundary: boundary)
            for (index, subRaw) in subParts.enumerated() {
                let (subHeaderText, subBodyData) = splitHeadersAndBody(subRaw)
                let subHeaders = parseHeaders(subHeaderText)
                let nextSpecifier = partSpecifier == "1" ? "\(index + 1)" : "\(partSpecifier).\(index + 1)"
                parsePart(
                    headers: subHeaders,
                    bodyData: subBodyData,
                    partSpecifier: nextSpecifier,
                    plainParts: &plainParts,
                    htmlParts: &htmlParts,
                    attachments: &attachments
                )
            }
            return
        }

        let transferEncoding = (headerValue("content-transfer-encoding", in: headers) ?? "7bit")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let decodedData = decodeTransferEncoding(bodyData, encoding: transferEncoding)

        let dispositionRaw = headerValue("content-disposition", in: headers) ?? ""
        let (dispType, dispParams) = parseParameterizedHeader(dispositionRaw)

        if lowerMime == "message/rfc822" {
            let nested = parse(rawData: decodedData)
            let rawName = dispParams["filename"] ?? ctParams["name"]
            let decodedName = rawName.map { RFC2047Decoder.decode($0) }
            let fallbackSubject = nested.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeSubjectName = fallbackSubject.isEmpty
                ? "forwarded-message-\(attachments.count + 1)"
                : String(fallbackSubject.prefix(64))
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
            let emlFilename = (decodedName?.isEmpty == false)
                ? decodedName!
                : "\(safeSubjectName).eml"
            if !decodedData.isEmpty {
                attachments.append(ParsedAttachment(
                    filename: emlFilename,
                    mimeType: "message/rfc822",
                    contentId: nil,
                    isInline: false,
                    data: decodedData,
                    partSpecifier: partSpecifier
                ))
            }
            attachments.append(contentsOf: nested.attachments)
            if plainParts.isEmpty && !nested.bodyPlain.isEmpty {
                plainParts.append(nested.bodyPlain)
            }
            if htmlParts.isEmpty, let nestedHTML = nested.bodyHTML, !nestedHTML.isEmpty {
                htmlParts.append(nestedHTML)
            }
            return
        }

        var contentId = Attachment.normalizeContentId(headerValue("content-id", in: headers))
        if contentId == nil, lowerMime.hasPrefix("image/"),
           let contentLoc = headerValue("content-location", in: headers)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !contentLoc.isEmpty,
           !contentLoc.lowercased().hasPrefix("http://"),
           !contentLoc.lowercased().hasPrefix("https://") {
            contentId = Attachment.normalizeContentId(contentLoc)
        }
        let filenameRaw = dispParams["filename"] ?? ctParams["name"]
        let filename = filenameRaw.map { RFC2047Decoder.decode($0) }

        let isAttachmentDisposition = dispType.lowercased() == "attachment"
        let isInlineMedia = (dispType.lowercased() == "inline" || contentId != nil)
            && !lowerMime.hasPrefix("text/plain")
            && !lowerMime.hasPrefix("text/html")

        if isAttachmentDisposition || isInlineMedia || (filename != nil && lowerMime != "text/html") {
            let resolvedFilename = (filename?.isEmpty == false)
                ? filename!
                : "attachment-\(attachments.count + 1).\(Self.fileExtension(forMIME: lowerMime))"
            attachments.append(ParsedAttachment(
                filename: resolvedFilename,
                mimeType: lowerMime,
                contentId: contentId,
                isInline: lowerMime.hasPrefix("image/") && (contentId != nil || dispType.lowercased() == "inline"),
                data: decodedData,
                partSpecifier: partSpecifier
            ))
            return
        }

        let charset = ctParams["charset"] ?? "utf-8"
        if lowerMime == "text/html" {
            let html = RFC2047Decoder.decodeString(from: decodedData, charset: charset)
            htmlParts.append(html)
        } else if lowerMime.hasPrefix("text/") {
            let text = RFC2047Decoder.decodeString(from: decodedData, charset: charset)
            plainParts.append(text)
        } else if !decodedData.isEmpty {
            let resolvedFilename = filename ?? "part-\(partSpecifier).dat"
            attachments.append(ParsedAttachment(
                filename: resolvedFilename,
                mimeType: lowerMime,
                contentId: contentId,
                isInline: contentId != nil,
                data: decodedData,
                partSpecifier: partSpecifier
            ))
        }
    }

    // MARK: - Header & Body Splitting

    private static func splitHeadersAndBody(_ data: Data) -> (String, Data) {
        let bytes = [UInt8](data)
        var splitIndex: Int?
        var bodyStart = bytes.count

        var i = 0
        while i < bytes.count {
            if i + 3 < bytes.count,
               bytes[i] == 13, bytes[i + 1] == 10, bytes[i + 2] == 13, bytes[i + 3] == 10 {
                splitIndex = i
                bodyStart = i + 4
                break
            }
            if i + 1 < bytes.count, bytes[i] == 10, bytes[i + 1] == 10 {
                splitIndex = i
                bodyStart = i + 2
                break
            }
            i += 1
        }

        guard let splitIndex else {
            let text = String(decoding: data, as: UTF8.self)
            return (text, Data())
        }

        let headerData = Data(bytes[0..<splitIndex])
        let bodyData = bodyStart < bytes.count ? Data(bytes[bodyStart..<bytes.count]) : Data()
        let headerText = String(decoding: headerData, as: UTF8.self)
        return (headerText, bodyData)
    }

    static func parseHeaders(_ headerText: String) -> [(name: String, value: String)] {
        let normalized = headerText.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var unfolded: [String] = []

        for line in lines {
            if let first = line.first, (first == " " || first == "\t"), !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                unfolded.append(line)
            }
        }

        var result: [(name: String, value: String)] = []
        for line in unfolded {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            result.append((name: name, value: value))
        }
        return result
    }

    private static func headerValue(_ key: String, in headers: [(name: String, value: String)]) -> String? {
        headers.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame })?.value
    }

    private static func parseParameterizedHeader(_ raw: String) -> (String, [String: String]) {
        var segments: [String] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == ";" && !inQuotes {
                segments.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }

        let mainType = segments.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "text/plain"
        var params: [String: String] = [:]
        var continuations: [String: [(index: Int, value: String, extended: Bool)]] = [:]

        for segment in segments.dropFirst() {
            guard let eq = segment.firstIndex(of: "=") else { continue }
            let key = String(segment[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var val = String(segment[segment.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }

            if let starIdx = key.firstIndex(of: "*") {
                let baseKey = String(key[..<starIdx])
                let suffix = String(key[key.index(after: starIdx)...])
                if suffix.isEmpty {
                    if let firstQuote = val.firstIndex(of: "'"),
                       let secondQuote = val[val.index(after: firstQuote)...].firstIndex(of: "'") {
                        let encoded = String(val[val.index(after: secondQuote)...])
                        val = encoded.removingPercentEncoding ?? encoded
                    }
                    params[baseKey] = val
                } else {
                    let isExtended = suffix.hasSuffix("*")
                    let indexDigits = isExtended ? String(suffix.dropLast()) : suffix
                    if let idx = Int(indexDigits) {
                        continuations[baseKey, default: []].append((idx, val, isExtended))
                    } else {
                        params[baseKey] = val
                    }
                }
                continue
            }

            params[key] = val
        }

        for (baseKey, parts) in continuations where params[baseKey] == nil {
            let sorted = parts.sorted { $0.index < $1.index }
            var combined = ""
            for (pos, part) in sorted.enumerated() {
                var chunk = part.value
                if part.extended {
                    if pos == 0,
                       let firstQuote = chunk.firstIndex(of: "'"),
                       let secondQuote = chunk[chunk.index(after: firstQuote)...].firstIndex(of: "'") {
                        chunk = String(chunk[chunk.index(after: secondQuote)...])
                    }
                    chunk = chunk.removingPercentEncoding ?? chunk
                }
                combined += chunk
            }
            if !combined.isEmpty {
                params[baseKey] = combined
            }
        }

        return (mainType, params)
    }

    private static func fileExtension(forMIME mime: String) -> String {
        switch mime.lowercased() {
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/svg+xml": return "svg"
        case "image/bmp": return "bmp"
        case "image/tiff": return "tiff"
        case "image/x-icon", "image/vnd.microsoft.icon": return "ico"
        default: return "bin"
        }
    }

    private static func splitMultipartBody(_ bodyData: Data, boundary: String) -> [Data] {
        let delimiter = Data("--\(boundary)".utf8)
        let bytes = [UInt8](bodyData)
        let delimBytes = [UInt8](delimiter)
        guard !delimBytes.isEmpty, bytes.count >= delimBytes.count else { return [] }

        var positions: [Int] = []
        var i = 0
        while i <= bytes.count - delimBytes.count {
            if bytes[i..<(i + delimBytes.count)].elementsEqual(delimBytes) {
                let startsAtLineBoundary = (i == 0 || bytes[i - 1] == 10 || bytes[i - 1] == 13)
                let after = i + delimBytes.count
                let endsAtBoundaryDelimiter: Bool
                if after == bytes.count {
                    endsAtBoundaryDelimiter = true
                } else if bytes[after] == 13 || bytes[after] == 10 || bytes[after] == 32 || bytes[after] == 9 {
                    endsAtBoundaryDelimiter = true
                } else if after + 1 < bytes.count, bytes[after] == 45, bytes[after + 1] == 45 {
                    let afterClose = after + 2
                    endsAtBoundaryDelimiter = (afterClose == bytes.count
                        || bytes[afterClose] == 13
                        || bytes[afterClose] == 10
                        || bytes[afterClose] == 32
                        || bytes[afterClose] == 9)
                } else {
                    endsAtBoundaryDelimiter = false
                }

                if startsAtLineBoundary && endsAtBoundaryDelimiter {
                    positions.append(i)
                    i += delimBytes.count
                    continue
                }
            }
            i += 1
        }

        guard positions.count >= 2 else { return [] }
        var parts: [Data] = []
        for idx in 0..<(positions.count - 1) {
            var start = positions[idx] + delimBytes.count
            if start + 1 < bytes.count, bytes[start] == 45, bytes[start + 1] == 45 {
                break // closing --boundary--
            }
            if start + 1 < bytes.count, bytes[start] == 13, bytes[start + 1] == 10 {
                start += 2
            } else if start < bytes.count, bytes[start] == 10 {
                start += 1
            }
            var end = positions[idx + 1]
            if end >= 2, bytes[end - 2] == 13, bytes[end - 1] == 10 {
                end -= 2
            } else if end >= 1, bytes[end - 1] == 10 {
                end -= 1
            }
            if start < end {
                parts.append(Data(bytes[start..<end]))
            }
        }
        return parts
    }

    static func decodeTransferEncoding(_ data: Data, encoding: String) -> Data {
        switch encoding {
        case "base64":
            if let decoded = Data(base64Encoded: data, options: [.ignoreUnknownCharacters]) {
                return decoded
            }
            var filtered = Data()
            filtered.reserveCapacity(data.count)
            for byte in data {
                let isUpper = byte >= 65 && byte <= 90
                let isLower = byte >= 97 && byte <= 122
                let isDigit = byte >= 48 && byte <= 57
                if isUpper || isLower || isDigit || byte == 43 || byte == 47 || byte == 61 {
                    filtered.append(byte)
                }
            }
            let remainder = filtered.count % 4
            if remainder != 0 {
                filtered.append(contentsOf: repeatElement(UInt8(61), count: 4 - remainder))
            }
            return Data(base64Encoded: filtered) ?? data
        case "quoted-printable":
            return decodeQuotedPrintable(data)
        default:
            return data
        }
    }

    private static func decodeQuotedPrintable(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x3D { // '='
                if i + 2 < bytes.count, bytes[i + 1] == 13, bytes[i + 2] == 10 {
                    i += 3 // soft CRLF break
                    continue
                }
                if i + 1 < bytes.count, bytes[i + 1] == 10 {
                    i += 2 // soft LF break
                    continue
                }
                if i + 2 < bytes.count {
                    let hex = String(bytes: [bytes[i + 1], bytes[i + 2]], encoding: .ascii) ?? ""
                    if let val = UInt8(hex, radix: 16) {
                        output.append(val)
                        i += 3
                        continue
                    }
                }
            }
            output.append(b)
            i += 1
        }
        return Data(output)
    }

    private static func parseReferences(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        let pattern = "<([^>]+)>"
        if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
            let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            let matches = regex.matches(in: raw, range: range)
            if !matches.isEmpty {
                return matches.compactMap { match in
                    guard let r = Range(match.range(at: 1), in: raw) else { return nil }
                    return EmailMessage.normalizeMessageId(String(raw[r]))
                }
            }
        }
        return raw
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { EmailMessage.normalizeMessageId(String($0)) }
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let formats = [
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss z",
            "EEE, d MMM yyyy HH:mm Z",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: cleaned) {
                return date
            }
        }
        let iso = ISO8601DateFormatter()
        return iso.date(from: cleaned)
    }

    private static let styleTagRegex = try! NSRegularExpression(pattern: "(?is)<style[^>]*>.*?</style>", options: [])
    private static let scriptTagRegex = try! NSRegularExpression(pattern: "(?is)<script[^>]*>.*?</script>", options: [])
    private static let htmlCommentRegex = try! NSRegularExpression(pattern: "(?is)<!--.*?-->", options: [])
    private static let brTagRegex = try! NSRegularExpression(pattern: "(?i)<br\\s*/?>", options: [])
    private static let blockEndTagRegex = try! NSRegularExpression(pattern: "(?i)</(p|div|li|tr|h[1-6])>", options: [])
    private static let anyTagRegex = try! NSRegularExpression(pattern: "<[^>]+>", options: [])

    static func stripHTMLTags(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        let mutable = NSMutableString(string: html)
        styleTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: " ")
        scriptTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: " ")
        htmlCommentRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: " ")
        brTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "\n")
        blockEndTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "\n")
        anyTagRegex.replaceMatches(in: mutable, options: [], range: NSRange(location: 0, length: mutable.length), withTemplate: "")
        let text = decodeHTMLEntities(mutable as String)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}
