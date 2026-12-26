import LightwellApple
import LightwellCore
import SwiftUI

struct AccountSettingsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var cacheBytes: Int64 = 0
    @State private var showClearCacheConfirm = false
    @State private var accountToRemove: ServerAccount?
    @State private var hapticsEnabled = Haptics.isEnabled
    @State private var showLocalURLEditor = false
    @State private var localURLDraft = ""

    var body: some View {
        NavigationStack {
            List {
                if let account = appState.activeAccount {
                    activeProfileSection(account)
                    serverStatusSection(account)
                }

                uploadSection

                preferencesSection

                accountsSection

                storageAndCacheSection

                aboutSection
            }
            .navigationTitle("Account & Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                cacheBytes = await appState.imagePipeline.diskCacheByteCount()
                await appState.refreshCounts()
            }
            .confirmationDialog(
                "Clear Cached Thumbnails?",
                isPresented: $showClearCacheConfirm,
                titleVisibility: .visible
            ) {
                Button("Clear Cache", role: .destructive) {
                    Task {
                        await appState.imagePipeline.clearAllCaches()
                        cacheBytes = await appState.imagePipeline.diskCacheByteCount()
                        appState.showToast("Image cache cleared")
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Thumbnails and previews will be downloaded again when needed. Offline albums are kept.")
            }
            .confirmationDialog(
                "Sign Out of \(accountToRemove?.hostDisplayName ?? "Server")?",
                isPresented: Binding(
                    get: { accountToRemove != nil },
                    set: { if !$0 { accountToRemove = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = accountToRemove {
                    Button("Sign Out", role: .destructive) {
                        appState.signOut(accountID: target.id)
                        accountToRemove = nil
                        if appState.activeAccount == nil {
                            dismiss()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {
                    accountToRemove = nil
                }
            }
        }
    }

    private func activeProfileSection(_ account: ServerAccount) -> some View {
        Section {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.gradient)
                        .frame(width: 52, height: 52)
                    Text(account.initials)
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(account.displayName)
                        .font(.headline)
                    Text(account.email)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(appState.accountStore.resolvedUsingLocalEndpoint ? Color.green : Color.accentColor)
                            .frame(width: 7, height: 7)
                        Text(
                            (appState.accountStore.resolvedActiveURL ?? account.activeServerURL).absoluteString
                        )
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    }
                }
                Spacer()
            }
            .padding(.vertical, 4)

            if account.localServerURL != nil {
                Toggle("Auto-Switch Local Network", isOn: Binding(
                    get: { account.autoSwitchLocalURL },
                    set: { next in
                        Haptics.selection()
                        var updated = account
                        updated.autoSwitchLocalURL = next
                        appState.accountStore.updateAccount(updated)
                        Task { await appState.refreshActiveAccountMetadata() }
                    }
                ))

                if !account.autoSwitchLocalURL {
                    Toggle("Prefer Local Network URL", isOn: Binding(
                        get: { account.preferLocalURL },
                        set: { next in
                            Haptics.selection()
                            var updated = account
                            updated.preferLocalURL = next
                            appState.accountStore.updateAccount(updated)
                            appState.timelineReloadToken = UUID()
                            Task { await appState.refreshActiveAccountMetadata() }
                        }
                    ))
                }
            }

            Button {
                localURLDraft = account.localServerURL?.absoluteString ?? ""
                showLocalURLEditor = true
            } label: {
                LabeledContent(
                    "Local Network URL",
                    value: account.localServerURL?.host() ?? "Not Set"
                )
            }
            .alert("Local Network URL", isPresented: $showLocalURLEditor) {
                TextField("http://192.168.1.10:2283", text: $localURLDraft)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                Button("Save") {
                    var updated = account
                    let trimmed = localURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        updated.localServerURL = nil
                    } else if let parsed = try? ServerURLNormalizer.normalize(trimmed) {
                        updated.localServerURL = parsed
                    } else {
                        Haptics.error()
                        appState.showError(ImmichError.invalidServerURL(trimmed))
                        return
                    }
                    appState.accountStore.updateAccount(updated)
                    Haptics.success()
                    Task { await appState.refreshActiveAccountMetadata() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Lightwell automatically uses this address on your home Wi-Fi and falls back to your external URL away from home.")
            }
        }
    }

    private func serverStatusSection(_ account: ServerAccount) -> some View {
        Section("Library & Server") {
            LabeledContent("Photos", value: appState.statistics.images.formatted())
            LabeledContent("Videos", value: appState.statistics.videos.formatted())

            if let version = appState.serverAbout?.version ?? account.serverVersion {
                LabeledContent("Immich Server", value: version)
            }

            if let storage = appState.serverStorage {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Server Storage")
                        Spacer()
                        Text("\(storage.diskUse) of \(storage.diskSize)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(max(storage.diskUsagePercentage / 100.0, 0), 1))
                        .tint(storage.diskUsagePercentage > 85 ? .orange : .accentColor)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var uploadSection: some View {
        Section("Backup & Uploads") {
            Button {
                Haptics.selection()
                dismiss()
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    appState.isBackupSheetPresented = true
                }
            } label: {
                HStack {
                    Label("Automatic Photo Backup", systemImage: "icloud.and.arrow.up.fill")
                    Spacer()
                    Text(appState.backupService.configuration.isEnabled ? "On" : "Off")
                        .font(.subheadline)
                        .foregroundStyle(appState.backupService.configuration.isEnabled ? .green : .secondary)
                }
            }

            Button {
                Haptics.selection()
                dismiss()
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    appState.isUploadSheetPresented = true
                }
            } label: {
                Label("Manual Upload from Library", systemImage: "photo.badge.plus")
            }

            if !appState.uploadService.items.isEmpty {
                LabeledContent(
                    "Recent Uploads",
                    value: "\(appState.uploadService.completedCount)/\(appState.uploadService.items.count)"
                )
            }
        }
    }

    private var preferencesSection: some View {
        Section("Preferences & Privacy") {
            Toggle(isOn: Binding(
                get: { appState.showPartnerPhotos },
                set: { next in
                    Haptics.selection()
                    appState.showPartnerPhotos = next
                }
            )) {
                Label("Show Partner Photos", systemImage: "person.2")
            }

            Toggle(isOn: $hapticsEnabled) {
                Label("Haptic Feedback", systemImage: "hand.tap")
            }
            .onChange(of: hapticsEnabled) { _, next in
                Haptics.isEnabled = next
                if next { Haptics.selection() }
            }

            Toggle(isOn: Binding(
                get: { appState.biometricLock.isEnabled },
                set: { next in
                    Haptics.selection()
                    Task {
                        if await !appState.biometricLock.setEnabled(next), !appState.biometricLock.isAvailable {
                            appState.showToast("Set up a device passcode to use the lock", icon: "lock.slash")
                        }
                    }
                }
            )) {
                Label(
                    "Require \(appState.biometricLock.biometryDisplayName)",
                    systemImage: appState.biometricLock.biometrySystemImage
                )
            }
        }
    }

    private var accountsSection: some View {
        Section("Connected Servers") {
            ForEach(appState.accountStore.accounts) { account in
                Button {
                    if account.id != appState.activeAccount?.id {
                        appState.switchAccount(to: account.id)
                        dismiss()
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.displayName)
                                .foregroundStyle(.primary)
                            Text(account.hostDisplayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if account.id == appState.activeAccount?.id {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Sign Out", role: .destructive) {
                        accountToRemove = account
                    }
                }
            }

            Button {
                dismiss()
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    appState.isAddServerSheetPresented = true
                }
            } label: {
                Label("Add Immich Server", systemImage: "plus.circle")
            }

            if let active = appState.activeAccount {
                Button("Sign Out", role: .destructive) {
                    accountToRemove = active
                }
            }
        }
    }

    private var storageAndCacheSection: some View {
        Section("Cache") {
            LabeledContent("Image Cache", value: ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
            Button("Clear Image Cache", role: .destructive) {
                showClearCacheConfirm = true
            }
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("App", value: "Lightwell \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            LabeledContent("License", value: "Apache 2.0")
        } header: {
            Text("About")
        } footer: {
            Text("Lightwell is an independent, unofficial open-source client for self-hosted Immich servers. Not affiliated with Immich or FUTO.")
        }
    }
}
