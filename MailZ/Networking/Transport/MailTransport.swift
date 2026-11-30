import Foundation
import Network

nonisolated enum MailTransportError: LocalizedError, Sendable {
    case invalidEndpoint
    case notConnected
    case connectionFailed(String)
    case timeout
    case endOfStream
    case tlsUpgradeFailed(String)
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Invalid server host or port."
        case .notConnected: return "Transport is not connected."
        case .connectionFailed(let msg): return "Connection failed: \(msg)"
        case .timeout: return "Network operation timed out."
        case .endOfStream: return "Connection closed by remote server."
        case .tlsUpgradeFailed(let msg): return "TLS upgrade failed: \(msg)"
        case .protocolError(let msg): return msg
        }
    }
}

nonisolated protocol MailTransportProtocol: AnyObject, Sendable {
    func connect() async throws
    func readLine() async throws -> String
    func readBytes(_ count: Int) async throws -> Data
    func write(_ data: Data) async throws
    func writeLine(_ line: String) async throws
    func upgradeToTLS() async throws
    func close() async
}

nonisolated enum MailTransportFactory {
    static func makeTransport(host: String, port: Int, tlsMode: TLSMode) -> any MailTransportProtocol {
        switch tlsMode {
        case .implicitTLS:
            return NWMailTransport(host: host, port: port, useTLS: true)
        case .none:
            return NWMailTransport(host: host, port: port, useTLS: false)
        case .startTLS:
            return StartTLSMailTransport(host: host, port: port)
        }
    }
}

// MARK: - NWMailTransport (Implicit TLS & Plain TCP)

nonisolated final class NWMailTransport: MailTransportProtocol, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let useTLS: Bool
    private let queue = DispatchQueue(label: "pl.unoverse.MailZ.nwtransport")
    private var connection: NWConnection?
    private var buffer = Data()

    init(host: String, port: Int, useTLS: Bool) {
        self.host = host
        self.port = port
        self.useTLS = useTLS
    }

    func connect() async throws {
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            throw MailTransportError.invalidEndpoint
        }
        let parameters: NWParameters = useTLS ? .tls : .tcp
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        self.connection = conn

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class ResumeGuard: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func resume(_ body: () -> Void) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    body()
                }
            }
            let guardObj = ResumeGuard()

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guardObj.resume { continuation.resume() }
                case .failed(let error):
                    guardObj.resume { continuation.resume(throwing: MailTransportError.connectionFailed(error.localizedDescription)) }
                case .cancelled:
                    guardObj.resume { continuation.resume(throwing: MailTransportError.endOfStream) }
                default:
                    break
                }
            }
            conn.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 20) {
                guardObj.resume {
                    conn.cancel()
                    continuation.resume(throwing: MailTransportError.timeout)
                }
            }
        }
    }

    func readLine() async throws -> String {
        while true {
            if let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newlineIdx]
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                var line = String(decoding: lineData, as: UTF8.self)
                if line.hasSuffix("\r") {
                    line.removeLast()
                }
                return line
            }
            let chunk = try await receiveChunk()
            buffer.append(chunk)
        }
    }

    func readBytes(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        while buffer.count < count {
            let chunk = try await receiveChunk()
            buffer.append(chunk)
        }
        let result = Data(buffer.prefix(count))
        buffer.removeFirst(count)
        return result
    }

    func write(_ data: Data) async throws {
        guard let connection else { throw MailTransportError.notConnected }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: MailTransportError.connectionFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func writeLine(_ line: String) async throws {
        try await write(Data((line + "\r\n").utf8))
    }

    func upgradeToTLS() async throws {
        throw MailTransportError.tlsUpgradeFailed("NWMailTransport does not support mid-stream STARTTLS; use StartTLSMailTransport.")
    }

    func close() async {
        connection?.cancel()
        connection = nil
        buffer.removeAll()
    }

    private func receiveChunk() async throws -> Data {
        guard let connection else { throw MailTransportError.notConnected }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: MailTransportError.connectionFailed(error.localizedDescription))
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: MailTransportError.endOfStream)
                } else {
                    continuation.resume(throwing: MailTransportError.endOfStream)
                }
            }
        }
    }
}

// MARK: - StartTLSMailTransport (Mid-stream STARTTLS / STLS)

