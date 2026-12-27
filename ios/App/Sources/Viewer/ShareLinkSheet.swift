import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// Creates a public link to one photo, after saying what that means.
struct ShareLinkSheet: View {
    private enum Expiry: Int, CaseIterable, Identifiable {
        case never = 0, day = 1, week = 7, month = 30

        var id: Int { rawValue }

        var title: String {
            rawValue == 0 ? "Never" : "After \(counted(rawValue, "Day"))"
        }

        var date: Date? {
            rawValue == 0 ? nil : Date().addingTimeInterval(TimeInterval(rawValue) * 86_400)
        }
    }

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let item: TimelineItem

    @State private var includesDetails = false
    @State private var expiry = Expiry.never
    @State private var isCreating = false
    @State private var createdURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                if let createdURL {
                    Section {
                        ShareLink("Share Link", item: createdURL)
                        Button("Copy Link", systemImage: "doc.on.doc") {
                            UIPasteboard.general.url = createdURL
                            Haptics.success()
                            appState.showToast("Link copied", icon: "doc.on.doc")
                        }
                    } footer: {
                        Text("The link works until \(expiry == .never ? "" : "it expires or ")you delete it in Shared Links.")
                    }
                } else {
                    Section {
                        Toggle("Include Location and Details", isOn: $includesDetails)
                        Picker("Expires", selection: $expiry) {
                            ForEach(Expiry.allCases) { Text($0.title).tag($0) }
                        }
                    } footer: {
                        Text(
                            "Anyone with the link can view this \(item.isVideo ? "video" : "photo") without signing in. "
                                + (includesDetails
                                    ? "They can also download the original and see its date, camera and location."
                                    : "Location and details are not shown, and downloads are off.")
                        )
                    }
                    .disabled(isCreating)
                }
            }
            .navigationTitle(createdURL == nil ? "Create Share Link" : "Link Created")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if createdURL == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(isCreating)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isCreating ? "Creating…" : "Create") {
                            Task { await create() }
                        }
                        .disabled(isCreating)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(isCreating)
    }

    private func create() async {
        guard let client = appState.activeClient, let accountID = appState.activeAccount?.id else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            let link = try await client.createSharedLink(CreateSharedLinkRequest(
                type: "INDIVIDUAL",
                assetIds: [item.id],
                allowDownload: includesDetails,
                showMetadata: includesDetails,
                expiresAt: expiry.date
            ))
            Haptics.success()
            createdURL = appState.publicShareURL(for: link)
            if let links = try? await client.fetchSharedLinks(), appState.activeAccount?.id == accountID {
                appState.sharedLinks = links
            }
        } catch {
            Haptics.error()
            appState.showError(error)
        }
    }
}
