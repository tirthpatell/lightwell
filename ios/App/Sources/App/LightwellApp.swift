import SwiftUI

@main
struct LightwellApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            RootNavigationView()
                .environment(appState)
        }
    }
}
