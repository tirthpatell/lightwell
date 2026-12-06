# Lightwell

**Lightwell** is an open-source, native SwiftUI & UIKit client for [Immich](https://immich.app/) on iPhone and iPad.

> **Unofficial Client Notice:** Lightwell is an independent, community-built application compatible with self-hosted Immich servers. It is not affiliated with, endorsed by, or sponsored by Immich or FUTO.

## Highlights

- **Pure Swift 6, Zero Third-Party Dependencies** — Built directly on Apple system frameworks (SwiftUI, UIKit, ImageIO, AVFoundation, MapKit, PhotosUI, CryptoKit, Security, SQLite3).
- **First-Class iPhone & iPad Support** — Three-tab Liquid Glass navigation on iPhone; adaptive sidebar (`TabSection`s + live albums) on iPad.
- **High-Performance Timeline** — `UICollectionView` grid driven by Immich `/timeline/buckets` counts with on-demand columnar bucket loading, SQLite cold-start mirroring, pinch-to-zoom column density, ThumbHash placeholders, and a right-edge month/year scrubber with haptic feedback.
- **Progressive HDR Viewer & Native Video** — Instant thumbnail-to-preview-to-original zoom pipeline, double-tap zoom, swipe-down dismiss, authenticated `AVPlayer` video playback, EXIF & MapKit inspector sheet, sharing, and Save to Apple Photos.
- **Multi-Server & Dual Endpoint** — Connect multiple self-hosted Immich accounts (email/password or API key) with Keychain-isolated credentials and optional local LAN URL switching.
- **Collections, Search & Uploads** — Memories, Albums (create/rename/delete/organize), People, interactive Photo Map, Favorites/Videos/Archive/Trash utilities, Smart + Metadata search, and SHA-1 deduplicated photo/video uploads.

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
3. Optional: to sign for a physical device, create `ios/Config/Local.xcconfig` (git-ignored) with:
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ```

## Architecture

- `ios/LightwellKit` — Local Swift package containing:
  - `LightwellCore`: Foundation-only, strictly `Sendable` Immich API client, models, columnar timeline index, and ThumbHash decoder.
  - `LightwellApple`: Keychain credential store, multi-account manager, SQLite timeline mirror, ImageIO image pipeline, authenticated AVFoundation playback, and SHA-1 upload service.
- `ios/App` — Universal iPhone & iPad SwiftUI + UIKit application.

## License

Licensed under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for details.
