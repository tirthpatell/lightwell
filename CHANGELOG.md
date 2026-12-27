# Changelog

All notable changes to **Lightwell** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.1] - 2026-12-26

### Fixed
- **Locked Folder:** Leaving it while it is still being unlocked no longer leaves it open.
- **Backup:** An edited photo waits instead of going to the timeline when Lightwell cannot find out whether its earlier version is archived or in the Locked Folder.

## [1.2.0] - 2026-12-26

Every screen was checked for whether it tells the truth and does what it says, on Immich 3.3 and 4.0.

### Fixed
- **Tags:** The Info sheet showed every tag in the library on every photo. It now shows only the photo's own tags; adding and removing them has its own page.
- **Backup:** Photos and videos edited on the iPhone were backed up in their unedited version. New edits are now uploaded and stacked on the earlier version. Items that older versions backed up without their edits stay as they are until you choose "Back Up Edited Versions" in Photo Backup.
- **Backup status:** "Everything is backed up" appears only when it is true. Limited photo access, albums that no longer exist, items that could not be checked, a full quota and failed items are shown as such, and one refused item no longer holds up the rest.
- **Uploads:** Hand-picked Live Photos keep their motion. Photos that are in the server's trash are restored instead of being reported as "Already on server". Uploads go on for a while after leaving the app and can be retried.
- **Locked Folder:** Its photos could appear in search and Large Files while it was unlocked, "Move to Trash" made them disappear for good, and accounts without a PIN could never open it. It now locks when you leave it, and a PIN can be created in the app.
- **Memories** never appeared.
- **Refreshing:** Lists, counts, map, memories and the widget follow every change, and the app refreshes when you come back to it. Photos edited elsewhere show their new version.
- **Viewer:** Swiping continues through the whole library instead of skipping or stopping at months that were not loaded. A changed date or place shows at once. Saving a Live Photo keeps its motion. Videos have sound in silent mode and usable controls.
- **Other people's photos:** Actions that only the owner may use are no longer offered, and one such photo no longer makes a whole selection fail.
- **Albums:** "Oldest first" is respected, offline albums open without a connection, and actions follow your role in a shared album.
- **Duplicates:** The kept photo takes over albums, favorite, tags, rating and caption.
- **Search and map:** The current search mode is always visible, filters depend on each other correctly, no photos are left out of the map, and recent searches are kept per account.
- **Messages:** Nothing is reported as "added", "deleted" or "empty" unless the server said so. If the server's trash is turned off, deleting says that it is permanent.
- **Grid:** Photos at the right edge react to taps, and rotating a large iPhone keeps your place.

### Added
- Remove photos from an album without deleting them, and leave a shared album.
- Expiry, password and a choice about location details for share links.
- Partners' photos can be turned on for each partner.

### Changed
- OAuth sign-in uses `app.immich:///oauth-callback`, as Immich documents. If only `lightwell://oauth-callback` is registered with your provider, add this address.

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
