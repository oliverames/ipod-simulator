<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="iPod Simulator icon">
</p>

<h1 align="center">iPod Simulator</h1>

<p align="center">
  <strong>An iPod emulator for the Mac that runs Apple's original iPod Video software, click wheel and all</strong>
</p>

<p align="center">
  <code>macOS 27</code> &bull;
  <code>Apple silicon</code> &bull;
  <code>iPod 5G and 5.5G</code> &bull;
  <code>Swift</code>
</p>

<p align="center">
  <a href="https://github.com/oliverames/ipod-simulator/releases/latest"><img src="https://img.shields.io/github/v/release/oliverames/ipod-simulator?style=flat-square&color=f5a542" alt="Latest release"></a>
  <a href="https://github.com/oliverames/ipod-simulator/actions/workflows/tests.yml"><img src="https://img.shields.io/github/actions/workflow/status/oliverames/ipod-simulator/tests.yml?branch=main&style=flat-square&label=tests" alt="Tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-f5a542?style=flat-square" alt="License: MIT"></a>
  <a href="https://www.buymeacoffee.com/oliverames"><img src="https://img.shields.io/badge/Buy_Me_a_Coffee-support-f5a542?style=flat-square&logo=buy-me-a-coffee&logoColor=white" alt="Buy Me a Coffee"></a>
</p>

<p align="center">
  <a href="https://github.com/oliverames/ipod-simulator/releases/latest"><strong>Download for Mac</strong></a>
  &bull; <a href="#get-started">Get started</a>
  &bull; <a href="#controls">Controls</a>
  &bull; <a href="#what-works">What works</a>
  &bull; <a href="docs/emulator.md">How it works</a>
</p>

<p align="center">
  <img src="docs/images/hero.png" width="900" alt="Three iPods running in iPod Simulator: a white one showing photo thumbnails, a black one playing a song, and a white one running Brick">
</p>

iPod Simulator puts an iPod Video on your Mac, with a click wheel you can turn and your own music on it. Everything on the iPod's screen comes from Apple's own firmware, running unmodified on emulated hardware: the menus, the clock, the player, even Brick.

It supports the fifth-generation iPod of 2005 (5G) and the enhanced model of 2006 (5.5G), both with software 1.3.

## See it work

<p align="center">
  <img src="docs/images/demo.gif" width="380" alt="Turning the click wheel through Music and Artists to an album, then playing a song and showing its cover">
</p>

| | | |
| :---: | :---: | :---: |
| <img src="docs/images/music.png" width="260" alt="The Music menu"><br>Music | <img src="docs/images/photos.png" width="260" alt="Photo thumbnails"><br>Photos | <img src="docs/images/video.png" width="260" alt="A movie playing full screen"><br>Video |
| <img src="docs/images/calendar.png" width="260" alt="The month view in Calendars"><br>Calendars | <img src="docs/images/solitaire.png" width="260" alt="Solitaire"><br>Solitaire | <img src="docs/images/music-quiz.png" width="260" alt="Music Quiz, naming a song from the library"><br>Music Quiz |

Hide the wheel and the screen gets bigger, which suits Parachute well:

<p align="center">
  <img src="docs/images/parachute.png" width="560" alt="Parachute in the iPod Simulator window with the wheel hidden">
</p>

## Why this exists

Look-alike iPods copy the menus. This one emulates the hardware and lets Apple's software do the rest, so the lists scroll, the wheel speeds up and the screens behave the way the original firmware decides. The players themselves are wearing out, and this is a way to keep using the real software and to study how it worked.

## Get started

