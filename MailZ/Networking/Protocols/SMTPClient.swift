import CryptoKit
import Foundation

actor SMTPClient {
    private let credentials: MailCredentials
    private var transport: (any MailTransportProtocol)?
    private var ehloFeatures: [String] = []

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

        let greeting = try await readReply()
        guard greeting.code == 220 else {
            throw MailTransportError.protocolError("Unexpected SMTP greeting: \(greeting.message)")
        }

        try await sendEHLO()

        if credentials.tlsMode == .startTLS {
            let startResp = try await sendCommand("STARTTLS")
            guard startResp.code == 220 else {
                throw MailTransportError.tlsUpgradeFailed("SMTP STARTTLS failed: \(startResp.message)")
            }
            try await newTransport.upgradeToTLS()
            try await sendEHLO()
        }
    }

    func authenticate() async throws {
        guard !credentials.username.isEmpty else { return }
        let authLine = ehloFeatures.first(where: { $0.uppercased().hasPrefix("AUTH ") || $0.uppercased().hasPrefix("AUTH=") }) ?? ""
        let upperAuth = authLine.uppercased()

        if upperAuth.contains("PLAIN") {
            let payload = "\0\(credentials.username)\0\(credentials.password)"
            let b64 = Data(payload.utf8).base64EncodedString()
            let resp = try await sendCommand("AUTH PLAIN \(b64)")
            guard resp.code == 235 else {
                throw MailTransportError.protocolError("SMTP AUTH PLAIN failed: \(resp.message)")
            }
            return
        }

        if upperAuth.contains("LOGIN") {
            let initResp = try await sendCommand("AUTH LOGIN")
            guard initResp.code == 334 else {
                throw MailTransportError.protocolError("SMTP AUTH LOGIN failed: \(initResp.message)")
            }
            let userResp = try await sendCommand(Data(credentials.username.utf8).base64EncodedString())
            guard userResp.code == 334 else {
                throw MailTransportError.protocolError("SMTP AUTH LOGIN username rejected: \(userResp.message)")
            }
            let passResp = try await sendCommand(Data(credentials.password.utf8).base64EncodedString())
            guard passResp.code == 235 else {
                throw MailTransportError.protocolError("SMTP AUTH LOGIN password rejected: \(passResp.message)")
            }
            return
        }

        if upperAuth.contains("CRAM-MD5") {
            let initResp = try await sendCommand("AUTH CRAM-MD5")
            guard initResp.code == 334,
                  let challengeData = Data(base64Encoded: initResp.message.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw MailTransportError.protocolError("SMTP AUTH CRAM-MD5 challenge failed: \(initResp.message)")
            }
            let key = SymmetricKey(data: Data(credentials.password.utf8))
            let mac = HMAC<Insecure.MD5>.authenticationCode(for: challengeData, using: key)
            let hex = mac.map { String(format: "%02x", $0) }.joined()
            let responseStr = "\(credentials.username) \(hex)"
            let authResp = try await sendCommand(Data(responseStr.utf8).base64EncodedString())
            guard authResp.code == 235 else {
                throw MailTransportError.protocolError("SMTP AUTH CRAM-MD5 rejected: \(authResp.message)")
            }
            return
        }

        // Default fallback attempt with PLAIN
        let payload = "\0\(credentials.username)\0\(credentials.password)"
        let b64 = Data(payload.utf8).base64EncodedString()
        let resp = try await sendCommand("AUTH PLAIN \(b64)")
        guard resp.code == 235 else {
            throw MailTransportError.protocolError("SMTP authentication failed: \(resp.message)")
        }
    }

    func send(from senderEmail: String, recipients: [String], rawData: Data) async throws {
        guard let transport else { throw MailTransportError.notConnected }
        let mailFromResp = try await sendCommand("MAIL FROM:<\(senderEmail)>")
        guard mailFromResp.code == 250 else {
            throw MailTransportError.protocolError("SMTP MAIL FROM failed: \(mailFromResp.message)")
        }

        for recipient in recipients {
            let rcptResp = try await sendCommand("RCPT TO:<\(recipient)>")
            guard rcptResp.code == 250 || rcptResp.code == 251 else {
                throw MailTransportError.protocolError("SMTP RCPT TO <\(recipient)> failed: \(rcptResp.message)")
            }
        }

        let dataResp = try await sendCommand("DATA")
        guard dataResp.code == 354 else {
            throw MailTransportError.protocolError("SMTP DATA rejected: \(dataResp.message)")
        }

        let stuffed = dotStuffData(rawData)
        try await transport.write(stuffed)
        try await transport.writeLine(".")

        let endResp = try await readReply()
        guard endResp.code == 250 else {
            throw MailTransportError.protocolError("SMTP message delivery failed: \(endResp.message)")
        }
    }

    func testConnection() async throws {
        try await connect()
        try await authenticate()
        await quit()
    }

    func quit() async {
        _ = try? await sendCommand("QUIT")
        await transport?.close()
        transport = nil
    }

    // MARK: - Internal SMTP Helpers

    private struct SMTPReply {
        var code: Int
        var lines: [String]
        var message: String { lines.joined(separator: "\n") }
    }

    private func sendEHLO() async throws {
        let hostname = ProcessInfo.processInfo.hostName
        let cleanHost = hostname.isEmpty ? "mailz.local" : hostname
        let resp = try await sendCommand("EHLO \(cleanHost)")
        guard resp.code == 250 else {
            let helo = try await sendCommand("HELO \(cleanHost)")
            guard helo.code == 250 else {
                throw MailTransportError.protocolError("SMTP EHLO/HELO failed: \(resp.message)")
            }
            ehloFeatures = helo.lines
            return
        }
        ehloFeatures = resp.lines
    }

    private func sendCommand(_ command: String) async throws -> SMTPReply {
        guard let transport else { throw MailTransportError.notConnected }
        try await transport.writeLine(command)
        return try await readReply()
    }

    private func readReply() async throws -> SMTPReply {
        guard let transport else { throw MailTransportError.notConnected }
        var lines: [String] = []
        var code = 0

        while true {
            let line = try await transport.readLine()
            guard line.count >= 3, let parsedCode = Int(line.prefix(3)) else {
                throw MailTransportError.protocolError("Invalid SMTP response: \(line)")
            }
            code = parsedCode
            if line.count > 3 {
                let idx = line.index(line.startIndex, offsetBy: 3)
                let separator = line[idx]
                let text = String(line[line.index(after: idx)...])
                lines.append(text)
                if separator == " " {
                    break
                }
            } else {
                break
            }
        }
        return SMTPReply(code: code, lines: lines)
    }

    private func dotStuffData(_ data: Data) -> Data {
        let rawString = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = rawString.components(separatedBy: "\n")
        let stuffedLines = lines.map { line -> String in
            line.hasPrefix(".") ? "." + line : line
        }
        let joined = stuffedLines.joined(separator: "\r\n")
        let finalStr = joined.hasSuffix("\r\n") ? joined : joined + "\r\n"
        return Data(finalStr.utf8)
    }
}
