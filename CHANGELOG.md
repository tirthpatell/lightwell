# Changelog

All notable changes to **Lightwell** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.1.1] - 2026-12-26

### Added
- **HDR photos:** The viewer shows the original's HDR on Wi-Fi shortly after the preview, and on zooming in otherwise.

### Fixed
- **Photo editing:** The editor no longer stays open for a minute on a slow connection when the edit is already saved.

## [1.1.0] - 2026-12-26

### Fixed
- **Backup crash:** Backing up the camera roll crashed as soon as the first photo was read. Originals are now streamed to a temporary file, so long videos no longer have to fit into memory either.
- **Backup completeness:** Live Photos keep their motion, and stills that were uploaded without it are completed. A failed item no longer ends the whole backup, an interrupted backup continues when the app is opened again, and "Wi-Fi Only" is respected while a backup is running.
- **Immich v4:** Search, Videos and Find Similar Photos failed on v4 servers. Clearing a rating and signing in to pre-release servers work again.
- **Photo editing:** Crops hit the wrong area on rotated photos or were refused by the server, and saved edits did not appear.
- **Dates:** Capture times are shown and edited as the local time where the photo was taken.
- **App lock:** The lock now also covers open photos and sheets, and hides the app in the app switcher.
- **Locked Folder:** Its photos are no longer written to the phone's storage.
- **Switching accounts and signing out:** Photos, widgets and answers of the previous account no longer show up in the next one. Sign-in details are never forwarded to another server by a redirect.
- **Viewer and timeline:** Fixed crashes and wrong photos when items changed during a swipe, photos shown sideways at full zoom, and outdated months after changes on the server.
- **Duplicates:** "Keep best" can no longer move a whole group to the trash.
- **Shared links:** Links use the server's public address instead of the local one.

### Added
- Restore or permanently delete single items from the Trash menu and the viewer.
- Sign in again when the server no longer accepts a session, without losing the account's settings.

### Changed
- Albums kept for offline viewing are now stored permanently instead of in the image cache. Albums pinned with an earlier version have to be pinned again.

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
