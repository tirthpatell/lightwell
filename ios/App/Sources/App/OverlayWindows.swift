import SwiftUI
import UIKit

/// Windows above everything SwiftUI presents. A view inside the root hierarchy sits below sheets and
/// full-screen covers, so a lock screen there would leave an open photo visible, and toasts would be hidden.
@MainActor
final class OverlayWindows {
    private weak var scene: UIWindowScene?
    private var lockWindow: UIWindow?
    private var toastWindow: UIWindow?
    private var hideToastTask: Task<Void, Never>?

    func attach(to scene: UIWindowScene) {
        self.scene = scene
    }

    func setLockVisible(_ visible: Bool, appState: AppState) {
        guard visible else {
            lockWindow?.isHidden = true
            lockWindow = nil
            return
        }
        guard lockWindow == nil, let scene else { return }
        // The keyboard would stay on top of the lock.
        scene.windows.forEach { $0.endEditing(true) }
        lockWindow = makeWindow(BiometricLockOverlay().environment(appState), in: scene, level: .alert + 1)
    }

    func toastChanged(appState: AppState) {
        hideToastTask?.cancel()
        if appState.toast != nil {
            guard toastWindow == nil, let scene else { return }
            toastWindow = makeWindow(ToastOverlay().environment(appState), in: scene, level: .normal + 1)
            toastWindow?.isUserInteractionEnabled = false
        } else {
            hideToastTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                toastWindow?.isHidden = true
                toastWindow = nil
            }
        }
    }

    private func makeWindow(_ content: some View, in scene: UIWindowScene, level: UIWindow.Level) -> UIWindow {
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        let window = UIWindow(windowScene: scene)
        window.windowLevel = level
        window.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        return window
    }
}

/// Reports the scene a SwiftUI hierarchy ends up in.
struct WindowSceneReader: UIViewRepresentable {
    let onScene: (UIWindowScene) -> Void

    final class ReaderView: UIView {
        var onScene: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { onScene?(scene) }
        }
    }

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.onScene = onScene
        return view
    }

    func updateUIView(_ uiView: ReaderView, context: Context) {
        uiView.onScene = onScene
    }
}

private struct ToastOverlay: View {
    @Environment(AppState.self) private var appState
    @State private var hasAppeared = false

    var body: some View {
        VStack {
            Spacer()
            if hasAppeared, let toast = appState.toast {
                HStack(spacing: 8) {
                    if let icon = toast.systemImage {
                        Image(systemName: icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(toast.message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
                .padding(.horizontal, 20)
                .padding(.bottom, 76)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(duration: 0.32, bounce: 0.2), value: appState.toast)
        .animation(.spring(duration: 0.32, bounce: 0.2), value: hasAppeared)
        .onAppear { hasAppeared = true }
    }
}

struct BiometricLockOverlay: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            // Opaque: a blurred photo still gives a lot away, also in the app switcher.
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                LightwellEmblem(size: 72)
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)

                if appState.biometricLock.isLocked {
                    VStack(spacing: 6) {
                        Text("Lightwell Locked")
                            .font(.title2.bold())
                        Text("Authenticate to view your photo library.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        Task { await appState.biometricLock.unlock() }
                    } label: {
                        Label(
                            "Unlock with \(appState.biometricLock.biometryDisplayName)",
                            systemImage: appState.biometricLock.biometrySystemImage
                        )
                        .fontWeight(.semibold)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(32)
        }
    }
}
