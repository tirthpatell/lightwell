import LightwellApple
import LightwellCore
import SwiftUI
import UIKit

/// High-performance SwiftUI image view backed by `ImagePipeline` with instant ThumbHash placeholders.
struct AsyncAssetImage: View {
    @Environment(AppState.self) private var appState

    let resourceID: String
    let variant: ImagePipeline.RequestKey.Variant
    let thumbhash: String?
    let maxPixelSize: Int
    var contentMode: ContentMode = .fill
    /// For photos in the Locked Folder: never written to disk.
    var isPrivate = false
    /// Tells image versions apart where there is no thumbhash (faces).
    var version: String?

    @State private var loadedImage: UIImage?
    @State private var placeholderImage: UIImage?
    @State private var shownTaskID: String?

    var body: some View {
        Group {
            if contentMode == .fill {
                Color(.secondarySystemFill)
                    .overlay {
                        if let image = loadedImage ?? placeholderImage {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .clipped()
            } else {
                ZStack {
                    if let image = loadedImage ?? placeholderImage {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    } else {
                        Rectangle()
                            .fill(Color(.secondarySystemFill))
                    }
                }
            }
        }
        .task(id: taskID) {
            await load()
        }
    }

    private var taskID: String {
        "\(appState.activeAccount?.id.uuidString ?? "none")|\(resourceID)|\(variant.rawValue)|\(maxPixelSize)|\(version ?? thumbhash ?? "")"
    }

    private func load() async {
        // A reused view must not keep showing the previous photo while the new one loads.
        if shownTaskID != taskID {
            shownTaskID = taskID
            loadedImage = nil
            placeholderImage = nil
        }
        guard let account = appState.activeAccount,
              let client = appState.activeClient
        else { return }

        let key = ImagePipeline.RequestKey(
            accountID: account.id,
            resourceID: resourceID,
            variant: variant,
            maxPixelSize: maxPixelSize,
            isPrivate: isPrivate,
            version: version ?? thumbhash
        )

        if let cached = appState.imagePipeline.cachedImage(for: key) {
            loadedImage = cached
            return
        }

        if loadedImage == nil, placeholderImage == nil, let thumbhash {
            placeholderImage = appState.imagePipeline.thumbHashImage(for: thumbhash)
        }

        do {
            let img = try await appState.imagePipeline.image(for: key, client: client)
            if !Task.isCancelled {
                loadedImage = img
            }
        } catch {
            // Leave ThumbHash or neutral placeholder visible on transient errors
        }
    }
}
