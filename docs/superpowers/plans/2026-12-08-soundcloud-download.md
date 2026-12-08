# SoundCloud Download Implementation Plan

> **Withdrawn in 0.6.1.** This feature shipped in 0.6.0 and was removed in 0.6.1. SoundCloud's API terms forbid "downloading or storing of any audio content of SoundCloud", including originals an uploader made downloadable, and creating an API app requires Artist Pro. The route this design assumed was allowed isn't. Download originals with the **Download file** button on soundcloud.com instead.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Paste a SoundCloud track or set link into PurePlay and save each track's original upload (when the uploader allows downloads) into the music library, labelled with its real format.

**Architecture:** Pure helpers and the API client live in `PurePlayCore/SoundCloud/` next to `Drive/`; a `SoundCloudDownloader` turns one resolved track into a saved file. The app adds a `SoundCloudModel`, a download sheet, a Settings section and a File-menu item. The library's existing folder watcher picks up saved files.

**Tech Stack:** Swift 5.10 package, SwiftUI, URLSession, Security (keychain). No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-08-soundcloud-download-design.md`

## Global Constraints

- macOS 14+, Swift tools 5.10, no new package dependencies.
- Never fetch or save the stream (`/streams`, `media.transcodings`, HLS). Only `/tracks/{id}/download`.
- Save bytes exactly as downloaded: no transcoding, no tag writing.
- Extension and format come from the file's magic bytes, never from the URL or API metadata.
- Layout: `<download folder>/SoundCloud/<Artist>/<Title>.<ext>` plus `cover.jpg` (artwork at `t500x500`). Never overwrite; add ` (2)`, ` (3)`, …
- Menu item: **File ▸ Download from SoundCloud…**, shortcut ⇧⌘D.
- Errors are plain sentences, in the style of `GoogleAuthError.errorDescription`.
- Tests: this machine has Command Line Tools only, where `swift test` with swift-testing fails to build. Follow the project's convention instead: checks run through `pureplay-probe` flags, print `PASS`/`FAIL` per check, and `exit(1)` on any failure.
- Work on branch `soundcloud-download`, not `main`.

## Review Focus

1. **Share links with junk:** `https://soundcloud.com/a/b?si=…&utm_source=…`, `m.soundcloud.com/…`, trailing `/` → all normalise to `https://soundcloud.com/a/b`. `on.soundcloud.com/XyZ` short links are kept for the client to expand. Tested in Task 1.
2. **Titles that aren't filenames:** `"AC/DC: Live?"`, `"..."`, emoji, 300-character titles → safe, non-empty names of ≤ 120 characters. Tested in Task 1.
3. **Lossy "originals":** an uploader's original that is MP3 or AAC-in-M4A must be reported as lossy, not as "lossless". Tested in Task 1 (sniffer) and Task 3 (outcome label).
4. **Sets with partial track data:** long playlists return some tracks with only `id`. These must be fetched in full, not shown as "Untitled". Tested in Task 2 (fixture decode plus the `needsFullFetch` check).
5. **A download that dies halfway:** no partial file may appear in the library folder, because the watcher would index it. Download to a temp file and move into place only on success. Tested in Task 3.

---

### Task 1: Core helpers and self-test harness

**Files:**
- Create: `Sources/PurePlayCore/SoundCloud/SoundCloudLink.swift`
- Create: `Sources/PurePlayCore/SoundCloud/AudioSniffer.swift`
- Create: `Sources/PurePlayCore/SoundCloud/DownloadNaming.swift`
- Modify: `Sources/PurePlayCore/Drive/GoogleAuth.swift:381-388`: give `Keychain.write` a `label: String = "PurePlay – Google Drive"` parameter.
- Modify: `Sources/pureplay-probe/main.swift`: add `--soundcloud-selftest`.

**Interfaces:**
- Produces:
  - `public enum SoundCloudLink { static func normalize(_ input: String) -> URL? }`: trims whitespace; host must be `soundcloud.com`, `www.`, `m.` or `on.soundcloud.com`; forces `https`; `m.`/`www.` → `soundcloud.com`; drops query and fragment; drops a trailing `/`. Path needs ≥ 2 components, except for `on.` links (≥ 1). Returns nil otherwise.
  - `public enum AudioFormat: Equatable { case flac, wav, aiff, mp3, m4a, ogg; var fileExtension: String; var isLosslessContainer: Bool }`: `isLosslessContainer` is true for flac/wav/aiff only. For m4a, the caller decides from the decoded codec (ALAC vs AAC).
  - `public enum AudioSniffer { static func sniff(_ header: Data) -> AudioFormat?; static func sniff(fileAt: URL) -> AudioFormat? }` (the second reads the first 12 bytes).
  - `public enum DownloadNaming { static func sanitize(_ name: String) -> String; static func destination(root: URL, artist: String, title: String, format: AudioFormat) -> URL; static func uniqueURL(_ url: URL, fileManager: FileManager = .default) -> URL }`

