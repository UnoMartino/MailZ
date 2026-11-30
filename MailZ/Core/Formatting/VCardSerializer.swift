import Foundation

nonisolated enum VCardSerializer {
    static func exportVCard(contacts: [Contact]) -> String {
        contacts.map { contact in
            var lines: [String] = [
                "BEGIN:VCARD",
                "VERSION:3.0",
                "FN:\(escape(contact.effectiveName))",
                "N:\(escape(contact.lastName));\(escape(contact.firstName));;;"
            ]
            if !contact.email.isEmpty {
                lines.append("EMAIL;TYPE=INTERNET:\(contact.email)")
            }
            if !contact.company.isEmpty {
                lines.append("ORG:\(escape(contact.company))")
            }
            if !contact.phone.isEmpty {
                lines.append("TEL;TYPE=WORK,VOICE:\(contact.phone)")
            }
            if !contact.notes.isEmpty {
                lines.append("NOTE:\(escape(contact.notes))")
            }
            lines.append("END:VCARD")
            return lines.joined(separator: "\r\n")
        }.joined(separator: "\r\n")
    }

    static func importVCards(from raw: String) -> [Contact] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")

        let blocks = normalized.components(separatedBy: "BEGIN:VCARD")
        var results: [Contact] = []

        for block in blocks {
            guard block.contains("END:VCARD") else { continue }
            var firstName = ""
            var lastName = ""
            var displayName = ""
            var email = ""
            var company = ""
            var phone = ""
            var notes = ""

            for line in block.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let colon = trimmed.firstIndex(of: ":") else { continue }
                let rawKey = String(trimmed[..<colon]).uppercased()
                let baseKey = rawKey.split(separator: ";").first.map(String.init) ?? rawKey
                let value = unescape(String(trimmed[trimmed.index(after: colon)...]))

                switch baseKey {
                case "FN":
                    displayName = value
                case "N":
                    let parts = value.components(separatedBy: ";")
                    lastName = parts.first ?? ""
                    firstName = parts.count > 1 ? parts[1] : ""
                case "EMAIL":
                    if email.isEmpty { email = value }
                case "ORG":
                    company = value.replacingOccurrences(of: ";", with: " ")
                case "TEL":
                    if phone.isEmpty { phone = value }
                case "NOTE":
                    notes = value
                default:
                    break
                }
            }

            guard !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            results.append(Contact(
                firstName: firstName,
                lastName: lastName,
                displayName: displayName,
                email: email,
                company: company,
                phone: phone,
                notes: notes,
                autoCollected: false
            ))
        }
        return results
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
    }

    private static func unescape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }
}
