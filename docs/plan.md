# Plan

Open work is in the [issues](https://github.com/oliverames/ipod-simulator/issues). The next two steps:

1. Work through the [testing list](https://github.com/oliverames/ipod-simulator/issues/2), starting with movies and photos on the 5G.
2. iTunes Store games: record a full test of the preserved games with a keybag, on both models ([#2](https://github.com/oliverames/ipod-simulator/issues/2)).

Later: an iPhone app. The core has no Mac dependencies, but speed, distribution and touch control are untested.

## Decided

- MIT licence, public repository, and a ready-made Mac download.
- Firmware comes only from Apple and is never patched.
- iTunes Store games: since 0.3 the app can copy the preserved games and install a keybag file (`IC-Info.sidb`) that the user supplies, so the games open without iTunes authorizing that iPod. The project does not include or download a keybag, and the game files are not changed.
- A real iPod (5G or 5.5G) only ever gets games and a keybag the user supplies. The app does not write its music database, photos or saved games, and never replaces a game that is there. A different keybag on the iPod is replaced only after the user agrees and a copy is kept on the Mac.
- The window shows the whole iPod, with an option to hide the wheel.
- The README shows a few pictures of the running firmware, with sample data only. The full picture sets stay out of the repository.

## Dead ends

- iPod classic: its software is encrypted with a key inside the chip ([#6](https://github.com/oliverames/ipod-simulator/issues/6)).
- The games download alone is not enough: the games stay locked without a matching keybag ([#4](https://github.com/oliverames/ipod-simulator/issues/4)).
- Apple's iTunesLibrary framework says that songs have covers but hands over almost none, so the Music app is asked instead.
- Lowering the battery voltage of a running iPod shows few levels, because the firmware averages it slowly. Start the iPod at each voltage.
