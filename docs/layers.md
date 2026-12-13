# Layers and the guards that hold them

This is one Swift module, so the compiler cannot stop a file from reaching
across the tree. Two boundaries are worth more than the rest, because crossing
them fails silently on a device instead of failing in CI, and both are frozen
by `Scripts/check_layers.py` (run by `tests.yml` on every push).

## 1. The audio render path

`Audio/AudioDSP.swift` wraps the source unit's render callback, and
`Audio/Karaoke/KaraokeEngine.swift` runs on the same thread before the DSP
chain. Both are called every few milliseconds while audio plays, with a hard
deadline.

The guard treats every `Audio/AudioDSP*.swift` (glob) plus `KaraokeEngine.swift`
as render path, minus the files listed in `RENDER_EXEMPT`. A new
`AudioDSP*.swift` therefore has to obey the rules by default; exempting it is a
line in the script with a stated reason.

Rules for those files:

- **Imports**: `Foundation`, `AudioToolbox`, `CoreAudio`, `os`, `Darwin`,
  `Accelerate`. `UIKit`, `SwiftUI`, `CoreML`, `MediaPlayer` and `AVFoundation`
  are rejected — each one drags in the Objective-C runtime, a main-thread
  dependency, or a subsystem that allocates and takes locks.
- **No I/O or log sinks**: `FileManager.`, `Bundle.main`, `Bundle(`, `NSLog(`,
  `print(`. Writing a log line copies strings into a buffer, which on the render
  thread is an allocation and, with the sink busy, a stalled audio device.

What the guard cannot see is a Swift allocation (`[Double](…)`, string
interpolation) or a blocking lock taken in a function that is only *called* from
the render path. Keep those out by hand: parameters are published by the main
thread under `os_unfair_lock`, and the render thread only ever *snapshots* them
with `os_unfair_lock_trylock`.

## 2. Privacy and flags

`Privacy/` decides whether a request may leave the process and `Flags/` answers
flag overrides; both are read from background controllers that have no UI. They
must not import `UIKit` or `SwiftUI` — once a settings view is reachable from
them, the decision can no longer be exercised without a running app, and the
only place it could be tested is the device.

The settings pages for these layers live under `Settings/Sections/`, which is
allowed to import SwiftUI and does the presentation.
