# Changelog

All notable changes to **Lightwell** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.1] - 2026-12-13

### Fixed
- **Share Extension Authentication & Migration:** Store account state atomically in the shared App Group container alongside `UserDefaults` and store/migrate Keychain credentials in the shared App Group access group so Share-to-Upload works reliably out of the box and across upgrades.
- **Share Extension Local Network & Media Loading:** Added `NSLocalNetworkUsageDescription` to `LightwellShareExtension`, raised share attachment limits (`100` images / `25` videos), added fallback media loaders (including Files app URLs), preserved file creation dates, and surfaced clear error headings/messages.
- **Missing Credential Fallback:** Show a clear "Sign In Required" prompt instead of an empty screen if saved Keychain credentials are ever missing for an active account.

## [1.0.0] - 2026-12-06

### Added
- **Universal iPhone & iPad App (iOS 26+):** Native Liquid Glass tab navigation on iPhone and sidebar-adaptable navigation with keyboard shortcuts on iPad.
- **High-Performance Timeline:** UIKit `UICollectionView` driven by Immich `/api/timeline/buckets` with columnar bucket loading, SQLite cold-start cache, pinch-to-zoom density, ThumbHash placeholders, context menus, multi-select actions, and haptic month/year scrubber.
- **Native UIKit Full-Screen Viewer:** `UIPageViewController` horizontal paging, progressive HDR zoom (`UIScrollView`), interactive swipe-down dismiss, Live Photo playback, authenticated `AVPlayer` video streaming, filmstrip scrubber, slideshow mode, and native iOS 26 toolbars.
- **Editing & Metadata:** Non-destructive crop/rotate/mirror editing, date/time and location adjustment, 5-star ratings, OCR text extraction, tags, and EXIF/Map inspector.
- **Full-Parity Search & Discovery:** Smart CLIP search, OCR search, filename/caption search, Find Similar Photos, and live suggestion filters (location, camera/lens, date range, rating, motion, people, albums, tags).
- **Clustered Photo Map:** Viewport spatial clustering for fast global exploration across large geotagged libraries.
- **Collections & Utilities:** Memories stories, Albums (All/My/Shared tabs, collaborators, comments/likes, offline pinning), People management, Shared Links, Duplicates, Large Files, Photo Stacks, Locked Folder, Partner Photos toggle, Archive, and Trash.
- **Backup, Widgets & Share Extension:** PhotoKit camera roll backup with SHA-1 deduplication and `BGTaskScheduler` refresh, `LightwellWidgets` Home Screen widgets, and `LightwellShareExtension` iOS Share Sheet uploads via shared App Group container.
- **Multi-Server & Auth:** Multiple Immich accounts, Email/Password, API Key, OAuth 2.0 + PKCE, automatic Local/External URL reachability switching, and Face ID / Touch ID lock.
