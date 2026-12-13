import Foundation
import Security

/// Account-namespaced Keychain storage for Immich access tokens and API keys.
/// Uses the configured App Group (`LightwellAppGroup`) as the shared Keychain access group
/// so extensions (e.g. Share Extension) can authenticate using the active account's credentials,
/// while transparently migrating legacy ungrouped items saved by earlier builds.
public struct KeychainStore: Sendable {
    private let service: String
    private let accessGroup: String?

    public init(
        service: String = "app.lightwell.credentials",
        accessGroup: String? = WidgetSnapshotStore.configuredAppGroupIdentifier
    ) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func saveSecret(_ secret: String, for accountID: UUID) throws {
        let data = Data(secret.utf8)
        let key = accountID.uuidString

        if let accessGroup {
            deleteItem(accountKey: key, accessGroup: accessGroup)
            let sharedStatus = addItem(data: data, accountKey: key, accessGroup: accessGroup)
            if sharedStatus == errSecSuccess {
                return
            }
            // Fall back to default access group if the App Group entitlement is unavailable
            // (for example, in unit tests or ad-hoc unsigned runs).
            if sharedStatus != errSecMissingEntitlement {
                throw KeychainError.unhandledError(status: sharedStatus)
            }
        }

        deleteItem(accountKey: key, accessGroup: nil)
        let fallbackStatus = addItem(data: data, accountKey: key, accessGroup: nil)
        guard fallbackStatus == errSecSuccess else {
            throw KeychainError.unhandledError(status: fallbackStatus)
        }
    }

    public func readSecret(for accountID: UUID) -> String? {
        let key = accountID.uuidString
        if let accessGroup, let shared = copyItem(accountKey: key, accessGroup: accessGroup) {
            return shared
        }
        return copyItem(accountKey: key, accessGroup: nil)
    }

    /// Copies an existing legacy (ungrouped) Keychain item into the shared App Group access group
    /// so extensions immediately gain access without requiring the user to sign in again.
    /// Note: Never call `SecItemDelete` without `kSecAttrAccessGroup` after adding, because omitting
    /// `kSecAttrAccessGroup` in `SecItemDelete` wildcard-deletes matching items across all groups.
    public func migrateSecretToSharedGroupIfNeeded(for accountID: UUID) {
        guard let accessGroup else { return }
        let key = accountID.uuidString
        if copyItem(accountKey: key, accessGroup: accessGroup) != nil {
            return
        }
        guard let legacySecret = copyItem(accountKey: key, accessGroup: nil) else {
            return
        }
        _ = addItem(data: Data(legacySecret.utf8), accountKey: key, accessGroup: accessGroup)
    }

    public func deleteSecret(for accountID: UUID) {
        let key = accountID.uuidString
        if let accessGroup {
            deleteItem(accountKey: key, accessGroup: accessGroup)
        }
        deleteItem(accountKey: key, accessGroup: nil)
    }

    // MARK: - Private Keychain Helpers

    private func addItem(data: Data, accountKey: String, accessGroup: String?) -> OSStatus {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return SecItemAdd(query as CFDictionary, nil)
    }

    private func copyItem(accountKey: String, accessGroup: String?) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deleteItem(accountKey: String, accessGroup: String?) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        SecItemDelete(query as CFDictionary)
    }
}

public enum KeychainError: Error, LocalizedError, Sendable {
    case unhandledError(status: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unhandledError(let status):
            return "Keychain operation failed (status \(status))."
        }
    }
}
