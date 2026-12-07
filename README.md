# Lightwell

**Lightwell** is an open-source, native SwiftUI & UIKit client for [Immich](https://immich.app/) on iPhone and iPad.

> **Unofficial Client Notice:** Lightwell is an independent, community-built application compatible with self-hosted Immich servers. It is not affiliated with, endorsed by, or sponsored by Immich or FUTO.

## Highlights

- **Pure Swift 6, Zero Third-Party Dependencies** — Built directly on Apple system frameworks (SwiftUI, UIKit, ImageIO, AVFoundation, MapKit, PhotosUI, PhotoKit, AuthenticationServices, LocalAuthentication, WidgetKit, BackgroundTasks, CryptoKit, Security, SQLite3).
- **First-Class iPhone & iPad Support** — Three-tab Liquid Glass navigation on iPhone; adaptive sidebar (`TabSection`s + live albums) and hardware keyboard shortcuts on iPad.
- **High-Performance Timeline** — `UICollectionView` grid driven by Immich `/timeline/buckets` counts with on-demand columnar bucket loading, SQLite cold-start mirroring, pinch-to-zoom column density, ThumbHash placeholders with smooth crossfades, long-press context menus, and a right-edge month/year scrubber with tactile haptics.
- **Progressive HDR Viewer, Non-Destructive Editing, Live Photos & Slideshow** — Instant thumbnail-to-preview-to-original zoom pipeline, filmstrip scrubber, double-tap zoom, swipe-down dismiss, long-press Live Photo playback, authenticated `AVPlayer` video playback, non-destructive Crop/Rotate/Mirror editing (`/api/assets/{id}/edits`), timed Slideshow mode, EXIF + MapKit + Date/Location editing + OCR + Tags inspector, sharing, and Save to Apple Photos.
- **Automatic Camera Roll Backup & Share Sheet Extension** — PhotoKit library scanner with album selection, Wi-Fi-only guard, SHA-1 duplicate pre-check, animated progress ring, `BGTaskScheduler` refresh, plus a native iOS Share Extension (`LightwellShareExtension`) to upload directly from Apple Photos, Files, or Safari.
- **Multi-Server, Auto Local ↔ External URL Switching, OAuth SSO & Privacy Lock** — Connect multiple self-hosted Immich accounts via Email/Password, API Key, or OAuth 2.0 + PKCE (`ASWebAuthenticationSession`), automatic LAN reachability switching with external fallback, and Face ID / Touch ID app lock.
- **Full-Parity Search & Discovery** — Smart CLIP context search, OCR text-in-image search, Filename/Caption search, Find Similar Photos, and live server-backed filter pickers for Country/State/City, Camera Make/Model/Lens, Date Range, Star Rating, Motion/Live Photos, Not-in-Album, People, Albums, and Tags.
- **Collections, Collaboration, Offline Albums & Widgets** — Animated Memories stories, Albums (All/My/Shared tabs, collaborator roles, activity/comments & likes, Offline Pinning), Shared Links manager, Duplicate Finder, Large Files scanner, Locked Folder (PIN/password session elevation), Photo Stacks, Tags browser, People management, interactive Photo Map, Partner Photos toggle, and Small/Medium/Large Home Screen Photo Widgets.

## Requirements

- Xcode 26 or newer (Swift 6.2+)
- iOS 26.0 / iPadOS 26.0 or newer
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- A self-hosted Immich server (tested against Immich v3.x)

## Building from Source

1. Run unit tests for `LightwellKit`:
   ```bash
   cd ios/LightwellKit
   swift test
   ```
2. Generate the Xcode project and open it:
   ```bash
   cd ios/App
   xcodegen generate
   open Lightwell.xcodeproj
   ```
3. Optional: to sign for a physical device or TestFlight, create `ios/Config/Local.xcconfig` (git-ignored) with:
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   LIGHTWELL_BUNDLE_ID = com.example.lightwell
   ```

## Architecture

- `ios/LightwellKit` — Local Swift package containing:
  - `LightwellCore`: Foundation-only, strictly `Sendable` Immich API client, models, columnar timeline index, and ThumbHash decoder.
  - `LightwellApple`: Keychain credential store, multi-account manager, SQLite timeline mirror, ImageIO image pipeline, authenticated AVFoundation playback, PhotoKit backup & upload services, biometric lock, widget snapshot store, and haptics engine.
- `ios/App` — Universal iPhone & iPad SwiftUI + UIKit application.
- `ios/Widgets` — WidgetKit extension for Featured Photos Home Screen widgets.
- `ios/ShareExtension` — iOS Share Sheet extension for uploading media from other apps.

## License

Licensed under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for details.