1. [Download the latest version](https://github.com/oliverames/ipod-simulator/releases/latest). It needs a Mac with Apple silicon and macOS 27.
2. Open the disk image and drag iPod Simulator to Applications.
3. Open it and click New iPod. The assistant downloads the iPod software from Apple, creates an iPod and copies music, movies and photos from folders you choose. A **Preserved games** step can download the Clickwheel Games Preservation Project archive from GitHub or set up games from a folder you already have.

Your files are only read, never changed. Songs without a cover of their own get it from the album's folder or from the Mac's Music app, which asks for permission the first time.

## Controls

| iPod | Mac |
| --- | --- |
| Turn the wheel | Two-finger scroll, or Up and Down |
| Select | Click, or Return |
| Menu | Esc or Delete |
| Play/Pause | Space |
| Previous, Next | Left, Right |

Hold a key to hold the button. You can also click and drag on the iPod's own wheel. View > Hide Wheel leaves a larger screen and brings up playback buttons. The title bar and controls hide while you use the iPod; move the pointer to bring them back. Command-S saves a picture of the iPod's screen.

## What works

| Area | What you get |
| --- | --- |
| Music | MP3, AAC and Apple Lossless with album covers. FLAC, WAV and AIFF are converted to AAC as they're copied. |
| Movies | H.264 and MPEG-4. Movies the iPod can't play are converted as they're copied, if the Mac can read them. |
| Photos | Albums and slideshows. Slideshows were tested on the 5.5G only. Each folder with photos in it becomes an album. |
| Built-in games | Brick, Music Quiz, Parachute and Solitaire |
| iTunes Store games | Copied and listed, but locked without a matching keybag file (see below) |
| Extras | Contacts, calendars, notes, clocks and the stopwatch |
| The iPod itself | Settings, suspend and resume, a white, black or Liquid Glass finish |

**Good to know:**

- **Folders can change later.** An iPod's settings have the same folders for music, movies, photos and games. Files that can't be copied, such as copy-protected ones, are listed there with the reason.
- **TV shows and music videos** are copied as movies. Listing them under their own menus still needs the `ipodfiles` command line tool in this repository.
- **Games from the iTunes Store** only open if the iPod has a keybag file, `IC-Info.sidb`, that matches it. The app can install one you already have, but neither this project nor the Preserved games download includes it. Without it, the games show up in the menu and won't start.
- **A real iPod** (5G or 5.5G) that is connected over USB appears at the top of the library. Add Games copies click wheel games to it and leaves everything else on it alone. Disk use has to be on for it in Finder. It can copy a keybag you have along with the games, and asks before replacing a different one. Whether a keybag fits that iPod only shows when a game starts. This has not been tried on a real iPod yet, so back yours up first.
- **Unpacking the Preserved games download** needs 7-Zip, which you can get with `brew install 7zip`.
- **The iPod classic** is [not possible yet](docs/open-questions.md), because its software is encrypted with a key inside the chip.

The [worklog](docs/worklog.md) and the [open issues](https://github.com/oliverames/ipod-simulator/issues) have the details and known gaps.

## Build it yourself

With Xcode installed:

```sh
scripts/build-app.sh
open ".build/iPod Simulator.app"
```

- `Sources/IPodCore`: the emulator, with no Mac dependencies
- `Sources/IPodLibrary`: the disk, databases and thumbnails an iPod expects
- `Sources/IPodImport`: copying from folders on the Mac
- `Sources/MacApp`: the app
- `Sources/ipodsim`, `Sources/ipodfiles`: command line tools for running and filling an iPod
- `scripts/capture`: tools that take pictures of the interface

The tests cover the core and the library, need no firmware, and run on GitHub: `sh scripts/check.sh`. `scripts/release.sh` makes the signed and notarized download.

More: [how it works and what it simplifies](docs/emulator.md), [plan and decisions](docs/plan.md), [open questions](docs/open-questions.md), and the [October research](docs/project-comparison.md) that came first.

Found a bug, or something that doesn't behave like the iPod you remember? [Open an issue](https://github.com/oliverames/ipod-simulator/issues/new). And if this brought back a good memory, a star helps other people find it.

## Apple's software and your files

Firmware, disk images, games and personal data stay out of this repository. The app gets firmware only from Apple. The pictures on this page show the running firmware with a made-up sample library.

## Credits

Written from the public hardware research of [Rockbox](https://www.rockbox.org), iPodLinux, [ipod-emulator](https://github.com/siggifly/ipod-emulator), [clicky](https://github.com/daniel5151/clicky) and [qemu-ipod-classic](https://github.com/davidmonterocrespo24/qemu-ipod-classic). [VirtualBuddy](https://github.com/insidegui/VirtualBuddy) was a design reference for the library window. No code from these projects is included.

iPod is a trademark of Apple Inc. This project is not affiliated with Apple.

## License

[MIT](LICENSE). It covers this project's code only, not Apple's software.

---

<p align="center">
  <a href="https://www.buymeacoffee.com/oliverames"><img src="https://img.shields.io/badge/Buy_Me_a_Coffee-support-f5a542?style=for-the-badge&logo=buy-me-a-coffee&logoColor=white" alt="Buy Me a Coffee"></a>
</p>

<p align="center">
  <sub>
    Built by <a href="https://ames.consulting">Oliver Ames</a> in Vermont
    &bull; <a href="https://github.com/oliverames">GitHub</a>
    &bull; <a href="https://linkedin.com/in/oliverames">LinkedIn</a>
    &bull; <a href="https://bsky.app/profile/oliverames.bsky.social">Bluesky</a>
  </sub>
</p>
