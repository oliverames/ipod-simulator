# Worklog

Newest first. "Seen" means seen on the emulated screen or in the app.

## 2027-01-02

- A connected iPod 5G or 5.5G gets an Add Games button in the library. It copies games and a keybag the user supplies, and nothing else. Tried on two made-up disk images, one formatted for Mac and one for Windows: every earlier file kept its checksum, games already there were not replaced, and copies cut off midway left only whole games. A different keybag is replaced only after a question, with a copy kept on the Mac. macOS left hidden "._" files on the Windows format, which are now removed. Not checked: a real iPod, its recognition over USB, whether a game starts, and choosing a folder in the sheet.
- Version 1.0 Beta 1 is out, built from `d87f8d0` with `VERSION="1.0 Beta 1" BUILD=6 scripts/release.sh` and notarized. It is GitHub's latest release, not a pre-release, because the README's download link opens the latest. The released copy opened and synced made-up music. Starting an iPod was seen only in a test copy of the same source. Not checked: what the release notes list, and the 5G.
- Movies and photos can be added in the app, in setup and in an iPod's settings. Movies the iPod cannot play are converted with the Mac's own setting for iPods; files the Mac cannot read and copy-protected ones are skipped with a reason. Each folder with photos becomes an album. Tried with made-up files: conversion, skipping, albums, repeated syncs, removing files, and a sync after a folder changed. The originals did not change. An iPod saved by the version before this still loads.
- Movies and photos were seen on both models: six movies on the 5.5G, one copied and two converted on the 5G, and albums, thumbnails and full-screen photos on both. One movie was played in the app's window and the rest in the same emulator without a window. Not checked: choosing the folders with the Mac's folder chooser (they were written into the test iPods' settings), Stop, a sync while the iPod is on, long or copy-protected movies, and sound by ear.
- The first sync on a busy Mac took about seven minutes for a few small files, about four of them reading the Music library for covers. The same sync later took 18 seconds.
- Music syncs no longer delete movies, and movies added with `ipodfiles add` stay. A suspended iPod's saved state now goes just before its disk first changes, also when a keybag is installed.
- Games from setup stay through later syncs, also after a games folder is added in Settings. On iPods set up by an earlier version, games that are in none of the chosen folders count as games from setup. Installing a keybag waits for a running sync, and an iPod cannot be erased during one.
- Labels that went stale now follow: the count beside a folder after a sync, the keybag label after the iPod has run, and "Put away" in the library after a keybag is added. Stop no longer waits for Music while the Mac asks about controlling it, and a Music library that does not answer for ten minutes is left for the next sync.

## 2026-12-26

- Version 0.2.1 fixes the cover search. In 0.2.0, a Music app that failed to open could leave an iPod's disk inconsistent, quitting could hang for up to ten minutes, Music could be closed while someone was using it, and covers missed after a failure were not looked for again. Songs are now saved before the search starts. Quitting was tested while the Music library was being read, while Music was opening and while it was answering: the app closed within 16 seconds, Music closed too, all 1,650 songs stayed, and a later search found the rest. A Music app that fails to open was not reproduced.
- Version 0.2.0 is out, built from `e627428` with `VERSION=0.2.0 BUILD=2 scripts/release.sh` and notarized. The released copy, started with an empty library, downloaded Apple's software, created a 5.5G and reached the language screen. Not checked: opening it on another Mac.
- The unit tests ran for the first time, on GitHub's Linux machines. They found that the wheel kept turning for up to seven positions after a held arrow key was let go. It now stops at once.
- Album covers that are not in the song files are found in the album's folder, the Music library or the Music app. In a library of 1,650 songs with no covers in the files, 1,603 now have one, and covers were seen in Now Playing. Songs are not copied again and the original files did not change. Each song is looked up once, so later syncs do not wait for the Music library. An image in the album's folder has not been tried with a real album.
- The iPod window shows the whole iPod, in white or black, with a wheel that can be clicked, held and turned. Hide Wheel leaves a larger screen, and File > Take Screenshot saves a sharp picture. Tested with timed mouse events: a full turn is 96 positions each way, holds work on all five buttons, and hiding the wheel is smooth and stays centered. The wheel clicks on both models, 5 clicks per quarter turn. Black, white and the Classic message were seen in the app. Not yet checked: full screen, Reduce Transparency, Increase Contrast.
- Songs from a real library sync and play in the app. Recordings of five songs matched their files, and closing and reopening the window carries on the same song. A library of 1,650 songs (15 GB) synced with none skipped, opened, scrolled and played, and the original files did not change.
- Movies play on the 5.5G, with the iPod's own overlay on top. The iPod reads the file and hands over packets; the Mac decodes them. Copy-protected movies are left alone. With H.264, sound, pausing, seeking and picking up after a suspend work. With MPEG-4, only picture and sound have been checked.
- Slideshows play on the 5.5G. Slides change with a plain cut, without Apple's transitions.
- The iPod classic cannot run from Apple's download alone, because its software is encrypted with a key inside the chip.
- Photos appear. The iPod's parser stopped at the first photo because file name records did not state their padding. Seen on the 5.5G: the album list, thumbnails, full-screen photos and moving between them with the wheel.
- The app has a library of saved iPods, a setup assistant and an icon. Both models boot to the menus and play music. Suspend and resume work.

## Known gaps

- On the 5G, pausing and seeking in movies, and slideshows, have not been checked.
- iTunes Store games are listed but stay locked without a matching keybag file. The app can install one, but does not include it.
- The app copies TV shows and music videos as movies.
- An iPod takes at most 6,213 photos, because each size of picture is kept in one file.
- About shows no model number.
- The emulated iPod does not sleep.
