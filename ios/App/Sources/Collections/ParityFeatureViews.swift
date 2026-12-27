import LightwellApple
import LightwellCore
import SwiftUI

// MARK: - Find Similar Photos Sheet

struct SimilarPhotosSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let sourceAssetID: String
    let onSelect: ([TimelineItem], Int) -> Void

    @State private var similarAssets: [Asset] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 108, maximum: 160), spacing: 2)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Finding Similar Photos…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Unable to Load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(errorMessage)
                    } actions: {
                        Button("Try Again") { Task { await loadSimilar() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else if similarAssets.isEmpty {
                    ContentUnavailableView(
                        "No Similar Photos",
                        systemImage: "sparkles.rectangle.stack",
                        description: Text("No visually similar photos were found in your library.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(Array(similarAssets.enumerated()), id: \.element.id) { idx, asset in
                                Button {
                                    Haptics.selection()
                                    let items = similarAssets.map { TimelineItem(asset: $0) }
                                    onSelect(items, idx)
                                } label: {
                                    Color.clear
                                        .aspectRatio(1, contentMode: .fit)
                                        .overlay {
                                            AsyncAssetImage(
                                                resourceID: asset.id,
                                                variant: .thumbnail,
                                                thumbhash: asset.thumbhash,
                                                maxPixelSize: 320
                                            )
                                        }
                                        .clipped()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Similar Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await loadSimilar()
            }
        }
    }

    private func loadSimilar() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // Without a visibility the server adds archived photos and, while it is unlocked, the Locked Folder.
            let response = try await client.smartSearch(
                SmartSearchRequest(queryAssetId: sourceAssetID, visibility: .timeline, size: 30)
            )
            similarAssets = response.assets.items.filter { $0.id != sourceAssetID && appState.isShown($0) }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Stack Detail Sheet

struct StackDetailSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let stackID: String
    let onSelect: ([TimelineItem], Int) -> Void
    let onUnstacked: () -> Void

    @State private var stack: PhotoStack?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var showUnstackConfirm = false

    private var isOwn: Bool {
        stack?.assets.allSatisfy { appState.isOwn($0.ownerId) } ?? false
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading Stack…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let stack, !stack.assets.isEmpty {
                    List {
                        ForEach(Array(stack.assets.enumerated()), id: \.element.id) { idx, asset in
                            Button {
                                Haptics.selection()
                                onSelect(stack.assets.map { TimelineItem(asset: $0) }, idx)
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncAssetImage(
                                        resourceID: asset.id,
                                        variant: .thumbnail,
                                        thumbhash: asset.thumbhash,
                                        maxPixelSize: 180,
                                        isPrivate: asset.effectiveVisibility == .locked
                                    )
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(asset.originalFileName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if asset.id == stack.primaryAssetId {
                                            Text("Primary Cover")
                                                .font(.caption2.bold())
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                    Spacer()
                                }
                            }
                        }
                    }
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Unable to Load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView("Empty Stack", systemImage: "square.stack")
                }
            }
            .navigationTitle("Photo Stack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isOwn {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Unstack", role: .destructive) {
                            showUnstackConfirm = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await load()
            }
            .confirmationDialog("Unstack All Photos?", isPresented: $showUnstackConfirm, titleVisibility: .visible) {
                Button("Unstack", role: .destructive) {
                    Task {
                        guard let client = appState.activeClient else { return }
                        do {
                            try await client.deleteStack(id: stackID)
                            Haptics.success()
                            appState.showToast("Photos unstacked", icon: "square.stack")
                            onUnstacked()
                        } catch {
                            Haptics.error()
                            appState.showError(error)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func load() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            stack = try await client.fetchStack(id: stackID)
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }
}

// MARK: - Locked Folder Screen

struct LockedFolderScreen: View {
    @Environment(AppState.self) private var appState

    private enum Access {
        case checking
        case needsNewPIN
        case needsPIN
        case failed(String)
    }

    @State private var access = Access.checking
    @State private var pin = ""
    @State private var repeatedPIN = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        // Not a Group: that would hand onDisappear to each branch, and unlocking would lock again.
        ZStack {
            if appState.activeAccount?.authMethod == .apiKey {
                ContentUnavailableView(
                    "Not Available with an API Key",
                    systemImage: "lock.slash",
                    description: Text("Immich opens the Locked Folder only for people who signed in with their password or OAuth. Add this server again that way to use it.")
                )
            } else if appState.isLockedFolderUnlocked {
                TimelineScreen(
                    title: "Locked Folder",
                    filter: .locked,
                    emptyIcon: "lock",
                    emptyTitle: "Locked Folder is Empty",
                    emptyMessage: "Move sensitive photos here from the viewer menu to hide them from your timeline and search."
                )
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Haptics.lightImpact()
                            appState.lockLockedFolder()
                        } label: {
                            Label("Lock", systemImage: "lock.fill")
                        }
                    }
                }
            } else {
                switch access {
                case .checking:
                    ProgressView("Checking Session…")
                case .needsNewPIN:
                    pinForm(isNew: true)
                case .needsPIN:
                    pinForm(isNew: false)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Unable to Load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { Task { await checkStatus() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Locked Folder")
        .task(id: appState.isLockedFolderUnlocked) {
            if appState.isLockedFolderUnlocked {
                await lockWhenExpired()
            } else if case .needsPIN = access {
                // Just locked again: the PIN form is already there.
            } else {
                await checkStatus()
            }
        }
        .onChange(of: pin) { _, new in pin = Self.sixDigits(new) }
        .onChange(of: repeatedPIN) { _, new in repeatedPIN = Self.sixDigits(new) }
        .onDisappear {
            // The viewer covers this screen without leaving it.
            if appState.activeViewer == nil { appState.lockLockedFolder() }
        }
    }

    private func pinForm(isNew: Bool) -> some View {
        Form {
            Section {
                SecureField("PIN", text: $pin)
                    .keyboardType(.numberPad)
                if isNew {
                    SecureField("Repeat PIN", text: $repeatedPIN)
                        .keyboardType(.numberPad)
                }
            } header: {
                Text(isNew ? "Create a Six-Digit PIN" : "Enter Your Immich PIN")
            } footer: {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                } else if isNew {
                    Text("Your account has no PIN yet. It protects the Locked Folder in every Immich app, also on the web.")
                }
            }

            Section {
                Button {
                    Task { await (isNew ? createPIN() : unlock()) }
                } label: {
                    HStack {
                        Text(isNew ? "Create PIN and Unlock" : "Unlock")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || pin.count != 6 || (isNew && repeatedPIN.count != 6))
            }
        }
    }

    private static func sixDigits(_ text: String) -> String {
        String(text.filter { ("0"..."9").contains($0) }.prefix(6))
    }

    private func checkStatus() async {
        guard appState.activeAccount?.authMethod != .apiKey, let client = appState.activeClient else { return }
        access = .checking
        do {
            let status = try await client.fetchAuthStatus()
            access = status.pinCode ? .needsPIN : .needsNewPIN
            // Still open from before, because locking failed or the app was closed: lock it and ask for the PIN.
            if status.isElevated {
                appState.lockedFolderUnlocked()
                appState.lockLockedFolder()
            }
        } catch is CancellationError {
        } catch {
            access = .failed(error.localizedDescription)
        }
    }

    private func unlock() async {
        await perform { client in
            try await client.unlockSession(pinCode: pin)
        }
    }

    private func createPIN() async {
        guard pin == repeatedPIN else {
            Haptics.error()
            errorMessage = "The two PINs are not the same."
            repeatedPIN = ""
            return
        }
        await perform { client in
            try await client.createPinCode(pin)
            access = .needsPIN
            try await client.unlockSession(pinCode: pin)
        }
    }

    private func perform(_ unlocking: (ImmichClient) async throws -> Void) async {
        guard let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        errorMessage = nil
        isWorking = true
        defer { isWorking = false }
        let mark = await appState.beginUnlocking(accountID: accountID)
        do {
            try await unlocking(client)
            pin = ""
            repeatedPIN = ""
            if appState.finishUnlocking(succeeded: true, mark: mark, accountID: accountID, client: client) {
                Haptics.success()
            }
        } catch {
            _ = appState.finishUnlocking(succeeded: false, mark: mark, accountID: accountID, client: client)
            Haptics.error()
            pin = ""
            repeatedPIN = ""
            if case ImmichError.serverError(_, let message?) = error {
                errorMessage = message
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// The server ends the unlock after 15 minutes, or 5 minutes after the last request made close to that end.
    /// Asking counts as a request too, hence only at the moments when it can have ended.
    private func lockWhenExpired() async {
        var minutes = 15
        while true {
            try? await Task.sleep(for: .seconds(minutes * 60 + 5))
            guard !Task.isCancelled, appState.isLockedFolderUnlocked, let client = appState.activeClient else { return }
            if let status = try? await client.fetchAuthStatus(), !status.isElevated {
                appState.lockLockedFolder()
                return
            }
            minutes = 5
        }
    }
}

// MARK: - Large Files Utility Screen

struct LargeFilesScreen: View {
    @Environment(AppState.self) private var appState

    @State private var assets: [Asset] = []
    @State private var isLoading = true
    @State private var loadError: String?

    private static let limit = 250

    var body: some View {
        Group {
            if isLoading && assets.isEmpty {
                ProgressView("Scanning Largest Files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, assets.isEmpty {
                ContentUnavailableView {
                    Label("Unable to Load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await loadLargeFiles() } }
                        .buttonStyle(.borderedProminent)
                }
            } else if assets.isEmpty {
                ContentUnavailableView(
                    "No Large Files",
                    systemImage: "externaldrive",
                    description: Text("Your largest photos and videos will appear here.")
                )
            } else {
                List {
                    Section {
                        ForEach(Array(assets.enumerated()), id: \.element.id) { idx, asset in
                            row(asset, at: idx)
                        }
                    } footer: {
                        Text("Shows up to \(Self.limit) files, largest first.")
                    }
                }
            }
        }
        .navigationTitle("Large Files")
        .task(id: appState.timelineReloadToken) {
            await loadLargeFiles()
        }
        .refreshable {
            await loadLargeFiles()
            if let loadError, !assets.isEmpty {
                appState.showToast(loadError, icon: "exclamationmark.triangle.fill")
            }
        }
        .onChange(of: appState.lastChange) { _, change in
            // Archived files stay: they take up space as well.
            guard let change, change.removesFromLibrary, change.kind != .visibility(.archive) else { return }
            assets.removeAll { change.assetIDs.contains($0.id) }
        }
    }

    private func row(_ asset: Asset, at index: Int) -> some View {
        Button {
            let items = assets.map { TimelineItem(asset: $0) }
            appState.activeViewer = ViewerPresentation(items: items, initialIndex: index)
        } label: {
            HStack(spacing: 14) {
                AsyncAssetImage(
                    resourceID: asset.id,
                    variant: .thumbnail,
                    thumbhash: asset.thumbhash,
                    maxPixelSize: 180
                )
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(asset.originalFileName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(asset.isVideo ? "Video" : "Photo")
                        if let w = asset.pixelWidth, let h = asset.pixelHeight {
                            Text(verbatim: "• \(w) × \(h)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if let bytes = asset.exifInfo?.fileSizeInByte {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private func loadLargeFiles() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            assets = try await client.fetchLargeAssets(size: Self.limit).filter { appState.isShown($0) }
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }
}