- [ ] **Step 1: Write the failing checks.** Add `--soundcloud-selftest` to `pureplay-probe`, with a tiny `check(_ name: String, _ ok: Bool)` that prints `PASS name` / `FAIL name` and counts failures, then `exit(failures == 0 ? 0 : 1)`. Checks:

```swift
check("strip query", SoundCloudLink.normalize("https://soundcloud.com/a/b?si=x&utm_source=y")?.absoluteString == "https://soundcloud.com/a/b")
check("mobile host", SoundCloudLink.normalize(" http://m.soundcloud.com/a/b/ ")?.absoluteString == "https://soundcloud.com/a/b")
check("set link",    SoundCloudLink.normalize("https://soundcloud.com/a/sets/c")?.absoluteString == "https://soundcloud.com/a/sets/c")
check("short link",  SoundCloudLink.normalize("https://on.soundcloud.com/XyZ")?.absoluteString == "https://on.soundcloud.com/XyZ")
check("profile only rejected", SoundCloudLink.normalize("https://soundcloud.com/a") == nil)
check("other host rejected",   SoundCloudLink.normalize("https://evil.com/a/b") == nil)

check("flac", AudioSniffer.sniff(Data("fLaC".utf8) + Data(count: 8)) == .flac)
check("wav",  AudioSniffer.sniff(Data("RIFF\0\0\0\0WAVE".utf8)) == .wav)
check("aiff", AudioSniffer.sniff(Data("FORM\0\0\0\0AIFF".utf8)) == .aiff)
check("aifc", AudioSniffer.sniff(Data("FORM\0\0\0\0AIFC".utf8)) == .aiff)
check("mp3 id3",   AudioSniffer.sniff(Data("ID3".utf8) + Data(count: 9)) == .mp3)
check("mp3 frame", AudioSniffer.sniff(Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 8)) == .mp3)
check("m4a",  AudioSniffer.sniff(Data(count: 4) + Data("ftypM4A ".utf8)) == .m4a)
check("ogg",  AudioSniffer.sniff(Data("OggS".utf8) + Data(count: 8)) == .ogg)
check("html is not audio", AudioSniffer.sniff(Data("<!DOCTYPE html>".utf8)) == nil)
check("mp3 not lossless", !AudioFormat.mp3.isLosslessContainer)

check("slashes/colons", DownloadNaming.sanitize("AC/DC: Live?") == "AC-DC- Live?")
check("dots only",      DownloadNaming.sanitize("...") == "Untitled")
check("long title",     DownloadNaming.sanitize(String(repeating: "a", count: 300)).count == 120)
check("layout", DownloadNaming.destination(root: URL(fileURLWithPath: "/M"), artist: "A/B", title: "T", format: .flac).path == "/M/SoundCloud/A-B/T.flac")
// uniqueURL: in a temp dir, create T.flac and T (2).flac; expect "T (3).flac".
```

- [ ] **Step 2: Run them and see them fail.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: a build error, because `SoundCloudLink` isn't defined yet.
- [ ] **Step 3: Implement the three files.** `sanitize`: replace `/` and `:` with `-`, remove control characters, trim whitespace and leading/trailing dots, cut to 120 characters, and return `"Untitled"` if nothing is left. MP3 frame sync: `b0 == 0xFF && b1 & 0xE0 == 0xE0`. Also add the `label:` parameter to `Keychain.write`.
- [ ] **Step 4: Run the checks again.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: every line `PASS`, exit code 0. Then run `swift build` to make sure the app still compiles.
- [ ] **Step 5: Commit.**

```bash
git add Sources/PurePlayCore/SoundCloud Sources/PurePlayCore/Drive/GoogleAuth.swift Sources/pureplay-probe/main.swift
git commit -m "Add SoundCloud link, format and file-naming helpers"
```

---

### Task 2: SoundCloud API client and setup guide

