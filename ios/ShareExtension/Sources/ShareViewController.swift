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

private struct LoadedSharedMedia: Sendable {
    let data: Data
    let filename: String
    let mimeType: String
    let createdAt: Date
    let modifiedAt: Date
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

    private var hasFailureOnly: Bool {
        errorMessage != nil || (isFinished && failedCount > 0 && uploadedCount == 0 && duplicateCount == 0)
    }

    private var headingText: String {
        if !isFinished {
            return "Uploading to Immich"
        }
        return hasFailureOnly ? "Couldn’t Upload" : "Upload Complete"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 72, height: 72)
                    if isFinished {
                        Image(systemName: hasFailureOnly ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(hasFailureOnly ? .orange : .green)
                    } else {
                        ProgressView()
                            .scaleEffect(1.3)
                    }
                }

                VStack(spacing: 6) {
                    Text(headingText)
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
        accountStore.reloadFromSharedStorage()
        guard let account = accountStore.activeAccount else {
            errorMessage = "Open Lightwell once to sync your signed-in account, then try sharing again."
            isFinished = true
            return
        }

        _ = await accountStore.resolveActiveEndpoint()
        guard let client = accountStore.activeClient() else {
            errorMessage = "Saved credentials for \(account.hostDisplayName) weren’t accessible. Open Lightwell once and try again."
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

        var firstFailureReason: String?
        for (index, item) in providers.enumerated() {
            statusText = "Uploading \(index + 1) of \(providers.count) to \(account.hostDisplayName)…"
            if let loaded = await loadMediaData(from: item.provider, type: item.type, index: index) {
                let sha1 = Insecure.SHA1.hash(data: loaded.data).map { String(format: "%02x", $0) }.joined()
                do {
                    let resp = try await client.uploadAsset(
                        data: loaded.data,
                        filename: loaded.filename,
                        mimeType: loaded.mimeType,
                        createdAt: loaded.createdAt,
                        modifiedAt: loaded.modifiedAt,
                        sha1Hex: sha1
                    )
                    if resp.status == "duplicate" {
                        duplicateCount += 1
                    } else {
                        uploadedCount += 1
                    }
                } catch {
                    failedCount += 1
                    if firstFailureReason == nil {
                        firstFailureReason = error.localizedDescription
                    }
                }
            } else {
                failedCount += 1
                if firstFailureReason == nil {
                    firstFailureReason = "Unable to read shared media file."
                }
            }
        }

        if failedCount > 0 && uploadedCount == 0 && duplicateCount == 0 {
            errorMessage = firstFailureReason ?? "Failed to upload \(failedCount) item\(failedCount == 1 ? "" : "s")."
            Haptics.error()
        } else {
            var parts: [String] = []
            if uploadedCount > 0 { parts.append("\(uploadedCount) uploaded") }
            if duplicateCount > 0 { parts.append("\(duplicateCount) already on server") }
            if failedCount > 0 { parts.append("\(failedCount) failed") }
            statusText = parts.isEmpty ? "Done." : parts.joined(separator: " • ")
            Haptics.success()
        }
        isFinished = true
    }

    private func collectMediaProviders() -> [(provider: NSItemProvider, type: UTType)] {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return [] }
        var list: [(NSItemProvider, UTType)] = []
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    list.append((provider, .movie))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    list.append((provider, .image))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    list.append((provider, .fileURL))
                }
            }
        }
        return list
    }

    private func loadMediaData(
        from provider: NSItemProvider,
        type: UTType,
        index: Int
    ) async -> LoadedSharedMedia? {
        if type == .fileURL {
            return await loadViaFileURLItem(from: provider, index: index)
        }
        if let fromFile = await loadViaFileRepresentation(from: provider, type: type, index: index) {
            return fromFile
        }
        if let fromData = await loadViaDataRepresentation(from: provider, type: type, index: index) {
            return fromData
        }
        if type == .image {
            return await loadViaUIImage(from: provider, index: index)
        }
        return nil
    }

    private func loadViaFileURLItem(
        from provider: NSItemProvider,
        index: Int
    ) async -> LoadedSharedMedia? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let url = item as? URL {
                    resolvedURL = url
                } else if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    resolvedURL = nil
                }
                guard let url = resolvedURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }

                let ext = url.pathExtension
                let utType = UTType(filenameExtension: ext)
                guard let utType, utType.conforms(to: .image) || utType.conforms(to: .movie),
                      let data = try? Data(contentsOf: url), !data.isEmpty
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let created = (attrs?[.creationDate] as? Date) ?? Date()
                let modified = (attrs?[.modificationDate] as? Date) ?? created
                let name = url.lastPathComponent.isEmpty
                    ? "Shared_\(Int(Date().timeIntervalSince1970))_\(index).\(ext)"
                    : url.lastPathComponent
                let mime = utType.preferredMIMEType ?? (utType.conforms(to: .movie) ? "video/mp4" : "image/jpeg")

                continuation.resume(
                    returning: LoadedSharedMedia(
                        data: data,
                        filename: name,
                        mimeType: mime,
                        createdAt: created,
                        modifiedAt: modified
                    )
                )
            }
        }
    }

    private func loadViaFileRepresentation(
        from provider: NSItemProvider,
        type: UTType,
        index: Int
    ) async -> LoadedSharedMedia? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url, let data = try? Data(contentsOf: url), !data.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                let created = (attrs?[.creationDate] as? Date) ?? Date()
                let modified = (attrs?[.modificationDate] as? Date) ?? created

                let fallbackExt = (type == .movie) ? "mp4" : "jpg"
                let ext = url.pathExtension.isEmpty ? fallbackExt : url.pathExtension
                let name = url.lastPathComponent.isEmpty
                    ? "Shared_\(Int(Date().timeIntervalSince1970))_\(index).\(ext)"
                    : url.lastPathComponent
                let mime = UTType(filenameExtension: ext)?.preferredMIMEType
                    ?? (type == .movie ? "video/mp4" : "image/jpeg")

                continuation.resume(
                    returning: LoadedSharedMedia(
                        data: data,
                        filename: name,
                        mimeType: mime,
                        createdAt: created,
                        modifiedAt: modified
                    )
                )
            }
        }
    }

    private func loadViaDataRepresentation(
        from provider: NSItemProvider,
        type: UTType,
        index: Int
    ) async -> LoadedSharedMedia? {
        guard type != .fileURL else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                guard let data, !data.isEmpty else {
                    continuation.resume(returning: nil)
                    return
                }
                let ext = (type == .movie) ? "mp4" : "jpg"
                let mime = (type == .movie) ? "video/mp4" : "image/jpeg"
                let now = Date()
                continuation.resume(
                    returning: LoadedSharedMedia(
                        data: data,
                        filename: "Shared_\(Int(now.timeIntervalSince1970))_\(index).\(ext)",
                        mimeType: mime,
                        createdAt: now,
                        modifiedAt: now
                    )
                )
            }
        }
    }

    private func loadViaUIImage(
        from provider: NSItemProvider,
        index: Int
    ) async -> LoadedSharedMedia? {
        guard provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage,
                      let data = image.jpegData(compressionQuality: 0.92),
                      !data.isEmpty
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let now = Date()
                continuation.resume(
                    returning: LoadedSharedMedia(
                        data: data,
                        filename: "Shared_\(Int(now.timeIntervalSince1970))_\(index).jpg",
                        mimeType: "image/jpeg",
                        createdAt: now,
                        modifiedAt: now
                    )
                )
            }
        }
    }
}
