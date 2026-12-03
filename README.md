# Sonos Switch

A small macOS menu bar app that switches your Sonos speakers on and off, sets their volume and groups them.

<p>
  <img src="docs/light.png" width="300" alt="Sonos Switch panel in light mode, with two grouped speakers playing and one switched off">
  <img src="docs/dark.png" width="300" alt="The same panel in dark mode">
</p>

- Finds the speakers on your network by itself
- One switch and one volume slider per speaker, plus **All on** and **All off**
- Groups speakers so that two, three or all of them play together
- Talks directly to the speakers: no account, no cloud service, no tracking
- Plain Swift and SwiftUI, with no dependencies

## Install

You need macOS 14 or later and Apple's command line tools (`xcode-select --install`). There is no ready-made download, so you build it yourself with one command:

```bash
git clone https://github.com/grgslbn/sonos-switch.git
cd sonos-switch
./build.sh
cp -R "Sonos Switch.app" /Applications/
open "/Applications/Sonos Switch.app"
```

When macOS asks whether Sonos Switch can find devices on your local network, click **Allow**. Then click the speaker icon in the menu bar.

Your speakers must already be set up in the Sonos app and be on the same network as your Mac.

**To update**, quit the app, then run:

```bash
git pull
./build.sh
rm -rf "/Applications/Sonos Switch.app"
cp -R "Sonos Switch.app" /Applications/
open "/Applications/Sonos Switch.app"
```

**To uninstall**, untick **Open at login**, quit the app and delete it from Applications.

## How it works

### On and off

Sonos speakers have no real power switch, so "off" means silent:

- **Off** mutes the speaker. If every speaker in its group is now off, the music is paused too.
- **On** unmutes the speaker, and resumes the music only if this app paused it. It never starts something new; use Spotify, the Sonos app or similar for that.

### Groups

Click the link button next to a speaker. It is solid when the speaker is in a group and faded when it is on its own.

| To do this | Choose |
|---|---|
| Add a speaker | Tick its name |
| Remove a speaker | Untick its name |
| Play everywhere | **All speakers** |
| Keep the music on one speaker | **Only** *speaker name* |

If just one side is playing, the others join its music. If both are playing, the speaker whose button you clicked wins. Adding a speaker that is off switches it on.

## Command line

The same program works from a terminal, which is handy for scripts:

```bash
app="/Applications/Sonos Switch.app/Contents/MacOS/SonosSwitch"
"$app" --list
"$app" --off "Kitchen"
"$app" --on "Kitchen"
"$app" --group "Living Room" "Kitchen" "Bedroom"
"$app" --ungroup "Bedroom"
"$app" --only "Living Room"
```

## Troubleshooting

**No speakers found.** Open System Settings > Privacy & Security > Local Network and turn on Sonos Switch. After an update you may need to allow it again. Also check that your Mac is on the same network as the speakers, not on a guest network, and try turning off any VPN.

**A speaker is missing.** Check that it shows up in the Sonos app. One that was only just added can take a few minutes to appear.

**The music stops when you remove a speaker from a group.** If the music was started on that speaker, Sonos has to hand it over to the others. Some sources may not survive this; press play again.

## Limitations

- It uses the speakers' local UPnP interface on port 1400. Sonos doesn't officially support this for third-party apps, so a future update could break it.
- Tested with a One SL, an Era 100 and an Era 100 SL on macOS 26 with Apple silicon. Other models, Intel Macs, stereo pairs and home theatre sets are untested.
- If you have more than one Sonos system on the same network, their speakers appear in one list and can't be grouped with each other.

## Code

| File | What it does |
|---|---|
| [`Sources/Sonos.swift`](Sources/Sonos.swift) | Finds speakers through Bonjour and sends them commands |
| [`Sources/Model.swift`](Sources/Model.swift) | Keeps track of speakers; the on/off and grouping rules |
| [`Sources/Views.swift`](Sources/Views.swift) | The menu bar panel |
| [`Sources/main.swift`](Sources/main.swift) | Starts the app or runs a command |
| [`build.sh`](build.sh) | Builds and signs the app locally |

To regenerate the screenshots with made-up speakers, run the program with `--snapshot docs/light.png demo` or `--snapshot docs/dark.png dark demo`.

Issues and pull requests are welcome.

## License

[MIT](LICENSE). This is an independent project, not affiliated with or endorsed by Sonos, Inc. "Sonos" is a trademark of Sonos, Inc.
