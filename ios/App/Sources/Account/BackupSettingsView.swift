import LightwellApple
import LightwellCore
import Photos
import SwiftUI

/// PhotoKit automatic camera-roll backup center with album selection, Wi-Fi guard,
/// SHA-1 deduplication scan, and animated progress ring.
struct BackupSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var isModal: Bool = true

    var body: some View {
        NavigationStack {
            List {
                statusHeaderSection

                if backup.hasLibraryAccess {
                    actionsSection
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
                await backup.reloadLocalAlbums()
            }
            // iOS suspends the app when the screen locks, which would stop a long backup.
            .onChange(of: backup.isBackingUp, initial: true) { _, isRunning in
                UIApplication.shared.isIdleTimerDisabled = isRunning
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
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

                if backup.summary.totalOnDevice > 0 {
                    HStack(spacing: 0) {
                        metricColumn(title: "On Device", value: "\(backup.summary.totalOnDevice)", color: .primary)
                        Divider().frame(height: 28)
                        metricColumn(title: "Backed Up", value: "\(backup.summary.alreadyBackedUp)", color: .green)
                        Divider().frame(height: 28)
                        metricColumn(title: "Remaining", value: "\(backup.summary.pendingUpload)", color: backup.summary.pendingUpload > 0 ? .orange : .secondary)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 6)
        }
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
                    } else if let url = URL(string: UIApplication.openSettingsURLString) {
                        // iOS asks only once; after that the switch is in Settings.
                        openURL(url)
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
                    backup.cancelBackup()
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
                            Haptics.success()
                            appState.notifyLibraryChanged()
                            appState.showToast("Backed up \(uploaded) item\(uploaded == 1 ? "" : "s")")
                        } else if backup.failedCount > 0 {
                            Haptics.error()
                        }
                    }
                } label: {
                    Label("Back Up Now", systemImage: "icloud.and.arrow.up.fill")
                        .fontWeight(.semibold)
                }
                .disabled(backup.isScanning)

                Button {
                    guard let client = appState.activeClient else { return }
                    Haptics.selection()
                    Task {
                        await backup.scanLibrary(using: client)
                        Haptics.success()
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
            Toggle("Automatic Backup", isOn: Binding(
                get: { backup.configuration.isEnabled },
                set: { next in
                    Haptics.selection()
                    backup.configuration.isEnabled = next
                    backup.saveConfiguration()
                    if next { appState.becameActive() }
                }
            ))

            Toggle("Wi-Fi Only", isOn: Binding(
                get: { backup.configuration.wifiOnly },
                set: { next in
                    Haptics.selection()
                    backup.configuration.wifiOnly = next
                    backup.saveConfiguration()
                }
            ))

            Toggle("Include Videos", isOn: Binding(
                get: { backup.configuration.includeVideos },
                set: { next in
                    Haptics.selection()
                    backup.configuration.includeVideos = next
                    backup.saveConfiguration()
                }
            ))

            Toggle("Background Sync", isOn: Binding(
                get: { backup.configuration.backgroundSyncEnabled },
                set: { next in
                    Haptics.selection()
                    backup.configuration.backgroundSyncEnabled = next
                    backup.saveConfiguration()
                }
            ))
        } header: {
            Text("Options")
        } footer: {
            Text("Automatic Backup runs whenever you open Lightwell. Background Sync adds short runs that iOS schedules in between; keep the app open for a first or large backup.")
        }
    }

    private var albumsSection: some View {
        Section {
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
                                Text("\(album.assetCount) items")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                                .font(.title3)
                        }
                    }
                }
            }
        } header: {
            Text("Albums to Back Up")
        } footer: {
            Text("Leave all albums unchecked to back up your entire Photo Library automatically. Duplicates are skipped via SHA-1 checksum.")
        }
    }

    private func metricColumn(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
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
        if backup.hasLibraryAccess && backup.summary.totalOnDevice > 0 {
            return Double(backup.summary.alreadyBackedUp) / Double(backup.summary.totalOnDevice)
        }
        return 0.0
    }

    private var ringColor: Color {
        if backup.isBackingUp || backup.isScanning { return .accentColor }
        if !backup.hasLibraryAccess { return .accentColor }
        if backup.summary.pendingUpload > 0 { return .orange }
        if backup.summary.totalOnDevice > 0 { return .green }
        return .accentColor
    }

    private var ringSymbol: String {
        if backup.isBackingUp { return "arrow.up" }
        if backup.isScanning { return "magnifyingglass" }
        if !backup.hasLibraryAccess { return "icloud.and.arrow.up" }
        if backup.summary.totalOnDevice > 0 && backup.summary.pendingUpload == 0 { return "checkmark" }
        return "icloud.and.arrow.up"
    }

    private var headerTitle: String {
        if backup.isBackingUp {
            return "Backing Up (\(backup.processedCount)/\(backup.totalQueuedCount))"
        }
        if backup.isScanning { return "Checking Library…" }
        return backup.configuration.isEnabled ? "Backup Enabled" : "Camera Roll Backup"
    }

    private var headerSubtitle: String {
        if let host = appState.activeAccount?.hostDisplayName {
            return "Syncs directly to \(host)"
        }
        return "Back up your iPhone & iPad library"
    }
}