**Files:**
- Create: `Sources/PurePlayCore/SoundCloud/SoundCloudAuth.swift`
- Create: `Sources/PurePlayCore/SoundCloud/SoundCloudClient.swift`
- Create: `docs/SOUNDCLOUD_SETUP.md`
- Modify: `Sources/pureplay-probe/main.swift`: fixture checks in `--soundcloud-selftest`, plus a live `--soundcloud-resolve <link>`.

**Interfaces:**
- Consumes: `SoundCloudLink.normalize`, `Keychain` (with `label:`).
- Produces:
  - `public struct SoundCloudConfig: Sendable, Equatable { clientID, clientSecret; isComplete }`, shaped like `GoogleOAuthConfig`.
  - `public actor SoundCloudAuth { init(); func configure(_:); func accessToken(forceRefresh: Bool = false) async throws -> String; static func saveSecret(_:) ; static func loadSecret() -> String? }`. Token: `POST https://secure.soundcloud.com/oauth/token`, `Authorization: Basic base64(id:secret)`, form body `grant_type=client_credentials`. Cache until `expires_in − 60 s`. Keychain service: `<bundle id>.soundcloud`, account `client_secret`, label `"PurePlay – SoundCloud"`.
  - `public struct SoundCloudTrack: Decodable, Sendable, Identifiable { id: Int; title: String?; user: User?; downloadable: Bool?; artworkURL: URL?; permalinkURL: URL?; var needsFullFetch: Bool { title == nil }; var artistName: String; var displayTitle: String }` (snake_case keys; `artistName` falls back to `"Unknown Artist"` and `displayTitle` to `"Untitled"`).
  - `public enum SoundCloudItem: Sendable { case track(SoundCloudTrack); case set(title: String, tracks: [SoundCloudTrack]) }`, decoded from `kind` (`"track"` / `"playlist"`).
  - `public enum SoundCloudError: LocalizedError, Equatable { notConfigured, badLink, notTrackOrSet, downloadsDisabled, rateLimited, notFound, http(Int), badResponse(String) }`. `downloadsDisabled` reads: “The uploader hasn't made this track downloadable, so there's no original file to save.”
  - `public struct SoundCloudClient: Sendable { init(auth: SoundCloudAuth); func resolve(_ link: URL) async throws -> SoundCloudItem; func tracks(ids: [Int]) async throws -> [SoundCloudTrack]; func originalFileURL(trackID: Int) async throws -> URL }`
    - Every API request sends `Authorization: OAuth <token>`. On a 401, refresh once and retry, like `DriveClient.download`.
    - `resolve`: expand an `on.soundcloud.com` link first (a HEAD request that follows redirects, then take `response.url`), call `GET https://api.soundcloud.com/resolve?url=<link>`, then fill in any `needsFullFetch` tracks via `tracks(ids:)` (`GET /tracks?ids=1,2,…`, in batches of 50, keeping the set's order).
    - `originalFileURL`: `GET /tracks/{id}/download` **without following redirects** (use a task delegate that returns nil from `willPerformHTTPRedirection`). Return the `Location` header on a 302. If the response is 200 with JSON `{"redirectUri": …}`, return that instead. Map 401/403 → `downloadsDisabled` (when `downloadable == false` was already known, fail before making the request), 404 → `notFound`, 429 → `rateLimited`. The returned CDN URL is fetched later with **no** Authorization header.

- [ ] **Step 1: Write the failing fixture checks** in `--soundcloud-selftest`. They decode inline JSON:
  - a track `{"kind":"track","id":1,"title":"T","user":{"username":"U"},"downloadable":true,"artwork_url":"https://i1.sndcdn.com/artworks-x-large.jpg"}` → `.track` with `artistName == "U"`, `downloadable == true`, `needsFullFetch == false`.
  - a playlist `{"kind":"playlist","title":"S","tracks":[{"id":1,"title":"T","user":{"username":"U"}},{"id":2}]}` → `.set` with 2 tracks, where `tracks[1].needsFullFetch == true` and `tracks[1].displayTitle == "Untitled"`.
  - `{"kind":"user"}` → decoding throws, and `resolve` maps that to `notTrackOrSet`. For the fixture check, assert that decoding throws.
  - `SoundCloudTrack.artwork(size: "t500x500") -> URL?` (add this helper) turns `-large.jpg` into `-t500x500.jpg`, and is nil when `artworkURL` is nil.
- [ ] **Step 2: Run them and see them fail.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: a build error, because the types don't exist yet.
- [ ] **Step 3: Implement `SoundCloudAuth` and `SoundCloudClient`** to the interfaces above.
- [ ] **Step 4: Run the checks again.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: all `PASS`.
- [ ] **Step 5: Add the live command and check it against the real API.** `pureplay-probe --soundcloud-resolve <link>` reads `SOUNDCLOUD_CLIENT_ID` / `SOUNDCLOUD_CLIENT_SECRET` from the environment, prints each track as `id · artist – title · downloadable=…`, and for downloadable tracks prints the host of `originalFileURL`. This step needs the user's SoundCloud app credentials. Ask them to run it with one downloadable link and one non-downloadable link. Expected: the downloadable track prints a CDN host; the other prints the `downloadsDisabled` sentence. If the real response shape differs from the above (redirect vs `redirectUri`, status codes), fix the client to match and note what you found in the commit message.
- [ ] **Step 6: Write `docs/SOUNDCLOUD_SETUP.md`** in the style of `docs/GOOGLE_DRIVE_SETUP.md`: register an app at soundcloud.com/you/apps, copy the client ID and secret into PurePlay ▸ Settings ▸ SoundCloud, and explain that only tracks whose uploader enabled downloads can be saved, and why.
- [ ] **Step 7: Commit.**

```bash
git add Sources/PurePlayCore/SoundCloud Sources/pureplay-probe/main.swift docs/SOUNDCLOUD_SETUP.md
git commit -m "Add SoundCloud API client for original-file downloads"
```

---

### Task 3: Downloader (one track → a saved, labelled file)

**Files:**
- Create: `Sources/PurePlayCore/SoundCloud/SoundCloudDownloader.swift`
- Modify: `Sources/PurePlayCore/Drive/DriveClient.swift:167`: make `DownloadOperation` `internal` (it is currently `private`) so it can be reused.
- Modify: `Sources/pureplay-probe/main.swift`: `--soundcloud-download <link> <folder>`, plus the outcome-label checks in `--soundcloud-selftest`.

**Interfaces:**
- Consumes: `SoundCloudClient.originalFileURL`, `AudioSniffer.sniff(fileAt:)`, `DownloadNaming.destination` / `uniqueURL`, `TrackLoader.load(url:)`, `DownloadOperation`.
- Produces:
  - `public struct SavedDownload: Sendable { url: URL; track: Track?; format: AudioFormat; isLossless: Bool; var label: String }`. `label` is `track.formatDescription` when lossless; otherwise `"\(codec) — the uploader's original is lossy"`. `isLossless` is `format.isLosslessContainer || (format == .m4a && track?.codec == "ALAC")`.
  - `public struct SoundCloudDownloader: Sendable { init(client: SoundCloudClient); func download(_ track: SoundCloudTrack, into root: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> SavedDownload }`
    - Order: fail fast with `downloadsDisabled` if `track.downloadable == false` → `originalFileURL` → download to a temp file in `FileManager.default.temporaryDirectory`, with no auth header → sniff (`nil` → `badResponse("not an audio file")`, then delete the temp file) → `uniqueURL(destination(…))` → create folders → `moveItem` → write `cover.jpg` in that folder if it doesn't exist yet (best effort; errors ignored) → `TrackLoader.load`.
    - On any thrown error, the temp file is removed and nothing is left under `root`.

- [ ] **Step 1: Write the failing checks** in `--soundcloud-selftest` for the label logic. Add `static func makeLabel(format: AudioFormat, track: Track?) -> (isLossless: Bool, label: String)` on `SavedDownload` so it can be checked without a network:
  - `.flac` with a track whose `formatDescription` is `"FLAC · 24-bit · 48 kHz · Stereo"` → `(true, that string)`.
  - `.mp3` with codec `"MP3"` → `(false, "MP3 — the uploader's original is lossy")`.
  - `.m4a` with codec `"AAC"` → lossy; `.m4a` with codec `"ALAC"` → lossless.
- [ ] **Step 2: Run them and see them fail.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: a build error.
- [ ] **Step 3: Implement `SoundCloudDownloader` and `SavedDownload`.**
- [ ] **Step 4: Run the checks again.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: all `PASS`.
- [ ] **Step 5: Check it live, with the user's credentials.** Run `swift run pureplay-probe --soundcloud-download <downloadable link> /tmp/sc-test`. Expected: the file lands at `/tmp/sc-test/SoundCloud/<Artist>/<Title>.<ext>` with `cover.jpg` beside it, and the printed label matches `swift run pureplay-probe <that file>`. Run it again and expect a ` (2)` file. Then press Ctrl-C partway through a large download and check that `find /tmp/sc-test -newer <marker>` shows no partial file.
- [ ] **Step 6: Commit.**

```bash
git add Sources/PurePlayCore Sources/pureplay-probe/main.swift
git commit -m "Save SoundCloud originals into the library with honest format labels"
```

---

### Task 4: In-app download sheet, Settings and menu

**Files:**
- Create: `Sources/PurePlay/SoundCloudModel.swift`
- Create: `Sources/PurePlay/SoundCloudViews.swift`
- Modify: `Sources/PurePlay/PlayerModel.swift:115-118`: add `let soundCloud = SoundCloudModel(library:)`, built after `library`.
- Modify: `Sources/PurePlay/PurePlayApp.swift`: inject `model.soundCloud` into `ContentView` and `SettingsView`; in `PlayerCommands`, add **Download from SoundCloud…** (⇧⌘D) after **Add Music…**, setting `soundCloud.isSheetPresented = true`.
- Modify: `Sources/PurePlay/ContentView.swift`: `.sheet(isPresented: $soundCloud.isSheetPresented) { SoundCloudDownloadSheet() }`.
- Modify: `Sources/PurePlay/DriveViews.swift` (`SettingsView`): add `SoundCloudSettingsSection()` after the Google Drive section.
- Modify: `README.md`: a features-table row and a `pureplay-probe --soundcloud-download` line under the probe examples.

**Interfaces:**
- Consumes: `SoundCloudAuth`, `SoundCloudClient`, `SoundCloudDownloader`, `SavedDownload`, `SoundCloudError`, `LibraryModel.folders`.
- Produces:
  - `@MainActor final class SoundCloudModel: ObservableObject` with:
    - `@Published var clientID` (UserDefaults `soundCloudClientID`), `@Published var clientSecret` (keychain, saved on change), `@Published var downloadFolder: URL?` (UserDefaults `soundCloudDownloadFolder`; defaults to `library.folders.first`), `@Published var isSheetPresented`, `@Published var link`, `@Published private(set) var jobs: [Job]`.
    - `var isConfigured: Bool`, `func startDownload()`, `func chooseDownloadFolder()`, `func clearFinished()`.
  - `struct Job: Identifiable { id: Int (track id); title; artist; state: State }` with `enum State { case waiting, downloading(Double), saved(SavedDownload), unavailable(String), failed(String) }`.
  - `startDownload()`: if `downloadFolder` is nil (no library folder and none chosen), call `chooseDownloadFolder()` first and stop if the user cancels; normalise the link (show `badLink` if nil), resolve it, append one `Job` per track, then run at most **2** downloads at a time. `downloadsDisabled` → `.unavailable(message)`. Every other error → `.failed(message)`. A track that is already queued or downloading is not added again.

- [ ] **Step 1: Build `SoundCloudModel` and the views.** The sheet has a link field with a Download button (disabled while the field is empty or `!isConfigured`); a "Saving to: <folder> [Change…]" row; a list of jobs. Each job row shows a progress bar, a ✓ with `label` (secondary colour when lossy), "No original available", or a red error. The list ends with Clear Finished and Done. When not configured, the sheet shows the same "Open Settings…" prompt `DriveViews.swift:14-16` uses, pointing to `docs/SOUNDCLOUD_SETUP.md`. The Settings section has Client ID, a secure Client secret field, and Download folder with Change…, with a footer pointing to the setup guide.
- [ ] **Step 2: Build.** Run `swift build`. Expected: it compiles with no new warnings in the SoundCloud files.
- [ ] **Step 3: Check it in the app.** Run `swift run PurePlay`. Then:
  - Press ⇧⌘D and check the sheet opens.
  - With no credentials, check the sheet shows the Settings prompt.
  - With credentials, paste one downloadable link, one non-downloadable link and one set, and check each row ends in the right state.
  - Check the saved files appear in the library's album grid without a manual rescan.
  - Take a screenshot of the finished sheet.
- [ ] **Step 4: Run the self-tests again.** Run `swift run pureplay-probe --soundcloud-selftest`. Expected: all `PASS`.
- [ ] **Step 5: Commit.**

```bash
git add Sources/PurePlay README.md
git commit -m "Add Download from SoundCloud to PurePlay"
```
