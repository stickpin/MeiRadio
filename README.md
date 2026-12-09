<p align="center">
  <img src="MeiRadio/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="128" height="128" alt="MeiRadio icon">
</p>

<h1 align="center">MeiRadio</h1>

<p align="center">A small macOS radio player for the Nostalgie and Energy (NRG) web radios.</p>

## Download

Download the latest `MeiRadio-x.y.z.zip` from the [Releases](../../releases/latest) page, unzip it and move `MeiRadio.app` to Applications. The app isn't signed with an Apple Developer ID, so see [Opening an unsigned build on another Mac](#opening-an-unsigned-build-on-another-mac) the first time you open it.

## Features

- All 72 channels from the Nostalgie and Energy configs, grouped by radio and sorted by name.
- Favorites on top, sorted by name.
- Station icons from each channel's `streamCover`, with a blue (Nostalgie) or red (Energy) dot.
- Now playing: the current song with cover art and progress, refreshed when the song ends.
- In sync with what you hear: the song changes when it actually starts in your speakers, using the song markers inside the stream (the station's song data runs up to a minute ahead of the audio). Ads show as "Advertisement", and the playlist only lists songs you've already heard.
- Last-hour history, with links to Apple Music.
- Control Center (Now Playing) and the keyboard media keys.
- Optional notification when the song changes (bell button in the toolbar, or the Playback menu).
- Keep Window on Top (pin button in the toolbar, or the Window menu). Off by default, remembered between launches.
- Mini player: just the now-playing header in a small window (toolbar button, or Window > Mini Player, ⇧⌘M). The player stays in the same place on screen when you switch, and MeiRadio reopens in the mini player if you quit in it.
- Search across channels.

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

## Stations

The radios are defined in `RadioSource.all` in `MeiRadio/Models.swift`. Each entry points to a config file on `api.nrjnet.de`; every channel in it is loaded automatically.

## Disclaimer

MeiRadio is an unofficial personal project. It is not affiliated with or endorsed by NRJ. The streams, artwork and song metadata belong to their respective owners.

---

Copyright © 2026 Jacob Berelman. Released under the [MIT License](LICENSE).
