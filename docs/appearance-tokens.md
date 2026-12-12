# The redesign layer's numbers: inventory, tokens, ratchet

Target version: Spotify **9.2.6** (frozen for now; the decrypted IPA lives in `C:\dsh\ipa`).
Inventory script: `Scripts/appearance_tokens.py`. Token layer:
`Sources/EeveeSpotify/Design/DesignTokens.swift`.

The redesign layer is split by what the code does, not by which upstream folder it
came from:

| directory | contents |
|---|---|
| `Design/` | design tokens, theme, glass, layout geometry, new-design detection |
| `Screens/` | Home, Library, album / playlist / artist pages |
| `Player/` | Now Playing, lyrics plate, queue, mini bar, player menu |
| `Chrome/` | tab bar, status bar, new-design yield |

## 1. What this document covers

The redesign's numbers have two sources: Apple Music screenshots (measured) and
pw v0.21.1 constants (copied). That is not a problem by itself — we have no design
files, so screenshots are the spec. The problems are:

1. one intent written once per file (radius 8, control 44, crossfade 0.35);
2. when two values differ, the code does not say whether that is a deliberate
   profile or a copy that drifted (field fade 0.55 vs 0.50);
3. changing one global decision means touching a dozen files, and nothing stops
   new bare numbers from coming in.

This document sorts the layer's numbers into three kinds, then records the token
boundary, the migration, the open decisions and the check.

## 2. Inventory

`Scripts/appearance_tokens.py` walks the four layer directories (`Design/`,
`Screens/`, `Player/`, `Chrome/`, token file excluded), strips comments and string
literals, and counts:

- **85 files**, about **320 `static let/var` declarations** that carry numbers;
- about 120 of them are visual; the rest are caches, limits, polling intervals,
  log counters and TTLs;
- only **30** are concepts shared across pages — exactly what lives in
  `DesignTokens.swift`.

So the conclusion is not "tokenize 204 numbers". It is "30 shared concepts are
written more than once; the rest are page parameters or observations". Moving all
320 into the token layer would turn it into a second metrics dump.

## 3. Three kinds of numbers

| kind | examples | where it lives | rule |
|---|---|---|---|
| design token (shared intent) | radius 4/6/8/12, control 44, row 56, crossfade 0.35, field caps 0.55, white 92% | `Design/DesignTokens.swift` | pages reference it, never a literal |
| page optics (single-page craft) | artwork fade 0.50, title inset 28, artwork height 0.58, scrim midpoint 0.78 | that page's metrics enum | may stay hard-coded, but named and commented; not a token |
| Spotify layout observation | tab bar row 49, nav bar 48/54, queue song row 64, lyrics card 374x320 | that page's metrics, comment names the source | may stay hard-coded; prefer measuring at runtime |

Only the first kind enters the token layer. The second is not technical debt — it
is the Apple Music feel, and changing it needs a device pass. The third changes
with Spotify builds; a token would disguise an observation as a decision.

## 4. The token layer

`DesignTokens.swift` holds six namespaces and 30 values. Every value was copied
verbatim from the page that owned it: this step establishes the source of truth,
it does not change the look.

| group | members | values | used by |
|---|---|---|---|
| `AMRadius` | `tile` / `thumb` / `cover` / `artwork` | 4 / 6 / 8 / 12 | Home tiles, list thumbnails, album and queue covers, full-size player artwork |
| `AMControl` | `side` / `hitTarget` / `rowHeight` | 44 / 44 / 56 | header overflow, lyrics toggle, queue buttons; 44pt tap target; speed panel, lyrics offset row |
| `AMGlass` | `capsuleHeight` / `edgeWidth` / `edgeAlpha` / `sideInset` | 60 / 0.75 / 0.22 / 8 | mini bar and tab bar glass capsule |
| `AMMotion` | `crossfade` / `move` / `layout` / `dismiss` / `fadeIn` / `fadeOut` / `backdrop` / `damping` | 0.35 / 0.45 / 0.38 / 0.28 / 0.24 / 0.18 / 0.8 / 0.85 | track crossfade, lyrics plate move, control-row show/hide, field recolour, lyrics follow spring |
| `AMField` | `blackFromPage` / `blackFromPlayer` / `blackTo` / `saturationCap` / `backdropTint` / `scrim` | 0.55 / 0.50 / 1 / 0.55 / 0.45 / 0.92 | artwork field and the player's readability layers |
| `AMInk` | `bright` / `played` / `rest` / `hairlineAlpha` / `disabledAlpha` | white 92% / 95% / 30% / 0.12 / 0.35 | icons and secondary text, progress bar, hairlines, disabled state |

`blackFromPage` and `blackFromPlayer` are two named profiles, not two bare values.
That is what "a difference becomes a declaration" looks like.

## 5. What was migrated

18 files, 44 references:

