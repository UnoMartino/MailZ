import Foundation

nonisolated struct ExtractedTicketCustomFields: Sendable, Equatable {
    var serialNumber: String?
    var partNumber: String?
    var customerName: String?
    var rmaNumber: String?
}

nonisolated enum TicketCustomFieldsExtractor {
    private static let serialRegex = try! NSRegularExpression(
        pattern: "(?i)(?:\\bS/N|\\bSN|\\bSerial(?:\\s+No\\.?|\\s+Number)?|\\bNumer\\s+seryjny(?:\\s*\\(S/N\\))?|\\bNr\\.?\\s*seryjn(?:y|ym))\\s*[:#=-]?\\s*([A-Za-z0-9][A-Za-z0-9._-]{3,39})",
        options: []
    )
    private static let partRegex = try! NSRegularExpression(
        pattern: "(?i)(?:\\bP/N|\\bPN|\\bPart(?:\\s+No\\.?|\\s+Number)?|\\bKod\\s+produktu(?:\\s*\\(P/N\\))?|\\bNr\\s+katalogowy|\\bSKU)\\s*[:#=-]?\\s*([A-Za-z0-9][A-Za-z0-9._/-]{2,39})",
        options: []
    )
    private static let customerRegex = try! NSRegularExpression(
        pattern: "(?im)^\\s*(?:Customer|Klient|Firma|Company|Odbiorca)\\s*[:=-]\\s*([^\\r\\n<]{2,80})",
        options: []
    )
    private static let rmaRegex = try! NSRegularExpression(
        pattern: "(?i)(?:\\bNr\\.?\\s*RMA|\\bNumer(?:u)?\\s+RMA|\\bRMA\\s*(?:No\\.?|Number|Nr\\.?|#)|\\bRMA)(?:\\s*[:#=]\\s*([A-Za-z0-9][A-Za-z0-9._/-]{2,39})|(?:\\s+|\\s*-\\s*)((?=[A-Za-z0-9._/-]*\\d)[A-Za-z0-9][A-Za-z0-9._/-]{2,39}))",
        options: []
    )

    static func extract(subject: String, bodyPlain: String, bodyHTML: String? = nil) -> ExtractedTicketCustomFields {
        let strippedHTML = bodyHTML.map { MIMEParser.stripHTMLTags($0) } ?? ""
        let combined = [subject, bodyPlain, strippedHTML]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")

        let sn = firstMatch(in: combined, regex: serialRegex)
        let pn = firstMatch(in: combined, regex: partRegex)
        let customer = firstMatch(in: combined, regex: customerRegex)
        let rma = firstMatch(in: combined, regex: rmaRegex)

        return ExtractedTicketCustomFields(
            serialNumber: sn,
            partNumber: pn,
            customerName: customer,
            rmaNumber: rma
        )
    }

    static func extract(from messages: [EmailMessage], fallbackSubject: String = "") -> ExtractedTicketCustomFields {
        var serial: String?
        var part: String?
        var customer: String?
        var rma: String?

        for msg in messages {
            let fields = extract(subject: msg.subject, bodyPlain: msg.bodyPlain, bodyHTML: msg.bodyHTML)
            if serial == nil, let sn = fields.serialNumber { serial = sn }
            if part == nil, let pn = fields.partNumber { part = pn }
            if customer == nil, let cust = fields.customerName { customer = cust }
            if rma == nil, let rmaVal = fields.rmaNumber { rma = rmaVal }
            if serial != nil && part != nil && customer != nil && rma != nil { break }
        }

        if (serial == nil || part == nil || rma == nil) && !fallbackSubject.isEmpty {
            let subFields = extract(subject: fallbackSubject, bodyPlain: "", bodyHTML: nil)
            if serial == nil { serial = subFields.serialNumber }
            if part == nil { part = subFields.partNumber }
            if rma == nil { rma = subFields.rmaNumber }
        }

        return ExtractedTicketCustomFields(
            serialNumber: serial,
            partNumber: part,
            customerName: customer,
            rmaNumber: rma
        )
    }

    private static func firstMatch(in text: String, regex: NSRegularExpression) -> String? {
        guard !text.isEmpty else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              match.numberOfRanges > 1 else {
            return nil
        }
        for idx in 1..<match.numberOfRanges {
            let capture = match.range(at: idx)
            guard capture.location != NSNotFound,
                  let range = Range(capture, in: text) else {
                continue
            }
            let cleaned = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return nil
    }
}
