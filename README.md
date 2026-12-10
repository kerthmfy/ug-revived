<p align="center"><img src="assets/icon.png" width="128" alt="UG Revived icon"></p>

# UG... Revived!

Brings the Ultimate Guitar Tabs 2.1.0 app back to life on iOS 6.

UG Revived is a MobileSubstrate tweak that answers the
app's old requests on the device itself, using Ultimate Guitar's public web
pages as the source. 

Not affiliated with Ultimate Guitar.

## What works

- Search with live suggestions (above the field on an iPhone, clear of the
  keyboard; under it on an iPad, down to the tab bar), artist pages, advanced
  search
- Tabs and chords, with chord diagrams and transpose
- Top 100, Random, Tab packs, What's new
- Favorites, kept on the device
- Tools: metronome, chromatic and guitar tuners, chords library
- Tools pack, Guitar Tools and Tab Pro unlocked (these one-time purchases are
  no longer sold). Tab Pro opens, but Pro tabs themselves are not fetched.
- Reading: a bigger or smaller tab text, dark reading, wrapped long lines, the
  reading position kept per tab, and the screen kept awake while reading
- Recent searches, offered before a word is typed
- Offline: tabs read before open again with no network, and a search falls
  back to what was read or to the tabs already on the device
- Favorites: each list keeps its search bar in reach, and sorts by name
- iPad: a native layout in portrait and landscape, the app's own navigation
  bar (or a rail down the left, see Settings), and the list a tab was opened
  from beside the tab in landscape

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

Navigation is the app's own on both devices: the bottom bar with its order,
icons and labels, and the original navigation bars and back buttons. The rail
is off by default; Settings > UG Revived > Side navigation turns it on, and
then it takes the bottom bar's place on an iPad.

Checked on an iPad 2 and an iPhone 4S (iOS 6.1.3): the original bottom bar on
both, the Top 100 list beside a tab it opened on the iPad, and the reading
settings (size, dark, wrapped lines, the column) on a real tab.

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
| Clear the last search (iPhone; off on iPad, where the app crashes after a search, see below) | on |
| Sort favorites by name | on |
| Side navigation (iPad, a rail down the left instead of the bottom bar) | off |
| List beside the tab (iPad, landscape) | on |

Reading positions and recent searches are kept in the app's own Documents
folder, and never leave the device.

## Offline

What the app has already opened is kept on the device. A tab's page and its
chord shapes are kept for a week, then fetched again (so an edited tab shows
up), and kept for two months for reading with no network. A search's results
are kept for an hour, and for two weeks offline; with no network and nothing
kept for a query, the tabs on the device that match it are offered instead, and
they open from the same cache.

Every page is checked before it is kept and when it is read: a page the app
could not parse is dropped and fetched again, and a failed write never leaves
a half-written file behind. At launch the caches are pruned: pages older than
two months go, and all but the newest 300 tabs.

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
builds contain none of it.

### Tests

The tweak's own logic (the XML it builds, its escaping, chords, transpose,
caches, and how requests are dropped and serialised) is checked on a Mac, with
no device or app:

```sh
tools/tests/run.sh             # 102 checks, all passing
```

The tests are built from `tweak/src` as it is, so they cannot pass against
code that has drifted. What needs the app, the rail and the network is checked
on the device instead, by the debug build below. How the app talks to its old servers, and how each
route is answered now, is in [docs/PROTOCOL.md](docs/PROTOCOL.md).

### Checking a build on the device

Changes made by the tweak are not visible from a Mac, so the debug build
answers over SSH instead. Install it with `make UGDEBUG=1` then
`./deploy.sh <device-ip>`, and drive it:

```sh
cd tweak
./ugtest.sh <ip> launch "wait 8" selfcheck shell "shot home"
./pull-log.sh <ip>            # what every step answered
open shots/home.png           # the screen it was on
```

`selfcheck` checks the tweak's own decisions inside the app (the rail and panel
sizes, the reading column, recent searches, the hash) and answers how many
passed. `shell` answers what the iPad shell is doing now (rail, tab bar, panel,
screen size). `css`, `recent` and `readpos` answer the reading settings and
what is stored, and `cache` what is kept for offline. `tables`, `dump` and
`shot` show the screen: table geometry, the view tree, and a screenshot;
`screen` answers the window, the app view and the rail, with their turns.
`stress N` asks for N tab pages at once, and `js` runs a script in the tab's
page (from its argument, or `Documents/ug-js.txt`). Every answer is a line in the probe log
(`<app>/Documents/ug-probe.jsonl`), with no tab text in it.

---
## AI Disclosure

Roughly 70-80% of this project were AI assisted with my own supervision and carefully reviewing each of its output. If you're against AI-made tweaks/apps then this is not for you. These were just personal projects of mine that i'd love to share with y'all :)
