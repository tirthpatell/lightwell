#if canImport(LocalAuthentication)
import Foundation
import LocalAuthentication
import Observation

/// Optional Face ID / Touch ID / Passcode privacy lock for Lightwell.
@MainActor
@Observable
public final class BiometricLockService {
    private let enabledKey = "lightwell.biometricLockEnabled.v1"

    public var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: enabledKey)
            if !isEnabled {
                isLocked = false
            }
        }
    }

    public private(set) var isLocked: Bool = false
    public private(set) var lastError: String?

    public init() {
        let saved = UserDefaults.standard.bool(forKey: enabledKey)
        self.isEnabled = saved
        self.isLocked = saved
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
    }

    public func unlock() async {
        guard isEnabled else {
            isLocked = false
            return
        }
        lastError = nil
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock Lightwell to view your photo library."
            )
            if ok {
                isLocked = false
            }
        } catch {
            lastError = error.localizedDescription
        }
    }
}
#endif
