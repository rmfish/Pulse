# Pulse · Native Navidrome player for macOS

[简体中文](README.zh-CN.md) · **English**

Pulse is a lightweight Navidrome client for Mac with a design inspired by Apple Music. Stream your self-hosted music library from a NAS or home server. Download tracks for a flight, click a synced lyric to replay a line, or skip tracks from the menu bar without leaving your work.

**[Download for Apple Silicon](https://github.com/rmfish/Pulse/releases/latest)** · macOS 26+ · Simplified Chinese interface · Requires a Navidrome server

![Pulse on macOS showing album artwork, recent plays and the floating playback bar](docs/screenshots/home.png)

## Listen your way

- **Bring your playlists.** Import a playlist XML file exported from Apple Music on Mac. Review the matches in your Navidrome library before importing. Pulse skips missing and ambiguous tracks. You can also export playlists as XML.
- **Listen offline.** Download tracks before you leave home. Browse and play your downloads even when your server or macOS Keychain is unavailable.
- **Follow the lyrics.** Now Playing takes its colors from the album cover. When Navidrome supplies timed lyrics, each line lights up as it plays. Click a line to jump there.
- **Stay in your current app.** Seek and adjust volume in the menu bar mini player, or use macOS media controls. Open the queue to see what’s next and revisit earlier tracks.
- **Find a recording.** Press ⌘F to search artists, albums and songs together. Browse by genre, revisit favourites or sort songs by play count.

![Now Playing with a background tinted by the album cover](docs/screenshots/immersive.png)

## Get started

1. Download `Pulse-*-macos-arm64.dmg` from [GitHub Releases](https://github.com/rmfish/Pulse/releases/latest). Open the disk image and drag **Pulse.app** to **Applications**. The build is signed ad hoc. If macOS blocks it, verify the source before using **Open Anyway** in **System Settings → Privacy & Security**.
2. Choose **连接音乐库** (Connect library). Enter your Navidrome HTTPS address, username and password. Clear **在钥匙串中记住密码** to connect for this session only. Otherwise Pulse saves the password in Keychain and reconnects at launch.
3. Pick a song from an album or search results. Click the title in the floating player to open Now Playing.

Use the gear at the bottom of the sidebar to switch servers or disconnect. After an outage, choose **重新连接** (Reconnect). If Keychain was unavailable, choose **重试已保存的连接** (Retry saved connection) to reload credentials and restore the queue.

## How playback works

Pulse is a native SwiftUI and AVFoundation client. Liquid Glass navigation and playback controls respect Reduce Motion. There’s no Electron runtime.

Pulse requests the original audio through Navidrome’s Subsonic API. If playback fails, it retries with MP3 transcoding when the server supports it. Music comes from your own server. You don’t need an Apple Music subscription.

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| <kbd>⌘F</kbd> | Search |
| <kbd>Space</kbd> | Play / Pause |
| <kbd>⌥⌘←</kbd> / <kbd>⌥⌘→</kbd> | Previous / Next track |

<details>
<summary>More screenshots</summary>

| <img src="docs/screenshots/album.png" width="480"> | <img src="docs/screenshots/albums.png" width="480"> |
| :--: | :--: |
| **Album** — hero artwork, shuffle / play / favourite controls and a full track list. | **Albums** — an adaptive cover grid with instant favourite stars. |

| <img src="docs/screenshots/artists.png" width="480"> | <img src="docs/screenshots/songs.png" width="480"> |
| :--: | :--: |
| **Artists** — a two-column artist page with the current track highlighted in pink. | **Songs** — sortable table with title, duration, artist, album, genre, rating and play count. |

| <img src="docs/screenshots/search.png" width="480"> | <img src="docs/screenshots/queue.png" width="480"> |
| :--: | :--: |
| **Search** — best matches followed by artist, album and song sections. | **Queue** — a side panel for Now Playing, Up Next and History. |

</details>

## Build from Source

You need a Swift 6 toolchain and the macOS 26 SDK (Xcode 26 or the Command Line Tools).

```sh
./build.sh
open dist/Pulse.app
```

`build.sh` compiles `Sources/Pulse/*.swift` and produces a signed `.app` in `dist/`. If the Keychain contains exactly one valid code-signing identity it is used automatically; set `PULSE_SIGN_IDENTITY` to a certificate name or fingerprint when several are installed. With no identity the app is signed ad hoc and may ask for Keychain access again after each rebuild. `PULSE_SWIFTC` overrides the compiler path.

## Releasing

Pushing a `v*` tag triggers GitHub Actions to build on a macOS 26 runner and upload the DMG to that release:

```sh
git tag v0.1.1
git push origin v0.1.1
```

The workflow can also be started manually with a tag. It installs the Swift 6.4.2 toolchain, selects Xcode 26, signs ad hoc, and uploads `Pulse-<version>-macos-<arch>.dmg`.
