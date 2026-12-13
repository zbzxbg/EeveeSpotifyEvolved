#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""对比两份 `extract_flags.py` 产出（`flag-scopes/names/table` 三份表）。

为什么需要它
------------
`docs/reverse-engineering/flag-*.txt` 是仓库里的**基线**：设置页上每一行指向的
flag key 都来自它，`audit_stale_targets.py` 也拿它当 KnownFlagCatalog 的对照表。
换一个 Spotify 版本后要回答的两个问题是：

  · 新版本**新加了哪些** scope / flag（值得露到设置页上的新设计开关）；
  · 我们正用着的 flag 里**哪些没了**（那一行会变成"点了没反应"的开关）。

`extract_flags.py` 只能给出"当前版本有什么"，所以对比这一半放在这里。

用法
----
    python Tools/eevee-hookfinder/diff_flag_tables.py \
        --old docs/reverse-engineering --new .spotify-ipa -o flag-diff.md

三份表的口径不同，报告里分开列：
  · `flag-table.txt`（`scope<TAB>name` 配对）—— **权威**；名字换了 scope 也算变化。
  · `flag-names.txt` / `flag-scopes.txt` —— 只是两个独立集合。一个名字在 A scope
    退了、在 B scope 进了，集合这边看不出来（配对那边能），所以判读以配对为准。

退出码恒为 0：这是分析工具，不是闸门。
"""

from __future__ import annotations

import argparse
import os
import sys

FILES = ("flag-names.txt", "flag-scopes.txt")


def read_lines(path):
    if not os.path.isfile(path):
        return None
    out = []
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.rstrip("\r\n").strip()
            if line and not line.startswith("#"):
                out.append(line)
    return out


def read_pairs(path):
    """`flag-table.txt` 是 `scope<TAB>name`；缺表时返回 None。"""
    if not os.path.isfile(path):
        return None
    pairs = set()
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) >= 2 and parts[0].strip() and parts[1].strip():
                pairs.add((parts[0].strip(), parts[1].strip()))
    return pairs


def group_by_scope(pairs):
    out = {}
    for scope, name in sorted(pairs):
        out.setdefault(scope, []).append(name)
    return out


def bullet_pairs(lines, pairs):
    if not pairs:
        lines.append("_none_")
        lines.append("")
        return
    for scope, names in group_by_scope(pairs).items():
        lines.append("- `%s`" % scope)
        for name in names:
            lines.append("  - `%s`" % name)
    lines.append("")


def bullet_set(lines, values):
    if not values:
        lines.append("_none_")
        lines.append("")
        return
    for value in values:
        lines.append("- `%s`" % value)
    lines.append("")


def main(argv=None):
    ap = argparse.ArgumentParser(description="diff two extract_flags.py output dirs")
    ap.add_argument("--old", required=True, help="baseline dir (e.g. docs/reverse-engineering)")
    ap.add_argument("--new", required=True, help="dir produced from the new build")
    ap.add_argument("-o", "--out", help="write the Markdown report here instead of stdout")
    ap.add_argument("--label-old", default=None, help="shown in the report header")
    ap.add_argument("--label-new", default=None, help="shown in the report header")
    args = ap.parse_args(argv)

    label_old = args.label_old or args.old
    label_new = args.label_new or args.new

    lines = ["# Spotify flag diff", "",
             "old: `%s`" % label_old,
             "new: `%s`" % label_new, ""]

    # ---- scope / name sets ----
    for fname in FILES:
        old = read_lines(os.path.join(args.old, fname))
        new = read_lines(os.path.join(args.new, fname))
        if old is None or new is None:
            missing = args.old if old is None else args.new
            lines.append("## `%s` — missing in `%s`" % (fname, missing))
            lines.append("")
            continue
        added, removed = sorted(set(new) - set(old)), sorted(set(old) - set(new))
        lines.append("## `%s`: %d -> %d (+%d / -%d)"
                     % (fname, len(old), len(new), len(added), len(removed)))
        lines.append("")
        lines.append("### Added (%d)" % len(added))
        lines.append("")
        bullet_set(lines, added)
        lines.append("### Removed (%d)" % len(removed))
        lines.append("")
        bullet_set(lines, removed)

    # ---- scope/name pairs ----
    old_pairs = read_pairs(os.path.join(args.old, "flag-table.txt"))
    new_pairs = read_pairs(os.path.join(args.new, "flag-table.txt"))
    if old_pairs is None or new_pairs is None:
        missing = args.old if old_pairs is None else args.new
        lines.append("## `flag-table.txt` — missing in `%s`" % missing)
        lines.append("")
    else:
        added = new_pairs - old_pairs
        removed = old_pairs - new_pairs
        lines.append("## `flag-table.txt` pairs: %d -> %d (+%d / -%d)"
                     % (len(old_pairs), len(new_pairs), len(added), len(removed)))
        lines.append("")
        lines.append("A pair is what the app resolves at runtime; a name that only moved")
        lines.append("to another scope shows up here and not in `flag-names.txt`.")
        lines.append("")
        lines.append("### Added (%d)" % len(added))
        lines.append("")
        bullet_pairs(lines, added)
        lines.append("### Removed (%d)" % len(removed))
        lines.append("")
        bullet_pairs(lines, removed)

    report = "\n".join(lines).rstrip() + "\n"
    if args.out:
        with open(args.out, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(report)
        print("wrote %s" % args.out)
    else:
        sys.stdout.write(report)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
