<div align="center">

# EeveeSpotifyEvolved

Spotify, arranged like Apple Music.

**Built for people who read the lyrics.**

[![iOS](https://img.shields.io/badge/iOS-16.1%2B-000000?style=for-the-badge&logo=ios&logoColor=white)](#requirements)
[![Spotify](https://img.shields.io/badge/Spotify-9.2.2%20%7C%209.2.6-1ED760?style=for-the-badge&logo=spotify&logoColor=white)](#requirements)
[![License](https://img.shields.io/badge/License-GPL--3.0-2C6EDB?style=for-the-badge)](LICENSE)

[Install](#install) · [What makes it different](#what-makes-it-different) · [Features](#features) · [Build](docs/BUILDING.md) · [Credits](#credits)

</div>

An independent, GPL-3.0 fork of [EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) and [EeveeSpotify-ng](https://github.com/zbzxbg/EeveeSpotify-ng). It pairs Apple Music–style album, playlist and artist pages with a lyric workflow built around **12 sources, automatic quality selection and word-by-word timing** — plus experiments in audio and gesture control.

<p align="center">
  <img src="docs/screenshots/lock.webp" width="30%" alt="Lock screen lyrics: the line being sung takes over the artwork">
  <img src="docs/screenshots/pages.webp" width="30%" alt="Apple Music–style album page sliding into the full-screen player">
</p>
<p align="center">
  <img src="docs/screenshots/lyrics.webp" width="30%" alt="Word-by-word lyrics with romanization and translation, credit line showing the source">
  <img src="docs/screenshots/artist.webp" width="30%" alt="Apple Music–style artist page, with Apple Music's artist wordmark in place of the name">
</p>
<p align="center">
  <sub>Lock screen lyrics · album page sliding into the player · lyrics with romanization and translation · artist page with the artist's wordmark</sub>
</p>

## What makes it different

- **Twelve lyric sources, one automatic choice.** Auto Select asks the sources in the order you set, prefers real word timing over line timing and plain text, and keeps looking for the translation or romanization you asked for. Details are under [Lyrics](#lyrics).
- **Lyrics you can bring with you.** An imported LRC, SPL, YRC, Lyricify or TTML file takes priority for the matching track, with your per-song offset still applied.
- **More than a new coat of paint.** Remove vocals on-device, skip tracks with a nod, feel kick and snare through haptics, and give the cover a pulse. Experimental features are labelled below.
- **The Apple Music look, carried through.** Album, playlist and artist pages, animated artwork and lock-screen lyrics make the player feel like one piece.

## Install

> [!IMPORTANT]
> **Compatibility at a glance.** iOS **16.1 or later**; **iOS 26 is the showcase** for the liquid-glass layout, in-page lyrics and lock-screen lyrics. The IPAs on the side-load source are built on **Spotify 9.2.2**. There are no offline downloads and no lossless audio — those are out of scope. See [Requirements](#requirements).

| Your setup | Build | Where |
| --- | --- | --- |
| Jailbroken | `.deb` (rootless and roothide variants) | [Releases](https://github.com/zbzxbg/EeveeSpotifyEvolved/releases) |
| TrollStore (iOS 16.1 – 17.0) | `.ipa` (no patch) | [side-load source](https://zbzxbg.github.io/EeveeSpotifyEvolved-AltSource/) |
| LiveContainer | `.ipa` (no patch) | [side-load source](https://zbzxbg.github.io/EeveeSpotifyEvolved-AltSource/) |
| Anything a certificate signs — paid, free or enterprise, including SideStore, AltStore and Sideloadly | `-patched.ipa` | [side-load source](https://zbzxbg.github.io/EeveeSpotifyEvolved-AltSource/) |

Releases carries the `.deb` packages — the tweak itself, with no Spotify binary inside (see [Legal](#legal)). The two IPAs are built from a decrypted copy of Spotify and served by the side-load source rather than attached here. The IPAs currently served there are built on Spotify **9.2.2**; the `.deb` builds support Spotify 9.2.2 and 9.2.6. To build an IPA from your own copy on either version, follow **[docs/BUILDING.md](docs/BUILDING.md)** (GitHub Actions or a Mac).

Side-load source: <https://zbzxbg.github.io/EeveeSpotifyEvolved-AltSource/>. Every release is also posted to the Telegram channel as a file: <https://t.me/zbzxbg>.

> [!NOTE]
> Offline downloads and lossless audio are not supported and will not be added. If either is essential, look at [EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) or [Taurus](https://github.com/samj-exe/taurus) instead.

> [!IMPORTANT]
> **Jailbroken users:** the `.deb` depends on `dev.theos.orion`. Add <https://repo.theos.dev/> to your package manager first, otherwise the install fails with an unmet dependency.

<details>
<summary>Why two IPAs? (pick one, not both)</summary>

- **`.ipa` (no patch)** — the plain build. Right for TrollStore and LiveContainer.
- **`-patched.ipa`** — the same build plus `zxPluginsInject.dylib`, a sideload shim that rebinds the keychain access group, neuters iCloud entitlements and stubs app groups. Install this one whenever a certificate re-signs the app: signing replaces the entitlements with the profile's, so the build can lose the keychain group Spotify hardcodes and then the login does not survive a relaunch (`errSecMissingEntitlement` / `-34018`).
- **TrollStore** — it re-signs with its own fake certificate but keeps the app's entitlements, so the keychain group and the app group stay valid and the shim has nothing to fix. `-patched.ipa` installs there too and behaves the same.
- **LiveContainer** — it virtualises keychain, app groups and preferences itself, so the shim would conflict; use the unpatched `.ipa`.

Free profiles usually have no wildcard, so both builds ship without the Watch app and the native appex. How each file is produced: [docs/BUILDING.md](docs/BUILDING.md).

</details>

## Features

### Lyrics

- **12 sources** — Spicy Lyrics (needs your own client key), AMLL, PetitLyrics, NetEase, QQ Music, KuGou, Unison, Musixmatch, LRC.RED, LRCLIB, Genius, plus an experimental Apple Music source.
- **Auto Select** — asks the sources in an order you choose and keeps the best answer: word-by-word beats line-by-line, which beats plain text; within the same tier it prefers the answer that also has the translation, official romanization or word-level romanization your settings ask for. A plain-text answer never ends the search.
- **Word-by-word karaoke** — real word timing, long-tone emphasis and interlude handling.
- **Imported lyrics** — bring your own LRC, SPL, YRC, Lyricify Syllable/Lines or TTML file; one whose file name (or metadata) matches the playing track is used before any online source, with the player's per-song offset still applying. Files are copied into the app's Documents folder, so they survive restarts; the switch, the import button and the file list are under Settings → Lyrics → Imported lyrics.

### Look and feel

- Apple Music–style album, playlist and artist pages. The artist page swaps the plain name for Apple Music's designed wordmark when the catalogue carries one, and keeps the name for every other artist; Settings → Interface → Pages & library → Artist page (Artist logo).
- A single cover for playlists instead of the four-up mosaic.
- Liquid-glass tab bar and mini player.
- **Animated lock screen** (iOS 26+) — a short looping video in place of the still cover: Spotify's Canvas when the track has one, Apple Music's editorial video otherwise. With neither, the lock screen keeps the still cover. Settings → Interface → Lock screen artwork.
- **Lock screen lyrics** (iOS 26+) — the line being sung takes over the lock screen's full-screen artwork, with the next line dimmed under it. Every line is drawn once as a short clip and cached per track, so changes cost no network. Uses the same lyrics source as the in-app views. Settings → Interface → Lock screen lyrics.
- **Listening stats** — plays and listening time are recorded on the device, with 7-day, 30-day, 1-year and all-time views plus top songs and artists. A play counts after 30 seconds; history starts when the feature first runs. Settings → Premium & playback → Listening stats.

<details>
<summary>Lyrics source details</summary>

- The default order is `AMLL → Spicy Lyrics → PetitLyrics → KuGou → NetEase → QQ Music → Unison → Musixmatch → LRC.RED → LRCLIB → Genius`. Drag to reorder it under Settings → Lyrics → Lyrics sources & behaviour → Lyrics Source Order.
- Spicy Lyrics is **skipped without being asked** when no client key is set (Settings → Lyrics → Lyrics sources & behaviour), so a fresh install starts the chain at AMLL instead of waiting on a source that cannot answer.
- An answer that reports the track as **instrumental** ends the chain on the spot: no later source can carry lyrics for that track.
- The order only decides **who is asked first**; it never decides who wins. A word-by-word answer always beats a line-by-line one, which always beats plain text. Among answers with the same timing tier, the one that also carries a translation, official romanization, or word-level romanization (whichever switch asks for it) wins; a tie keeps the first arrival.
- With word-by-word lyrics on, Auto Select may keep asking until 4 seconds after the chain started — to upgrade a line-timed answer to a word-timed one, or to find one that also has the translation / romanization the current settings ask for. That cap exists so the lyrics card is not delayed past the point where it can still be built. It stops earlier when the best answer so far is line-timed and no source left in the chain can produce word timing.
- Auto Select is only offered when the now-playing style is **Apple Music**. With Spotify's own layout the lyrics go straight into Spotify's card, so a single source is used instead.
- Word-timed sources: Spicy Lyrics, AMLL, PetitLyrics, NetEase (yrc), QQ Music (QRC), KuGou (KRC), Unison, Musixmatch (richsync), LRC.RED, Apple Music TTML. LRCLIB is line-timed unless its `lyricsfile` record carries word timings; Genius is plain text.
- The Apple Music official TTML source is under Settings → Advanced → Experiments. It needs your own `media-user-token`, because Apple has no public lyrics API.

</details>

### Playback

- **Sleep timer** — pauses playback when the time is up, 1 to 90 minutes, and keeps counting with the screen off. Settings → Premium & playback → Sleep timer.

### Audio

- **Karaoke vocal separation** (experimental) — a Core ML separator splits the playing track into vocals and backing on the device: the star button above the like button removes the vocal, and a long-press sets how much of it is left. The model is a one-time download (30 MB or 209 MB) under Settings → Advanced → Experiments, and the feature needs iOS 18 and a recent iPhone — one two-second window has to be separated inside a 1.5 s hop, so an older phone keeps playing the original audio while the first window is being prepared. Off by default.
- **Cover pulse** — on the iOS 27 player the artwork breathes with the bass (low-band envelope, up to 2% scale) and the blurred backdrop follows it. Only animates while the player page is visible. Settings → Audio & gestures → Rhythm & beat haptics.
- **Beat haptics** — kick and snare transients become light taps. Taps are throttled to one per 90 ms and step themselves down after 30 seconds of continuous triggering; strength has three steps. Settings → Audio & gestures → Rhythm & beat haptics.
- Both read the decoded PCM through a read-only tap: the audio itself is never altered. If a track is already playing when you turn them on, pause and resume once so the tap attaches.
- **Audio effects** — a chain built from a preamp, bass and clarity shelves (below 150 Hz, above 6 kHz), a 15-band graphic equalizer (25 Hz to 16 kHz, ±12 dB), a single-band compressor and headphone crossfeed, inserted between Spotify's own source unit and the output unit. The first time you switch it on, restart Spotify so the tap can wrap the output callback; after that the sliders apply live. Lower the preamp if loud tracks start clipping. Settings → Audio & gestures → Audio effects.

### Gestures

- **Head gestures** — nod once for the next track, shake once for the previous one. Reads the head-attitude stream that AirPods Pro / AirPods Max expose through Core Motion, so it needs headphones with motion sensors. Detection is deliberately conservative (two opposite swings, 1.5 s cooldown) and the switch is off by default. Settings → Audio & gestures → Head gestures.
- The IPA build adds `NSMotionUsageDescription` to Spotify's Info.plist for the head gestures; the switch is inert when that string is missing.

## Troubleshooting

Common issues, a longer FAQ, and why some Premium features stay locked: **[common_issues.md](common_issues.md)**.

## Requirements

- iOS **16.1** or later — the floor is Spotify 9.2.2's own `MinimumOSVersion`, so anything
  the app installs on, the tweak installs on. iOS 26 is recommended: the liquid-glass look,
  in-page lyrics and lock-screen lyrics are built on iOS 26 parts and simply do not appear
  below it.
- Karaoke vocal separation needs iOS 18 and a recent iPhone (the model only keeps up on
  newer chips); everything else runs on the 16.1 floor.
- Spotify **9.2.2** or **9.2.6** — releases are built from either decrypted IPA, and every
  layer that hooks Spotify resolves its class names at runtime, falling back to the other
  build's name when a class moved. Earlier 9.x builds still install, but they are not
  re-tested each release: every layer is guarded, so a class Spotify renamed turns that
  layer off instead of crashing the app.

Latest release: [releases/latest](https://github.com/zbzxbg/EeveeSpotifyEvolved/releases/latest) · every build: [all releases](https://github.com/zbzxbg/EeveeSpotifyEvolved/releases)

## Credits

- [whoeevee](https://github.com/whoeevee) — the original EeveeSpotify project this fork descends from (GPL-3.0).
- [SideloadLabs](https://github.com/SideloadLabs/EeveeSpotifyReincarnated) — the Spicy Lyrics provider, logging and export.
- [LDDC](https://github.com/chenmozhijin/LDDC) and [pyqdes](https://github.com/naiyQAQ/pyqdes) — the key bytes and step order for the KuGou (KRC) and QQ Music (QRC) lyric decryption.
- [Taurus](https://github.com/samj-exe/taurus) — the provider list and the "ask in order, keep the finest timing" idea, the lock screen's clip-per-line delivery, the sleep timer's countdown, and the page field's colour mapping. Taurus is PolyForm Strict: **no code was copied**; see [docs/CREDITS.md](docs/CREDITS.md).
- [PaletteKit](https://github.com/2dubu/PaletteKit) and [AndroidX Palette](https://developer.android.com/develop/ui/views/graphics/palette-colors) — the quantise-then-score approach behind the page field colour (no code used).

Full list of credits and licensing notes: [docs/CREDITS.md](docs/CREDITS.md).

## Reverse-engineered data

The class names, flag keys and recorded view trees that the hook targets and layout
constants refer to live in **[docs/reverse-engineering/](docs/reverse-engineering/)** — text
only, regenerated from a decrypted Spotify IPA with the scripts in `Tools/eevee-hookfinder/`
and `Scripts/dump-spotify-symbols.py`. New dumps stay in the local, gitignored
`.spotify-ipa/` directory; the files that are committed are the small tables a comment can
point at.

## Legal

This repository contains derived technical identifiers and the scripts that regenerate them. It contains no Spotify binary, no decrypted `.ipa`, no audio or lyrics files, and no account credentials. Details, and how to request removal: [docs/LEGAL.md](docs/LEGAL.md).

## License

GPL-3.0, see [LICENSE](LICENSE). Not affiliated with, endorsed by, or connected to Spotify.
