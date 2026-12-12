# Credits

The following projects shaped this one. Some of their code was modified to fit; some only provided the approach or a protocol detail — each entry says which, because the difference matters for licensing.

## Upstream

- **EeveeSpotify** — created by [whoeevee](https://github.com/whoeevee), and the project this fork descends from: the tweak, its entry into Spotify and the release packaging all started there. GPL-3.0.
- **[EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated)** — the fork this build sits on. It supplies the Spicy Lyrics provider, the in-app logging and the log export. Several other pieces are ported or rewritten from it — the file comments name the source in each case:
  - `Pages/Theme.swift` → the AMOLED palette and accent colour (`Design/Theme.swift`);
  - `Player/PlayerDeclutter.x.swift` → the Now Playing card declutter (`Player/PlayerDeclutter.x.swift`);
  - `Shared/Helpers/PerfMeter.swift` → the layout-pass timing meter;
  - `Sources/EeveeSpotifyC/ColorSwap.m` → the theme colour swizzles, carried over as-is (its own header still says so);
  - `Flags/RemoteFlagsHooks.x.swift` → the remote-flag page, and the curated flag keys in `docs/reverse-engineering/flag-table.txt`;
  - the Lrclib transport hardening, and the "persist both copies" behaviour in `SpotifyResponsePatcher`;
  - the Premium unlock configuration, the anti-logout keys, the round-artwork switch and the Instagram destination experiment.
- The Settings page arrangement follows the upstream one where the source says so (`EeveeExtrasSettingsView`, `EeveeFlagBrowserView`).

## Lyrics

- The Spicy Lyrics lyrics provider, as well as the logging and export functionality, comes from [SideloadLabs](https://github.com/SideloadLabs/EeveeSpotifyReincarnated).
- The AMLL source and the TTML pipeline the word-by-word renderer is built on follow [amll.dev](https://amll.dev) and the [amll-dev](https://github.com/amll-dev) projects. The TTML parser and mapper here are our own Swift (`AmllTtmlParser.swift`, `AmllLyricsMapper.swift`).
- The Apple Music official TTML source (Settings → Experiments) follows [apple-music-downloader](https://github.com/zhaarey/apple-music-downloader) for finding the web player's developer token (`internal/amp-api/token.go`), and [Manzana-Apple-Music-Lyrics](https://github.com/dropcreations/Manzana-Apple-Music-Lyrics) for the songs/lyrics endpoints (`api/api.py`).
- NetEase's lyric source search logic is based on the following projects:
  - [NeteaseCloudMusicApi](https://github.com/Binaryify/NeteaseCloudMusicApi)
  - [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper)
  - [163MusicLyrics](https://github.com/jitwxs/163MusicLyrics)
- The QQ Music and KuGou endpoints (`Providers/Web/QQMusic`, `Providers/Web/KuGou`) follow [Lyricify Lyrics Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper).
- The KuGou (KRC) and QQ Music (QRC) decryption follows [LDDC](https://github.com/chenmozhijin/LDDC) (`core/decryptor/`) and [pyqdes](https://github.com/naiyQAQ/pyqdes) for the key bytes and the order of the DES steps. The KRC unpacking here is our own Swift (`KrcText.swift`).
- **QQ Music's `QrcDES.swift` is a Swift translation** of [L-1124/QQMusicApi](https://github.com/L-1124/QQMusicApi)'s `qqmusic_api/algorithms/tripledes.py` (GPL-3.0-only), which in turn documents its origin in the C# [WXRIW/QQMusicDecoder](https://github.com/WXRIW/QQMusicDecoder). QQ does **not** use standard 3DES: its S-box S4 has `10` where the standard table has `1`, and its PC-2 step indexes the D half from `- 27` instead of `- 28`. That is why CommonCrypto's `kCCAlgorithm3DES` never decrypts this data. The S-box table and the three position permutations were generated from that Python source by script rather than retyped.
- The LRC.RED and Unison endpoints came to us by way of [Taurus](https://github.com/samj-exe/taurus); the implementations — candidate gates, response handling, parse path — are our own, written against each service's public API. See the note on PolyForm Strict below.
- PetitLyrics, Musixmatch, LRCLIB and Genius are spoken to over the services' own public endpoints.
- **LRC.RED serves both the index and the text.** `GET https://lrc.red/api/v1` returns hits whose `lyricsUrl` points at `https://lrc.red/s/<isrc>.ttml`, so the TTML body of a hit comes from [lrc.red](https://lrc.red). That is why a result is credited to lrc.red — in the artist line, in the `providedBy` line of the injected payload, and as a tappable link. Its terms also ask every request to say who is calling, so both the search and the body request carry an identifying `User-Agent` (app name, repository URL) instead of a browser one.
- The inspiration for the karaoke lyrics and interludes came from [MeloX](https://github.com/youshen2/MeloX).

## Lock screen

- The moving artwork comes from the services' own data, never from a file we ship: Spotify's **Canvas** (the `canvas.url` in track metadata, which the player only fills while Spotify's `canvas_enabled` flag is on) and Apple Music's **editorial video** (the album-level `editorialVideo` objects from `amp-api.music.apple.com`, read with the same web-player developer token credited above — Apple hangs them on albums, so a single often has none).
- Everything that is drawn or muxed is ours: the local cover loop (`FillArtworkRenderer`), the per-line lyric clip (`LyricClipRenderer`), the crop/transcode step (`AnimatedArtworkVideo`) and the hand-rolled HLS reassembly (`HLSVideoDownloader`).
- How a lyric clip reaches the lock screen — one clip per line, a fresh `artworkID` per line, the quarter-second GCD tick, the clock derived from elapsed time and rate, and the now-playing rewrite on each line — follows Taurus, reimplemented from scratch. See below.

## Taurus (PolyForm Strict 1.0.0)

`Taurus` 0.60.5 is licensed under **PolyForm Strict 1.0.0**, which does not permit distributing modified or derivative versions. **No Taurus source code was copied or translated into this repository.** What was taken is the *approach*, reimplemented from scratch in Swift:

- which provider each of its lyrics sources talks to, and the "word timing first, then closest length" ordering behind the LRC.RED pick (`BiniLyricsRepository.swift`);
- the "ask in order, keep the finest timing, stop once something is timed" walk behind **Auto Select** (`LyricsAutoSelect.swift`);
- how it finds a playlist page's header when the page has none of the usual landmarks — by the view controller's class name rather than by an accessibility id (`EntityPageHeader.playlistHeaderRoot`, `EntityPageHeaderHooks`);
- the pointer that `TranslationSession` has a public initializer from iOS 26, which is what makes on-device translation usable outside SwiftUI (`OnDeviceLyricsTranslation.swift`);
- the lock screen's delivery mechanism: the clip handed over through `MPMediaItemAnimatedArtwork`, the new `artworkID` per line (the system only re-fetches when the ID changes), the quarter-second GCD tick (a run-loop timer gets throttled once the screen locks), the clock built from `elapsedPlaybackTime` and the playback rate, and the now-playing rewrite on every line change (`LockScreenLyricsController.swift`, `LyricClipRenderer.swift`). Its `LockScreenLyrics/` files were read for the mechanism only;
- the sleep timer: a GCD countdown against an absolute deadline, pausing only when something is actually playing, and coexisting with Spotify's own episode timer (`Playback/SleepTimer.swift`);
- its full takeover of the player menu (`Redesigned/Player/PlayerMenu.x`) was read and deliberately **not** adopted; the lyrics-offset row is appended as a table footer instead (`PlayerMenuOffsetRow.x.swift`);
- the page field's colour mapping — keep the hue, clamp perceptual lightness, lift the chroma and cap it, then walk the chroma down until the colour is inside sRGB (`CoverPalette.swift`). The OKLab transform itself is Björn Ottosson's published formula; the axes and the gamut walk are the part that follows its `SGRPalette`. The ceilings are ours: 0.41 for album / playlist pages and 0.68 for artist pages, where Taurus uses 0.34 for both.

All of the above was read from a locally supplied copy for reference only. If a rights holder disagrees with this use, open an issue and it will be reworked or removed.

## Native cache decryption (GPL-3.0, ported)

The code under `Sources/EeveeSpotifyC/MediaDecrypt/` and the trampoline encoder in `Tools/karaoke/` are **ported from [EeveeSpotifyReincarnated](https://github.com/SideloadLabs/EeveeSpotifyReincarnated)** (`NativeDownloads/src/Export/`), which is GPL-3.0 — the same licence as this repository, so the code can be carried over with attribution. Unlike the Taurus entry above, this is **not** a reimplementation: the files are the upstream ones, with the changes listed below.

Ported with changes:

- `MediaDecode.c/h` — AES-CTR with a bounded candidate matrix. Upstream includes `OggExport.h`; here it includes `OggValidate.h`, because the export side was not carried over.
- `NativeCacheMap.m/h`, `ExportKeyStore.m/h`, `CacheStorageKey.m/h`, `ExportObservation.m/h`, `ExportRegisterFrame.h` — the observation layer.

Written for this repository:

- `OggValidate.c/h` — upstream's `OggExport.c` is the export pipeline (it also writes files). Only `SAPOggChecksum` and `SAPOggBufferHasVorbisBOS` are needed here, so those two are reimplemented against the same algorithm. The CRC table is computed rather than transcribed; `Tests/MediaDecrypt/test_ogg_validate.py` pins it to the upstream constants bit for bit.
- `CacheProbe.m/h` — the in-memory probe that drives the above.
- `Tools/karaoke/trampoline.py` — upstream builds the observation trampolines by compiling a `.S` file with `xcrun clang`. That is unavailable on Windows and should not be a build dependency on CI, so the instruction encoding is computed directly. `Tests/KaraokeTrampoline/test.py` pins the output to the nine machine-code blocks upstream generated.
- `Tools/karaoke/patch_export.py`, `patch_ipa.py` — which bytes to write, and the checks that make a mismatched profile fail loudly.

**What was deliberately not ported**: `TrackCacheExport.m` (the export orchestration), `M4AExport.m` (transcoding), `OggExport.c`, `OggArtwork.c`, `ExportShareFolder.m`, `ShareFilePromise.m`, `ExportKeyVault.m` (Keychain persistence) and the download orchestration that feeds them. The decrypted bytes here stay in process memory and are discarded after validation; there is no code path that writes audio to disk, and no entry point that produces a shareable file.

## Look and feel

- **[spoti.pw](https://spoti.pw)** — the liquid glass look, and the code several screens were built from: the Home header (`Redesigned/Home/HomeHeader.x`), library rows (`Redesigned/Library/LibraryRows.x`), the Home shortcut tiles (`Redesigned/Home/HomeTiles.m`), the album / playlist field (`Redesigned/Playlist/PlaylistHeader.x`, `PlaylistField.x`, whose `SGRField` constants gave us the "fade to black from 55%" recipe), and the Now Playing background on the iOS 27-style player (`Redesigned/Player/PlayerField.x`). Code from v0.21.1 and earlier is GPL-3.0 (© Vojtěch Škopek); the licence text is `LICENSE` in the repository root. v0.22.0+ is PolyForm Strict: none of its source code was read or reused.
- **[kumone](https://github.com/missuo/kumone)** — the Now Playing side, at the level of actual layout, not just inspiration: the backdrop recipe (colour field → white radial glow from the top-left → 35% black at the bottom, 0.8 s crossfade between tracks, `endRadius: 700`), the lyrics block's spacing and its clearance above the progress bar, and the bare-glyph transport controls (`Player/NowPlayingBackdrop.swift`, `NowPlayingMetrics.swift`, `NowPlayingLyricsPlate*.swift`). kumone is LGPL-3.0 / GPL-3.0, compatible with this repository's GPL-3.0.
- **[PaletteKit](https://github.com/2dubu/PaletteKit)** (MIT) and the **AndroidX Palette** library (Apache-2.0) — the *approach* behind the cover-to-field-colour step (`CoverPalette.swift`): quantise the cover, merge colours that look alike, score the clusters on population, lightness and chroma, then map the winner into the page's range. Neither library is linked, and no code from either is copied; the quantiser here is a 5-bit histogram with OKLab merging, and PaletteKit's own description of its pipeline (a Wu quantiser into OKLab swatches, with the swatch roles coming from Android's Palette) is the shape this follows.

## Design references (no code)

- **Apple Music (Apple Inc.)** is the *look* these screens aim at — the Now Playing page (the iOS 27 arrangement: full-bleed cover, title under its lower edge, progress right below), the artist page, the Home header and the Library. What was taken is the arrangement and the type scale; no Apple code is involved, and the implementations are either our own or the spoti.pw / kumone code named above.
