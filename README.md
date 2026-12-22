<h1 align="center">Brim</h1>

<p align="center"><strong>Small touches. A better everyday.</strong></p>

<p align="center">Inspired by the iPhone's Dynamic Island, made for the notch on your Mac.<br>Quiet until there's something to show.</p>

<p align="center"><img src="docs/images/hero.png" alt="The island open below the notch, playing Poker Face by Lady Gaga with artwork, a progress bar and playback controls" width="100%"></p>

Brim is a small native Mac app that lives around your camera. Music, timers, charging and AirPods appear beside the notch, the way they do on iPhone, and hovering opens them up. When nothing is happening, you won't know it's there.

It has no accounts and no cloud, and it asks for a permission only when a feature you turned on needs it.

## What’s new in Brim 0.4.5

The island reopens faster when you come back to it. Brim keeps the idle overview ready for up to three minutes and releases it sooner if your Mac needs the memory.

Diagonal scrolling is less likely to dismiss an activity or change tabs. Brim also handles large file drops more efficiently and does less work when you open the island with nothing playing.

[Get Brim](#get-brim) · [Release notes](https://github.com/jonasgandrup/Brim/releases/tag/v0.4.5)

## Around the notch

What's happening sits on either side of the camera, and it stays out of your way:

<p align="center"><img src="docs/images/compact-music.png" alt="Album artwork to the left of the notch and playback bars to the right" width="100%"></p>

- **It stays out of the way.** Inside the app that's playing, the music steps aside, because you can already see it. Switch away and it comes back in the notch.
- **Colors from your music.** The playback bars take their color from the album art.
- **Swipe to hide.** Swipe an activity away with two fingers, and it stays hidden until something new happens.
- **Click to go there.** Click the music to jump to the app that's playing it. Hover to open the island instead.
- **It makes room for menus.** If a menu or status icon is under the activity, reaching for it makes the activity step aside.

Swipe sideways across the open tab bar to switch sections, or swipe a notice to dismiss it. Swiping the compact island hides the current activities. A new download or export brings it back, even while the previous job is still running.

With music playing, a timer or transfer gets its own bubble beside the notch. Hover over the bubble to open its controls. If all three are running, the timer gets the bubble and the transfer stays in the activity tab.

<p align="center"><img src="docs/images/dual-activities.png" alt="Music beside the notch, with a timer in a small round bubble next to it" width="100%"></p>

## Open the island

Hover over the activity and it opens, only as tall as what's inside.

<table>
  <tr>
    <td width="50%"><img src="docs/images/player.png" alt="Now Playing with artwork, seek bar and controls"></td>
    <td width="50%"><img src="docs/images/files.png" alt="Four files waiting in the island's file shelf"></td>
  </tr>
  <tr>
    <td><strong>Now Playing</strong><br>Control Spotify, Music, or a video in your browser. Seek, and set a sleep timer.</td>
    <td><strong>Files</strong><br>Drop files on the notch and drag them out anywhere later. They wait while you switch windows or Spaces.</td>
  </tr>
  <tr>
    <td><img src="docs/images/clipboard.png" alt="A note, a link and an image pinned in the clipboard section"></td>
    <td><img src="docs/images/timer.png" alt="A five-minute timer running with Pause and Cancel"></td>
  </tr>
  <tr>
    <td><strong>Clipboard</strong><br>Pin text, links and images, and click one to copy it again.</td>
    <td><strong>Clock</strong><br>Timers, focus sessions, a stopwatch and alarms, one click from wherever you are.</td>
  </tr>
  <tr>
    <td><img src="docs/images/drop-zones.png" alt="Dragging a file over the island, with Files and AirDrop drop zones"></td>
    <td><img src="docs/images/activity.png" alt="A video export at 40 percent shown as a progress bar"></td>
  </tr>
  <tr>
    <td><strong>Drag to AirDrop</strong><br>Drag a file to the notch and choose where it goes: the shelf or AirDrop.</td>
    <td><strong>Your own activities</strong><br>Shortcuts and scripts can show their progress in the notch with a simple <code>brim://</code> link.</td>
  </tr>
  <tr>
    <td><img src="docs/images/airpods.png" alt="An AirPods Pro card showing left, right and case battery levels"></td>
    <td></td>
  </tr>
  <tr>
    <td><strong>Accessories</strong><br>Connect your AirPods and see every battery level at a glance, as on iPhone.</td>
    <td></td>
  </tr>
</table>

## Long tasks, right in the notch

Put `brim run` in front of any terminal command. It shows in the notch while it runs, then ends with a checkmark or a cross, so you can look away from that build.

```sh
brim run npm run build
brim run --title "Nightly backup" ./backup.sh
```

The command runs just as it would otherwise, with the same output and exit code. To set it up once:

```sh
ln -s /Applications/Brim.app/Contents/Resources/brim ~/.local/bin/brim
```

Any folder on your `PATH` works in place of `~/.local/bin`.

## Choose how much it shows

A new install starts with **Essentials**, which does what the iPhone does and nothing more. Move up to **More** or **Everything** when you want the shelf, clipboard, clock and controls.

Anything that reads your calendar, downloads or screenshots, or needs a macOS permission, stays its own switch. Choosing a level never sets off a run of prompts.

<p align="center"><img src="docs/images/settings.png" alt="Brim's settings window, in the style of System Settings, showing the three levels" width="80%"></p>

## Window Switcher

Every window on ⌘Tab, not just every app. Hold, tab through, and let go. Search with `/`, and quit, close or hide right from the switcher. It's optional and off until you turn it on.

<p align="center"><img src="docs/images/switcher.png" alt="A row of window previews with app icons, the selected window softly highlighted and named below" width="100%"></p>

## Labs

Two experiments that lean on your Mac's sensors. Fun, and a little unpredictable.

<table>
  <tr>
    <td width="62%"><img src="docs/images/lid-fold.png" alt="The desktop tipping back in perspective as the lid closes"></td>
    <td width="38%"><img src="docs/images/scale.png" alt="The Trackpad Scale window with steps for weighing an object"></td>
  </tr>
  <tr>
    <td><strong>Lid Fold</strong><br>Your desktop follows the lid as you close your MacBook.</td>
    <td><strong>Trackpad Scale</strong><br>Weigh small objects on a Force Touch trackpad. An estimate, not a precision scale.</td>
  </tr>
</table>

## Get Brim

Brim runs on Apple Silicon Macs with macOS 14 or later. On displays without a notch, you can turn on a floating island in Settings.

**Before you download**

Brim 0.4.5 uses a local signature and has not been notarized by Apple. macOS may warn that it can’t verify Brim or prevent it from opening. [Learn about these alerts from Apple](https://support.apple.com/en-us/102445).

**[Download Brim 0.4.5 for Mac](https://github.com/jonasgandrup/Brim/releases/download/v0.4.5/Brim-0.4.5.dmg)**

1. Quit Brim from the menu bar if it’s running.
2. Open the disk image and drag Brim to Applications. If you’re updating, choose **Replace**.
3. Eject the disk image and open Brim from Applications.

Already using Brim? Check for updates in **Settings → General → Software Update**. Daily checks are optional.

Prefer to build it yourself? You only need Apple's free Command Line Tools:

```sh
xcode-select --install
git clone https://github.com/jonasgandrup/Brim.git
cd Brim
./build.sh
open dist/Brim.app
```

Brim is available in English and Danish.

## More

- [How it works, and what its limits are](docs/TECHNICAL.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

Now Playing and a few other features use private macOS interfaces, so they can stop working after a macOS update. When that happens they show as unavailable, and Brim never makes up a value.

<sub>Brim is an independent project, not affiliated with or endorsed by Apple or Spotify. Dynamic Island is Apple's name for its iPhone feature. Album art belongs to its owners and is shown only to illustrate the player. Screenshots are real captures of the app on a plain drawn backdrop. The files, clipboard pins, AirPods levels, export progress and window previews in them are samples.</sub>
