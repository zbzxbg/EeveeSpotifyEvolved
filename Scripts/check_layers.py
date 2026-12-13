#!/usr/bin/env python3
"""Layering guards for the tweak's sources.

Two boundaries are worth freezing because crossing them breaks in ways no
test catches:

1. **The audio render path** — the callbacks that run on the audio render
   thread every ~10 ms. They may only import the frameworks that do not drag
   in Objective-C runtime/UI machinery, and they may not touch the file
   system, the bundle, or blocking log sinks: allocating or taking a lock
   there stalls playback or trips the watchdog. The files are matched by glob
   so a new `AudioDSP*.swift` cannot silently escape the rule.

2. **The privacy and flag layers** — they answer "block this request?" and
   "is this flag overridden?" on paths that also run in background
   controllers. UIKit/SwiftUI must not appear there; once a settings view is
   referenced from these files, the logic can no longer be exercised without
   a running app.

Exit code: 0 = clean, 1 = violation (details printed).

Usage: python3 Scripts/check_layers.py
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources/EeveeSpotify"

# ── Layer 1: the audio render path ────────────────────────────────────────
#
# Glob → why it is on the render thread.
RENDER_GLOBS = {
    "Audio/AudioDSP*.swift": "wraps the source unit's render callback",
    "Audio/AudioOnsetDetector.swift": "decides kick and snare hits on the render thread",
    "Audio/Karaoke/KaraokeEngine.swift": "runs before DSP on every render buffer",
}

# Files the glob above catches that are not on the render thread. Anything not
# listed here has to obey the render rules, so a new `AudioDSP*.swift` is
# checked by default instead of being trusted.
RENDER_EXEMPT = {
    "Audio/AudioDSPDeviceProfiles.swift": "observes AVAudioSession route changes on the main thread",
}

# Frameworks allowed on the render thread. Everything else (UIKit, SwiftUI,
# CoreML, MediaPlayer, AVFoundation, …) allocates, takes locks, or both.
RENDER_ALLOWED_IMPORTS = {
    "Foundation",
    "AudioToolbox",
    "CoreAudio",
    "os",
    "Darwin",
    "Accelerate",
}

# Text that must not appear: I/O, bundle lookups, and log sinks that copy
# strings into a buffer while the render thread holds the audio device.
RENDER_FORBIDDEN = {
    "FileManager.": "does file I/O",
    "Bundle.main": "reads the bundle (allocation + lock)",
    "Bundle(": "reads the bundle (allocation + lock)",
    'NSLog(': "blocking log sink",
    "print(": "console log on the render thread",
}

# ── Layer 2: privacy and flags stay UI-free ───────────────────────────────
UI_FREE_DIRS = {
    "Privacy": "decides whether a request may leave the process",
    "Flags": "answers flag overrides for background readers",
}
UI_FREE_FORBIDDEN_IMPORTS = {"UIKit", "SwiftUI"}

IMPORT_PATTERN = re.compile(r"^\s*(?:@testable\s+)?import\s+([A-Za-z_][\w.]*)", re.M)


def imports_of(text: str) -> set:
    return {match.group(1) for match in IMPORT_PATTERN.finditer(text)}


def line_of(text: str, needle: str) -> int:
    """1-based line number of the first occurrence, for the error message."""
    index = text.find(needle)
    if index < 0:
        return 0
    return text.count("\n", 0, index) + 1


def main() -> int:
    problems = []
    checked = 0

    for pattern, why in RENDER_GLOBS.items():
        matches = sorted(SOURCES.glob(pattern))
        if not matches:
            problems.append(f"{pattern}: no file matched (the render path moved? it {why})")
            continue
        for path in matches:
            rel_globless = path.relative_to(SOURCES).as_posix()
            if rel_globless in RENDER_EXEMPT:
                continue
            checked += 1
            rel = path.relative_to(ROOT).as_posix()
            text = path.read_text(encoding="utf-8", errors="replace")

            for name in sorted(imports_of(text) - RENDER_ALLOWED_IMPORTS):
                problems.append(
                    f"{rel}: imports {name} — the render path may only import "
                    f"{', '.join(sorted(RENDER_ALLOWED_IMPORTS))} ({why})"
                )

            for needle, reason in RENDER_FORBIDDEN.items():
                if needle in text:
                    problems.append(f"{rel}:{line_of(text, needle)}: {needle} {reason}")

    for name, why in UI_FREE_DIRS.items():
        directory = SOURCES / name
        if not directory.is_dir():
            problems.append(f"Sources/EeveeSpotify/{name}: missing (it {why})")
            continue
        for path in sorted(directory.rglob("*.swift")):
            checked += 1
            rel = path.relative_to(ROOT).as_posix()
            text = path.read_text(encoding="utf-8", errors="replace")
            for framework in sorted(imports_of(text) & UI_FREE_FORBIDDEN_IMPORTS):
                problems.append(
                    f"{rel}: imports {framework} — this layer {why} "
                    "and must stay free of UI frameworks"
                )

    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        print(f"layers: {len(problems)} violation(s) across {checked} file(s)")
        return 1

    print(f"layers: clean ({checked} file(s) checked)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
