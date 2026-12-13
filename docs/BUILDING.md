# Building an IPA

You supply your own decrypted Spotify IPA. This repository never ships one and never says where to get one — see [LEGAL.md](LEGAL.md).

Two paths: **CI** (nothing installed locally) and **a local build on macOS**. Both take your decrypted Spotify IPA (9.2.2 or 9.2.6; the cache-export observation points are only located against 9.2.2 and the build skips them for any other version) and produce an unsigned `-patched.ipa` / `.ipa` to sign yourself.

## CI (nothing installed locally)

Actions → **Build IPA — patched (Orion.framework + zxPluginsInject)** or **Build IPA — no patch (Orion.framework)** → Run workflow.

| Input | Meaning |
| --- | --- |
| `ipa_url` | **Required.** Direct download URL of your decrypted Spotify IPA. It must return the `.ipa` itself, e.g. `https://example.com/abc.ipa`. Do not use cloud-drive share pages, login-gated links, or links that redirect to a preview page. |
| `orion_url` | The bundled `Orion.zip`. Defaults to this project's own mirror; leave it alone unless it 404s. |
| `upload_method` | Where the finished IPA(s) go: `artifacts` (default), `filebin`, or `both`. |
| `liquid_glass` | On by default. Removes `UIDesignRequiresCompatibility` so iOS 26+ gets the new design language; set it to false to keep Spotify's own compatibility-mode look. |

There is no "compile the tweak only" mode; an empty `ipa_url` fails the download step.

## Locally (macOS)

```
./setup-build-ipa.sh /path/to/Spotify-vanilla.ipa
```

`setup-build-ipa.sh` only installs the toolchain (Homebrew packages, `cyan`, `ipapatch`, Theos) and then hands off to `build-ipa-local.sh`, which does the actual work. To run the build directly once the toolchain is in place:

```
ALLOW_LIQUID_GLASS=0 ./build-ipa-local.sh /path/to/Spotify-vanilla.ipa
```

`ALLOW_LIQUID_GLASS` is the local equivalent of the CI `liquid_glass` input and defaults to `1` (on); set it to `0` to keep Spotify's compatibility-mode look.

## What ends up in the IPA

- **The tweak itself** is built from `Sources/EeveeSpotify` with Theos and injected with [cyan](https://github.com/asdfzxcvbn/pyzule-rw).
- **`Orion.framework`** is bundled into the app, because a sideloaded app has no package manager to resolve the `dev.theos.orion` dependency the `.deb` declares. The pipeline pulls a prebuilt copy (the `orion_url` input, which defaults to this project's mirror) — it is not compiled by the runner.
- **Patched builds** additionally inject `zxPluginsInject.dylib`, a sideload shim: keychain access-group rebind, iCloud entitlement neutering, app-group `group.*` stubs. It fixes what breaks when an app is re-signed by a different team, so if a sideloaded build misbehaves around login or keychain, try the patched one.
- **Free profiles** usually have no wildcard, so the Watch app and the native appex have to be stripped (`Tools/strip-ipa.sh`). That is also why the patched builds are smaller.
- `ALLOW_LIQUID_GLASS` / `liquid_glass` only decides whether `UIDesignRequiresCompatibility` stays in the app's `Info.plist`.

## Checking a new Spotify release

Actions → **Spotify Flag Diff** → Run workflow, with the same `ipa_url` the build takes. It extracts the feature-flag tables from that build (`Tools/eevee-hookfinder/extract_flags.py`), diffs them against the committed `docs/reverse-engineering/flag-*.txt` (`Tools/eevee-hookfinder/diff_flag_tables.py`), and puts the differences in the job summary and an artifact. It then runs `Tools/eevee-hookfinder/audit_stale_targets.py --ipa`, which checks every `targetName` / `NSClassFromString` literal in `Sources/` against that build byte for byte.

This is the check that matters for the settings pages: a row keeps rendering after Spotify drops its flag key, and writing an override for a key nobody reads does nothing visible.

It cannot see two things, so a clean run is not a promise: a method signature change (Orion resolves "class + selector", so a renamed selector fails at registration) and a hook that finds its button by accessibility label or view hierarchy. Both only show up on a device.

Set `update_docs` to true to push the freshly extracted tables over `docs/reverse-engineering` on a `flag-tables-<version>` branch; that is how the baseline moves forward.

## Symbol baseline

`Scripts/dump-spotify-symbols.py` dumps the classes, selectors, methods and flags of a Spotify build; `Scripts/diff-symbol-dumps.py` diffs two dumps or a dump against a committed baseline (`Symbols/baseline-<version>.txt`; none is committed yet). Both are local tools with no workflow around them: run them by hand when a new Spotify version lands, because they catch "Spotify renamed a class and the tweak silently stopped hooking it" and nothing else can.

---

Back to the [README](../README.md) · [Contributing](../CONTRIBUTING.md) · [Credits](CREDITS.md)
