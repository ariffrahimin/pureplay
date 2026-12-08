<p align="center">
  <img src="docs/images/icon.png" width="160" alt="PurePlay icon">
</p>

<h1 align="center">PurePlay</h1>

<p align="center">
  <b>A small, native macOS player for lossless music.</b><br>
  FLAC · ALAC · WAV · AIFF, played at the file's own sample rate, gaplessly, from your music library or your Google Drive.<br>
  And it shows what you're listening to on Discord.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-M1%2B-555555">
  <img alt="Swift 5.10" src="https://img.shields.io/badge/Swift-5.10-F05138?logo=swift&logoColor=white">
  <img alt="SwiftUI + AVAudioEngine" src="https://img.shields.io/badge/SwiftUI-AVAudioEngine-0A84FF">
  <img alt="Dependencies: Sparkle" src="https://img.shields.io/badge/dependencies-Sparkle-2EA44F">
</p>

<p align="center">
  <a href="https://github.com/ariffrahimin/pureplay/releases/latest"><b>⬇︎ Download the latest release</b></a>
  &nbsp;·&nbsp;
  <a href="#install">Install</a>
  &nbsp;·&nbsp;
  <a href="docs/GOOGLE_DRIVE_SETUP.md">Google Drive setup</a>
  &nbsp;·&nbsp;
  <a href="docs/DISCORD_SETUP.md">Discord setup</a>
  &nbsp;·&nbsp;
  <a href="docs/SOUNDCLOUD_SETUP.md">SoundCloud setup</a>
  &nbsp;·&nbsp;
  <a href="#build-from-source">Build from source</a>
</p>

<p align="center">
  <img src="docs/images/screenshot.jpg" width="820" alt="PurePlay playing a 24-bit / 48 kHz FLAC album">
</p>

---

## ✨ Features

| | |
| --- | --- |
| 🎚️ **Native sample rate** | Before each track starts, the output device switches to that track's sample rate, so a 24/96 FLAC reaches your DAC at 96 kHz instead of being converted. |
| 📚 **Music library** | Point PurePlay at your music folders and it builds an album grid with covers, a song list and instant search. New files show up by themselves. |
| ❤️ **Playlists & Liked Music** | Make your own playlists from your library, Google Drive or the queue, and like songs with the heart; they collect in a Liked Music playlist. |
| 🔊 **ReplayGain** | Optional: every song (or every album) at the same loudness, from ReplayGain tags or PurePlay's own EBU R128 measurement. |
| 🔒 **Exclusive mode** | Optional: PurePlay takes the output device for itself (hog mode) and runs it in an integer format such as 24-bit, with no other app mixed in. |
| 🔁 **Gapless playback** | The next track is lined up about 8 seconds early and starts the instant the current one ends. Live albums and continuous mixes have no silence between tracks. |
| ☁️ **Google Drive** | Sign in (read-only) and your Drive's music becomes a searchable library. Tracks stream on demand into an offline cache. |
| ⬇️ **SoundCloud originals** | Paste a SoundCloud track or set link (⇧⌘D) and PurePlay saves each track's original upload into your library — when the uploader allows downloads. It's labelled with its real format, so a lossy original never passes for lossless. [Setup](docs/SOUNDCLOUD_SETUP.md). |
| 🎮 **Discord status** | "Listening to PurePlay" on your Discord profile, with the song, artist, album cover and a progress bar, like Spotify's. |
| 🏷️ **Tags & artwork** | Reads FLAC Vorbis comments and embedded cover art directly, and AVFoundation tags for other formats. |
| 🔍 **Know what you hear** | Shows each track's format (`FLAC · 24-bit · 96 kHz · Stereo`) and the output device playing it. |
| 🔄 **Automatic updates** | PurePlay checks for new versions and installs them in one click, with signed updates (Sparkle). |
| 🎛️ **Mac-native** | Drag-and-drop queue, ⌘O and Finder's *Open With*, media keys, Now Playing in Control Center, and repeat off/all/one. |

**Formats:** FLAC, ALAC, WAV and AIFF. MP3 and AAC play too.

<details>
<summary><b>More detail on sample-rate matching and gapless playback</b></summary>

<br>

**Sample-rate matching.** If the device can't run at the file's rate, PurePlay uses the highest rate the device supports. It picks an exact multiple of the file's rate when it can (44.1 → 88.2). The window warns you when audio is still being converted. You can turn matching off from the toolbar or the **Playback** menu.

**Gapless playback.** Joining two tracks seamlessly needs both files to have the same sample rate and channel count. When they don't (e.g. 44.1 kHz → 96 kHz), PurePlay pauses briefly and switches the device rate first. You can turn gapless playback off in the **Playback** menu.

**Queue.** Drop files or whole folders on the window. Folders are sorted by disc, then by track number.

