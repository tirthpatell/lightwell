import AuthenticationServices
import CryptoKit
import Foundation
import LightwellCore
import UIKit

/// Implements Immich's OAuth 2.0 + PKCE mobile sign-in flow using `ASWebAuthenticationSession`.
@MainActor
final class OAuthSessionController: NSObject, ASWebAuthenticationPresentationContextProviding {
    /// Immich's own mobile address: administrators register it, and the server's redirect override replaces only it.
    static let callbackScheme = "app.immich"
    static let redirectURI = "app.immich:///oauth-callback"

    private var activeSession: ASWebAuthenticationSession?

    override init() {
        super.init()
    }

    func signIn(baseURL: URL) async throws -> LoginResponse {
        let state = Self.randomBase64URL(byteCount: 24)
        let verifier = Self.randomBase64URL(byteCount: 32)
        let challenge = Self.sha256Base64URL(verifier)

        let client = ImmichClient(baseURL: baseURL)
        let authResponse = try await client.startOAuth(
            redirectURI: Self.redirectURI,
            state: state,
            codeChallenge: challenge
        )
        guard let authorizeURL = URL(string: authResponse.url) else {
            throw ImmichError.invalidServerURL(authResponse.url)
        }

        let callbackURL = try await runWebAuthSession(url: authorizeURL)
        return try await client.finishOAuth(
            callbackURL: Self.normalized(callbackURL.absoluteString),
            state: state,
            codeVerifier: verifier
        )
    }

    /// Some providers shorten the slashes; the server compares the address literally.
    private static func normalized(_ callback: String) -> String {
        guard let path = callback.range(of: "oauth-callback") else { return callback }
        return redirectURI + callback[path.upperBound...]
    }

    /// Throws `CancellationError` when the user closes the window.
    private func runWebAuthSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Self.callbackScheme
            ) { @Sendable [weak self] callbackURL, error in
                // `@Sendable`: the system does not promise to call this on the main thread.
                Task { @MainActor in
                    self?.activeSession = nil
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        continuation.resume(throwing: CancellationError())
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else {
                        continuation.resume(throwing: ImmichError.invalidResponse)
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                activeSession = nil
                continuation.resume(throwing: ImmichError.invalidResponse)
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in windowScenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                return window
            }
        }
        if let firstScene = windowScenes.first {
            return ASPresentationAnchor(windowScene: firstScene)
        }
        preconditionFailure("No active UIWindowScene available for OAuth presentation.")
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func sha256Base64URL(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
