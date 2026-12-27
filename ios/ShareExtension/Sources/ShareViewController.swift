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
    @State private var restoredCount = 0
    @State private var failedCount = 0
    @State private var totalCount = 0
    @State private var isFinished = false
    @State private var errorMessage: String?

    private var settledCount: Int { uploadedCount + duplicateCount + restoredCount }

    private var hasFailure: Bool { errorMessage != nil || failedCount > 0 }

    private var headingText: String {
        if !isFinished {
            return "Uploading to Immich"
        }
        guard hasFailure else { return "Upload Complete" }
        return settledCount > 0 ? "Some Items Weren’t Uploaded" : "Couldn’t Upload"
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
                        Image(systemName: hasFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(hasFailure ? .orange : .green)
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
                    ProgressView(value: Double(settledCount + failedCount), total: Double(totalCount))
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
        UploadBodyWriter.removeLeftovers()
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
            statusText = "Uploading \(index + 1) of \(providers.count) to \(client.baseURL.host() ?? account.hostDisplayName)…"
            if let file = await SharedMediaLoader.load(item, index: index) {
                defer { try? FileManager.default.removeItem(at: file.url) }
                do {
                    switch try await MediaFileUploader.upload(fileURL: file.url, metadata: file.metadata, using: client) {
                    case .duplicate, .inTrash: duplicateCount += 1
                    case .uploaded: uploadedCount += 1
                    case .restored: restoredCount += 1
                    }
                    tellApp()
                } catch let error as QuotaExceededError {
                    // The rest would be sent only to be refused, too.
                    failedCount += providers.count - index
                    firstFailureReason = error.localizedDescription
                    break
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

        var parts: [String] = []
        if uploadedCount > 0 { parts.append("\(uploadedCount) uploaded") }
        if duplicateCount > 0 { parts.append("\(duplicateCount) already on server") }
        if restoredCount > 0 { parts.append("\(restoredCount) restored from the server’s trash") }
        if failedCount > 0 { parts.append("\(failedCount) failed") }
        statusText = ([parts.joined(separator: " • ")] + [firstFailureReason].compactMap { $0 }).joined(separator: "\n")
        if failedCount == 0 {
            Haptics.success()
        } else if settledCount > 0 {
            Haptics.warning()
        } else {
            Haptics.error()
        }
        isFinished = true
    }

    /// The app reads this when it comes to the front, and reloads its timeline.
    private func tellApp() {
        guard uploadedCount + restoredCount > 0 else { return }
        UserDefaults(suiteName: WidgetSnapshotStore.appGroupIdentifier)?.set(true, forKey: "lightwell.sharedUpload.v1")
    }

    private func collectMediaProviders() -> [SharedItem] {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return [] }
        var list: [SharedItem] = []
        for item in items {
            for provider in item.attachments ?? [] {
                // First the image: a Live Photo can offer both.
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    list.append(SharedItem(provider: provider, type: .image))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    list.append(SharedItem(provider: provider, type: .movie))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    list.append(SharedItem(provider: provider, type: .fileURL))
                }
            }
        }
        return list
    }
}

/// Item providers may be used from any thread but are not marked so.
private struct SharedItem: @unchecked Sendable {
    let provider: NSItemProvider
    let type: UTType
}

/// Turns shared items into files. Extensions are killed at about 120 MB, so nothing is loaded into memory,
/// and the item providers call back on their own queues, so none of this may be tied to the main actor.
private enum SharedMediaLoader {
    static func load(_ item: SharedItem, index: Int) async -> PickedMediaFile? {
        let (provider, type) = (item.provider, item.type)
        if type == .fileURL {
            return await loadFileURL(provider, index: index)
        }
        if let file = await loadFile(provider, type: type, index: index) {
            return file
        }
        // Screenshots shared from the editor exist only as an image object.
        return type == .image ? await loadImageObject(provider, index: index) : nil
    }

    private static func loadFile(_ provider: NSItemProvider, type: UTType, index: Int) async -> PickedMediaFile? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable url, _ in
                continuation.resume(returning: url.flatMap { copy($0, isVideo: type == .movie, index: index) })
            }
        }
    }

    private static func loadFileURL(_ provider: NSItemProvider, index: Int) async -> PickedMediaFile? {
        let url: URL? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                continuation.resume(returning: url)
            }
        }
        guard let url, let type = UTType(filenameExtension: url.pathExtension),
              type.conforms(to: .image) || type.conforms(to: .movie)
        else { return nil }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        return copy(url, isVideo: type.conforms(to: .movie), index: index)
    }

    private static func loadImageObject(_ provider: NSItemProvider, index: Int) async -> PickedMediaFile? {
        guard provider.canLoadObject(ofClass: UIImage.self) else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: UIImage.self) { @Sendable object, _ in
                continuation.resume(returning: (object as? UIImage)?.jpegData(compressionQuality: 0.92))
            }
        }
        guard let data, let url = try? newFileURL(extension: "jpg"), (try? data.write(to: url)) != nil else { return nil }
        return describe(url, name: "", isVideo: false, index: index)
    }

    /// The system removes its file when the callback returns.
    private static func copy(_ source: URL, isVideo: Bool, index: Int) -> PickedMediaFile? {
        let fallback = isVideo ? "mp4" : "jpg"
        let ext = source.pathExtension.isEmpty ? fallback : source.pathExtension
        guard let url = try? newFileURL(extension: ext),
              (try? FileManager.default.copyItem(at: source, to: url)) != nil
        else { return nil }
        // The server refuses names without an extension.
        let name = source.pathExtension.isEmpty ? "\(source.lastPathComponent).\(ext)" : source.lastPathComponent
        return describe(url, name: name, isVideo: isVideo, index: index)
    }

    private static func newFileURL(extension ext: String) throws -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
    }

    private static func describe(_ url: URL, name: String, isVideo: Bool, index: Int) -> PickedMediaFile {
        let created = MediaFileUploader.creationDate(of: url)
        return PickedMediaFile(
            url: url,
            metadata: UploadMetadata(
                filename: name.isEmpty
                    ? "Shared_\(Int(created.timeIntervalSince1970))_\(index).\(url.pathExtension)"
                    : name,
                mimeType: MediaFileUploader.mimeType(forExtension: url.pathExtension, isVideo: isVideo),
                createdAt: created,
                modifiedAt: created
            )
        )
    }
}
