# Preservation checklist

Planning checklist from October 2026. No physical-device actions have been performed. Preserve the source device and data before experimentation.

## Before emulation work

- [ ] Record model number, capacity, visible firmware version, and relevant condition. Do not publish serial numbers or account identifiers.
- [ ] Determine whether games are installed/purchased on the iPod, in a computer library or backup, or represented as separate files. Keep those cases distinct.
- [ ] Make a verified backup using a trusted, documented workflow. Keep an untouched original and a separate working copy; record checksums where appropriate.
- [ ] Confirm the backup is readable and represents music, metadata, and game data important to the owner. Do not assume a successful sync is a full preservation backup.
- [ ] Keep firmware, disk images, game files, account data, and credentials out of this repository and public issues, logs, or screenshots.
- [ ] Verify applicable ownership, licensing, and service terms before extracting, transferring, or executing copyrighted or DRM-protected content.

## Game compatibility caveat

The [iPod emulator known-bugs list](https://github.com/siggifly/ipod-emulator/blob/dev/KNOWN-BUGS.md#purchased-titles-do-not-launch) reports purchased titles fail even with matching identity. The [game recompilation project](https://github.com/Olsro/iPodClickWheelRecomps) is not a substitute for the original game library. A full library is valuable source material but does not establish that titles can run in an emulator.

## Not done

No firmware or game files were downloaded, extracted, uploaded, or committed. No firmware dump/decryption steps or device modifications were performed.
## Installing the preserved clickwheel games in the iPod Simulator

The game files and the unique `IC-Info.sidb` keybag are **not** part of this repository. Download them from the [Clickwheel Games Preservation Project](https://github.com/Olsro/ipodclickwheelgamespreservationproject). That project also documents how the keybag works and which iPod identity it belongs to.

### 1. Get the game folders

Extract `iPod.Games.Files.7z` (the archive that holds the ready-to-use folders):

- `iPod Games Files/All iPods/iPod_Control/Games_RO` — 47 games for all iPods
- `iPod Games Files/iPod Videos (5G and 5.5G only)/iPod_Control/Games_RO` — 7 video-only games

Total: 54 games. `iTunes.Games.Files.7z` holds the `.ipg` packages and is not needed for the emulator. The helper script does the extraction for you:

```sh
./scripts/extract-games.sh "path/to/archive folder" ~/ClickwheelGames
```

### 2. Install into an iPod in the Simulator app

1. Open **New iPod** in the app. Steps: choose model, get Apple's software, name and storage, Media (music), then **Preserved games**.
2. In the **Preserved games** step either click **Download All Games** — downloads `iPod.Games.Files.7z` from the Clickwheel Games Preservation Project release on GitHub and extracts the two `Games_RO` folders — or use **Manual Setup…** to pick a folder that holds `iPod.Games.Files.7z` plus `IC-Info.sidb`, or an already-extracted games folder.
3. Finish creating the iPod. The assistant copies the game folders onto the iPod during creation and installs `IC-Info.sidb` with `Store.installPreservedKeybag(_:archiveDir:)`. GitHub's release does not contain `IC-Info.sidb`, so after a download the keybag is added separately: **Settings → Games → Add Keybag Folder…**, picking any folder that contains `IC-Info.sidb`.
4. **Sync**. The games copy to `iPod_Control/games_RO`. Without the keybag, **Settings → Games** shows "Needs a keybag" and the games don't start. With one it shows "Keybag installed", and the games start if the keybag matches the iPod (see the identity note below). Without the app, the same file can be written with:

```sh
./scripts/copy-ic-info.sh <archive_dir> <disk image>
```

### 3. Identity note

`IC-Info.sidb` is unique to the iPod it was written for: the firmware builds the game keybag from `iEKInfo` + `IC-Info.sidb` + the device GUID/serial. The preservation archive was produced on an iPod whose identity matches a fresh simulator iPod (serial `SIM0000PV9K`, GUID `0x000A_2700_0000_0001`). If you are using an archive made for a different iPod, set that iPod record's `identity.serial` and `identity.guid` to match before copying the keybag. If games still refuse to launch, re-check the GUID first.

### 4. Reproducibility for others

- The repository contains **no** game data, no firmware and no keybag — only the two small helper scripts and the app support above.
- **One-click setup**: The iPod Simulator app now includes a **Preserved games** step that lets you either:
  - **Download All Games**: Automatically downloads the Clickwheel Games Preservation Project archive from GitHub, extracts it and adopts the two `Games_RO` folders; the release does not carry `IC-Info.sidb`, so the keybag is added afterwards (for example via **Settings → Games → Add Keybag Folder…**).
  - **Manual Setup**: Opens a file picker so you can select an existing archive folder containing the games and keybag, or an already-extracted games folder.
- Always download the games from the upstream Clickwheel Games Preservation Project so the source stays traceable.
- `scripts/build-app.sh` builds the app; `scripts/copy-ic-info.sh` and `scripts/extract-games.sh` are the only maintenance scripts.
