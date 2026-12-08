<p align="center"><img src="assets/icon.png" width="128" alt="UG Revived icon"></p>

# UG... Revived!

Brings the Ultimate Guitar Tabs 2.1.0 app back to life on iOS 6.

UG Revived is a MobileSubstrate tweak that answers the
app's old requests on the device itself, using Ultimate Guitar's public web
pages as the source. 

Not affiliated with Ultimate Guitar.

## What works

- Search with live suggestions, artist pages, advanced search
- Tabs and chords, with chord diagrams and transpose
- Top 100, Random, Tab packs, What's new
- Favorites, kept on the device
- Tools: metronome, chromatic and guitar tuners, chords library
- Tools pack, Guitar Tools and Tab Pro unlocked (these one-time purchases are
  no longer sold). Tab Pro opens, but Pro tabs themselves are not fetched.
- Reading: a bigger or smaller tab text, dark reading, wrapped long lines, the
  reading position kept per tab, and the screen kept awake while reading
- Recent searches, offered before a word is typed
- Favorites: each list keeps its search bar in reach, and sorts by name
- iPad: a native layout in portrait and landscape

Removed: the rating bar, "Now playing", the big search button and the
notification badges.

## Requirements

- A jailbroken device on iOS 6 with MobileSubstrate
- TLSFix, so iOS 6 can reach today's HTTPS (installed automatically from the Cydia source)
- Ultimate Guitar Tabs 2.1.0 (`com.ultimateguitar.tabs100`). It is no longer
  on the App Store; get it with [Veteris](https://repo.victorlobe.me), which
  downloads old app versions with your Apple ID (a paid app needs to be in your
  purchases). Version 1.7.9 also works for search and tabs, without the extras.

Tested on an iPhone 4S and an iPad 2, both on iOS 6.1.3.

### iPad

2.1.0 is an iPhone app, but on an iPad UG Revived opens it full screen in its
iPad layout. Nothing in the app needs editing: a small part of the tweak tells
SpringBoard not to run it in the iPhone-sized window. Restart SpringBoard once
after installing (Cydia offers it).

## Settings

Settings > UG Revived, on the device (a change applies the next time the app
needs the value, usually the next tab opened):

| option | default |
|---|---|
| Tab font size (app default, 13, 15, 18 or 21 pt) | app default |
| Dark reading mode | off |
| Remember reading position | on |
| Keep screen awake while reading | on |
| Recent searches | on |
| Sort favorites by name | on |

Reading positions and recent searches are kept in the app's own Documents
folder, and never leave the device.

## Install

1. In Cydia, add the source `https://kerthmfy.github.io/repo/`.
2. Install **UG Revived**. Cydia installs TLSFix along with it.
3. Reopen Ultimate Guitar. No respring is needed.

The `.deb` is also on [Releases](https://github.com/kerthmfy/ug-revived/releases)
for installing with iFile or `dpkg -i`.

## Build

Theos with the iOS 6.1 SDK. Theos does not accept paths with spaces.

```sh
cd tweak
make package FINALPACKAGE=1        # release .deb in tweak/packages/
./deploy.sh <device-ip>            # or install a build over SSH
```

`make UGDEBUG=1` adds a test harness driven by `tweak/ugtest.sh`; release
builds contain none of it. How the app talks to its old servers, and how each
route is answered now, is in [docs/PROTOCOL.md](docs/PROTOCOL.md).

---
## AI Disclosure

Roughly 70-80% of this project were AI assisted with my own supervision and carefully reviewing each of its output. If you're against AI-made tweaks/apps then this is not for you. These were just personal projects of mine that i'd love to share with y'all :)
