# Pulse

A lightweight Navidrome client for macOS, built with SwiftUI and AVFoundation.
Targets macOS 26; the floating navigation and playback bar use the system Liquid Glass material.

**English** | [简体中文](README.zh-CN.md)

## Screenshots

| <img src="docs/screenshots/home.png" width="480"> | <img src="docs/screenshots/albums.png" width="480"> |
| :--: | :--: |
| **Home** — curated shelves, recent plays and radio recommendations above the floating player bar. | **Albums** — an adaptive cover grid with instant favourite stars. |

| <img src="docs/screenshots/artists.png" width="480"> | <img src="docs/screenshots/songs.png" width="480"> |
| :--: | :--: |
| **Artists** — a two-column artist page with the current track highlighted in pink. | **Songs** — sortable table with title, duration, artist, album, genre, rating and play count. |

| <img src="docs/screenshots/search.png" width="480"> | <img src="docs/screenshots/queue.png" width="480"> |
| :--: | :--: |
| **Search** — best matches followed by artist, album and song sections. | **Queue** — a side panel for Now Playing, Up Next and History. |

| <img src="docs/screenshots/album.png" width="480"> | <img src="docs/screenshots/immersive.png" width="480"> |
| :--: | :--: |
| **Album** — hero artwork, shuffle / play / favourite controls and a full track list. | **Immersive Now Playing** — artwork-driven background, lyrics and autoplay / transition queues. |

> The interface is currently Simplified Chinese.

## Features

- Native SwiftUI app with a single Swift toolchain build — no Xcode project or Electron runtime.
- Streams from Navidrome: original audio first, with an automatic MP3 transcode fallback.
- Downloads tracks for offline listening; the downloaded library stays browsable when the server or Keychain is unavailable.
- Browse albums, artists, songs, genres, playlists and favourites, with search grouped into best matches and sections.
- Immersive Now Playing view: artwork-tinted background, timestamped lyrics that highlight and scroll with playback, and tap-to-seek lines.
- Menu bar mini player, system playback controls, and a floating player bar that follows you across pages.
- Playlist import and export.
- Password storage in the macOS Keychain, or a session-only connection without touching the Keychain.
- Liquid Glass floating navigation and playback bar; motion respects the system Reduce Motion setting.

## Download & Install

Grab the latest `Pulse-*-macos-arm64.dmg` from [Releases](https://github.com/rmfish/Pulse/releases) and drag `Pulse.app` into Applications.

The current release is an Apple Silicon build signed ad hoc. On first launch, right-click the app and choose **Open**, or clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/Pulse.app
```

## Build from Source

You need a Swift 6 toolchain and the macOS 26 SDK (Xcode 26 or the Command Line Tools).

```sh
./build.sh
open dist/Pulse.app
```

`build.sh` compiles `Sources/Pulse/*.swift` and produces a signed `.app` in `dist/`. If the Keychain contains exactly one valid code-signing identity it is used automatically; set `PULSE_SIGN_IDENTITY` to a certificate name or fingerprint when several are installed. With no identity the app is signed ad hoc and may ask for Keychain access again after each rebuild. `PULSE_SWIFTC` overrides the compiler path.

## Connect to Navidrome

Click **连接音乐库** (Connect library), then enter your own Navidrome server address, username and password. The password is saved in the macOS Keychain by default; clear the remember checkbox to connect for this run only, without Keychain access. Previously saved connections are restored on the next launch.

Use the gear at the bottom of the sidebar to switch to an HTTPS server or to disconnect. If the Keychain is temporarily unavailable, downloaded tracks remain available in offline mode; **Reconnect** restores online features, and **Retry saved connection** on the connection page re-reads the Keychain and restores the queue.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌘F</kbd> | Search |
| <kbd>Space</kbd> | Play / Pause |
| <kbd>⌥⌘←</kbd> / <kbd>⌥⌘→</kbd> | Previous / Next track |

## Releasing

Pushing a `v*` tag triggers GitHub Actions to build on a macOS 26 runner and upload the DMG to that release:

```sh
git tag v0.1.1
git push origin v0.1.1
```

The workflow can also be started manually with a tag. It installs the Swift 6.4.2 toolchain, selects Xcode 26, signs ad hoc, and uploads `Pulse-<version>-macos-<arch>.dmg`.
