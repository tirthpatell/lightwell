import Foundation
import LightwellCore
import Network
import Observation

/// Manages connected Immich server accounts, active account switching,
/// automatic Local ↔ External URL reachability switching, and credential retrieval.
@MainActor
@Observable
public final class AccountStore {
    public private(set) var accounts: [ServerAccount] = []
    public private(set) var activeAccountID: UUID?
    public private(set) var resolvedUsingLocalEndpoint: Bool = false

    private let defaults: UserDefaults
    private let sharedDefaults: UserDefaults?
    private let sharedStateFileURL: URL?
    private let keychain: KeychainStore
    private let accountsKey = "lightwell.accounts.v1"
    private let activeAccountKey = "lightwell.activeAccountID.v1"
    private let pathMonitor = NWPathMonitor()
    /// Clients are asked for per image and per view update; the Keychain is too slow for that.
    @ObservationIgnored private var secrets: [UUID: String] = [:]

    private struct SharedAccountsState: Codable {
        let accounts: [ServerAccount]
        let activeAccountID: UUID?
    }

    public init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore()
    ) {
        self.defaults = defaults
        self.sharedDefaults = UserDefaults(suiteName: WidgetSnapshotStore.appGroupIdentifier)
        self.sharedStateFileURL = WidgetSnapshotStore.sharedGroupContainerURL()?
            .appending(path: "accounts-state.json")
        self.keychain = keychain
        loadFromDisk()

        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                await self?.resolveActiveEndpoint()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.lightwell.endpoint.monitor"))
    }

    deinit {
        pathMonitor.cancel()
    }

    public var activeAccount: ServerAccount? {
        guard let activeAccountID else { return accounts.first }
        return accounts.first(where: { $0.id == activeAccountID }) ?? accounts.first
    }

    public var resolvedActiveURL: URL? {
        guard let account = activeAccount else { return nil }
        if account.localServerURL != nil {
            if account.autoSwitchLocalURL {
                return resolvedUsingLocalEndpoint ? account.localServerURL : account.serverURL
            }
            return account.activeServerURL
        }
        return account.serverURL
    }

    public func activeClient() -> ImmichClient? {
        guard let account = activeAccount else { return nil }
        return client(for: account, overrideURL: resolvedActiveURL)
    }

    public func hasStoredCredential(for account: ServerAccount) -> Bool {
        secret(for: account) != nil
    }

    public func client(for account: ServerAccount, overrideURL: URL? = nil) -> ImmichClient? {
        guard let secret = secret(for: account) else { return nil }
        let creds = ImmichCredentials(method: account.authMethod, secret: secret)
        return ImmichClient(baseURL: overrideURL ?? account.activeServerURL, credentials: creds)
    }

    private func secret(for account: ServerAccount) -> String? {
        if let known = secrets[account.id] { return known }
        let stored = keychain.readSecret(for: account.id)
        secrets[account.id] = stored
        return stored
    }

    /// Probes the configured `localServerURL` with a short timeout (~1.2s) and switches
    /// seamlessly between LAN and external endpoints when `autoSwitchLocalURL` is enabled.
    @discardableResult
    public func resolveActiveEndpoint() async -> Bool {
        guard let account = activeAccount else {
            resolvedUsingLocalEndpoint = false
            return false
        }
        guard let localURL = account.localServerURL else {
            resolvedUsingLocalEndpoint = false
            return false
        }
        if !account.autoSwitchLocalURL {
            resolvedUsingLocalEndpoint = account.preferLocalURL
            return resolvedUsingLocalEndpoint
        }

        let reachable = await Self.probeReachability(url: localURL)
        // The account may have been switched or edited during the probe.
        guard activeAccount?.id == account.id, activeAccount?.localServerURL == localURL else {
            return resolvedUsingLocalEndpoint
        }
        resolvedUsingLocalEndpoint = reachable
        return reachable
    }

    private static func probeReachability(url: URL) async -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.2
        config.timeoutIntervalForResource = 1.5
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let pingURL = url.appending(path: "api").appending(path: "server").appending(path: "ping")
        var req = URLRequest(url: pingURL)
        req.httpMethod = "GET"
        // Any device can answer at 192.168.x.x on another network. Only an Immich server says "pong",
        // and only that may receive the access token.
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200
        else { return false }
        return (try? JSONDecoder().decode(ServerPingResponse.self, from: data))?.res == "pong"
    }

    public func addAccount(_ account: ServerAccount, secret: String, makeActive: Bool = true) throws {
        var account = account
        let existing = accounts.firstIndex { $0.serverURL == account.serverURL && $0.userID == account.userID }
        if let existing {
            let old = accounts[existing]
            account = account.adoptingID(old.id)
            if account.localServerURL == nil {
                account.localServerURL = old.localServerURL
                account.preferLocalURL = old.preferLocalURL
                account.autoSwitchLocalURL = old.autoSwitchLocalURL
            }
        }
        try keychain.saveSecret(secret, for: account.id)
        secrets[account.id] = secret
        if let existing {
            accounts[existing] = account
        } else {
            accounts.append(account)
        }
        if makeActive || activeAccountID == nil {
            activeAccountID = account.id
        }
        persist()
        Task { await resolveActiveEndpoint() }
    }

    public func updateAccount(_ account: ServerAccount) {
        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx] = account
        persist()
        Task { await resolveActiveEndpoint() }
    }

    public func setActiveAccount(_ accountID: UUID) {
        guard accounts.contains(where: { $0.id == accountID }) else { return }
        activeAccountID = accountID
        resolvedUsingLocalEndpoint = false
        persist()
        Task { await resolveActiveEndpoint() }
    }

    public func removeAccount(_ accountID: UUID) {
        keychain.deleteSecret(for: accountID)
        secrets[accountID] = nil
        accounts.removeAll(where: { $0.id == accountID })
        if activeAccountID == accountID {
            activeAccountID = accounts.first?.id
            resolvedUsingLocalEndpoint = false
        }
        persist()
        Task { await resolveActiveEndpoint() }
    }

    private func loadFromDisk() {
        var loadedFromSharedFile = false
        var loadedAccounts: [ServerAccount] = []
        var loadedActiveID: UUID?

        // 1. Prefer the atomic App Group container file (immune to cross-process UserDefaults caching).
        if let fileURL = sharedStateFileURL,
           let fileData = try? Data(contentsOf: fileURL),
           let state = try? JSONDecoder().decode(SharedAccountsState.self, from: fileData),
           !state.accounts.isEmpty
        {
            loadedAccounts = state.accounts
            loadedActiveID = state.activeAccountID
            loadedFromSharedFile = true
        }

        // 2. Fall back to shared App Group UserDefaults, then standard app UserDefaults.
        if loadedAccounts.isEmpty {
            let source = sharedDefaults?.data(forKey: accountsKey) ?? defaults.data(forKey: accountsKey)
            if let data = source,
               let decoded = try? JSONDecoder().decode([ServerAccount].self, from: data)
            {
                loadedAccounts = decoded
            }
            let rawID = sharedDefaults?.string(forKey: activeAccountKey) ?? defaults.string(forKey: activeAccountKey)
            if let rawID, let uuid = UUID(uuidString: rawID) {
                loadedActiveID = uuid
            }
        }

        self.accounts = loadedAccounts
        if let loadedActiveID, loadedAccounts.contains(where: { $0.id == loadedActiveID }) {
            self.activeAccountID = loadedActiveID
        } else {
            self.activeAccountID = loadedAccounts.first?.id
        }

        // 3. Backfill shared storage & migrate legacy Keychain items so extensions work immediately
        //    even for accounts that signed in before the App Group was enabled.
        if !loadedAccounts.isEmpty {
            for account in loadedAccounts {
                keychain.migrateSecretToSharedGroupIfNeeded(for: account.id)
            }
            let sharedDefaultsMissing = sharedDefaults?.data(forKey: accountsKey) == nil
            if !loadedFromSharedFile || sharedDefaultsMissing {
                persistSharedStorageOnly()
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: accountsKey)
        }
        defaults.set(activeAccountID?.uuidString, forKey: activeAccountKey)
        persistSharedStorageOnly()
    }

    private func persistSharedStorageOnly() {
        if let data = try? JSONEncoder().encode(accounts) {
            sharedDefaults?.set(data, forKey: accountsKey)
        }
        sharedDefaults?.set(activeAccountID?.uuidString, forKey: activeAccountKey)

        if let fileURL = sharedStateFileURL {
            if accounts.isEmpty {
                try? FileManager.default.removeItem(at: fileURL)
            } else {
                let state = SharedAccountsState(accounts: accounts, activeAccountID: activeAccountID)
                if let encoded = try? JSONEncoder().encode(state) {
                    try? encoded.write(to: fileURL, options: [.atomic])
                }
            }
        }
    }
}
