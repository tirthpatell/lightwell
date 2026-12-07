import CryptoKit
import LightwellApple
import LightwellCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// iOS Share Sheet Extension allowing users to upload photos and videos directly
/// to their active self-hosted Immich server from Apple Photos, Files, or Safari.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let host = UIHostingController(
            rootView: ShareUploadSheetView(
                extensionContext: extensionContext,
                onDismiss: { [weak self] in
                    self?.extensionContext?.completeRequest(returningItems: nil)
                }
            )
        )
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }
}

private struct ShareUploadSheetView: View {
    let extensionContext: NSExtensionContext?
    let onDismiss: () -> Void

    @State private var accountStore = AccountStore()
    @State private var statusText = "Preparing shared media…"
    @State private var uploadedCount = 0
    @State private var duplicateCount = 0
    @State private var failedCount = 0
    @State private var totalCount = 0
    @State private var isFinished = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 72, height: 72)
                    if isFinished {
                        Image(systemName: errorMessage == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(errorMessage == nil ? .green : .orange)
                    } else {
                        ProgressView()
                            .scaleEffect(1.3)
                    }
                }

                VStack(spacing: 6) {
                    Text(isFinished ? "Upload Complete" : "Uploading to Immich")
                        .font(.title3.bold())
                    Text(errorMessage ?? statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if totalCount > 0 && !isFinished {
                    ProgressView(value: Double(uploadedCount + duplicateCount + failedCount), total: Double(totalCount))
                        .padding(.horizontal, 36)
                }

                Spacer()

                if isFinished {
                    Button("Done") {
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.bottom, 16)
                }
            }
            .padding(24)
            .navigationTitle("Lightwell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { onDismiss() }
                }
            }
            .task {
                await runUpload()
            }
        }
    }

    private func runUpload() async {
        _ = await accountStore.resolveActiveEndpoint()
        guard let client = accountStore.activeClient() else {
            errorMessage = "Open Lightwell and sign in to your Immich server first."
            isFinished = true
            return
        }

        let providers = collectMediaProviders()
        totalCount = providers.count
        guard !providers.isEmpty else {
            errorMessage = "No supported photos or videos were shared."
            isFinished = true
            return
        }

        for (index, item) in providers.enumerated() {
            statusText = "Uploading item \(index + 1) of \(providers.count)…"
            if let loaded = await loadMediaData(from: item.provider, type: item.type, index: index) {
                let sha1 = Insecure.SHA1.hash(data: loaded.data).map { String(format: "%02x", $0) }.joined()
                do {
                    let resp = try await client.uploadAsset(
                        data: loaded.data,
                        filename: loaded.filename,
                        mimeType: loaded.mimeType,
                        createdAt: Date(),
                        modifiedAt: Date(),
                        sha1Hex: sha1
                    )
                    if resp.status == "duplicate" {
                        duplicateCount += 1
                    } else {
                        uploadedCount += 1
                    }
                } catch {
                    failedCount += 1
                }
            } else {
                failedCount += 1
            }
        }

        var parts: [String] = []
        if uploadedCount > 0 { parts.append("\(uploadedCount) uploaded") }
        if duplicateCount > 0 { parts.append("\(duplicateCount) already on server") }
        if failedCount > 0 { parts.append("\(failedCount) failed") }
        statusText = parts.isEmpty ? "Done." : parts.joined(separator: " • ")
        Haptics.success()
        isFinished = true
    }

    private func collectMediaProviders() -> [(provider: NSItemProvider, type: UTType)] {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return [] }
        var list: [(NSItemProvider, UTType)] = []
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    list.append((provider, .image))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    list.append((provider, .movie))
                }
            }
        }
        return list
    }

    private func loadMediaData(
        from provider: NSItemProvider,
        type: UTType,
        index: Int
    ) async -> (data: Data, filename: String, mimeType: String)? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url, let data = try? Data(contentsOf: url) else {
                    continuation.resume(returning: nil)
                    return
                }
                let ext = url.pathExtension.isEmpty ? (type == .movie ? "mp4" : "jpg") : url.pathExtension
                let name = url.lastPathComponent.isEmpty ? "Shared_\(Int(Date().timeIntervalSince1970))_\(index).\(ext)" : url.lastPathComponent
                let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? (type == .movie ? "video/mp4" : "image/jpeg")
                continuation.resume(returning: (data, name, mime))
            }
        }
    }
}
