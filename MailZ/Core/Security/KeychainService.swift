import Foundation
import os
import Security

nonisolated enum KeychainCredentialKind: String, Sendable {
    case incoming
    case smtp
}

nonisolated enum KeychainError: LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return message
            }
            return "Keychain error (\(status))"
        case .encodingFailed:
            return "Failed to encode password for Keychain."
        }
    }
}

nonisolated final class KeychainService: Sendable {
    private let serviceName: String
    private let cache = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
    private let logger = Logger(subsystem: "pl.unoverse.MailZ", category: "Keychain")

    init(serviceName: String = "pl.unoverse.MailZ") {
        self.serviceName = serviceName
    }

    private func accountKey(accountId: UUID, kind: KeychainCredentialKind) -> String {
        "\(accountId.uuidString).\(kind.rawValue)"
    }

    private func baseQuery(accountKey: String, useDataProtection: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: serviceName,
            kSecAttrAccount: accountKey
        ]
        if useDataProtection {
            query[kSecUseDataProtectionKeychain] = kCFBooleanTrue
            query[kSecAttrSynchronizable] = kCFBooleanFalse
        } else {
            // Explicitly target the legacy file-based keychain so queries never fall through to secd.
            query[kSecUseDataProtectionKeychain] = kCFBooleanFalse
        }
        return query
    }

    func savePassword(_ password: String, accountId: UUID, kind: KeychainCredentialKind) throws {
        guard let data = password.data(using: .utf8) else {
            logger.error("Failed to encode password for kind=\(kind.rawValue, privacy: .public)")
            throw KeychainError.encodingFailed
        }
        let key = accountKey(accountId: accountId, kind: kind)

        do {
            try writeItem(data: data, accountKey: key, useDataProtection: true)
            logger.debug("Saved credential kind=\(kind.rawValue, privacy: .public) in dataProtection keychain")
        } catch KeychainError.unexpectedStatus(errSecMissingEntitlement) {
            logger.warning("Data Protection Keychain missing entitlement on save kind=\(kind.rawValue, privacy: .public); falling back to legacy keychain")
            try writeItem(data: data, accountKey: key, useDataProtection: false)
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to save credential kind=\(kind.rawValue, privacy: .public) store=dataProtection status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }

        cache.withLock { $0[key] = password }
    }

    func loadPassword(accountId: UUID, kind: KeychainCredentialKind) throws -> String? {
        let key = accountKey(accountId: accountId, kind: kind)
        if let cached = cache.withLock({ $0[key] }) {
            return cached
        }

        do {
            if let password = try readItem(accountKey: key, useDataProtection: true) {
                cache.withLock { $0[key] = password }
                logger.debug("Loaded credential kind=\(kind.rawValue, privacy: .public) store=dataProtection")
                return password
            }
        } catch KeychainError.unexpectedStatus(errSecMissingEntitlement) {
            logger.warning("Data Protection Keychain missing entitlement on load kind=\(kind.rawValue, privacy: .public); reading legacy keychain")
            do {
                if let legacy = try readItem(accountKey: key, useDataProtection: false) {
                    cache.withLock { $0[key] = legacy }
                    return legacy
                }
                return nil
            } catch let KeychainError.unexpectedStatus(status) {
                logger.error("Failed to read credential kind=\(kind.rawValue, privacy: .public) store=legacy status=\(status)")
                throw KeychainError.unexpectedStatus(status)
            }
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to read credential kind=\(kind.rawValue, privacy: .public) store=dataProtection status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }

        // One-time migration from legacy login keychain into Data Protection Keychain
        do {
            if let legacyPassword = try readItem(accountKey: key, useDataProtection: false) {
                if let data = legacyPassword.data(using: .utf8) {
                    do {
                        try writeItem(data: data, accountKey: key, useDataProtection: true)
                        logger.info("Migrated credential kind=\(kind.rawValue, privacy: .public) from legacy to dataProtection keychain")
                    } catch let KeychainError.unexpectedStatus(status) {
                        logger.warning("Best-effort migration failed kind=\(kind.rawValue, privacy: .public) status=\(status)")
                    } catch {
                        logger.warning("Best-effort migration failed kind=\(kind.rawValue, privacy: .public)")
                    }
                }
                cache.withLock { $0[key] = legacyPassword }
                return legacyPassword
            }
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to read credential kind=\(kind.rawValue, privacy: .public) store=legacy status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }

        return nil
    }

    func deletePassword(accountId: UUID, kind: KeychainCredentialKind) throws {
        let key = accountKey(accountId: accountId, kind: kind)
        _ = cache.withLock { $0.removeValue(forKey: key) }

        do {
            try deleteItem(accountKey: key, useDataProtection: true, ignoreMissingEntitlement: true)
            try deleteItem(accountKey: key, useDataProtection: false, ignoreMissingEntitlement: true)
            logger.debug("Deleted credential kind=\(kind.rawValue, privacy: .public) from keychains")
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to delete credential kind=\(kind.rawValue, privacy: .public) status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }
    }

    func deleteAllCredentials(for accountId: UUID) throws {
        try deletePassword(accountId: accountId, kind: .incoming)
        try deletePassword(accountId: accountId, kind: .smtp)
    }

    private func writeItem(data: Data, accountKey: String, useDataProtection: Bool) throws {
        let query = baseQuery(accountKey: accountKey, useDataProtection: useDataProtection)
        let attributesToUpdate: [CFString: Any] = [
            kSecValueData: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = useDataProtection
            ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            : kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    private func readItem(accountKey: String, useDataProtection: Bool) throws -> String? {
        var query = baseQuery(accountKey: accountKey, useDataProtection: useDataProtection)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            return nil
        }
        return password
    }

    private func deleteItem(
        accountKey: String,
        useDataProtection: Bool,
        ignoreMissingEntitlement: Bool = false
    ) throws {
        let query = baseQuery(accountKey: accountKey, useDataProtection: useDataProtection)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        if ignoreMissingEntitlement && status == errSecMissingEntitlement {
            return
        }
        throw KeychainError.unexpectedStatus(status)
    }
}
