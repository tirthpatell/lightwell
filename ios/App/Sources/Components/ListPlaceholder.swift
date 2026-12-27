import SwiftUI

/// Stands in for an empty list: says "there is nothing" only when the server has said so.
struct ListPlaceholder<Empty: View>: View {
    @Environment(AppState.self) private var appState

    let list: LibraryList
    @ViewBuilder let empty: Empty

    var body: some View {
        switch appState.loadState(of: list) {
        case .loaded:
            empty
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label("Unable to Load", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check the connection to your Immich server.")
            } actions: {
                Button("Try Again") { Task { await appState.refreshActiveAccountMetadata() } }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
