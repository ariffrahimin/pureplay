**PurePlay {{VERSION}}**, a native macOS player for FLAC and other lossless audio.

## What's new
- **Download from SoundCloud:** choose **File → Download from SoundCloud…** (⇧⌘D) and paste a track or set link. PurePlay saves each track's **original upload** into your library, under `SoundCloud/<Artist>/`, with its cover.
- **Only real originals:** SoundCloud's streams are never lossless, so PurePlay doesn't save them. It downloads only tracks whose uploader turned on downloads, and labels each file with its real format. A lossy original shows as "MP3 — the uploader's original is lossy", never as FLAC.
- Needs your own free SoundCloud app. The setup guide is [SOUNDCLOUD_SETUP.md](https://github.com/ariffrahimin/pureplay/blob/main/docs/SOUNDCLOUD_SETUP.md).

## Features
- **Lossless playback:** FLAC, ALAC, WAV and AIFF. MP3 and AAC play too.
- **Music library** with an album grid, covers and search.
- **Sample-rate matching**, **gapless playback**, optional **ReplayGain** and **exclusive mode**.
- **Playlists** and **Liked Music**.
- **Google Drive** streaming with an offline cache, and a **Discord** "Listening to" status.
- **SoundCloud originals** saved straight into your library.
- **Automatic updates** (PurePlay → Check for Updates…).

## Install
1. Download **PurePlay-{{VERSION}}.dmg** below and open it.
2. Drag **PurePlay** into **Applications**.
3. The first time you open it, macOS may say it can't verify the developer, because PurePlay isn't notarized yet. Go to **System Settings → Privacy & Security** and click **Open Anyway**. After that it opens normally.

## Requirements
- A Mac with Apple Silicon (M1 or newer)
- macOS 14 Sonoma or later
