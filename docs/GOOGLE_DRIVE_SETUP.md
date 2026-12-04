# Connecting PurePlay to Google Drive

PurePlay reads your music from Google Drive through your own Google Cloud OAuth client. Google doesn't let apps share one client for this kind of access without a paid security review, so each copy of PurePlay brings its own. It's free and takes about 10 minutes, once.

PurePlay only asks for **read-only** access (`drive.readonly`). It never changes, moves or deletes anything in your Drive.

## 1. Create a Google Cloud project

1. Go to <https://console.cloud.google.com/> and sign in with the Google account that holds your music.
2. Open the project picker at the top, then choose **New project**. Name it `PurePlay` and click **Create**, then make sure it's selected.

## 2. Turn on the Google Drive API

1. Go to **APIs & Services → Library**.
2. Search for **Google Drive API**, open it and click **Enable**.

## 3. Configure the consent screen

1. Go to **APIs & Services → OAuth consent screen**, which may be labelled **Google Auth Platform**. Click **Get started**.
2. Fill in the **App information**: app name `PurePlay` and your email as the support email.
3. For **Audience**, choose **External**. If you're on a Google Workspace account and only you will use it, **Internal** is simpler and skips steps 4–5.
4. Enter your email as the contact, agree to the policy, and click **Create**.
5. Under **Audience → Test users**, click **Add users** and add your own Google address.

> **Testing vs. production:** while the app's publishing status is *Testing*, Google expires its sign-ins after **7 days**, so PurePlay will ask you to sign in again weekly. To avoid that, click **Publish app** under **Audience**. You don't need Google's verification for personal use. You'll just see an "unverified app" warning when you sign in, and the app is limited to 100 users.

## 4. Create the OAuth client

1. Go to **Clients** (or **APIs & Services → Credentials**) and choose **Create client** (or **Create credentials → OAuth client ID**).
2. For **Application type**, choose **Desktop app**. Name it `PurePlay` and click **Create**.
3. Copy the **Client ID** and the **Client secret**.

A desktop client's "secret" isn't actually secret: Google expects it to ship inside apps. Even so, don't commit it to a public repo. PurePlay stores it in your user preferences, not in the project.

## 5. Sign in from PurePlay

1. Open PurePlay, then go to **PurePlay → Settings…** (⌘,).
2. Paste the **Client ID** and **Client secret**.
3. Click **Sign in with Google**. Your browser opens Google's sign-in page.
   - If you see **"Google hasn't verified this app"**, click **Continue**. This is your own app.
   - Allow **"See and download all your Google Drive files"**.
4. The browser says **"PurePlay is connected"**. Switch back to PurePlay.
5. Click **Google Drive** in the toolbar. PurePlay scans your Drive and lists your music.

## How it works

- **Library:** PurePlay lists every audio file in your Drive, in any folder. For FLAC files it reads just the beginning of each file, usually a few KB, to get tags, the format and the length, without downloading the whole thing. The library is saved locally, so it shows up instantly, and PurePlay checks Drive again every 10 minutes and whenever you click ↻.
- **Playback:** when you play a track, PurePlay downloads it first. A typical CD-quality FLAC takes 1–3 seconds on a good connection. While a track plays, the next one downloads in the background, so gapless playback and sample-rate matching work the same as with local files.
- **Offline cache:** downloaded tracks stay in `~/Library/Caches/app.pureplay.player/Drive` up to the limit you set in Settings (5 GB by default). When the cache is full, the tracks you played longest ago are removed first. A ✓ cloud icon means a track is downloaded, and **Download for Offline** in the right-click menu fetches tracks ahead of time.
- **Sign-in:** PurePlay keeps your Google refresh token in your login keychain. **Sign Out** deletes it, revokes access on Google's side, and clears the cache.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| `access_denied` or "app is being tested" | Add your Google account under **Audience → Test users** (step 3.5). |
| `redirect_uri_mismatch` | The client type must be **Desktop app**, not Web application. |
| Signed out after a week | The app is still in *Testing*. Publish it (see the note in step 3). |
| A keychain prompt after rebuilding PurePlay | Builds are signed ad hoc, so macOS sees each rebuild as a new app. Click **Always Allow**. |
| Some files are missing | PurePlay finds files Drive labels as audio. A FLAC uploaded with a generic type (`application/octet-stream`) won't appear until Drive recognises it. Re-uploading it usually fixes that. |
| WAV, AIFF or M4A tracks show no tags or length | PurePlay only reads tags ahead of time for FLAC. Other formats fill in after their first play. |
