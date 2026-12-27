import LightwellApple
import LightwellCore
import Photos
import PhotosUI
import SwiftUI

/// Camera-roll backup: what is on the server, what is missing, and the settings for it.
struct BackupSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var isModal: Bool = true

    @State private var albumToRemove: String?

    var body: some View {
        NavigationStack {
            List {
                statusHeaderSection

                if backup.hasLibraryAccess {
                    if backup.hasLimitedAccess { limitedAccessSection }
                    actionsSection
                    if let count = backup.summary?.withoutEdits, count > 0 { earlierEditsSection(count: count) }
                    settingsSection
                    albumsSection
                } else {
                    permissionSection
                }
            }
            .navigationTitle("Photo Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isModal {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .task {
                backup.bind(accountID: appState.activeAccount?.id)
                await backup.reloadLibrary()
            }
            // iOS suspends the app when the screen locks, which would stop a long backup.
            .onChange(of: backup.isBackingUp, initial: true) { _, isRunning in
                UIApplication.shared.isIdleTimerDisabled = isRunning
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
            }
            .confirmationDialog(
                "Select Your Entire Library Instead?",
                isPresented: Binding(get: { albumToRemove != nil }, set: { if !$0 { albumToRemove = nil } }),
                titleVisibility: .visible,
                presenting: albumToRemove
            ) { albumID in
                Button("Select Entire Library") { backup.toggleAlbumSelection(albumID) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This was the only selected album. Without one, Lightwell backs up your entire photo library. To avoid that, cancel and select another album first.")
            }
        }
    }

    private var backup: PhotoLibraryBackupService {
        appState.backupService
    }

    private var statusHeaderSection: some View {
        Section {
            VStack(spacing: 16) {
                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .stroke(Color(.tertiarySystemFill), lineWidth: 6)
                            .frame(width: 58, height: 58)

                        Circle()
                            .trim(from: 0, to: ringProgress)
                            .stroke(ringColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 58, height: 58)
                            .animation(.smooth(duration: 0.35), value: ringProgress)

                        Image(systemName: ringSymbol)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(ringColor)
                            .symbolEffect(.pulse, isActive: backup.isBackingUp || backup.isScanning)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(headerTitle)
                            .font(.headline)
                        Text(backup.statusMessage ?? headerSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let file = backup.currentFileName {
                            Text(file)
                                .font(.caption.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }

                if let summary = backup.summary {
                    HStack(spacing: 0) {
                        metricColumn(title: "On Server", value: summary.onServer, color: .green)
                        Divider().frame(height: 28)
                        metricColumn(title: "Missing", value: summary.missing, color: summary.missing > 0 ? .orange : .secondary)
                        Divider().frame(height: 28)
                        metricColumn(title: "Not Checked", value: summary.notChecked, color: .secondary)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 6)
        } footer: {
            if let summary = backup.summary {
                Text(summaryNote(summary))
            }
        }
    }

    private func summaryNote(_ summary: BackupScanSummary) -> String {
        let total = "\(counted(summary.totalOnDevice, "item")) selected on this device. "
        guard let checkedAt = summary.checkedAt else {
            return total + "Counted from earlier uploads; Check Backup Status compares with the server."
        }
        let isToday = Calendar.current.isDateInToday(checkedAt)
        return total + "Compared with the server "
            + (isToday ? "at " : "on ")
            + checkedAt.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened) + "."
    }

    private func earlierEditsSection(count: Int) -> some View {
        Section {
            Button {
                guard let client = appState.activeClient else { return }
                Haptics.lightImpact()
                Task {
                    if await backup.backUpEarlierEdits(using: client) > 0 { appState.notifyLibraryChanged() }
                }
            } label: {
                Label("Back Up Edited Versions", systemImage: "wand.and.stars")
            }
            .disabled(backup.isBackingUp || backup.isScanning)
        } footer: {
            Text("An earlier version of Lightwell backed up \(counted(count, "edited item")), such as retouched or Portrait photos, without the edits. This uploads the edited versions too and stacks them on top of the originals. Albums and captions on the server stay with the originals. New edits are backed up automatically.")
        }
    }

    private var limitedAccessSection: some View {
        Section {
            Label("Lightwell can only see the photos you selected.", systemImage: "exclamationmark.triangle")
            Button("Select More Photos") { selectMorePhotos() }
            Button("Open Settings") { openSettings() }
        } footer: {
            Text("All other photos on this device are not backed up. Allow full access in Settings to back up everything.")
        }
    }

    private func selectMorePhotos() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var presenter = scenes.compactMap({ $0.keyWindow?.rootViewController }).first else { return }
        while let next = presenter.presentedViewController { presenter = next }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter) { @Sendable [backup] _ in
            Task { @MainActor in await backup.reloadLibrary() }
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private var permissionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label("Photo Library Access Needed", systemImage: "photo.on.rectangle.angled")
                    .font(.headline)
                Text("Allow Lightwell to read your Apple Photos library so it can detect unbacked-up photos and upload them to your self-hosted Immich server.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    Haptics.lightImpact()
                    if backup.authorizationStatus == .notDetermined {
                        Task { await backup.requestLibraryAccess() }
                    } else {
                        // iOS asks only once; after that the switch is in Settings.
                        openSettings()
                    }
                } label: {
                    Text(backup.authorizationStatus == .notDetermined ? "Allow Photo Library Access" : "Open Settings")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 6)
        }
    }

    private var actionsSection: some View {
        Section {
            if backup.isBackingUp {
                Button(role: .destructive) {
                    Haptics.warning()
                    backup.pauseBackup()
                } label: {
                    Label("Pause Backup", systemImage: "pause.circle.fill")
                }
            } else {
                Button {
                    guard let client = appState.activeClient else { return }
                    Haptics.lightImpact()
                    Task {
                        let uploaded = await backup.startBackup(using: client)
                        if uploaded > 0 {
                            if backup.failedCount == 0 { Haptics.success() }
                            appState.notifyLibraryChanged()
                            appState.showToast("Backed up \(counted(uploaded, "item"))")
                        }
                        if backup.failedCount > 0 { Haptics.error() }
                    }
                } label: {
                    Label(backup.pausedUntil == nil ? "Back Up Now" : "Resume Backup", systemImage: "icloud.and.arrow.up.fill")
                        .fontWeight(.semibold)
                }
                .disabled(backup.isScanning)

                Button {
                    guard let client = appState.activeClient else { return }
                    Haptics.selection()
                    Task {
                        if await backup.scanLibrary(using: client) { Haptics.success() }
                    }
                } label: {
                    HStack {
                        Label("Check Backup Status", systemImage: "magnifyingglass")
                        Spacer()
                        if backup.isScanning {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(backup.isScanning)
            }
        }
    }

    private var settingsSection: some View {
        Section {
            Toggle("Automatic Backup", isOn: setting(\.isEnabled) { if $0 { appState.continueUploads() } })
            Toggle("Wi-Fi Only", isOn: setting(\.wifiOnly) { if !$0 { appState.continueUploads() } })
            Toggle("Include Videos", isOn: setting(\.includeVideos))
                .disabled(isBusy)
            Toggle("Background Sync", isOn: setting(\.backgroundSyncEnabled))
                .disabled(!backup.configuration.isEnabled)
        } header: {
            Text("Options")
        } footer: {
            Text("Automatic Backup runs whenever you open Lightwell. Background Sync adds short runs that iOS schedules in between; keep the app open for a first or large backup.")
        }
    }

    private func setting(
        _ key: any WritableKeyPath<BackupConfiguration, Bool> & Sendable,
        changed: @escaping @MainActor (Bool) -> Void = { _ in }
    ) -> Binding<Bool> {
        Binding(
            get: { backup.configuration[keyPath: key] },
            set: { next in
                Haptics.selection()
                backup.updateConfiguration { $0[keyPath: key] = next }
                changed(next)
            }
        )
    }

    /// The selection belongs to the numbers and the run on screen.
    private var isBusy: Bool { backup.isBackingUp || backup.isScanning }

    private var albumsSection: some View {
        Section {
            ForEach(backup.missingAlbumIdentifiers, id: \.self) { albumID in
                HStack {
                    Label(
                        backup.hasLimitedAccess ? "Album not visible to Lightwell" : "Album no longer available",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove", role: .destructive) {
                        if backup.configuration.selectedAlbumIdentifiers.count == 1 {
                            albumToRemove = albumID
                        } else {
                            backup.toggleAlbumSelection(albumID)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
                }
            }
            if backup.availableAlbums.isEmpty {
                Text("No local albums found.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(backup.availableAlbums) { album in
                    let isSelected = backup.configuration.selectedAlbumIdentifiers.contains(album.id)
                    Button {
                        Haptics.selection()
                        backup.toggleAlbumSelection(album.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title)
                                    .foregroundStyle(.primary)
                                Text(counted(album.assetCount, "item"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .font(.title3)
                        }
                    }
                    .disabled(isBusy)
                }
            }
        } header: {
            Text("Albums to Back Up")
        } footer: {
            Text("Leave all albums unchecked to back up your entire photo library. Edited photos are backed up as you see them in Photos. Not included: hidden photos, the RAW half of RAW+JPEG pairs, and burst photos you did not pick.")
        }
    }

    private func metricColumn(title: String, value: Int, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value.formatted())
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(color)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var ringProgress: Double {
        if backup.isBackingUp {
            return max(0.08, backup.progress)
        }
        if backup.hasLibraryAccess, let summary = backup.summary, summary.totalOnDevice > 0 {
            return Double(summary.onServer) / Double(summary.totalOnDevice)
        }
        return 0.0
    }

    private var ringColor: Color {
        if isBusy || !backup.hasLibraryAccess { return .accentColor }
        if let summary = backup.summary, summary.missing > 0 { return .orange }
        return backup.isEverythingBackedUp ? .green : .accentColor
    }

    private var ringSymbol: String {
        if backup.isBackingUp { return "arrow.up" }
        if backup.isScanning { return "magnifyingglass" }
        return backup.hasLibraryAccess && backup.isEverythingBackedUp ? "checkmark" : "icloud.and.arrow.up"
    }

    private var headerTitle: String {
        if backup.isBackingUp {
            guard backup.totalQueuedCount > 0 else { return "Preparing Backup…" }
            return "Backing Up (\(backup.processedCount.formatted())/\(backup.totalQueuedCount.formatted()))"
        }
        if backup.isScanning { return "Checking Library…" }
        if backup.pausedUntil != nil { return "Backup Paused" }
        return backup.configuration.isEnabled ? "Backup Enabled" : "Camera Roll Backup"
    }

    private var headerSubtitle: String {
        if let pausedUntil = backup.pausedUntil {
            return "Automatic Backup continues after \(pausedUntil.formatted(date: .omitted, time: .shortened))."
        }
        if let host = appState.accountStore.resolvedActiveURL?.host() {
            return "Syncs directly to \(host)"
        }
        return "Back up your iPhone & iPad library"
    }
}
