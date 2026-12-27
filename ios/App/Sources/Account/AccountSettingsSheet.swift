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
    /// Partner switches on their way to the server.
    @State private var pendingPartners: [String: Bool] = [:]

    var body: some View {
        NavigationStack {
            List {
                if let account = appState.activeAccount {
                    activeProfileSection(account)
                    serverStatusSection(account)
                }

                uploadSection

                if !appState.partners.isEmpty {
                    partnersSection
                }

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
                        reloadFromNewAddress()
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
                            reloadFromNewAddress()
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
                    reloadFromNewAddress()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Lightwell automatically uses this address on your home Wi-Fi and falls back to your external URL away from home.")
            }
        }
    }

    private func reloadFromNewAddress() {
        Task {
            await appState.accountStore.resolveActiveEndpoint()
            appState.timelineReloadToken = UUID()
            await appState.refreshActiveAccountMetadata()
        }
    }

    private func serverStatusSection(_ account: ServerAccount) -> some View {
        Section {
            LabeledContent("Photos", value: appState.statistics?.images.formatted() ?? "–")
            LabeledContent("Videos", value: appState.statistics?.videos.formatted() ?? "–")

            if let version = appState.serverAbout?.version ?? account.serverVersion {
                LabeledContent("Immich Server", value: version)
            }

            if let quota = appState.profile?.quotaSizeInBytes {
                let used = appState.profile?.quotaUsageInBytes ?? 0
                storageRow(
                    "Your Storage",
                    value: "\(used.formatted(.byteCount(style: .binary))) of \(quota.formatted(.byteCount(style: .binary)))",
                    fraction: quota > 0 ? Double(used) / Double(quota) : 1
                )
            } else if let storage = appState.serverStorage {
                storageRow(
                    "Server Storage",
                    value: "\(storage.diskUse) of \(storage.diskSize)",
                    fraction: storage.diskUsagePercentage / 100
                )
            }
        } header: {
            Text("Library & Server")
        } footer: {
            Text("The numbers include archived photos and videos.")
        }
    }

    private func storageRow(_ title: String, value: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(fraction > 0.85 ? .orange : .accentColor)
        }
        .padding(.vertical, 4)
    }

    private var uploadSection: some View {
        Section("Backup & Uploads") {
            Button {
                Haptics.selection()
                appState.sheetAfterAccount = .backup
                dismiss()
            } label: {
                HStack {
                    Label("Automatic Photo Backup", systemImage: "icloud.and.arrow.up.fill")
                    Spacer()
                    Text(backupState.text)
                        .font(.subheadline)
                        .foregroundStyle(backupState.color)
                }
            }

            Button {
                Haptics.selection()
                appState.sheetAfterAccount = .upload
                dismiss()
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

    private var backupState: (text: String, color: Color) {
        let backup = appState.backupService
        if backup.pausedUntil != nil { return ("Paused", .orange) }
        return backup.configuration.isEnabled ? ("On", .green) : ("Off", .secondary)
    }

    private var partnersSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { appState.showPartnerPhotos },
                set: { next in
                    Haptics.selection()
                    appState.showPartnerPhotos = next
                }
            )) {
                Label("Show Partner Photos", systemImage: "person.2")
            }

            if appState.showPartnerPhotos {
                ForEach(appState.partners) { partner in
                    Toggle(partner.name.isEmpty ? partner.email : partner.name, isOn: Binding(
                        get: { pendingPartners[partner.id] ?? partner.inTimeline ?? false },
                        set: { next in setInTimeline(next, partner: partner) }
                    ))
                    .disabled(pendingPartners[partner.id] != nil)
                }
            }
        } header: {
            Text("Partner Photos")
        } footer: {
            Text(appState.showPartnerPhotos
                ? "Your timeline shows the photos of everyone switched on here. The choice for each person is saved on the server and also applies to Immich’s web app."
                : "These people share their library with you. Turn this on to see their photos between your own.")
        }
    }

    private func setInTimeline(_ inTimeline: Bool, partner: Partner) {
        guard let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        Haptics.selection()
        pendingPartners[partner.id] = inTimeline
        Task {
            defer { pendingPartners[partner.id] = nil }
            do {
                let updated = try await client.updatePartner(id: partner.id, inTimeline: inTimeline)
                guard appState.activeAccount?.id == accountID else { return }
                if let index = appState.partners.firstIndex(where: { $0.id == updated.id }) {
                    appState.partners[index] = updated
                }
                appState.timelineReloadToken = UUID()
            } catch {
                Haptics.error()
                appState.showError(error)
            }
        }
    }

    private var preferencesSection: some View {
        Section("Preferences & Privacy") {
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
                appState.sheetAfterAccount = .addServer
                dismiss()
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
