<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="MeiRadio icon">
</p>

<h1 align="center">MeiRadio</h1>

<div align="center">
  
![Version](https://img.shields.io/github/v/release/stickpin/MeiRadio)
![Downloads](https://img.shields.io/github/downloads/stickpin/MeiRadio/total)

</div>

<p align="center">A small macOS radio player for the Nostalgie, Energy (NRJ) and Radio BOB! web radios.</p>

<p align="center">
  <img src="docs/screenshots/mini.png" width="560" alt="The mini player">
</p>
<p align="center">
  <img src="docs/screenshots/main.png" width="760" alt="MeiRadio playing Radio BOB! Classic Rock">
</p>


## Download

Download the latest `MeiRadio-x.y.z.zip` from the [Releases](../../releases/latest) page, unzip it and move `MeiRadio.app` to Applications. The app isn't signed with an Apple Developer ID, so see [Opening an unsigned build on another Mac](#opening-an-unsigned-build-on-another-mac) the first time you open it.

## Features

- Three radios: every Nostalgie and Energy channel, and all Radio BOB! streams (live, decades, genres and artists, grouped like on their website). Each radio is a section in the sidebar that you can open and close.
- Favorites on top, sorted by name.
- Station icons, with a blue (Nostalgie), red (Energy) or orange (Radio BOB!) dot.
- Now playing: the current song with cover art and progress, refreshed when the song ends.
- In sync with what you hear: the song changes when it actually starts in your speakers, using the song markers inside the stream (the station's song data runs up to a minute ahead of the audio). Ads show as "Advertisement", and the playlist only lists songs you've already heard.
- Last-hour history, with links to Apple Music.
- Control Center (Now Playing) and the keyboard media keys.
- Optional notification when the song changes (bell button in the toolbar, or the Playback menu).
- Keep Window on Top (pin button in the toolbar, or the Window menu). Off by default, remembered between launches.
- Mini player: just the now-playing header in a small window (toolbar button, or Window > Mini Player, ⇧⌘M). The player stays in the same place on screen when you switch, and MeiRadio reopens in the mini player if you quit in it.
- Search across channels (⌘F).
- Updates itself: MeiRadio looks for a new version once a day and installs it when you agree. Turn it off in Settings or the MeiRadio menu, where you can also check right away.
- App icon: Automatic (follows Light and Dark Mode), Light or Dark, in MeiRadio > Settings… (⌘,). The Dock shows it also while MeiRadio is closed; in Finder, macOS chooses the icon.
- English and German: MeiRadio follows the language of your Mac. Station and song names are shown as the stations send them.
- The About window thanks the stations and links to their websites.

## Requirements

- macOS 14 or later.
- Xcode to build.
- Release builds are universal (Apple silicon and Intel: arm64 and x86_64).

## Build from source

In Xcode: open `MeiRadio.xcodeproj` and press ⌘R.

From Terminal:

```bash
xcodebuild -project MeiRadio.xcodeproj -scheme MeiRadio -configuration Release -derivedDataPath build
open build/Build/Products/Release/MeiRadio.app
```

To keep it, drag `MeiRadio.app` into `/Applications`.

## Opening an unsigned build on another Mac

The app is not signed with a Developer ID, so macOS may refuse to open it after it is downloaded or copied over. Either:

- Run these in Terminal, then open the app:

  ```bash
  xattr -cr /Applications/MeiRadio.app
  chmod +x /Applications/MeiRadio.app/Contents/MacOS/MeiRadio
  codesign --force --deep --sign - /Applications/MeiRadio.app
  ```

- Or try to open it once, then go to System Settings › Privacy & Security and click **Open Anyway**.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘P | Play or pause |
| ⌘] | Next station |
| ⌘[ | Previous station |
| ⌘D | Add or remove the station from Favorites |
| ⌘F | Search the stations |
| ⌘, | Settings |

## Stations

The radios are defined in `RadioSource.all` in `MeiRadio/Models.swift`. Each radio has its own source adapter that maps the station's data to the same channels and songs:

- Nostalgie and Energy (`NRJSource.swift`): each radio points to a config file listing every channel, which is loaded automatically.
- Radio BOB! (`BobSource.swift`): the station list is built from the Radio BOB! website, kept on disk and refreshed in the background at most once a week (or when a stream fails). A copy ships inside the app, so the list is there at once on the first launch.

## Disclaimer

MeiRadio is an unofficial personal project. It is not affiliated with or endorsed by NRJ, ENERGY, NOSTALGIE or RADIO BOB!. All streams, names, logos, artwork and song metadata belong to the stations and their respective owners. Thank you to [ENERGY](https://www.energy.de), [NOSTALGIE](https://nostalgie-radio.de) and [RADIO BOB!](https://www.radiobob.de) for the music.

---

Copyright © 2026 Jacob Berelman. Released under the [MIT License](LICENSE).
