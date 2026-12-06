import Foundation
import LightwellCore
import Observation

/// Manages connected Immich server accounts, active account switching, and credential retrieval.
@MainActor
@Observable
public final class AccountStore {
    public private(set) var accounts: [ServerAccount] = []
    public private(set) var activeAccountID: UUID?

    private let defaults: UserDefaults
    private let keychain: KeychainStore
    private let accountsKey = "lightwell.accounts.v1"
    private let activeAccountKey = "lightwell.activeAccountID.v1"

    public init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore()
    ) {
        self.defaults = defaults
        self.keychain = keychain
        loadFromDisk()
    }

    public var activeAccount: ServerAccount? {
        guard let activeAccountID else { return accounts.first }
        return accounts.first(where: { $0.id == activeAccountID }) ?? accounts.first
    }

    public func activeClient() -> ImmichClient? {
        guard let account = activeAccount else { return nil }
        return client(for: account)
    }

    public func client(for account: ServerAccount) -> ImmichClient? {
        guard let secret = keychain.readSecret(for: account.id) else { return nil }
        let creds = ImmichCredentials(method: account.authMethod, secret: secret)
        return ImmichClient(baseURL: account.activeServerURL, credentials: creds)
    }

    public func addAccount(_ account: ServerAccount, secret: String, makeActive: Bool = true) throws {
        try keychain.saveSecret(secret, for: account.id)
        if let idx = accounts.firstIndex(where: {
            $0.serverURL == account.serverURL && $0.userID == account.userID
        }) {
            let oldID = accounts[idx].id
            if oldID != account.id {
                keychain.deleteSecret(for: oldID)
            }
            accounts[idx] = account
        } else {
            accounts.append(account)
        }
        if makeActive || activeAccountID == nil {
            activeAccountID = account.id
        }
        persist()
    }

    public func updateAccount(_ account: ServerAccount) {
        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx] = account
        persist()
    }

    public func setActiveAccount(_ accountID: UUID) {
        guard accounts.contains(where: { $0.id == accountID }) else { return }
        activeAccountID = accountID
        persist()
    }

    public func removeAccount(_ accountID: UUID) {
        keychain.deleteSecret(for: accountID)
        accounts.removeAll(where: { $0.id == accountID })
        if activeAccountID == accountID {
            activeAccountID = accounts.first?.id
        }
        persist()
    }

    private func loadFromDisk() {
        if let data = defaults.data(forKey: accountsKey),
           let decoded = try? JSONDecoder().decode([ServerAccount].self, from: data)
        {
            self.accounts = decoded
        }
        if let rawID = defaults.string(forKey: activeAccountKey),
           let uuid = UUID(uuidString: rawID),
           accounts.contains(where: { $0.id == uuid })
        {
            self.activeAccountID = uuid
        } else {
            self.activeAccountID = accounts.first?.id
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: accountsKey)
        }
        defaults.set(activeAccountID?.uuidString, forKey: activeAccountKey)
    }
}
