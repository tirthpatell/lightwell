# Contributing to Lightwell

Thank you for your interest in contributing to **Lightwell**! Lightwell is an independent, open-source native iPhone and iPad client for self-hosted Immich servers.

## Guiding Principles

- **Zero third-party dependencies:** Lightwell relies solely on Apple system frameworks and pure Swift. Please discuss in an issue before proposing any external package dependency.
- **Swift 6 strict concurrency:** Keep `SWIFT_STRICT_CONCURRENCY = complete` warning-free across `LightwellKit`, `Lightwell`, `LightwellWidgets`, and `LightwellShareExtension`.
- **Clean-room & trademark respect:** Never copy source code or proprietary assets from official Immich repositories or other clients. Keep all UI copy and documentation clear that Lightwell is an unofficial third-party client.
- **Privacy first:** Never introduce telemetry, analytics, or external endpoints beyond the user's configured self-hosted Immich server(s).
- **No personal configuration in Git:** Never commit Apple Team IDs, personal bundle identifiers, local IP addresses, personal domains, or test credentials. Keep local signing overrides in the git-ignored `ios/Config/Local.xcconfig`.

## Local Development Setup

### Prerequisites
- macOS with **Xcode 26+**
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
- Access to a self-hosted **Immich v3.x** instance (a dedicated test user account is recommended)

### Building & Testing

1. Run the `LightwellKit` Swift Package unit tests:
   ```bash
   cd ios/LightwellKit
   swift test
   ```

2. Generate the Xcode project:
   ```bash
   cd ios/App
   xcodegen generate
   ```
   > `Lightwell.xcodeproj` is generated and git-ignored. Always make target, resource, or build-setting changes in `ios/App/project.yml` and `ios/Config/Base.xcconfig`.

3. Build for iOS Simulator (zero signing required):
   ```bash
   cd ios/App
   xcodebuild -project Lightwell.xcodeproj \
     -scheme Lightwell \
     -configuration Debug \
     -destination 'generic/platform=iOS Simulator' \
     CODE_SIGN_IDENTITY='-' \
     build
   ```

4. For device testing, create `ios/Config/Local.xcconfig` (git-ignored):
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   LIGHTWELL_BUNDLE_ID = com.example.lightwell
   ```

## Submitting Pull Requests

1. Fork the repository and create a descriptive branch from `main` (e.g., `fix/map-clustering`, `feat/album-sorting`).
2. Keep commits focused and well-scoped. Conventional-style prefixes (`feat:`, `fix:`, `refactor:`, `docs:`, `test:`) are appreciated.
3. Verify before opening your PR:
   - `swift test` passes in `ios/LightwellKit`.
   - `xcodegen generate` and the Simulator build pass with **0 warnings and 0 errors**.
   - UI changes are checked on both iPhone and iPad layouts (and in Light & Dark Mode).
   - No secrets, personal endpoints, or `Local.xcconfig` values are included in your diff.
4. Fill out the Pull Request template clearly, including screenshots or screen recordings for UI changes.

## Reporting Bugs & Requesting Features

- Use the **Bug Report** or **Feature Request** issue forms under `.github/ISSUE_TEMPLATE/`.
- For bugs, please include your iOS/iPadOS version, device model, Immich server version, and clear reproduction steps.

## Licensing of Contributions

By submitting a contribution to Lightwell, you agree that your contribution will be licensed under the **Apache License, Version 2.0** (see [LICENSE](LICENSE) Section 5).
