import LightwellApple
import LightwellCore
import SwiftUI

struct SignInView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    var isModal: Bool = false

    @State private var serverURLInput = ""
    @State private var localServerURLInput = ""
    @State private var showAdvancedServer = false
    @State private var authMode: AuthMethod = .sessionToken
    @State private var email = ""
    @State private var password = ""
    @State private var apiKey = ""

    @State private var detectedVersion: ServerVersion?
    @State private var isCheckingServer = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    brandHeader
                        .padding(.top, isModal ? 12 : 36)

                    VStack(spacing: 20) {
                        serverSection
                        credentialsSection

                        if let errorMessage {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(errorMessage)
                                    .font(.subheadline)
                                    .foregroundStyle(.red)
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        Button {
                            Task { await submit() }
                        } label: {
                            HStack(spacing: 10) {
                                if isSubmitting {
                                    ProgressView()
                                        .tint(.white)
                                }
                                Text(isSubmitting ? "Connecting…" : "Sign In")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(!canSubmit || isSubmitting)
                    }
                    .frame(maxWidth: 460)

                    footerAttribution
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isModal ? "Add Server" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isModal {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
        }
    }

    private var brandHeader: some View {
        VStack(spacing: 14) {
            LightwellEmblem(size: 76)
                .shadow(color: Color.black.opacity(0.16), radius: 14, y: 6)

            VStack(spacing: 4) {
                Text("Lightwell")
                    .font(.largeTitle.bold())
                Text("Unofficial client for self-hosted Immich")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SERVER")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let version = detectedVersion {
                    Label("Immich \(version.formatted)", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                } else if isCheckingServer {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "server.rack")
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    TextField("https://photos.example.com", text: $serverURLInput)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.URL)
                        .submitLabel(.next)
                        .onChange(of: serverURLInput) { _, _ in
                            detectedVersion = nil
                        }

                    if !serverURLInput.isEmpty {
                        Button("Verify") {
                            Task { await probeServer() }
                        }
                        .font(.subheadline.weight(.medium))
                        .disabled(isCheckingServer)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)

                if showAdvancedServer {
                    Divider().padding(.leading, 46)
                    HStack(spacing: 10) {
                        Image(systemName: "wifi")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField("Local URL (optional, e.g. http://192.168.1.10:2283)", text: $localServerURLInput)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            Button {
                withAnimation(.snappy) { showAdvancedServer.toggle() }
            } label: {
                Label(
                    showAdvancedServer ? "Hide Local Network URL" : "Add Local Network URL",
                    systemImage: showAdvancedServer ? "chevron.up" : "plus.circle"
                )
                .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 4)
        }
    }

    private var credentialsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Sign-in Method", selection: $authMode) {
                Text("Account").tag(AuthMethod.sessionToken)
                Text("API Key").tag(AuthMethod.apiKey)
            }
            .pickerStyle(.segmented)

            VStack(spacing: 0) {
                if authMode == .sessionToken {
                    HStack(spacing: 10) {
                        Image(systemName: "envelope")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        TextField("Email", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.username)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)

                    Divider().padding(.leading, 46)

                    HStack(spacing: 10) {
                        Image(systemName: "lock")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .onSubmit {
                                if canSubmit { Task { await submit() } }
                            }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        SecureField("Immich API Key", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit {
                                if canSubmit { Task { await submit() } }
                            }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var footerAttribution: some View {
        Text("Lightwell connects directly to your self-hosted Immich instance. No data is sent to third-party servers.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 380)
    }

    private var canSubmit: Bool {
        guard !serverURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch authMode {
        case .sessionToken:
            return !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
        case .apiKey:
            return !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func probeServer() async {
        errorMessage = nil
        isCheckingServer = true
        defer { isCheckingServer = false }
        do {
            let url = try ServerURLNormalizer.normalize(serverURLInput)
            let client = ImmichClient(baseURL: url)
            detectedVersion = try await client.fetchServerVersion()
        } catch {
            detectedVersion = nil
            errorMessage = error.localizedDescription
        }
    }

    private func submit() async {
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let url = try ServerURLNormalizer.normalize(serverURLInput)
            let localURL: URL? = localServerURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : try ServerURLNormalizer.normalize(localServerURLInput)

            let unauthClient = ImmichClient(baseURL: url)
            let version = try? await unauthClient.fetchServerVersion()

            let account: ServerAccount
            let secret: String

            switch authMode {
            case .sessionToken:
                let response = try await unauthClient.login(
                    email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: password
                )
                secret = response.accessToken
                account = ServerAccount(
                    serverURL: url,
                    localServerURL: localURL,
                    preferLocalURL: false,
                    userID: response.userId,
                    email: response.userEmail,
                    displayName: response.name,
                    isAdmin: response.isAdmin,
                    authMethod: .sessionToken,
                    serverVersion: version?.formatted
                )
            case .apiKey:
                let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let keyClient = ImmichClient(
                    baseURL: url,
                    credentials: ImmichCredentials(method: .apiKey, secret: trimmedKey)
                )
                let profile = try await keyClient.fetchCurrentUser()
                secret = trimmedKey
                account = ServerAccount(
                    serverURL: url,
                    localServerURL: localURL,
                    preferLocalURL: false,
                    userID: profile.id,
                    email: profile.email,
                    displayName: profile.name,
                    isAdmin: profile.isAdmin ?? false,
                    authMethod: .apiKey,
                    serverVersion: version?.formatted
                )
            }

            try appState.accountStore.addAccount(account, secret: secret, makeActive: true)
            appState.timelineReloadToken = UUID()
            await appState.refreshActiveAccountMetadata()
            if isModal {
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Pure SwiftUI geometric rendering of the Lightwell stepped light-shaft icon.
struct LightwellEmblem: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.055, green: 0.094, blue: 0.180), Color(red: 0.086, green: 0.141, blue: 0.267)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            stepRect(x: 0.11, y: 0.14, s: 0.77, r: 0.17, color: Color(red: 0.110, green: 0.188, blue: 0.345))
            stepRect(x: 0.22, y: 0.17, s: 0.62, r: 0.145, color: Color(red: 0.180, green: 0.298, blue: 0.502))
            stepRect(x: 0.34, y: 0.20, s: 0.47, r: 0.115, color: Color(red: 0.329, green: 0.478, blue: 0.682))
            stepRect(x: 0.46, y: 0.23, s: 0.32, r: 0.085, color: Color(red: 0.761, green: 0.824, blue: 0.878))
            stepRect(x: 0.55, y: 0.255, s: 0.20, r: 0.056, color: Color(red: 1.0, green: 0.976, blue: 0.910))
                .shadow(color: Color(red: 1.0, green: 0.88, blue: 0.62).opacity(0.65), radius: size * 0.08)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }

    private func stepRect(x: CGFloat, y: CGFloat, s: CGFloat, r: CGFloat, color: Color) -> some View {
        GeometryReader { _ in
            RoundedRectangle(cornerRadius: size * r, style: .continuous)
                .fill(color)
                .frame(width: size * s, height: size * s)
                .offset(x: size * x, y: size * y)
                .shadow(color: .black.opacity(0.25), radius: size * 0.02, x: -size * 0.01, y: size * 0.012)
        }
    }
}
