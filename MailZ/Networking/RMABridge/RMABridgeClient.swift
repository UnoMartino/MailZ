import Foundation

nonisolated enum RMABridgeError: LocalizedError, Sendable {
    case notConfigured
    case invalidURL(String)
    case httpError(Int, String)
    case decodingError(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "RMA Bridge is disabled or missing API token in Settings."
        case .invalidURL(let url):
            return "Invalid RMA Bridge server URL: \(url)"
        case .httpError(let code, let detail):
            return "RMA Bridge HTTP \(code): \(detail)"
        case .decodingError(let msg):
            return "Failed to parse RMA Bridge response: \(msg)"
        }
    }
}

nonisolated final class RMABridgeClient: Sendable {
    static let tokenKeychainKey = "rma.bridge.api.token"

    private struct ErrorPayload: Decodable {
        var detail: String?
    }

    private let session: URLSession
    private let keychainService: KeychainService

    init(keychainService: KeychainService) {
        self.keychainService = keychainService
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    func loadToken() -> String {
        (try? keychainService.loadSecret(key: Self.tokenKeychainKey)) ?? ""
    }

    func saveToken(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try keychainService.deleteSecret(key: Self.tokenKeychainKey)
        } else {
            try keychainService.saveSecret(trimmed, key: Self.tokenKeychainKey)
        }
    }

    func health(baseURL: String, tokenOverride: String? = nil) async throws -> RMABridgeHealth {
        try await request(
            method: "GET",
            path: "/api/v1/health",
            baseURL: baseURL,
            tokenOverride: tokenOverride
        )
    }

    func listRMA(
        baseURL: String,
        rma: String? = nil,
        sn: String? = nil,
        externalRma: String? = nil,
        client: String? = nil,
        status: String? = nil,
        query: String? = nil,
        limit: Int = 100,
        fresh: Bool = false
    ) async throws -> RMABridgeListResponse {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let rma, !rma.isEmpty { items.append(URLQueryItem(name: "rma", value: rma)) }
        if let sn, !sn.isEmpty { items.append(URLQueryItem(name: "sn", value: sn)) }
        if let externalRma, !externalRma.isEmpty { items.append(URLQueryItem(name: "external_rma", value: externalRma)) }
        if let client, !client.isEmpty { items.append(URLQueryItem(name: "client", value: client)) }
        if let status, !status.isEmpty { items.append(URLQueryItem(name: "status", value: status)) }
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        if fresh { items.append(URLQueryItem(name: "fresh", value: "true")) }

        return try await request(
            method: "GET",
            path: "/api/v1/rma",
            queryItems: items,
            baseURL: baseURL
        )
    }

    func getRMA(baseURL: String, rmaNumber: String, fresh: Bool = false) async throws -> RMABridgeRecord {
        let encoded = encodePathSegment(rmaNumber)
        let items = fresh ? [URLQueryItem(name: "fresh", value: "true")] : []
        return try await request(
            method: "GET",
            path: "/api/v1/rma/\(encoded)",
            queryItems: items,
            baseURL: baseURL
        )
    }

    func createRMA(baseURL: String, payload: RMABridgeCreateRequest) async throws -> RMABridgeCreateResponse {
        try await request(
            method: "POST",
            path: "/api/v1/rma",
            body: payload,
            baseURL: baseURL,
            timeout: 30
        )
    }

    func updateRMA(baseURL: String, rmaNumber: String, patch: RMABridgeUpdateRequest) async throws -> RMABridgeRecord {
        let encoded = encodePathSegment(rmaNumber)
        return try await request(
            method: "PATCH",
            path: "/api/v1/rma/\(encoded)",
            body: patch,
            baseURL: baseURL,
            timeout: 20
        )
    }

    func bulkUpdateRMA(baseURL: String, payload: RMABridgeBulkUpdateRequest) async throws -> RMABridgeBulkUpdateResponse {
        try await request(
            method: "POST",
            path: "/api/v1/rma/bulk-update",
            body: payload,
            baseURL: baseURL,
            timeout: 30
        )
    }

    func receiveRMA(baseURL: String, payload: RMABridgeReceiveRequest) async throws -> RMABridgeRecord {
        try await request(
            method: "POST",
            path: "/api/v1/rma/receive",
            body: payload,
            baseURL: baseURL,
            timeout: 20
        )
    }

    func receiveExternalRMA(baseURL: String, payload: RMABridgeReceiveExternalRequest) async throws -> RMABridgeRecord {
        try await request(
            method: "POST",
            path: "/api/v1/rma/receive-external",
            body: payload,
            baseURL: baseURL,
            timeout: 20
        )
    }

    func closeClient(baseURL: String, payload: RMABridgeCloseClientRequest) async throws -> RMABridgeCloseClientResponse {
        try await request(
            method: "POST",
            path: "/api/v1/rma/close-client",
            body: payload,
            baseURL: baseURL,
            timeout: 30
        )
    }

    func lookupPN(baseURL: String, payload: RMABridgeLookupPnRequest) async throws -> RMABridgeLookupPnResponse {
        try await request(
            method: "POST",
            path: "/api/v1/serials/lookup-pn",
            body: payload,
            baseURL: baseURL,
            timeout: 30
        )
    }

    func syncExchanges(baseURL: String, payload: RMABridgeSyncExchangesRequest) async throws -> RMABridgeSyncExchangesResponse {
        try await request(
            method: "POST",
            path: "/api/v1/serials/sync-exchanges",
            body: payload,
            baseURL: baseURL,
            timeout: 45
        )
    }

    func generateCRS(baseURL: String, payload: RMABridgeGenerateCrsRequest) async throws -> RMABridgeCrsInfo {
        try await request(
            method: "POST",
            path: "/api/v1/crs/generate",
            body: payload,
            baseURL: baseURL,
            timeout: 45
        )
    }

    func latestCRS(baseURL: String) async throws -> RMABridgeCrsInfo {
        try await request(
            method: "GET",
            path: "/api/v1/crs/latest",
            baseURL: baseURL
        )
    }

    func listCRS(baseURL: String, client: String? = nil, limit: Int = 30) async throws -> RMABridgeCrsListResponse {
        var items: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: String(limit))
        ]
        if let client, !client.isEmpty {
            items.append(URLQueryItem(name: "client", value: client))
        }
        return try await request(
            method: "GET",
            path: "/api/v1/crs/list",
            queryItems: items,
            baseURL: baseURL
        )
    }

    func printCRS(baseURL: String, filename: String, printerName: String? = nil, copies: Int = 1) async throws -> RMABridgePrintCrsResponse {
        let encoded = encodePathSegment(filename)
        return try await request(
            method: "POST",
            path: "/api/v1/crs/\(encoded)/print",
            body: RMABridgePrintCrsRequest(printerName: printerName, copies: copies),
            baseURL: baseURL,
            timeout: 45
        )
    }

    func deleteLatestCRS(baseURL: String) async throws -> RMABridgeCrsInfo {
        try await request(
            method: "DELETE",
            path: "/api/v1/crs/latest",
            baseURL: baseURL
        )
    }

    func downloadCRS(baseURL: String, filename: String) async throws -> URL {
        let encoded = encodePathSegment(filename)
        let data = try await rawRequest(
            method: "GET",
            path: "/api/v1/crs/\(encoded)/download",
            baseURL: baseURL,
            timeout: 30
        )
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailZ-CRS-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = (filename as NSString).lastPathComponent
        let dest = dir.appendingPathComponent(safeName, isDirectory: false)
        try data.write(to: dest, options: .atomic)
        return dest
    }

    func getTxtAttachment(baseURL: String, rmaNumber: String) async throws -> RMABridgeTxtAttachment {
        let encoded = encodePathSegment(rmaNumber)
        return try await request(
            method: "GET",
            path: "/api/v1/rma/\(encoded)/txt",
            baseURL: baseURL
        )
    }

    func putTxtAttachment(baseURL: String, rmaNumber: String, payload: RMABridgeTxtUploadRequest) async throws -> RMABridgeTxtAttachment {
        let encoded = encodePathSegment(rmaNumber)
        return try await request(
            method: "POST",
            path: "/api/v1/rma/\(encoded)/txt",
            body: payload,
            baseURL: baseURL,
            timeout: 20
        )
    }

    func deleteTxtAttachment(baseURL: String, rmaNumber: String) async throws {
        let encoded = encodePathSegment(rmaNumber)
        _ = try await rawRequest(
            method: "DELETE",
            path: "/api/v1/rma/\(encoded)/txt",
            baseURL: baseURL
        )
    }

    private func encodePathSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
    }

    private func request<Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        baseURL: String,
        tokenOverride: String? = nil,
        timeout: TimeInterval = 12
    ) async throws -> Response {
        let data = try await rawRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            bodyData: nil,
            baseURL: baseURL,
            tokenOverride: tokenOverride,
            timeout: timeout
        )
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw RMABridgeError.decodingError(error.localizedDescription)
        }
    }

    private func request<Body: Encodable, Response: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Body,
        baseURL: String,
        tokenOverride: String? = nil,
        timeout: TimeInterval = 20
    ) async throws -> Response {
        let bodyData = try JSONEncoder().encode(body)
        let data = try await rawRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            bodyData: bodyData,
            baseURL: baseURL,
            tokenOverride: tokenOverride,
            timeout: timeout
        )
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw RMABridgeError.decodingError(error.localizedDescription)
        }
    }

    private func rawRequest(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        bodyData: Data? = nil,
        baseURL: String,
        tokenOverride: String? = nil,
        timeout: TimeInterval = 12
    ) async throws -> Data {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: trimmedBase + path),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw RMABridgeError.invalidURL(baseURL)
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw RMABridgeError.invalidURL(baseURL)
        }

        let token = (tokenOverride ?? loadToken()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw RMABridgeError.notConfigured
        }

        var urlRequest = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        urlRequest.httpMethod = method
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let bodyData {
            urlRequest.httpBody = bodyData
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw RMABridgeError.httpError(0, "Invalid network response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONDecoder().decode(ErrorPayload.self, from: data).detail)
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw RMABridgeError.httpError(http.statusCode, detail)
        }
        return data
    }
}
