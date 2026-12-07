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
    private let keychain: KeychainStore
    private let accountsKey = "lightwell.accounts.v1"
    private let activeAccountKey = "lightwell.activeAccountID.v1"
    private let pathMonitor = NWPathMonitor()

    public init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore()
    ) {
        self.defaults = defaults
        self.sharedDefaults = UserDefaults(suiteName: WidgetSnapshotStore.appGroupIdentifier)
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

    public func client(for account: ServerAccount, overrideURL: URL? = nil) -> ImmichClient? {
        guard let secret = keychain.readSecret(for: account.id) else { return nil }
        let creds = ImmichCredentials(method: account.authMethod, secret: secret)
        return ImmichClient(baseURL: overrideURL ?? account.activeServerURL, credentials: creds)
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
        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return false }
            return (200..<300).contains(http.statusCode)
        } catch {
            return false
        }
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
        persist()
        Task { await resolveActiveEndpoint() }
    }

    public func removeAccount(_ accountID: UUID) {
        keychain.deleteSecret(for: accountID)
        accounts.removeAll(where: { $0.id == accountID })
        if activeAccountID == accountID {
            activeAccountID = accounts.first?.id
        }
        persist()
        Task { await resolveActiveEndpoint() }
    }

    private func loadFromDisk() {
        let source = defaults.data(forKey: accountsKey) ?? sharedDefaults?.data(forKey: accountsKey)
        if let data = source,
           let decoded = try? JSONDecoder().decode([ServerAccount].self, from: data)
        {
            self.accounts = decoded
        }
        let rawID = defaults.string(forKey: activeAccountKey) ?? sharedDefaults?.string(forKey: activeAccountKey)
        if let rawID,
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
            sharedDefaults?.set(data, forKey: accountsKey)
        }
        defaults.set(activeAccountID?.uuidString, forKey: activeAccountKey)
        sharedDefaults?.set(activeAccountID?.uuidString, forKey: activeAccountKey)
    }
}
