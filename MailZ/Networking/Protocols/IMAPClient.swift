import Foundation

nonisolated struct IMAPFolderInfo: Sendable {
    var name: String
    var remotePath: String
    var role: FolderRole
    var attributes: [String]
    var hasExplicitRoleAttribute: Bool = false
}

nonisolated struct IMAPMailboxState: Sendable {
    var uidValidity: Int64
    var uidNext: Int64
    var exists: Int
}

nonisolated struct IMAPFetchedMessage: Sendable {
    var uid: Int64
    var flags: Set<String>
    var rawData: Data
}

actor IMAPClient {
    private let credentials: MailCredentials
    private var transport: (any MailTransportProtocol)?
    private var tagCounter: Int = 0
    private var capabilities: Set<String> = []

    init(credentials: MailCredentials) {
        self.credentials = credentials
    }

    func connect() async throws {
        let newTransport = MailTransportFactory.makeTransport(
            host: credentials.host,
            port: credentials.port,
            tlsMode: credentials.tlsMode
        )
        try await newTransport.connect()
        self.transport = newTransport

        let greeting = try await newTransport.readLine()
        guard greeting.hasPrefix("* OK") || greeting.hasPrefix("* PREAUTH") else {
            throw MailTransportError.protocolError("Unexpected IMAP greeting: \(greeting)")
        }

        try await refreshCapabilities()
        if credentials.tlsMode == .startTLS {
            try await startTLS()
            try await refreshCapabilities()
        }
    }

    func login() async throws {
        if capabilities.contains("AUTH=PLAIN") {
            let authPayload = "\0\(credentials.username)\0\(credentials.password)"
            let encoded = Data(authPayload.utf8).base64EncodedString()
            do {
                _ = try await sendCommand("AUTHENTICATE PLAIN \(encoded)")
                return
            } catch {
                // Fallback to LOGIN
            }
        }
        let userQuoted = quoteIMAPString(credentials.username)
        let passQuoted = quoteIMAPString(credentials.password)
        _ = try await sendCommand("LOGIN \(userQuoted) \(passQuoted)")
        try? await refreshCapabilities()
    }

    func testConnection() async throws {
        try await connect()
        try await login()
        _ = try await listFolders()
        await logout()
    }

    func listFolders() async throws -> [IMAPFolderInfo] {
        let resp = try await sendCommand("LIST \"\" \"*\"")
        var results: [IMAPFolderInfo] = []
        for line in resp.untaggedLines {
            guard line.uppercased().hasPrefix("* LIST ") else { continue }
            if let parsed = parseListLine(line) {
                results.append(parsed)
            }
        }
        if !results.contains(where: { $0.role == .inbox }) {
            results.insert(IMAPFolderInfo(name: FolderRole.inbox.localizedName, remotePath: "INBOX", role: .inbox, attributes: []), at: 0)
        }
        return results
    }

    func select(mailbox: String) async throws -> IMAPMailboxState {
        let resp = try await sendCommand("SELECT \(quoteIMAPString(mailbox))")
        var uidValidity: Int64 = 1
        var uidNext: Int64 = 1
        var exists: Int = 0

        for line in resp.untaggedLines {
            let upper = line.uppercased()
            if upper.hasPrefix("* ") && upper.contains(" EXISTS") {
                let parts = line.split(separator: " ")
                if parts.count >= 2, let val = Int(parts[1]) {
                    exists = val
                }
            }
            if let range = upper.range(of: "UIDVALIDITY ") {
                let tail = upper[range.upperBound...].split(whereSeparator: { !$0.isNumber }).first
                if let tail, let val = Int64(tail) {
                    uidValidity = val
                }
            }
            if let range = upper.range(of: "UIDNEXT ") {
                let tail = upper[range.upperBound...].split(whereSeparator: { !$0.isNumber }).first
                if let tail, let val = Int64(tail) {
                    uidNext = val
                }
            }
        }
        return IMAPMailboxState(uidValidity: uidValidity, uidNext: uidNext, exists: exists)
    }

    func uidSearch(minUID: Int64? = nil, maxUID: Int64? = nil) async throws -> [Int64] {
        let cmd: String
        if let minUID, minUID > 0, let maxUID, maxUID >= minUID {
            cmd = "UID SEARCH UID \(minUID):\(maxUID)"
        } else if let minUID, minUID > 0 {
            cmd = "UID SEARCH UID \(minUID):*"
        } else if let maxUID, maxUID > 0 {
            cmd = "UID SEARCH UID 1:\(maxUID)"
        } else {
            cmd = "UID SEARCH ALL"
        }
        let resp = try await sendCommand(cmd)
        var uids: [Int64] = []
        for line in resp.untaggedLines {
            if line.uppercased().hasPrefix("* SEARCH") {
                let tokens = line.dropFirst("* SEARCH".count).split(whereSeparator: { $0.isWhitespace })
                for token in tokens {
                    if let uid = Int64(token) {
                        if let minUID, uid < minUID { continue }
                        if let maxUID, uid > maxUID { continue }
                        uids.append(uid)
                    }
                }
            }
        }
        return uids.sorted()
    }

    func uidFetchRawMessage(uid: Int64) async throws -> IMAPFetchedMessage {
        let resp = try await sendCommand("UID FETCH \(uid) (FLAGS BODY.PEEK[])")
        var flags: Set<String> = []
        for line in resp.untaggedLines {
            if let fRange = line.range(of: "FLAGS (", options: .caseInsensitive),
               let close = line[fRange.upperBound...].firstIndex(of: ")") {
                let rawFlags = line[fRange.upperBound..<close]
                for f in rawFlags.split(whereSeparator: { $0.isWhitespace }) {
                    flags.insert(String(f))
                }
            }
        }
        let rawData = resp.literals.first ?? Data()
        return IMAPFetchedMessage(uid: uid, flags: flags, rawData: rawData)
    }

    func uidFetchBodyPart(uid: Int64, partSpecifier: String) async throws -> Data {
        let resp = try await sendCommand("UID FETCH \(uid) (BODY.PEEK[\(partSpecifier)])")
        return resp.literals.first ?? Data()
    }

    func uidStoreSeen(uid: Int64, isRead: Bool) async throws {
        let op = isRead ? "+FLAGS.SILENT" : "-FLAGS.SILENT"
        _ = try await sendCommand("UID STORE \(uid) \(op) (\\Seen)")
    }

    func storeAllSeen() async throws {
        _ = try await sendCommand("STORE 1:* +FLAGS.SILENT (\\Seen)")
    }

    func uidStoreFlagged(uid: Int64, isFlagged: Bool) async throws {
        let op = isFlagged ? "+FLAGS.SILENT" : "-FLAGS.SILENT"
        _ = try await sendCommand("UID STORE \(uid) \(op) (\\Flagged)")
    }

    func append(mailbox: String, rawData: Data, flags: [String] = ["\\Seen"]) async throws {
        guard let transport else { throw MailTransportError.notConnected }
        let tag = nextTag()
        let flagsStr = flags.joined(separator: " ")
        let header = "\(tag) APPEND \(quoteIMAPString(mailbox)) (\(flagsStr)) {\(rawData.count)}"
        try await transport.writeLine(header)

        let cont = try await transport.readLine()
        guard cont.hasPrefix("+") else {
            throw MailTransportError.protocolError("IMAP APPEND continuation failed: \(cont)")
        }
        try await transport.write(rawData)
        try await transport.writeLine("")
        _ = try await readTaggedResponse(tag: tag)
    }

    func idle(timeoutSeconds: TimeInterval = 180) async throws -> Bool {
        guard capabilities.contains("IDLE"), let transport else {
            return false
        }
        let tag = nextTag()
        try await transport.writeLine("\(tag) IDLE")
        let cont = try await transport.readLine()
        guard cont.hasPrefix("+") else {
            return false
        }

        let gotUpdate = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                while !Task.isCancelled {
                    let line = try await transport.readLine()
                    let upper = line.uppercased()
                    if upper.contains(" EXISTS") || upper.contains(" RECENT") || upper.contains(" EXPUNGE") {
                        return true
                    }
                    if line.hasPrefix("\(tag) ") {
                        return false
                    }
                }
                return false
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                return false
            }
            let first = try await group.next() ?? false
            group.cancelAll()
            return first
        }

        try? await transport.writeLine("DONE")
        _ = try? await readTaggedResponse(tag: tag)
        return gotUpdate
    }

    func logout() async {
        _ = try? await sendCommand("LOGOUT")
        await transport?.close()
        transport = nil
    }

    // MARK: - Internal IMAP Protocol Helpers

    private struct IMAPCommandResponse {
        var untaggedLines: [String]
        var literals: [Data]
        var taggedLine: String
    }

    private func startTLS() async throws {
        guard let transport else { throw MailTransportError.notConnected }
        _ = try await sendCommand("STARTTLS")
        try await transport.upgradeToTLS()
    }

    private func refreshCapabilities() async throws {
        let resp = try await sendCommand("CAPABILITY")
        var caps = Set<String>()
        for line in resp.untaggedLines where line.uppercased().hasPrefix("* CAPABILITY") {
            for token in line.dropFirst("* CAPABILITY".count).split(whereSeparator: { $0.isWhitespace }) {
                caps.insert(String(token).uppercased())
            }
        }
        capabilities = caps
    }

    private func nextTag() -> String {
        tagCounter += 1
        return String(format: "A%04d", tagCounter)
    }

    private func sendCommand(_ command: String) async throws -> IMAPCommandResponse {
        guard let transport else { throw MailTransportError.notConnected }
        let tag = nextTag()
        try await transport.writeLine("\(tag) \(command)")
        return try await readTaggedResponse(tag: tag)
    }

    private func readTaggedResponse(tag: String) async throws -> IMAPCommandResponse {
        guard let transport else { throw MailTransportError.notConnected }
        var untagged: [String] = []
        var literals: [Data] = []

        while true {
            let line = try await transport.readLine()
            if line.hasPrefix("\(tag) ") {
                let remainder = line.dropFirst(tag.count + 1).uppercased()
                if remainder.hasPrefix("OK") {
                    return IMAPCommandResponse(untaggedLines: untagged, literals: literals, taggedLine: line)
                }
                throw MailTransportError.protocolError("IMAP error: \(line)")
            }

            if let literalLen = trailingLiteralLength(in: line) {
                untagged.append(line)
                let literalData = try await transport.readBytes(literalLen)
                literals.append(literalData)
                // Consume trailing line after literal until closing parenthesis or end of untagged response
                let trailing = try await transport.readLine()
                if !trailing.isEmpty {
                    untagged.append(trailing)
                }
            } else {
                untagged.append(line)
            }
        }
    }

    private func trailingLiteralLength(in line: String) -> Int? {
        guard line.hasSuffix("}"), let openBrace = line.lastIndex(of: "{") else { return nil }
        let inner = line[line.index(after: openBrace)..<line.index(before: line.endIndex)]
        let digits = inner.hasSuffix("+") ? String(inner.dropLast()) : String(inner)
        return Int(digits)
    }

    private func quoteIMAPString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func parseListLine(_ line: String) -> IMAPFolderInfo? {
        guard let attrStart = line.firstIndex(of: "("),
              let attrEnd = line[attrStart...].firstIndex(of: ")") else {
            return nil
        }
        let attrText = String(line[line.index(after: attrStart)..<attrEnd])
        let attrs = attrText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if attrs.contains(where: { $0.caseInsensitiveCompare("\\Noselect") == .orderedSame }) {
            return nil
        }

        let afterAttrs = String(line[line.index(after: attrEnd)...]).trimmingCharacters(in: .whitespaces)
        guard !afterAttrs.isEmpty else { return nil }

        let delimiter: String?
        let mailboxTokenRaw: String

        if afterAttrs.hasPrefix("\"") {
            let contentStart = afterAttrs.index(after: afterAttrs.startIndex)
            var cursor = contentStart
            var delimiterChars = ""
            var closed = false
            while cursor < afterAttrs.endIndex {
                let ch = afterAttrs[cursor]
                if ch == "\\", afterAttrs.index(after: cursor) < afterAttrs.endIndex {
                    let nextIdx = afterAttrs.index(after: cursor)
                    delimiterChars.append(afterAttrs[nextIdx])
                    cursor = afterAttrs.index(after: nextIdx)
                } else if ch == "\"" {
                    closed = true
                    cursor = afterAttrs.index(after: cursor)
                    break
                } else {
                    delimiterChars.append(ch)
                    cursor = afterAttrs.index(after: cursor)
                }
            }
            guard closed else { return nil }
            delimiter = delimiterChars.isEmpty ? nil : delimiterChars
            mailboxTokenRaw = String(afterAttrs[cursor...]).trimmingCharacters(in: .whitespaces)
        } else {
            guard let spaceIdx = afterAttrs.firstIndex(where: { $0.isWhitespace }) else { return nil }
            let delimToken = String(afterAttrs[..<spaceIdx])
            delimiter = delimToken.caseInsensitiveCompare("NIL") == .orderedSame ? nil : delimToken
            mailboxTokenRaw = String(afterAttrs[spaceIdx...]).trimmingCharacters(in: .whitespaces)
        }

        var mailboxRaw = mailboxTokenRaw
        if mailboxRaw.hasPrefix("\""), mailboxRaw.hasSuffix("\""), mailboxRaw.count >= 2 {
            mailboxRaw = String(mailboxRaw.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        guard !mailboxRaw.isEmpty else { return nil }

        let decodedName = Self.cleanFolderDisplayName(remotePath: mailboxRaw, delimiter: delimiter)
        let (role, hasExplicitAttr) = inferFolderRole(
            decodedName: decodedName,
            remotePath: mailboxRaw,
            delimiter: delimiter,
            attributes: attrs
        )

        return IMAPFolderInfo(
            name: decodedName,
            remotePath: mailboxRaw,
            role: role,
            attributes: attrs,
            hasExplicitRoleAttribute: hasExplicitAttr
        )
    }

    nonisolated static func decodeModifiedUTF7(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var output = ""
        var idx = input.startIndex
        while idx < input.endIndex {
            let ch = input[idx]
            if ch == "&" {
                let nextIdx = input.index(after: idx)
                if let dashIdx = input[nextIdx...].firstIndex(of: "-") {
                    if dashIdx == nextIdx {
                        output.append("&")
                    } else {
                        let rawSlice = String(input[nextIdx..<dashIdx])
                        var b64 = rawSlice.replacingOccurrences(of: ",", with: "/")
                        let rem = b64.count % 4
                        if rem != 0 {
                            b64 += String(repeating: "=", count: 4 - rem)
                        }
                        if let data = Data(base64Encoded: b64),
                           let decoded = String(data: data, encoding: .utf16BigEndian) {
                            output.append(decoded)
                        } else {
                            output.append(String(input[idx...dashIdx]))
                        }
                    }
                    idx = input.index(after: dashIdx)
                    continue
                }
            }
            output.append(ch)
            idx = input.index(after: idx)
        }
        return output
    }

    nonisolated static func cleanFolderDisplayName(remotePath: String, delimiter: String? = nil) -> String {
        let decoded = decodeModifiedUTF7(remotePath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return remotePath }
        if decoded.caseInsensitiveCompare("INBOX") == .orderedSame {
            return FolderRole.inbox.localizedName
        }

        let effectiveDelimiter: String?
        if let delimiter, !delimiter.isEmpty {
            effectiveDelimiter = delimiter
        } else if decoded.lowercased().hasPrefix("inbox.") {
            effectiveDelimiter = "."
        } else if decoded.lowercased().hasPrefix("inbox/") {
            effectiveDelimiter = "/"
        } else {
            effectiveDelimiter = nil
        }

        var working = decoded
        if let sep = effectiveDelimiter {
            let prefix = "inbox" + sep.lowercased()
            if working.lowercased().hasPrefix(prefix) {
                working = String(working.dropFirst(prefix.count))
            }
            if sep != "/" {
                let parts = working.components(separatedBy: sep).filter { !$0.isEmpty }
                if !parts.isEmpty {
                    working = parts.joined(separator: " / ")
                }
            } else {
                let parts = working.components(separatedBy: "/").filter { !$0.isEmpty }
                if !parts.isEmpty {
                    working = parts.joined(separator: " / ")
                }
            }
        }
        return working.isEmpty ? decoded : working
    }

    private func inferFolderRole(
        decodedName: String,
        remotePath: String,
        delimiter: String?,
        attributes: [String]
    ) -> (role: FolderRole, hasExplicitAttribute: Bool) {
        let lowerAttrs = Set(attributes.map { $0.lowercased() })
        if lowerAttrs.contains("\\sent") { return (.sent, true) }
        if lowerAttrs.contains("\\drafts") { return (.drafts, true) }
        if lowerAttrs.contains("\\trash") { return (.trash, true) }
        if lowerAttrs.contains("\\junk") || lowerAttrs.contains("\\spam") { return (.spam, true) }
        if lowerAttrs.contains("\\archive") || lowerAttrs.contains("\\all") { return (.archive, true) }

        let lowerPath = Self.decodeModifiedUTF7(remotePath).lowercased()
        if lowerPath == "inbox" { return (.inbox, false) }

        let leaf = decodedName
            .components(separatedBy: " / ")
            .last?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? decodedName.lowercased()

        if ["sent", "sent items", "sent messages", "wysłane", "wyslane", "elementy wysłane", "elementy wyslane"].contains(leaf) {
            return (.sent, false)
        }
        if ["drafts", "draft", "szkice", "robocze", "wersje robocze"].contains(leaf) {
            return (.drafts, false)
        }
        if ["trash", "deleted", "deleted items", "deleted messages", "kosz", "elementy usunięte", "elementy usuniete", "bin"].contains(leaf) {
            return (.trash, false)
        }
        if ["junk", "junk e-mail", "junk email", "spam", "niechciana poczta", "wiadomości-śmieci", "wiadomosci-smieci"].contains(leaf) {
            return (.spam, false)
        }
        if ["archive", "archives", "archiwum"].contains(leaf) {
            return (.archive, false)
        }
        return (.custom, false)
    }
}
