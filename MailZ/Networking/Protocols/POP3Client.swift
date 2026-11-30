import CryptoKit
import Foundation

nonisolated struct POP3MessageEntry: Sendable {
    var number: Int
    var uidl: String
}

actor POP3Client {
    private let credentials: MailCredentials
    private var transport: (any MailTransportProtocol)?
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
        guard greeting.hasPrefix("+OK") else {
            throw MailTransportError.protocolError("Unexpected POP3 greeting: \(greeting)")
        }

        try? await refreshCapabilities()
        if credentials.tlsMode == .startTLS {
            try await stls()
            try? await refreshCapabilities()
        }
    }

    func authenticate() async throws {
        let userResp = try await sendSingleLineCommand("USER \(credentials.username)")
        guard userResp.hasPrefix("+OK") else {
            throw MailTransportError.protocolError("POP3 USER failed: \(userResp)")
        }
        let passResp = try await sendSingleLineCommand("PASS \(credentials.password)")
        guard passResp.hasPrefix("+OK") else {
            throw MailTransportError.protocolError("POP3 authentication failed: \(passResp)")
        }
    }

    func testConnection() async throws {
        try await connect()
        try await authenticate()
        _ = try await stat()
        await quit()
    }

    func stat() async throws -> (count: Int, totalBytes: Int64) {
        let resp = try await sendSingleLineCommand("STAT")
        guard resp.hasPrefix("+OK") else {
            throw MailTransportError.protocolError("POP3 STAT failed: \(resp)")
        }
        let parts = resp.split(whereSeparator: { $0.isWhitespace })
        let count = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        let size = parts.count >= 3 ? (Int64(parts[2]) ?? 0) : 0
        return (count, size)
    }

    func uidl() async throws -> [POP3MessageEntry] {
        do {
            let lines = try await sendMultiLineCommand("UIDL")
            var entries: [POP3MessageEntry] = []
            for line in lines {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let number = Int(parts[0]) {
                    entries.append(POP3MessageEntry(number: number, uidl: String(parts[1])))
                }
            }
            return entries
        } catch {
            // Fallback for servers without UIDL: LIST + TOP headers hash
            let listLines = try await sendMultiLineCommand("LIST")
            var entries: [POP3MessageEntry] = []
            for line in listLines {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                guard let number = parts.first.flatMap({ Int($0) }) else { continue }
                let topLines = (try? await sendMultiLineCommand("TOP \(number) 0")) ?? []
                let joined = topLines.joined(separator: "\n")
                let digest = SHA256.hash(data: Data(joined.utf8))
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                entries.append(POP3MessageEntry(number: number, uidl: "top-\(hex.prefix(24))"))
            }
            return entries
        }
    }

    func retr(number: Int) async throws -> Data {
        let lines = try await sendMultiLineCommand("RETR \(number)")
        let joined = lines.joined(separator: "\r\n") + "\r\n"
        return Data(joined.utf8)
    }

    func dele(number: Int) async throws {
        let resp = try await sendSingleLineCommand("DELE \(number)")
        guard resp.hasPrefix("+OK") else {
            throw MailTransportError.protocolError("POP3 DELE failed: \(resp)")
        }
    }

    func quit() async {
        _ = try? await sendSingleLineCommand("QUIT")
        await transport?.close()
        transport = nil
    }

    // MARK: - Internal POP3 Helpers

    private func stls() async throws {
        guard let transport else { throw MailTransportError.notConnected }
        let resp = try await sendSingleLineCommand("STLS")
        guard resp.hasPrefix("+OK") else {
            throw MailTransportError.tlsUpgradeFailed("POP3 STLS rejected: \(resp)")
        }
        try await transport.upgradeToTLS()
    }

    private func refreshCapabilities() async throws {
        let lines = try await sendMultiLineCommand("CAPA")
        capabilities = Set(lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() })
    }

    private func sendSingleLineCommand(_ command: String) async throws -> String {
        guard let transport else { throw MailTransportError.notConnected }
        try await transport.writeLine(command)
        return try await transport.readLine()
    }

    private func sendMultiLineCommand(_ command: String) async throws -> [String] {
        guard let transport else { throw MailTransportError.notConnected }
        try await transport.writeLine(command)
        let first = try await transport.readLine()
        guard first.hasPrefix("+OK") else {
            throw MailTransportError.protocolError("POP3 error for '\(command)': \(first)")
        }

        var lines: [String] = []
        while true {
            let line = try await transport.readLine()
            if line == "." {
                break
            }
            if line.hasPrefix("..") {
                lines.append(String(line.dropFirst()))
            } else {
                lines.append(line)
            }
        }
        return lines
    }
}
