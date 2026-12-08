# SoundCloud download — design

> **Withdrawn in 0.6.1.** This feature shipped in 0.6.0 and was removed in 0.6.1. SoundCloud's API terms forbid "downloading or storing of any audio content of SoundCloud", including originals an uploader made downloadable, and creating an API app requires Artist Pro. The route this design assumed was allowed isn't. Download originals with the **Download file** button on soundcloud.com instead.

## Intent

Get music from SoundCloud into PurePlay as files on disk, in the best quality SoundCloud
actually has, without ever presenting lossy audio as lossless.

## Goals

- In PurePlay: **File ▸ Download from SoundCloud…** (⇧⌘D) opens a sheet. Paste a track or
  set (playlist) link, press Download.
- When the uploader has enabled downloads, fetch the **original upload** (WAV, FLAC, AIFF,
  or whatever they uploaded) and save it into the music library, where the existing folder
  watcher picks it up.
- Show per-track progress and outcome in the sheet.

## Non-goals

- Streaming SoundCloud inside the player.
- Saving the stream (MP3 / Opus / AAC) of tracks without downloads enabled, and anything
  touching Go+ DRM. Out of scope: lossy, and against SoundCloud's terms.
- Transcoding. The file is saved byte-for-byte as uploaded.
- Signing in as a SoundCloud user, likes, following, browsing.

## Anti-goals

- A lossy file labelled or named as lossless. Extension and format come from the bytes
  (magic number), never from the link or the site's claims.

## Approaches considered

| | Trade-off | |
|---|---|---|
| **In-app sheet + `PurePlayCore/SoundCloud`** | Files land in the library automatically; follows the Drive pattern. | **Chosen** |
| Separate CLI (`pureplay-sc`) | Quicker, good for batches, but outside the app. | Rejected by user |
| Stream ripping (what songverter does) | Works on every track, but never lossless and breaks SoundCloud's terms. | Out of scope |

## Design

**Core — `Sources/PurePlayCore/SoundCloud/`**
- `SoundCloudAuth` (actor): OAuth 2.1 client-credentials token from
  `secure.soundcloud.com/oauth/token`, cached until expiry. Client ID/secret come from
  Settings, the secret stored in the keychain (reusing the existing `Keychain` helper).
- `SoundCloudClient`: `resolve(url)` via `api.soundcloud.com/resolve` → one track or a
  set's tracks (`id`, `title`, `user.username`, `downloadable`, `artwork_url`).
  `downloadOriginal(trackID, to:)` follows `/tracks/{id}/download` to the file, streaming to
  a temp file with progress, then sniffs the format.
- Errors are plain sentences: not configured, link isn't a track/set, downloads not enabled
  by the uploader, rate-limited, network.

**App — `Sources/PurePlay/`**
- `SoundCloudModel` (`@MainActor ObservableObject`): settings, queue of jobs, per-job state
  (waiting / downloading n% / saved as FLAC 24/48 / no original available / failed).
- `SoundCloudViews.swift`: the download sheet and a SoundCloud section in Settings.
- `docs/SOUNDCLOUD_SETUP.md`: registering a SoundCloud app, like the Google Drive guide.

**Where files go** — `<download folder>/SoundCloud/<Artist>/<Title>.<ext>`, plus
`cover.jpg` (artwork at 500×500) in that folder. The download folder defaults to the first
library folder and can be changed in Settings; with no library folder, the sheet asks for
one. Untagged originals still read well: the library takes the title from the filename, the
album from the folder and the cover from `cover.jpg`. Existing files are not overwritten
(a ` (2)` suffix is added).

**Honest labelling** — after download the file is opened with the existing reader; the
sheet shows its real format (`FLAC · 24-bit · 48 kHz`, or `MP3 · 320 kbps — the uploader's
original is lossy`).

## Left to the builder

- Exact SoundCloud API response shapes and whether `/download` returns a redirect or a
  JSON `redirectUri`; verify against the live API with a real downloadable track.
- Concurrency (suggest 2 downloads at a time) and rate-limit back-off.
- Tests for link parsing, filename sanitising, format sniffing and the collision suffix.
