<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
    <img src="docs/assets/icon-light.png" alt="Lightwell App Icon" width="120" height="120">
  </picture>
</p>

<h1 align="center">Lightwell</h1>

<p align="center">
  <strong>An open-source, native SwiftUI &amp; UIKit iPhone and iPad client for self-hosted <a href="https://immich.app/">Immich</a> servers.</strong>
</p>

<p align="center">
  <a href="https://github.com/tirthpatell/lightwell/actions/workflows/ci.yml"><img src="https://github.com/tirthpatell/lightwell/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-26.0%2B-007AFF?style=flat-square&logo=apple&logoColor=white" alt="iOS 26+">
  <img src="https://img.shields.io/badge/Dependencies-Zero-34C759?style=flat-square" alt="Zero Dependencies">
  <img src="https://img.shields.io/badge/Immich-v3%20%7C%20v4-4250AF?style=flat-square" alt="Immich v3 and v4">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-blue?style=flat-square" alt="Apache-2.0 License"></a>
</p>

> [!NOTE]
> **Unofficial Client Notice:** Lightwell is an independent, community-built application compatible with self-hosted Immich servers. It is not affiliated with, endorsed by, or sponsored by Immich or FUTO. "Immich" is a trademark of its respective owners.

---

## Features

### Native Timeline & Navigation
- **Universal iPhone & iPad Experience** — Three-tab iOS 26 Liquid Glass layout on iPhone (`Photos`, `Collections`, `Search`) and an adaptive sidebar (`TabSection`s + live albums) with hardware keyboard shortcuts on iPad.
- **High-Performance Grid** — UIKit `UICollectionView` driven directly by Immich `/api/timeline/buckets` counts with on-demand columnar bucket loading, SQLite cold-start mirroring, pinch-to-zoom column density (`3/5/7` on iPhone, `5/7/9` on iPad), ThumbHash placeholders, long-press context menus, multi-select actions, and a right-edge month/year scrubber with haptics.

### Full-Screen Viewer & Editing
- **120fps UIKit Pager & Interactive Dismiss** — Smooth horizontal paging (`UIPageViewController`), progressive thumbnail-to-preview-to-original HDR zoom (`UIScrollView`), fluid swipe-down-to-dismiss over the underlying grid, filmstrip scrubber, and swipe-up EXIF inspector.
- **Live Photos, Video & Slideshow** — Press-and-hold Live Photo playback, authenticated `AVPlayer` streaming, and timed Slideshow mode.
- **Non-Destructive Editing & Metadata** — Crop/rotate/mirror via Immich asset edits (`/api/assets/{id}/edits`), adjust date/time and GPS location, 5-star ratings, OCR text extraction, tags, sharing, and Save Original to Apple Photos.

### Search, Discovery & Collections
- **Full-Parity Immich Search** — Smart (CLIP) context search, OCR text-in-image search, filename/caption search, Find Similar Photos, and live server-backed filter pickers (country/state/city, camera make/model/lens, date range, rating, motion photos, not-in-album, archived, people, albums, tags).
- **Clustered Photo Map** — Background viewport-clustered MapKit explorer displaying preview tiles with photo counts for smooth global panning even with tens of thousands of geotagged photos.
- **Collections & Utilities** — Animated Memories stories, Albums (`All` / `My` / `Shared` tabs, collaborator roles, activity comments & likes, offline album pinning), People management, Tags browser, Shared Links manager, Duplicate Finder, Large Files scanner, Photo Stacks, Locked Folder (PIN/password session elevation), Partner Photos toggle, Archive, and Trash.

### Backup, Extensions & Multi-Server
- **Automatic Camera Roll Backup** — PhotoKit library scanner with album selection, Wi-Fi-only guard, SHA-1 duplicate pre-check, Live Photo motion, resuming after interruptions, animated progress ring, and `BGTaskScheduler` background refresh.
- **iOS Share Extension & Home Screen Widgets** — Upload photos and videos directly from Apple Photos, Files, or Safari (`LightwellShareExtension`), and display Small/Medium/Large Featured Photo widgets (`LightwellWidgets`) via a shared App Group container.
- **Multi-Server & Auto Local/External Switching** — Connect multiple Immich accounts using Email/Password, API Key, or OAuth 2.0 + PKCE (`ASWebAuthenticationSession`), automatically switch between LAN and external server URLs based on reachability, and protect the app with Face ID / Touch ID.

