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
        try saveSecret(password, key: accountKey(accountId: accountId, kind: kind))
    }

    func loadPassword(accountId: UUID, kind: KeychainCredentialKind) throws -> String? {
        try loadSecret(key: accountKey(accountId: accountId, kind: kind))
    }

    func deletePassword(accountId: UUID, kind: KeychainCredentialKind) throws {
        try deleteSecret(key: accountKey(accountId: accountId, kind: kind))
    }

    func saveSecret(_ secret: String, key: String) throws {
        guard let data = secret.data(using: .utf8) else {
            logger.error("Failed to encode secret for key=\(key, privacy: .public)")
            throw KeychainError.encodingFailed
        }

        do {
            try writeItem(data: data, accountKey: key, useDataProtection: true)
            logger.debug("Saved secret key=\(key, privacy: .public) in dataProtection keychain")
        } catch KeychainError.unexpectedStatus(errSecMissingEntitlement) {
            logger.warning("Data Protection Keychain missing entitlement on save key=\(key, privacy: .public); falling back to legacy keychain")
            try writeItem(data: data, accountKey: key, useDataProtection: false)
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to save secret key=\(key, privacy: .public) store=dataProtection status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }

        cache.withLock { $0[key] = secret }
    }

    func loadSecret(key: String) throws -> String? {
        if let cached = cache.withLock({ $0[key] }) {
            return cached
        }

        do {
            if let secret = try readItem(accountKey: key, useDataProtection: true) {
                cache.withLock { $0[key] = secret }
                logger.debug("Loaded secret key=\(key, privacy: .public) store=dataProtection")
                return secret
            }
        } catch KeychainError.unexpectedStatus(errSecMissingEntitlement) {
            logger.warning("Data Protection Keychain missing entitlement on load key=\(key, privacy: .public); reading legacy keychain")
            do {
                if let legacy = try readItem(accountKey: key, useDataProtection: false) {
                    cache.withLock { $0[key] = legacy }
                    return legacy
                }
                return nil
            } catch let KeychainError.unexpectedStatus(status) {
                logger.error("Failed to read secret key=\(key, privacy: .public) store=legacy status=\(status)")
                throw KeychainError.unexpectedStatus(status)
            }
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to read secret key=\(key, privacy: .public) store=dataProtection status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }

        // One-time migration from legacy login keychain into Data Protection Keychain
        do {
            if let legacySecret = try readItem(accountKey: key, useDataProtection: false) {
                if let data = legacySecret.data(using: .utf8) {
                    do {
                        try writeItem(data: data, accountKey: key, useDataProtection: true)
                        logger.info("Migrated secret key=\(key, privacy: .public) from legacy to dataProtection keychain")
                    } catch let KeychainError.unexpectedStatus(status) {
                        logger.warning("Best-effort migration failed key=\(key, privacy: .public) status=\(status)")
                    } catch {
                        logger.warning("Best-effort migration failed key=\(key, privacy: .public)")
                    }
                }
                cache.withLock { $0[key] = legacySecret }
                return legacySecret
            }
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to read secret key=\(key, privacy: .public) store=legacy status=\(status)")
            throw KeychainError.unexpectedStatus(status)
        }

        return nil
    }

    func deleteSecret(key: String) throws {
        _ = cache.withLock { $0.removeValue(forKey: key) }

        do {
            try deleteItem(accountKey: key, useDataProtection: true, ignoreMissingEntitlement: true)
            try deleteItem(accountKey: key, useDataProtection: false, ignoreMissingEntitlement: true)
            logger.debug("Deleted secret key=\(key, privacy: .public) from keychains")
        } catch let KeychainError.unexpectedStatus(status) {
            logger.error("Failed to delete secret key=\(key, privacy: .public) status=\(status)")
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
