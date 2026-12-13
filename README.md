# MusicStuff

A jailbreak tweak that restyles and extends the Apple Music app, its lock screen player and Control Center.

**Made for iOS 16, rootless (Dopamine), arm64/arm64e.** Other iOS versions aren't tested; Feature Check
(below) shows what works on yours.

## Features

- **Look**: themes and custom colors, fonts, artwork backgrounds, a glass "pill" tab bar with a round
  now-playing button, a see-through top bar, decluttering (hide tabs, upsells, account button…).
- **Now Playing**: glass player, animated background, swipe the artwork to skip, double-tap to like,
  playback speed, sleep timer, audio info, long-press seeking, remembered shuffle/repeat.
- **Lyrics**: your songs' own lyrics plus synced lyrics from [LRCLIB](https://lrclib.net), in Music's
  lyrics panel and on the lock screen (size and height adjustable).
- **Lock screen**: glass player, swipe the song title to skip (same feel as Up Next), artwork
  background, hide AirPlay / volume / route label.
- **Up Next**: [NextUp 3](https://github.com/Yves000/NextUp3) by Yves, built in: shows the next song
  under the lock screen, Control Center and Dynamic Island players; swipe it to skip.
  Installing MusicStuff replaces a separate NextUp 3.
- **Discord status**: [iPresence](https://github.com/kainograze/iPresence) by kainograze, built in:
  "Listening to" with the song, time bar and Apple Music's icon. Log in on Discord's own page. Album
  covers come straight from the phone and are uploaded to your own Discord application (paste its
  Application ID). Setting a status from a user account isn't allowed by Discord's terms; use at your
  own risk.
- **Last.fm** scrobbling, **listening stats**, **song importer** (add your own files to Music),
  edit song info, Smart Shuffle.
- **Feature Check** (Settings → MusicStuff): what each feature found on your phone, a shareable
  debug report, and **Test Everything**, which turns every feature on, tests them all, then puts
  your settings back and shows a report.

## Install

Grab the `.deb` from Releases and install it with Sileo or Zebra (not plain `dpkg`: it needs
[libSandy](https://github.com/opa334/libSandy), which the package manager installs for you).
Then respring.

## Build

Needs macOS with Xcode (clang + the iOS SDK) and Python 3. No Theos needed: NextUp's Logos files
are preprocessed with the copy of Logos in `tools/logos`.

```sh
python3 build.py        # writes packages/com.musicstuff.tweak_<version>_iphoneos-arm64.deb
```

The version is set in `build.py` (`VERSION`) and `Shared/MSCommon.h` (`MS_VERSION`).

## Layout

| Folder | What |
| --- | --- |
| `Music/` | Hooks inside Music (MusicStuff.dylib) |
| `SpringBoard/` | Lock screen, lyrics on the lock screen, Discord status (MusicStuffSB.dylib) |
| `MRUI/` | The lock screen / Control Center player, which runs in MediaRemoteUI |
| `NextUp/` | NextUp 3 (upstream, lightly adapted; see `NextUp/README-MusicStuff.md`) |
| `Shared/` | Settings, preferences, settings screens shared by Music and the Settings app |
| `Prefs/` | The Settings app page |
| `Importer/`, `Import/` | The song importer app |
| `tools/logos/` | Logos preprocessor from Theos |

## Credits and license

- NextUp 3 by Yves, GPL-3.0.
- iPresence by kainograze, GPL-2.0 or later (ported to Objective-C inside SpringBoard).
- Logos from Theos, GPL-3.0 or later.
- Synced lyrics from LRCLIB.

MusicStuff is licensed under the GNU General Public License v3.0 (see `LICENSE`), since it includes
GPL-3.0 code. Apple Music and its icon are Apple's; this project isn't affiliated with Apple or Discord.
