import BackgroundTasks
import LightwellApple
import SwiftUI

@main
struct LightwellApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootNavigationView()
                .environment(appState)
        }
        .backgroundTask(.appRefresh(PhotoLibraryBackupService.backgroundTaskIdentifier)) {
            await performBackgroundBackup()
        }
    }

    @MainActor
    private func performBackgroundBackup() async {
        guard appState.backupService.configuration.isEnabled,
              appState.backupService.configuration.backgroundSyncEnabled,
              let client = appState.activeClient
        else { return }
        _ = await appState.backupService.startBackup(using: client)
    }
}