**Library.** Add folders in the Library tab or in **Settings → Library**. Albums are grouped by album artist and album title (files without an album tag are grouped by folder). Covers come from the files' embedded art or a `cover.jpg`/`folder.jpg` next to them. The index is saved, so later launches are instant and only new or changed files are read again. Double-click a song to play it with the rest of its album queued.

**Playlists & Liked Music.** Click the heart next to any song (or press <kbd>⌘</kbd> <kbd>L</kbd> while it plays) to add it to **Liked Music**, newest first. To make a playlist, click **New Playlist** in the Playlists tab, or right-click songs or an album anywhere and choose **Add to Playlist → New Playlist…**. Drag songs within a playlist to reorder them, and press <kbd>⌫</kbd> to remove them. Playlists can hold songs from your library and from Google Drive. If a file is moved or deleted, it stays in the playlist with a warning sign and is skipped when playing.

**ReplayGain.** Choose *Track* or *Album* in **Settings → Playback** or the **Playback** menu. PurePlay uses the file's `REPLAYGAIN_*` tags when there are any. Otherwise it measures the file itself (EBU R128 / ReplayGain 2.0, −18 LUFS, about a quarter of a second per track) and remembers the result. A pre-amp and clipping protection are included. The applied gain is shown next to the output device.

**Exclusive mode.** Turn it on in **Settings → Playback** or the **Playback** menu. While a track is playing or paused, other apps can't play sound through that device, including calls and notifications. PurePlay gives it back, with its original format, when playback stops, the queue ends, you turn the setting off or you quit. The integer format is the smallest one deep enough for the file (16-bit, 24-bit…). Some outputs, like the Mac's built-in headphone jack, only offer 32-bit float; there PurePlay still has the device to itself but leaves the format alone. The output label shows the format in use, e.g. `24-bit integer · exclusive`.

</details>

## ☁️ Google Drive

Your Drive's music shows up as a library you can search and play:

- **Light scanning.** FLAC tags are read with small range requests, so PurePlay doesn't download whole albums just to list them.
- **Stream on play.** A track downloads when you play it, and the next one downloads in the background, so gapless playback and sample-rate matching still work.
- **Offline cache.** Downloaded tracks are kept in a size-limited cache (5 GB by default, adjustable in Settings).
- **Stays current.** The library re-checks Drive every 10 minutes.

You need to create your own free Google OAuth client once. Follow **[docs/GOOGLE_DRIVE_SETUP.md](docs/GOOGLE_DRIVE_SETUP.md)**.

## 🎮 Discord

While music plays, your Discord profile shows **Listening to PurePlay** with the song, the artist, the album cover and a progress bar. It disappears when you pause or quit.

- Works with the Discord desktop app through Rich Presence. PurePlay never sees your Discord login.
- Covers are found online by artist and album (iTunes Search, then MusicBrainz). Only exact matches are used; otherwise it shows the PurePlay logo. You can turn the lookup off.
- Turn it on in **Settings → Discord**. You need a free Discord application ID, which takes about two minutes to create: **[docs/DISCORD_SETUP.md](docs/DISCORD_SETUP.md)**.

## 📦 Install

