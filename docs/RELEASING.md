# Releasing PurePlay

Releases are built by GitHub Actions ([`.github/workflows/release.yml`](../.github/workflows/release.yml)). Pushing a version tag builds the DMG, signs it for in-app updates, and publishes a GitHub Release with two files:

- `PurePlay-<version>.dmg`: the installer.
- `appcast.xml`: the update feed. Installed copies of PurePlay read it from `https://github.com/ariffrahimin/pureplay/releases/latest/download/appcast.xml`.

## One-time setup

### 1. The update signing key

Every update is signed with a private Ed25519 key. PurePlay only installs an update whose signature matches the public key built into the app (`SUPublicEDKey` in `Resources/Info.plist`). This protects against tampered downloads.

The key is in your login Keychain as **PurePlay update signing key** (service `app.pureplay.sparkle`). It was created with:

```bash
swift scripts/update-signing.swift generate
```

**Back it up**, for example in your password manager. If it's lost, existing installs can't accept updates signed with a new key, and everyone has to reinstall from a DMG once.

### 2. Give the key to GitHub Actions

1. Copy the key to the clipboard:
   ```bash
   security find-generic-password -s app.pureplay.sparkle -a ed25519 -w | pbcopy
   ```
2. On GitHub, open the repo's **Settings → Secrets and variables → Actions** and click **New repository secret**.
3. Name it **`SPARKLE_PRIVATE_KEY`**, paste the key, and click **Add secret**.

Without this secret, the release workflow stops with an error instead of publishing an update that can't be installed.

### 3. Keep the releases public

Installed copies download the feed and the DMG without signing in, so the repository (or at least its releases) must be public.

## Making a release

1. Update [`.github/release-notes.md`](../.github/release-notes.md). It's Markdown and is used for both the GitHub Release page and the **A new version is available** window in PurePlay. `{{VERSION}}` is replaced with the version number.
2. Commit and push.
3. Tag and push the tag:
   ```bash
   git tag v0.3.0
   git push origin v0.3.0
   ```

The workflow takes the version from the tag and uses the run number as the build number, which Sparkle compares to decide what's newer. When the release is published, installed copies find it within a day, or straight away with **PurePlay → Check for Updates…**.

## Notes

- Copies older than the first version with the updater (0.3.0) can't update themselves. They need one manual install from the DMG.
- Builds are ad-hoc signed, not notarized. Updates installed by PurePlay itself don't show the "Open Anyway" warning; only a first install from the DMG does.
- To build a feed by hand (for example, to test with a local server), see `scripts/make-appcast.sh`.