| file | constants |
|---|---|
| `Screens/EntityPageAppearance.x.swift` | `blackFrom` `blackTo` `maxFieldSaturation` `coverCornerRadius` |
| `Screens/EntityPageHeader.swift` | `glassCircle` `pinnedMoreSide` |
| `Screens/HomeShortcutTiles.x.swift` | `coverRadius` |
| `Screens/LibraryRowsAppearance.x.swift` | `thumbRadius` `coverRadius` `hairlineAlpha` |
| `Player/NowPlayingIOS27.swift` | `blackFromRatio` `blackScrimAlpha` `fieldSaturationCap` `backdropTintAlpha` `fieldCrossFadeDuration` `lyricsThumbCorner` |
| `Player/NowPlayingIOS27+Footer.swift` | `footerTapSide` `footerGlyphTint` |
| `Player/NowPlayingIOS27+Progress.swift` | `progressPlayedColour` `progressRestColour` |
| `Player/NowPlayingIOS27+Transport.swift` | `repeatIdleTint` |
| `Player/NowPlayingIOS27+LandscapePage.swift` | `landscapeControlsFadeDuration` |
| `Player/NowPlayingLyricsPlate.swift` | `toggleSide` `toggleDisabledAlpha` `thumbDrawnRadius` `moveDuration` `coverFullRadius` |
| `Player/NowPlayingMetrics.swift` | four control durations, `backdropCrossfadeDuration`, `lyricScrollFollowDamping` |
| `Player/QueuePage.swift` | `buttonSide` `cornerRadius` `buttonRowHeight` |
| `Player/SpeedPitchPanel.swift` / `Player/PlayerMenuOffsetRow.x.swift` | `rowHeight` |
| `Design/GlassCapsule.swift` | `height` `edgeHighlightWidth` `edgeHighlightAlpha` |
| `Player/MiniBarGlass.swift` / `Chrome/TabBarGlass.x.swift` | `sideInset` (two copies that a comment used to keep in sync) |
| `Player/NowPlayingKaraokeButton.swift` | `side` |

Only the right-hand side of each declaration changed; call sites are untouched and
switching a feature off behaves exactly as before. **No device pass yet**: this
machine has no Swift toolchain; the five text guards run locally, `swiftc -parse`
and the visual comparison wait for an IPA build.

## 6. What stays a page parameter (not a token)

| page | constants | why it stays |
|---|---|---|
| entity pages | `meltStartRatio 0.50` `maxFieldLuminance 0.07` `artistFadeFrom 0.62` `minHeroHeight 120` | artwork melt and artist-page luminance are tuned per page |
| entity header | `side 20` `playMinWidth 148` `rowHeight 56` `playSide 84` `glyphSide 24` | geometry specific to the Apple Music header |
| player | `titleLeadInset 28` `artworkFadeStart 0.45` `artworkHeightRatio 0.58` `blackMidAlpha 0.45` `fieldLuminanceCeiling 0.10` `spotifyColourSaturationFloor 0.12` | the player's own optical profile |
| lyrics plate | `lyricsTop 24` `stageSideInset 20` `controlBandHalfHeight 22` | bound to the lyrics layout |
| lists | `LibraryAppearance.titleScale 1.25` `LibraryRows.textGap 12` `HomeHeaderAppearance.titleSize 32` | per-page type scale |
| observations | `TabBarSystemGlass.stockRowHeight 49` `NowPlayingMetrics.navigationBarHeight 48/54` `QueuePage.songRowHeight 64` `lyricsCardSize 374x320` | facts about Spotify's own layout |

## 7. Open decisions (need a device pass)

| # | conflict | today | proposal | device |
|---|---|---|---|---|
| 1 | page margins | Home / Library 16, entity pages 20, player title 28 | name the three roles (list / page / player) without changing values; decide on unification when the Search page lands in v3.0 | no (naming) / yes (unify) |
| 2 | field fade start | entity pages 0.55, player 0.50 | keep both (already tokens) | no |
| 3 | field luminance ceiling | entity pages 0.07, player 0.10 | could unify at 0.10, but white text contrast has to be checked per cover | yes |
| 4 | lyric stage inset | old lyrics plate 20, new player 26 | first confirm whether both layers can be on screen together; if not, delete the old value | yes |
| 5 | row height | control row 56, queue song row 64 | keep (different meaning) | no |
| 6 | text gap | library row 12, entity header 14 | keep (different pages) | no |
| 7 | 44 | control diameter / tap target | already split into `side` and `hitTarget` | no |

Items 1, 3 and 4 are the ones that can actually change the look: change one at a
time, one commit each, one IPA comparison each.

## 8. The ratchet

```sh
python Scripts/appearance_tokens.py            # human summary
python Scripts/appearance_tokens.py --check    # CI: raw literals per file may only shrink
python Scripts/appearance_tokens.py --write-baseline   # lower the caps after a migration
```

The baseline is `Scripts/appearance-token-baseline.json`: one entry per layer file
(relative path), counting numeric literals in code — comments and string literals
are excluded, and the token file is not counted at all.

- **Never run `--write-baseline` before `--check`**: that would launder whatever
  bare numbers the change just added. The order is `--check` to see who turned
  red, migrate, then lower the baseline.
- A new page either uses tokens or keeps its baseline unchanged. A brand-new file
  starts at 0 and turns red on its first number — on purpose: it forces the
  "which of these are shared concepts" question.
- After a file is fully migrated, rerun `--write-baseline` so its own cap drops;
  otherwise the ratchet only gets looser over time.
- The scan refuses to report when it sees fewer than 60 layer files, so moving or
  renaming a layer directory fails loudly instead of reporting "all clean".

Not every literal in these files is an appearance decision. The diagnostic probes
behind the detailed-log switch carry scan budgets, hop and depth caps, loop
counters and colour-component arithmetic (`visited < 2500`, `red * 255`). Those
are bounds on a read-only walk: no token would mean anything for them, and they
cannot be written without literals, so they never migrate. A change that adds
such a probe raises the caps of exactly the files it touched in the same commit
and says so in the commit message; deleting the probe reruns `--write-baseline`
so those caps come back down.

## 9. Next steps

1. Build an IPA and confirm the 44 migrations are pixel-identical (header glass
   circle, player scrim, queue button row).
2. Do item 1 in the open-decisions table as naming only: turn 16/20/28 into three
   named roles without changing values.
3. Take one device comparison for items 3 and 4, then decide merge vs keep.
4. Before starting a new v3.0 surface (Search, podcast, player menu, nav chrome),
   apply the rules in section 8.