nonisolated final class StartTLSMailTransport: MailTransportProtocol, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let ioQueue = DispatchQueue(label: "pl.unoverse.MailZ.starttls.io")
    private var inputStream: InputStream?
    private var outputStream: OutputStream?
    private var buffer = Data()

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    func connect() async throws {
        guard !host.isEmpty, port > 0 && port <= 65535 else {
            throw MailTransportError.invalidEndpoint
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                var readStream: Unmanaged<CFReadStream>?
                var writeStream: Unmanaged<CFWriteStream>?
                CFStreamCreatePairWithSocketToHost(
                    kCFAllocatorDefault,
                    self.host as CFString,
                    UInt32(self.port),
                    &readStream,
                    &writeStream
                )
                guard let inStream = readStream?.takeRetainedValue() as InputStream?,
                      let outStream = writeStream?.takeRetainedValue() as OutputStream? else {
                    continuation.resume(throwing: MailTransportError.connectionFailed("Failed to allocate socket streams."))
                    return
                }
                inStream.open()
                outStream.open()

                let deadline = Date().addingTimeInterval(20)
                while Date() < deadline {
                    let inStatus = inStream.streamStatus
                    let outStatus = outStream.streamStatus
                    if inStatus == .error || outStatus == .error {
                        let msg = inStream.streamError?.localizedDescription
                            ?? outStream.streamError?.localizedDescription
                            ?? "Stream open error"
                        inStream.close()
                        outStream.close()
                        continuation.resume(throwing: MailTransportError.connectionFailed(msg))
                        return
                    }
                    if inStatus == .open && outStatus == .open {
                        self.inputStream = inStream
                        self.outputStream = outStream
                        continuation.resume()
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.02)
                }
                inStream.close()
                outStream.close()
                continuation.resume(throwing: MailTransportError.timeout)
            }
        }
    }

    func upgradeToTLS() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                guard let inputStream = self.inputStream, let outputStream = self.outputStream else {
                    continuation.resume(throwing: MailTransportError.notConnected)
                    return
                }
                let okIn = inputStream.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
                let okOut = outputStream.setProperty(StreamSocketSecurityLevel.negotiatedSSL, forKey: .socketSecurityLevelKey)
                if okIn && okOut {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: MailTransportError.tlsUpgradeFailed("Could not negotiate SSL/TLS on stream."))
                }
            }
        }
    }

    func readLine() async throws -> String {
        while true {
            if let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[buffer.startIndex..<newlineIdx]
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                var line = String(decoding: lineData, as: UTF8.self)
                if line.hasSuffix("\r") {
                    line.removeLast()
                }
                return line
            }
            let chunk = try await readAvailableChunk()
            buffer.append(chunk)
        }
    }

    func readBytes(_ count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        while buffer.count < count {
            let chunk = try await readAvailableChunk()
            buffer.append(chunk)
        }
        let result = Data(buffer.prefix(count))
        buffer.removeFirst(count)
        return result
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ioQueue.async {
                guard let outputStream = self.outputStream else {
                    continuation.resume(throwing: MailTransportError.notConnected)
                    return
                }
                let bytes = [UInt8](data)
                var totalWritten = 0
                let deadline = Date().addingTimeInterval(30)

                while totalWritten < bytes.count {
                    if Date() > deadline {
                        continuation.resume(throwing: MailTransportError.timeout)
                        return
                    }
                    if outputStream.hasSpaceAvailable {
                        let written = bytes.withUnsafeBytes { rawBuffer -> Int in
                            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                            return outputStream.write(base.advanced(by: totalWritten), maxLength: bytes.count - totalWritten)
                        }
                        if written < 0 {
                            let msg = outputStream.streamError?.localizedDescription ?? "Stream write failed"
                            continuation.resume(throwing: MailTransportError.connectionFailed(msg))
                            return
                        }
                        totalWritten += written
                    } else {
                        if outputStream.streamStatus == .error || outputStream.streamStatus == .closed {
                            continuation.resume(throwing: MailTransportError.endOfStream)
                            return
                        }
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                }
                continuation.resume()
            }
        }
    }

    func writeLine(_ line: String) async throws {
        try await write(Data((line + "\r\n").utf8))
    }

    func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ioQueue.async {
                self.inputStream?.close()
                self.outputStream?.close()
                self.inputStream = nil
                self.outputStream = nil
                self.buffer.removeAll()
                continuation.resume()
            }
        }
    }

    private func readAvailableChunk() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            ioQueue.async {
                guard let inputStream = self.inputStream else {
                    continuation.resume(throwing: MailTransportError.notConnected)
                    return
                }
                var temp = [UInt8](repeating: 0, count: 16384)
                let deadline = Date().addingTimeInterval(30)
                while Date() < deadline {
                    if inputStream.hasBytesAvailable {
                        let readCount = inputStream.read(&temp, maxLength: temp.count)
                        if readCount > 0 {
                            continuation.resume(returning: Data(temp[0..<readCount]))
                            return
                        } else if readCount == 0 {
                            continuation.resume(throwing: MailTransportError.endOfStream)
                            return
                        } else {
                            let msg = inputStream.streamError?.localizedDescription ?? "Stream read failed"
                            continuation.resume(throwing: MailTransportError.connectionFailed(msg))
                            return
                        }
                    }
                    let status = inputStream.streamStatus
                    if status == .atEnd || status == .closed {
                        continuation.resume(throwing: MailTransportError.endOfStream)
                        return
                    }
                    if status == .error {
                        let msg = inputStream.streamError?.localizedDescription ?? "Stream error"
                        continuation.resume(throwing: MailTransportError.connectionFailed(msg))
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                continuation.resume(throwing: MailTransportError.timeout)
            }
        }
    }
}