---

## Pure Swift 6, Zero Third-Party Dependencies

Lightwell is built exclusively on Apple system frameworks (`SwiftUI`, `UIKit`, `ImageIO`, `AVFoundation`, `AVKit`, `MapKit`, `Photos`, `PhotosUI`, `AuthenticationServices`, `LocalAuthentication`, `WidgetKit`, `BackgroundTasks`, `CryptoKit`, `Security`, `Network`, `SQLite3`) with Swift 6 strict concurrency enabled.

---

## Requirements

- **Xcode 26** or newer (Swift 6.2+)
- **iOS 26.0 / iPadOS 26.0** or newer
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
- A self-hosted **[Immich](https://immich.app/)** server (`v3` or `v4`; tested against `v4.0.1`)

---

## Installing / Building from Source

Pre-built **unsigned `.ipa` packages** and `SHA256SUMS.txt` are published on the [GitHub Releases](https://github.com/tirthpatell/lightwell/releases) page for every tagged version (ready to re-sign via AltStore, SideStore, Sideloadly, or LiveContainer).

To build from source with Xcode:

1. **Clone the repository:**
   ```bash
   git clone https://github.com/tirthpatell/lightwell.git
   cd lightwell
   ```

2. **Run `LightwellKit` unit tests:**
   ```bash
   cd ios/LightwellKit
   swift test
   ```

3. **Generate the Xcode project and open it:**
   ```bash
   cd ios/App
   xcodegen generate
   open Lightwell.xcodeproj
   ```

4. **Optional — Configure local signing for a physical device or TestFlight:**
   Create a git-ignored file at `ios/Config/Local.xcconfig`:
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_APPLE_TEAM_ID
   LIGHTWELL_BUNDLE_ID = com.example.lightwell
   ```
   `LIGHTWELL_APP_GROUP` automatically derives `group.$(LIGHTWELL_BUNDLE_ID)` for the App, Widgets, and Share Extension targets (and can be overridden in `Local.xcconfig` if needed).

---

## Project Structure

```text
lightwell/
├── ios/
│   ├── Config/             # Base.xcconfig (git-ignored Local.xcconfig for signing overrides)
│   ├── LightwellKit/       # Local Swift Package
│   │   ├── Sources/
│   │   │   ├── LightwellCore/   # Foundation-only, Sendable Immich API client, models, timeline index, ThumbHash
│   │   │   └── LightwellApple/  # Keychain, multi-account store, SQLite cache, ImageIO pipeline, AVFoundation, PhotoKit backup, haptics
│   │   └── Tests/
│   │       └── LightwellCoreTests/
│   ├── App/                # Universal iPhone & iPad SwiftUI + UIKit app + XcodeGen project.yml
│   ├── Widgets/            # WidgetKit Home Screen Featured Photo extension
│   └── ShareExtension/     # iOS Share Sheet upload extension
├── CONTRIBUTING.md
├── CODE_OF_CONDUCT.md
├── SECURITY.md
├── CHANGELOG.md
├── LICENSE
└── NOTICE
```

---

## Privacy & Security

- **Direct-to-server only:** Lightwell communicates exclusively with the self-hosted Immich server(s) you configure. It contains no analytics, crash-reporting SDKs, or third-party trackers.
- **Credential storage:** Session tokens and API keys are stored in the Apple Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) scoped to your app's Keychain access group.
- See [SECURITY.md](SECURITY.md) for vulnerability reporting guidelines.

---

## Contributing

Contributions, bug reports, and feature ideas are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md) before opening an issue or pull request.

---

## License & Attribution

Lightwell is licensed under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for full license terms and third-party attributions (including the MIT-licensed ThumbHash algorithm reference).
