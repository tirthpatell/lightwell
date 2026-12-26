#if canImport(LocalAuthentication)
import Foundation
import LocalAuthentication
import Observation

/// Optional Face ID / Touch ID / Passcode privacy lock for Lightwell.
@MainActor
@Observable
public final class BiometricLockService {
    private let enabledKey = "lightwell.biometricLockEnabled.v1"

    public private(set) var isEnabled: Bool
    public private(set) var isLocked: Bool = false
    @ObservationIgnored private var isAuthenticating = false
    /// The Face ID prompt itself makes the app inactive and active again. Without this, cancelling it would
    /// bring it straight back.
    @ObservationIgnored private var shouldPromptOnActivation = true

    public init() {
        let saved = UserDefaults.standard.bool(forKey: enabledKey)
        self.isEnabled = saved
        self.isLocked = saved
    }

    /// False when the device has no passcode.
    public var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    public var biometryDisplayName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    public var biometrySystemImage: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.shield"
        }
    }

    public func lockIfEnabled() {
        guard isEnabled else { return }
        isLocked = true
        shouldPromptOnActivation = true
    }

    /// Call when the app becomes active.
    public func unlockOnActivation() async {
        guard isLocked, shouldPromptOnActivation else { return }
        shouldPromptOnActivation = false
        await unlock()
    }

    public func unlock() async {
        do {
            if try await authenticate(reason: "Unlock Lightwell to view your photo library.") { isLocked = false }
        } catch LAError.passcodeNotSet {
            // The passcode was removed, which takes the passcode. Nothing is left to unlock with.
            isEnabled = false
            isLocked = false
            UserDefaults.standard.set(false, forKey: enabledKey)
        } catch {}
    }

    /// Turning the lock on or off needs the owner. Returns false when that failed or the device has no passcode.
    public func setEnabled(_ enabled: Bool) async -> Bool {
        guard enabled != isEnabled else { return true }
        let reason = enabled ? "Confirm it’s you to turn on the lock." : "Confirm it’s you to turn off the lock."
        guard (try? await authenticate(reason: reason)) == true else { return false }
        isEnabled = enabled
        isLocked = false
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        return true
    }

    private func authenticate(reason: String) async throws -> Bool {
        guard !isAuthenticating else { return false }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"
        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}
#endif
