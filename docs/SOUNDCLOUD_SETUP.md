# Downloading from SoundCloud

PurePlay can save a SoundCloud track's **original file**, meaning the exact file the artist uploaded, into your music library. It needs your own SoundCloud API app to do that. It's free and takes a few minutes, once.

## What you can (and can't) download

SoundCloud never streams lossless audio. Its streams are MP3, Opus or AAC at 64–256 kbps. Sites that offer "SoundCloud to FLAC" save that lossy stream inside a FLAC file: it's bigger, but it sounds no better.

The only lossless audio on SoundCloud is the **original upload**. It's available when the uploader has turned on downloads for a track, which shows as a **Download file** option on the track's page. So PurePlay:

- saves the original byte-for-byte when downloads are enabled. That's often a WAV, FLAC or AIFF.
- skips tracks without downloads enabled, and tells you so. It never saves the stream.
- labels the file with its real format. If an uploader's original is an MP3, PurePlay says so: "MP3 — the uploader's original is lossy".

## 1. Register a SoundCloud app

1. Sign in to SoundCloud and go to <https://soundcloud.com/you/apps>.
2. Choose **Register a new application**. Name it `PurePlay`, accept the API terms, and save.
   SoundCloud sometimes reviews new apps or pauses registrations. If the page asks you to fill in a form, describe it as "personal desktop app that downloads originals of tracks whose uploaders enabled downloads".
3. Copy the app's **Client ID** and **Client secret**.

## 2. Add it to PurePlay

1. Open PurePlay, then go to **PurePlay → Settings…** (⌘,).
2. Under **SoundCloud**, paste the **Client ID** and **Client secret**. The secret is kept in your login keychain.
3. Optionally, choose the **Download folder**. By default it's your first music library folder.

## 3. Download

1. Choose **File → Download from SoundCloud…** (⇧⌘D).
2. Paste a track or set (playlist) link and click **Download**. Share links from the app (`on.soundcloud.com/…`) work too.
3. Each track shows its progress and then its result:
   - **✓ FLAC · 24-bit · 48 kHz · Stereo**: saved, lossless.
   - **✓ MP3 — the uploader's original is lossy**: saved, but the original itself isn't lossless.
   - **No original available**: the uploader hasn't enabled downloads.
   - **Download limit reached**: downloads are on, but the uploader's free download limit for the track is used up.

Files are saved as `<Download folder>/SoundCloud/<Artist>/<Title>.<ext>`, with the track's artwork as `cover.jpg` in the same folder. If the folder is in your library, the files appear in the album grid by themselves. PurePlay never overwrites a file. A second copy is saved as `Title (2).flac`.

## Checking from the command line

```bash
SOUNDCLOUD_CLIENT_ID=… SOUNDCLOUD_CLIENT_SECRET=… swift run pureplay-probe --soundcloud-resolve <link>
```

This lists each track in the link and whether it has a downloadable original.
