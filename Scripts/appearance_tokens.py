#!/usr/bin/env python3
"""Inventory and ratchet the appearance layer's numeric constants.

Reads every Swift file of the redesign layer — `Design/`, `Screens/`, `Player/`
and `Chrome/` under `Sources/EeveeSpotify` (except the token file itself),
strips comments and string literals while keeping line numbers stable, and
reports the constants that decide how the redesigned pages look:
spacing, radii, sizes, durations, ratios and colours.

The point is not to count lines. It is to answer three questions before numbers
move into the token layer:

  * which numbers repeat across files (one concept written twice),
  * which numbers disagree under the same name (a decision or a drift),
  * which numbers are facts about Spotify's own layout rather than choices.

Usage:
    python Scripts/appearance_tokens.py               # human summary
    python Scripts/appearance_tokens.py --json        # machine readable
    python Scripts/appearance_tokens.py --check       # ratchet for CI
    python Scripts/appearance_tokens.py --write-baseline

`--check` compares the per-file count of numeric literals with
`Scripts/appearance-token-baseline.json` and fails when a file gained new raw
literals. A migrated file lowers its own baseline; a new page adds its numbers
to the token file (or extends the baseline deliberately, in the same commit).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys

SWIFT_ROOT = os.path.join("Sources", "EeveeSpotify")
LAYER_DIRS = ("Design", "Screens", "Player", "Chrome")
TOKEN_REL = "Design/DesignTokens.swift"
BASELINE = os.path.join("Scripts", "appearance-token-baseline.json")

# A moved or renamed layer dir must fail loudly instead of reporting "0 files, all clean".
MIN_FILES = 60

BUCKETS = [
    ("radius", re.compile(r"radius|corner|rounded", re.I)),
    ("motion", re.compile(r"duration|delay|fade|crossfade|spring|damping|velocity|anim", re.I)),
    ("ratio", re.compile(r"ratio|fraction|percent|scale|factor", re.I)),
    ("colour", re.compile(r"colou?r|tint|alpha|opacity|white|black|luminance|saturation", re.I)),
    ("size", re.compile(r"height|width|size|length|thickness|box|side|glyph", re.I)),
    ("space", re.compile(r"margin|inset|padding|gap|spacing|offset|lead|trail|top|bottom", re.I)),
]

DECL = re.compile(
    r"(?m)^[ \t]*"
    r"(?:(?:public|internal|private|fileprivate)[ \t]+)?"
    r"static[ \t]+(?:let|var)[ \t]+"
    r"(?P<name>[A-Za-z_]\w*)[ \t]*"
    r"(?::[ \t]*(?P<type>[^\n=]+?))?[ \t]*=[ \t]*"
    r"(?P<value>[^\n]+)$"
)

NUM = re.compile(r"(?<![\w$.])-?\d+(?:\.\d+)?(?![\w.])")


def strip_comments_and_strings(text: str) -> str:
    """Blank out comments and string literals, preserving offsets and newlines."""
    out = list(text)
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            out[i] = " "
            i += 1
            while i < n:
                if text[i] == "\\":
                    out[i] = " "
                    if i + 1 < n:
                        out[i + 1] = " "
                    i += 2
                    continue
                if text[i] == '"':
                    out[i] = " "
                    i += 1
                    break
                if text[i] != "\n":
                    out[i] = " "
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                out[i] = " "
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            while i < n and not (text[i] == "*" and i + 1 < n and text[i + 1] == "/"):
                if text[i] != "\n":
                    out[i] = " "
                i += 1
            if i < n:
                out[i] = " "
                if i + 1 < n:
                    out[i + 1] = " "
                i += 2
            continue
        i += 1
    return "".join(out)


def bucket_of(name: str) -> str:
    for bucket, pattern in BUCKETS:
        if pattern.search(name):
            return bucket
    return "other"


def scan(repo: str):
    base = os.path.join(repo, SWIFT_ROOT)
    decls = []
    counts = {}
    for layer in LAYER_DIRS:
        root_dir = os.path.join(base, layer)
        for dirpath, _dirnames, filenames in os.walk(root_dir):
            for fname in sorted(filenames):
                if not fname.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, fname)
                rel = os.path.relpath(path, base).replace(os.sep, "/")
                if rel == TOKEN_REL:
                    continue
                clean = strip_comments_and_strings(
                    open(path, encoding="utf-8", errors="replace").read()
                )
                for m in DECL.finditer(clean):
                    value = m.group("value").strip()
                    if not NUM.search(value):
                        continue
                    decls.append(
                        {
                            "file": rel,
                            "line": clean.count("\n", 0, m.start()) + 1,
                            "name": m.group("name"),
                            "type": (m.group("type") or "").strip(),
                            "value": value,
                            "bucket": bucket_of(m.group("name")),
                            "numbers": NUM.findall(value),
                        }
                    )
                counts[rel] = len(NUM.findall(clean))
    return decls, counts


def ensure_scope(counts) -> bool:
    if len(counts) >= MIN_FILES:
        return True
    print(
        f"appearance token scan: only {len(counts)} files under "
        f"{', '.join(LAYER_DIRS)} — the layer was moved or renamed, refusing to report"
    )
    return False


def clusters(decls):
    by_value = {}
    for d in decls:
        for n in d["numbers"]:
            by_value.setdefault(n, []).append(d)
    out = []
    for value, items in by_value.items():
        if len(items) >= 3:
            out.append(
                {
                    "value": value,
                    "count": len(items),
                    "names": sorted({i["name"] for i in items})[:12],
                    "files": sorted({i["file"] for i in items})[:8],
                }
            )
    out.sort(key=lambda x: (-x["count"], x["value"]))
    return out


def conflicts(decls):
    by_name = {}
    for d in decls:
        by_name.setdefault(d["name"].lower(), []).append(d)
    out = []
    for name, items in sorted(by_name.items()):
        values = sorted({i["value"] for i in items})
        if len(values) > 1 and len(items) > 1:
            out.append(
                {
                    "name": name,
                    "values": values,
                    "where": [f'{i["file"]}:{i["line"]}' for i in items][:8],
                }
            )
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--write-baseline", action="store_true")
    ap.add_argument("--repo", default=os.getcwd())
    args = ap.parse_args()

    decls, counts = scan(args.repo)
    if not ensure_scope(counts):
        return 1

    if args.write_baseline:
        path = os.path.join(args.repo, BASELINE)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            json.dump(dict(sorted(counts.items())), fh, indent=2)
            fh.write("\n")
        print(f"wrote {BASELINE} ({len(counts)} files)")
        return 0

    if args.check:
        path = os.path.join(args.repo, BASELINE)
        if not os.path.exists(path):
            print(f"missing {BASELINE}; run --write-baseline once")
            return 1
        baseline = json.load(open(path, encoding="utf-8"))
        grown = [
            (fname, baseline.get(fname, 0), count)
            for fname, count in counts.items()
            if count > baseline.get(fname, 0)
        ]
        if grown:
            print("appearance token ratchet: raw literals grew")
            for fname, allowed, count in sorted(grown):
                print(f"  {fname}: {allowed} -> {count}")
            print(
                "Move the number into Sources/EeveeSpotify/Design/DesignTokens.swift "
                "and reference the token, or lower the file's baseline in the same commit."
            )
            return 1
        print("appearance token ratchet: ok")
        return 0

    if args.json:
        print(
            json.dumps(
                {
                    "declarations": decls,
                    "counts": counts,
                    "clusters": clusters(decls),
                    "conflicts": conflicts(decls),
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    print(f"declarations: {len(decls)} in {len(counts)} files")
    by_bucket = {}
    for d in decls:
        by_bucket.setdefault(d["bucket"], []).append(d)
    for bucket, items in sorted(by_bucket.items()):
        print(f"  {bucket:8s} {len(items):3d}")
    print("\nvalues used 3+ times:")
    for c in clusters(decls)[:25]:
        print(f"  {c['value']:>8s} x{c['count']:3d}  {', '.join(c['names'][:6])}")
    print("\nsame name, different values:")
    for c in conflicts(decls)[:20]:
        print(f"  {c['name']:28s} {' | '.join(c['values'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
