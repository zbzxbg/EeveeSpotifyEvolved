# Reverse-engineered data (text only)

These files are **derived data**, not source: they carry the class names, feature-flag
keys and recorded view trees that the tweak's hook targets and layout constants refer to.
They are kept in the repository because a few comments point at them, and because they let
a reader check a hook target without repeating the whole dump.

Nothing here is a binary. No Spotify executable, no decrypted `.ipa`, no `.dylib`, no audio
or lyrics files. That is a standing rule for this repository (see `docs/LEGAL.md`); it holds
for every folder, including this one.

## What each file is

| file | contents | produced by |
|---|---|---|
| `objc-classnames.txt` / `objc-classnames-by-image.txt` | Objective-C class names, optionally grouped by image | `Tools/eevee-hookfinder/extract_objc_classnames.py` |
| `flag-table.txt`, `flag-names.txt`, `flag-scopes.txt`, `flag-design.txt` | the feature-flag keys Spotify ships, their scopes and the curated subset the settings pages use | `Tools/eevee-hookfinder/extract_flags.py` |
| `view-inventory*.txt` | recorded view trees: class name, frame and accessibility id per row | the in-app tree dumper, summarised by `Tools/eevee-hookfinder/summarize_view_trees.py` |
| | symbol dumps of a Spotify build | `Scripts/dump-spotify-symbols.py` (diff with `Scripts/diff-symbol-dumps.py`) |

## Where new dumps go

**Not here.** Run the extractors against your own decrypted IPA and write to a local
`.spotify-ipa/` directory, which is gitignored:

```sh
python Tools/eevee-hookfinder/extract_flags.py "<Spotify IPA>" -o .spotify-ipa --context 600
python Tools/eevee-hookfinder/extract_objc_classnames.py "<Spotify IPA>" -o .spotify-ipa
```

Re-dumping a Spotify build produces megabytes of text that only matters while a hook is
being written; committing it would bury the code. If a specific row is worth pointing a
comment at, copy that one line into the comment instead.

## Why these stay in-tree

A hook target is only as good as the build it was checked against. Without a recorded name
or frame there is nothing to compare when Spotify renames a class, and the failure is silent
by design (a missing class turns that layer off instead of crashing). Keeping the small
tables here keeps the check possible for anyone reading the code.
