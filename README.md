# PurePlay

A small native macOS music player for lossless audio: FLAC, ALAC, WAV and AIFF (MP3/AAC also play).
SwiftUI + AVAudioEngine, no third-party dependencies.

## Features

- **Plays at the file's own sample rate.** Before each track starts, the output device is switched to that track's sample rate, so a 24/96 FLAC reaches the DAC at 96 kHz instead of being converted to whatever rate macOS was set to. If the device can't run at that rate, the player uses the highest rate the device supports, picking an exact multiple of the file's rate when it can (44.1 → 88.2). The window warns you when the audio is still being converted. You can turn this off from the toolbar or the Playback menu.
- **Gapless playback.** About 8 seconds before a track ends, the next one is lined up to start the instant the current one finishes, so live albums and continuous mixes have no silence between tracks. This needs both files to share a sample rate and channel count. When they don't (e.g. 44.1 kHz → 96 kHz), the player stops briefly and switches the device rate first. You can turn this off in the Playback menu.
- **Google Drive.** Sign in with Google (read-only) and your Drive's music appears as a library you can search and play. FLAC tags are read with small range requests, so PurePlay doesn't download whole albums just to list them. A track downloads when you play it, and the next one downloads in the background, so gapless playback and sample-rate matching still work. Downloaded tracks are kept in a size-limited offline cache, and the library re-checks Drive every 10 minutes. You need to create your own free Google OAuth client once: see [docs/GOOGLE_DRIVE_SETUP.md](docs/GOOGLE_DRIVE_SETUP.md).
- Reads FLAC tags (Vorbis comments) and embedded cover art directly, and uses AVFoundation tags for other formats.
- Shows each track's format (e.g. `FLAC · 24-bit · 96 kHz · Stereo`) and which output device is playing it.
- A queue you can fill by dropping files or whole folders on the window, with ⌘O, or with Finder's "Open With". Folders are sorted by disc and then track number.
- Media keys and Control Center / Now Playing, repeat off/all/one, seeking, volume.

## Build & run

Requires macOS 14+ and the Swift toolchain (the Xcode Command Line Tools are enough).

```bash
./scripts/bundle.sh                 # -> build/PurePlay.app (ad-hoc signed)
open build/PurePlay.app
cp -R build/PurePlay.app /Applications/   # optional
```

`swift run PurePlay` also works for quick iteration.

### Installer (DMG)

```bash
./scripts/make-dmg.sh   # -> build/PurePlay-<version>.dmg
```

The DMG has the usual drag-to-Applications layout plus a short note for first launch. The app is ad-hoc signed, not notarized, so on another Mac it opens the first time via **System Settings → Privacy & Security → Open Anyway**. Builds are Apple Silicon only. The version comes from `CFBundleShortVersionString` in `Resources/Info.plist`.

### App icon

Generate square, full-bleed artwork (1024×1024 or larger, no rounded corners), then:

```bash
./scripts/make-icon.sh ~/Downloads/artwork.png   # -> Resources/AppIcon.png + AppIcon.icns
./scripts/bundle.sh
```

The script crops the artwork to the macOS rounded-square shape and adds the shadow, so the artwork itself should be a plain square.

### Probe tool

`pureplay-probe` prints what the player reads from a file and can play it without opening a window:

```bash
swift run pureplay-probe ~/Music/track.flac
swift run pureplay-probe ~/Music/track.flac --play 5 --volume 0 --seek 60
swift run pureplay-probe a.flac --next b.flac --play 16 --seek 170 --volume 0   # check the a→b transition
swift run pureplay-probe track.flac --ranged        # bytes a Drive library scan reads from this file
swift run pureplay-probe --oauth-selftest           # check the Google sign-in redirect flow, no account needed
```

## Shortcuts

| Key | Action |
| --- | --- |
| Space | Play / Pause |
| ⌘→ / ⌘← | Next / Previous |
| ⌘O | Add music |
| ⌘, | Settings (Google Drive, offline cache) |
| ⌫ | Remove selected from queue |
| ⇧⌘⌫ | Clear queue |

## Notes on bit-perfect output

- Keep the app volume at maximum and use the system or DAC volume. Any lower app volume scales the samples.
- Bluetooth headphones always re-encode the audio, and most only run at 44.1/48 kHz. For true lossless playback, use a wired or USB DAC.
- Samples go through AVAudioEngine as 32-bit float. That holds 24-bit audio without loss, but the player doesn't take exclusive control of the device ("hog mode"), so other apps can still play sound at the same time.

## Layout

```
Sources/PurePlayCore/   FLAC parser, Track loading, PlaybackEngine, OutputDevice (Core Audio)
  Drive/                Google sign-in (OAuth + PKCE), Drive API client, library sync, audio cache
Sources/PurePlay/       SwiftUI app: PlayerModel, DriveModel, views, Settings, menu commands
Sources/pureplay-probe/ CLI for inspecting files and headless playback
Resources/Info.plist    Bundle info and file associations
scripts/bundle.sh       Builds build/PurePlay.app
docs/                   Google Drive setup guide
```

## Roadmap ideas

- Hog mode / integer output formats
- A persistent library with album grid and search
- ReplayGain
