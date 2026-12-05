**PurePlay {{VERSION}}**, a native macOS player for FLAC and other lossless audio.

## Features
- **Lossless playback:** FLAC, ALAC, WAV and AIFF. MP3 and AAC play too.
- **Sample-rate matching:** the output device switches to each track's own rate (e.g. 96 kHz), so the audio isn't resampled. If the device can't do that rate, PurePlay tells you.
- **Gapless playback** between tracks.
- **Google Drive:** sign in with read-only access and play music straight from your Drive, with an offline cache. Setup guide: [docs/GOOGLE_DRIVE_SETUP.md](https://github.com/ariffrahimin/pureplay/blob/main/docs/GOOGLE_DRIVE_SETUP.md)
- **Discord status:** show "Listening to PurePlay" with the song, artist, album cover and a progress bar on your Discord profile. Setup guide: [docs/DISCORD_SETUP.md](https://github.com/ariffrahimin/pureplay/blob/main/docs/DISCORD_SETUP.md)
- **Automatic updates:** PurePlay now checks for new versions and installs them in one click (PurePlay → Check for Updates…). This version is the last one you need to install by hand.
- Reads FLAC tags and cover art, and shows each track's format (e.g. `FLAC · 24-bit · 96 kHz`).
- Drag-and-drop queue, media keys and Now Playing in Control Center, and repeat modes.

## Install
1. Download **PurePlay-{{VERSION}}.dmg** below and open it.
2. Drag **PurePlay** into **Applications**.
3. The first time you open it, macOS may say it can't verify the developer, because PurePlay isn't notarized yet. Go to **System Settings → Privacy & Security** and click **Open Anyway**. After that it opens normally.

## Requirements
- A Mac with Apple Silicon (M1 or newer)
- macOS 14 Sonoma or later
