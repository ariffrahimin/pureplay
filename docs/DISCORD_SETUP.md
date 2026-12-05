# Showing what's playing on Discord

PurePlay can show a **Listening to PurePlay** card on your Discord profile while music plays. The card has the song, the artist, the album cover and a progress bar. This uses Discord **Rich Presence**: PurePlay talks to the Discord app running on your Mac, so it never needs your Discord login or a bot.

Discord needs a free *application* to label the card. You create it once; it takes about two minutes.

## 1. Create a Discord application

1. Open the [Discord Developer Portal](https://discord.com/developers/applications) and sign in with your Discord account.
2. Click **New Application**.
3. Name it **PurePlay** and click **Create**. This name is what appears after "Listening to", so you can pick something else if you like.
4. On the **General Information** page, copy the **Application ID** (a long number).

## 2. Add the PurePlay logo

The logo shows when no album cover is found, and as the small badge in the corner of the cover.

1. In the same application, open **Rich Presence → Art Assets**.
2. Click **Add Image(s)** and choose `Resources/AppIcon.png` from this repo (or any square image at least 512×512).
3. Name the image exactly **`pureplay`** and click **Save Changes**.

Newly uploaded images can take a few minutes before Discord shows them.

## 3. Turn it on in PurePlay

1. Open **PurePlay → Settings** (⌘,).
2. In the **Discord** section, paste the Application ID.
3. Switch on **Show what's playing on Discord**.

**Status** should say **Connected as** followed by your Discord name. Play something and check your profile in Discord.

## How it behaves

- The card appears while music plays and disappears when you pause, stop or quit PurePlay, as Spotify's does.
- The progress bar follows seeking and track changes.
- **Album covers** are looked up by artist and album name, first in Apple's iTunes Search and then in MusicBrainz / the Cover Art Archive, because Discord can only show images from a web link. PurePlay only accepts a cover whose artist and album names match, so it shows the PurePlay logo rather than a wrong cover. Turn off **Look up album covers online** if you don't want the artist and album names sent to those services.
- If Discord isn't running, PurePlay keeps trying every 20 seconds and connects when Discord opens.

## Troubleshooting

| Status says | Fix |
| --- | --- |
| Discord isn't running. | Open the Discord desktop app. The web version of Discord can't receive Rich Presence. |
| Discord didn't accept the Application ID. | Copy the **Application ID** again from General Information. It isn't the Public Key or the client secret. |
| Connected, but nothing shows on the profile | In Discord, open **User Settings → Activity Privacy** and turn on **Share your detected activities with others**. |
| The card shows no image | Check that the art asset is named exactly `pureplay`, and give Discord a few minutes after uploading. |

To test without the app window:

```bash
swift run pureplay-probe --discord <application-id> 30            # shows a test card for 30 seconds
swift run pureplay-probe --cover "Radiohead" "OK Computer"        # the cover URL PurePlay would use
```