1. Download **`PurePlay-<version>.dmg`** from the [latest release](https://github.com/ariffrahimin/pureplay/releases/latest) and open it.
2. Drag **PurePlay** into **Applications**.
3. PurePlay isn't notarized yet, so the first time you open it macOS may say it can't verify the developer. Go to **System Settings → Privacy & Security**, click **Open Anyway** and confirm. After that it opens normally.

After that, PurePlay keeps itself up to date: it checks once a day, and **PurePlay → Check for Updates…** checks right away. You can turn automatic checks off in **Settings → Updates**. (Versions before 0.3.0 don't have the updater, so install 0.3.0 from the DMG once.)

> **Requirements:** a Mac with Apple Silicon (M1 or newer) running macOS 14 Sonoma or later.

## 🛠️ Build from source

You need macOS 14+ and the Swift toolchain. The Xcode Command Line Tools are enough.

```bash
./scripts/bundle.sh                       # -> build/PurePlay.app (ad-hoc signed)
open build/PurePlay.app
cp -R build/PurePlay.app /Applications/   # optional
```

For quick iteration, `swift run PurePlay` also works.

<details>
<summary><b>Installer (DMG)</b></summary>

<br>

```bash
./scripts/make-dmg.sh   # -> build/PurePlay-<version>.dmg
```

The DMG has the usual drag-to-Applications layout, plus a short note on opening the app the first time. The app is ad-hoc signed, not notarized, and builds are Apple Silicon only. The version number comes from `CFBundleShortVersionString` in `Resources/Info.plist`.

</details>

<details>
<summary><b>Releasing</b></summary>

<br>

GitHub Actions ([`.github/workflows/release.yml`](.github/workflows/release.yml)) builds the DMG on every push to `main` and attaches it to the run as an artifact. To publish a release, update [`.github/release-notes.md`](.github/release-notes.md) and push a version tag:

```bash
git tag v0.3.0
git push origin v0.3.0
```

The workflow takes the version from the tag, builds `PurePlay-0.3.0.dmg`, signs it for in-app updates and publishes a GitHub Release with the update feed (`appcast.xml`). It needs the `SPARKLE_PRIVATE_KEY` repository secret, which you set up once. Details: **[docs/RELEASING.md](docs/RELEASING.md)**.

</details>

<details>
<summary><b>App icon</b></summary>

<br>

Generate square, full-bleed artwork (1024×1024 or larger, no rounded corners), then run:

```bash
./scripts/make-icon.sh ~/Downloads/artwork.png   # -> Resources/AppIcon.png + AppIcon.icns
./scripts/bundle.sh
```

The script crops the artwork to the macOS rounded-square shape and adds the shadow, so the artwork itself should be a plain square.

</details>

<details>
<summary><b>Probe tool</b></summary>

<br>

`pureplay-probe` prints what the player reads from a file, and can play it without opening a window:

```bash
swift run pureplay-probe ~/Music/track.flac
swift run pureplay-probe ~/Music/track.flac --play 5 --volume 0 --seek 60
swift run pureplay-probe a.flac --next b.flac --play 16 --seek 170 --volume 0   # check the a→b transition
swift run pureplay-probe track.flac --ranged        # bytes a Drive library scan reads from this file
swift run pureplay-probe --oauth-selftest           # check the Google sign-in redirect flow, no account needed
swift run pureplay-probe --discord <application-id> 30   # show a test "Listening to" card on Discord
swift run pureplay-probe --cover "Artist" "Album"   # the album cover URL Discord would show
swift run pureplay-probe --loudness *.flac          # EBU R128 loudness, peak and ReplayGain per file, plus album gain
swift run pureplay-probe --formats                  # the output device's formats and what exclusive mode would pick
swift run pureplay-probe --soundcloud-selftest      # offline checks for SoundCloud links, formats and file names
swift run pureplay-probe --soundcloud-download <link> <folder>   # save originals (needs SOUNDCLOUD_CLIENT_ID/SECRET)
```

</details>

## ⌨️ Shortcuts

| Key | Action |
| :---: | --- |
| <kbd>Space</kbd> | Play / Pause |
| <kbd>⌘</kbd> <kbd>→</kbd> / <kbd>⌘</kbd> <kbd>←</kbd> | Next / Previous |
| <kbd>⌘</kbd> <kbd>O</kbd> | Add music |
| <kbd>⌘</kbd> <kbd>L</kbd> | Like / unlike the playing song |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>N</kbd> | New playlist |
| <kbd>⌘</kbd> <kbd>,</kbd> | Settings (library folders, playback, Google Drive, Discord) |
| <kbd>Esc</kbd> | Back from an album to the library |
| <kbd>⌫</kbd> | Remove selected from the queue or playlist |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>⌫</kbd> | Clear queue |

## 🎧 Getting bit-perfect output

- **Keep the app volume at maximum** and use the system or DAC volume instead. Any lower app volume scales the samples.
- **Avoid Bluetooth for lossless.** Bluetooth headphones always re-encode the audio, and most only run at 44.1/48 kHz. Use a wired or USB DAC.
- **Leave ReplayGain off** when you want untouched samples. It's off by default.
- **Turn on exclusive mode** so no other app's sound is mixed in and the DAC gets integer samples at the file's bit depth.
- **About the audio path.** Samples go through AVAudioEngine as 32-bit float, which holds 24-bit audio without loss. Core Audio converts them to the device's format at the very end. With exclusive mode off, other apps can play sound at the same time.

## 🗂️ Project layout

```
Sources/PurePlayCore/   FLAC parser, Track loading, PlaybackEngine, OutputDevice (Core Audio, hog mode),
                        LocalLibrary (folder scan, albums, covers), Loudness (EBU R128, ReplayGain),
                        Playlists (playlists and Liked Music), AppPaths (where data is saved)
  Drive/                Google sign-in (OAuth + PKCE), Drive API client, library sync, audio cache
  Discord/              Discord Rich Presence over local IPC, online album-cover lookup
Sources/PurePlay/       SwiftUI app: PlayerModel, LibraryModel, PlaylistsModel, DriveModel, DiscordPresence, Updater, views, Settings, menus
Sources/pureplay-probe/ CLI for inspecting files and headless playback
Resources/              Info.plist (bundle info, file associations) and the app icon
scripts/                bundle.sh, make-dmg.sh, make-icon.sh, make-appcast.sh, update-signing.swift
.github/workflows/      Release workflow (DMG build, update feed, GitHub Release)
docs/                   Setup guides (Google Drive, Discord), release guide, README images
```

## 🧭 Roadmap

- [x] Hog mode and integer output formats
- [x] A persistent library with an album grid and search
- [x] ReplayGain

---

<p align="center"><sub>Made for listening on a Mac. The screenshot shows a demo album of silent test tracks.</sub></p>
