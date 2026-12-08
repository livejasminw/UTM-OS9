# Duo Advance

A Game Boy / Game Boy Color / Game Boy Advance player for iPhone built on [mGBA](https://mgba.io),
with Nintendo e-Reader support:

- plays e-Reader saves that hold stored programs (for example mini-games) directly from the library
- reads e-Reader dot-code cards with the iPhone camera (or from scans) and keeps them in a card library
- inserts cards into the emulated e-Reader from the in-game menu

No games, BIOS, e-Reader ROM or cards are included: add your own dumps.

The GitHub Actions workflow builds an unsigned IPA (`DuoAdvance-ipa` artifact) to install with
iloader or SideStore.

mGBA is licensed under the Mozilla Public License 2.0. The card scanner is mGBA's, built without
FFmpeg: `Sources/Bridge/ScaleShim.c` replaces the one FFmpeg resize it uses.
