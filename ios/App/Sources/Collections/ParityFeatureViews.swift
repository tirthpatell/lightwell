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
                } else if similarAssets.isEmpty {
                    ContentUnavailableView(
                        "No Similar Photos",
                        systemImage: "sparkles.rectangle.stack",
                        description: Text(errorMessage ?? "No visually similar photos were found in your library.")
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
        defer { isLoading = false }
        do {
            let response = try await client.smartSearch(SmartSearchRequest(queryAssetId: sourceAssetID, size: 30))
            similarAssets = response.assets.items.filter { $0.id != sourceAssetID }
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
    @State private var showUnstackConfirm = false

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
                                        maxPixelSize: 180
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
                } else {
                    ContentUnavailableView("Empty Stack", systemImage: "square.stack")
                }
            }
            .navigationTitle("Photo Stack")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Unstack", role: .destructive) {
                        showUnstackConfirm = true
                    }
                    .disabled(stack == nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                guard let client = appState.activeClient else { return }
                isLoading = true
                stack = try? await client.fetchStack(id: stackID)
                isLoading = false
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
}

// MARK: - Locked Folder Screen

struct LockedFolderScreen: View {
    @Environment(AppState.self) private var appState

    @State private var authStatus: AuthStatus?
    @State private var isChecking = true
    @State private var isUnlocked = false
    @State private var pinInput = ""
    @State private var passwordInput = ""
    @State private var isUnlocking = false
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isChecking {
                ProgressView("Checking Session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isUnlocked {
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
                            Task { await lockNow() }
                        } label: {
                            Label("Lock", systemImage: "lock.fill")
                        }
                    }
                }
            } else {
                unlockPromptView
            }
        }
        .navigationTitle("Locked Folder")
        .task {
            await checkStatus()
        }
    }

    private var unlockPromptView: some View {
        VStack(spacing: 22) {
            Spacer()

            Image(systemName: "lock.shield.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.accentColor)

            VStack(spacing: 6) {
                Text("Locked Folder")
                    .font(.title2.bold())
                Text(
                    authStatus?.pinCode == true
                        ? "Enter your Immich PIN code to unlock."
                        : "Enter your Immich account password to unlock."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                if authStatus?.pinCode == true {
                    SecureField("PIN Code", text: $pinInput)
                        .keyboardType(.numberPad)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    SecureField("Account Password", text: $passwordInput)
                        .textContentType(.password)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onSubmit {
                            Task { await unlock() }
                        }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await unlock() }
                } label: {
                    HStack {
                        if isUnlocking { ProgressView().tint(.white) }
                        Text(isUnlocking ? "Unlocking…" : "Unlock")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isUnlocking || (authStatus?.pinCode == true ? pinInput.isEmpty : passwordInput.isEmpty))
            }
            .frame(maxWidth: 360)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func checkStatus() async {
        guard let client = appState.activeClient else { return }
        isChecking = true
        defer { isChecking = false }
        if let status = try? await client.fetchAuthStatus() {
            authStatus = status
            isUnlocked = status.isElevated
        }
    }

    private func unlock() async {
        guard let client = appState.activeClient else { return }
        errorMessage = nil
        isUnlocking = true
        defer { isUnlocking = false }
        do {
            if authStatus?.pinCode == true {
                try await client.unlockSession(pinCode: pinInput)
            } else {
                try await client.unlockSession(password: passwordInput)
            }
            pinInput = ""
            passwordInput = ""
            Haptics.success()
            withAnimation(.snappy) { isUnlocked = true }
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }

    private func lockNow() async {
        guard let client = appState.activeClient else { return }
        try? await client.lockSession()
        await appState.imagePipeline.clearMemory()
        MediaPlaybackFactory.removeExports()
        Haptics.lightImpact()
        withAnimation(.snappy) { isUnlocked = false }
    }
}

// MARK: - Large Files Utility Screen

struct LargeFilesScreen: View {
    @Environment(AppState.self) private var appState

    @State private var assets: [Asset] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading && assets.isEmpty {
                ProgressView("Scanning Largest Files…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if assets.isEmpty {
                ContentUnavailableView(
                    "No Large Files",
                    systemImage: "externaldrive",
                    description: Text("Your largest photos and videos will appear here.")
                )
            } else {
                List {
                    ForEach(Array(assets.enumerated()), id: \.element.id) { idx, asset in
                        Button {
                            let items = assets.map { TimelineItem(asset: $0) }
                            appState.activeViewer = ViewerPresentation(items: items, initialIndex: idx)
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
                                            Text("• \(w)×\(h)")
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
                }
            }
        }
        .navigationTitle("Large Files")
        .task {
            await loadLargeFiles()
        }
        .refreshable {
            await loadLargeFiles()
        }
    }

    private func loadLargeFiles() async {
        guard let client = appState.activeClient else { return }
        isLoading = true
        defer { isLoading = false }
        if let fetched = try? await client.fetchLargeAssets(size: 60) {
            assets = fetched
        }
    }
}
