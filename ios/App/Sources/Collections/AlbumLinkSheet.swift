import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// Copies a public link to an album, or creates one after saying what it gives away.
struct AlbumLinkSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let album: Album

    /// Links to this album that still work. Nil until loaded.
    @State private var existingLinks: [SharedLink]?
    @State private var loadError: String?
    @State private var expiresInDays = 0
    @State private var password = ""
    @State private var includesDetails = false
    @State private var isCreating = false

    var body: some View {
        NavigationStack {
            Group {
                if let existingLinks {
                    form(existingLinks)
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
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Share Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                await load()
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func form(_ links: [SharedLink]) -> some View {
        Form {
            ForEach(links) { link in
                Section {
                    LabeledContent("Expires", value: link.expirationDate?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                    if let password = link.password, link.hasPassword {
                        LabeledContent("Password", value: password)
                            .textSelection(.enabled)
                    }
                    Button("Copy Link") { copy(link) }
                } header: {
                    Text("Existing Link")
                } footer: {
                    if link.hasPassword {
                        Text("People who open this link are asked for the password.")
                    }
                }
            }

            Section {
                Picker("Expires", selection: $expiresInDays) {
                    Text("Never").tag(0)
                    Text("In 1 Day").tag(1)
                    Text("In 7 Days").tag(7)
                    Text("In 30 Days").tag(30)
                }
                TextField("Password (optional)", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Include Location and Details", isOn: $includesDetails)
                Button(isCreating ? "Creating…" : "Create and Copy Link") {
                    Task { await create() }
                }
                .disabled(isCreating)
            } header: {
                Text("New Link")
            } footer: {
                Text(
                    "Anyone with the link can view this album without signing in. "
                        + (includesDetails
                            ? "They can also download the originals and see their dates, cameras and locations."
                            : "Location and details are not shown, and downloads are off.")
                        + " You can revoke the link under Shared Links."
                )
            }
        }
    }

    private func load() async {
        guard let client = appState.activeClient else { return }
        loadError = nil
        do {
            existingLinks = try await client.fetchSharedLinks().filter {
                $0.album?.id == album.id && !$0.isExpired && !$0.allowUpload
            }
        } catch is CancellationError {
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func create() async {
        guard let client = appState.activeClient else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            let expiry = expiresInDays > 0 ? Date(timeIntervalSinceNow: Double(expiresInDays) * 86_400) : nil
            let link = try await client.createSharedLink(
                CreateSharedLinkRequest(
                    type: "ALBUM",
                    albumId: album.id,
                    description: album.albumName,
                    allowDownload: includesDetails,
                    showMetadata: includesDetails,
                    expiresAt: expiry,
                    password: password.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
            copy(link)
            Task { await appState.refreshActiveAccountMetadata() }
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }

    private func copy(_ link: SharedLink) {
        guard let url = appState.publicShareURL(for: link) else { return }
        UIPasteboard.general.string = url.absoluteString
        Haptics.success()
        appState.showToast(
            link.hasPassword ? "Link copied. It asks for a password." : "Album share link copied",
            icon: "link"
        )
        dismiss()
    }
}
