import Foundation

// MARK: - 锁屏逐字的帧表（`LockScreenKaraoke`）
//
// 跑法（CI 里就是这条，见 `.github/workflows/tests.yml`）：
//   swiftc Sources/EeveeSpotify/Lyrics/Models/LyricsWordDto.swift \
//          Sources/EeveeSpotify/LockScreen/LockScreenKaraoke.swift \
//          Tests/LockScreenKaraoke/main.swift -o lockscreen-karaoke-tests
//
// 钉住的是"哪一刻亮到第几个字符"这张表 —— 锁屏那段短片就是按它编帧的：
//   ① 一个词一帧，时间相对行首，第一帧恒为 0；
//   ② 词拼起来和这一行字**不完全一样**就不做（否则字符数会错位、亮到别的字上）；
//   ③ 少于两个词、多于 64 个词、空行、时间倒退 —— 一律退回单帧。

func writeDebugLog(_ message: String) {}

extension String {
    var localized: String { self }
}

var failures = 0

func require(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message)")
    }
}

func requireEqual(_ actual: Int, _ expected: Int, _ message: String) {
    if actual == expected {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message) — got \(actual), expected \(expected)")
    }
}

func requireEqual(_ actual: [LockScreenKaraokeFrame], _ expected: [LockScreenKaraokeFrame], _ message: String) {
    if actual == expected {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message) — got \(actual), expected \(expected)")
    }
}

// MARK: - ① 三个词 → 三帧，时间相对行首

let words = [
    LyricsWordDto(text: "夜に", startMs: 10_000, endMs: 10_400),
    LyricsWordDto(text: "駆ける", startMs: 10_400, endMs: 10_900),
    LyricsWordDto(text: "君", startMs: 11_200, endMs: 11_500),
]

let frames = LockScreenKaraoke.frames(words: words, lineText: "夜に駆ける君")
require(frames != nil, "three timed words produce frames")
if let frames {
    requireEqual(frames.count, 3, "one frame per word")
    requireEqual(frames[0].offsetMs, 0, "the first frame sits at the start of the line")
    requireEqual(frames[0].revealedCharacters, 2, "the first word is lit at zero")
    requireEqual(frames[1].offsetMs, 400, "the second frame is offset from the line start")
    requireEqual(frames[1].revealedCharacters, 5, "reveal counts accumulate across words")
    requireEqual(frames[2].offsetMs, 1200, "the third frame keeps the source timing")
    requireEqual(frames[2].revealedCharacters, 6, "the last frame reveals the whole line")
}

// MARK: - ② 词与行文本对不上 → 不做逐字

require(
    LockScreenKaraoke.frames(words: words, lineText: "夜に駆ける") == nil,
    "a line text that does not match the words produces no frames"
)
require(
    LockScreenKaraoke.frames(
        words: [
            LyricsWordDto(text: "夜に", startMs: 0),
            LyricsWordDto(text: " 駆ける", startMs: 100),
        ],
        lineText: "夜に駆ける"
    ) == nil,
    "a leading space inside the words is a mismatch, not something to guess around"
)

// MARK: - ③ 边界：词数、空行、时间倒退

require(
    LockScreenKaraoke.frames(
        words: [LyricsWordDto(text: "夜に", startMs: 0)],
        lineText: "夜に"
    ) == nil,
    "a single word is not word-by-word"
)
require(
    LockScreenKaraoke.frames(words: words, lineText: "   ") == nil,
    "a blank line produces no frames"
)

let reversed = [
    LyricsWordDto(text: "a", startMs: 500),
    LyricsWordDto(text: "b", startMs: 100),
    LyricsWordDto(text: "c", startMs: 900),
]
if let reversedFrames = LockScreenKaraoke.frames(words: reversed, lineText: "abc") {
    var monotonic = true
    for index in 1..<reversedFrames.count where reversedFrames[index].offsetMs < reversedFrames[index - 1].offsetMs {
        monotonic = false
    }
    require(monotonic, "frame times never go backwards")
    requireEqual(
        reversedFrames[reversedFrames.count - 1].revealedCharacters,
        3,
        "the last frame still reveals the last character"
    )
} else {
    failures += 1
    print("  FAIL reversed word timings should still yield frames, or nil — never a crash")
}

let manyWords = (0..<80).map { LyricsWordDto(text: "字", startMs: $0 * 100) }
require(
    LockScreenKaraoke.frames(words: manyWords, lineText: String(repeating: "字", count: 80)) == nil,
    "more than 64 words falls back to a single frame"
)

// MARK: - ④ 重复时间点的词合并成一帧

let repeated = [
    LyricsWordDto(text: "a", startMs: 0),
    LyricsWordDto(text: "b", startMs: 0),
    LyricsWordDto(text: "c", startMs: 300),
]
if let repeatedFrames = LockScreenKaraoke.frames(words: repeated, lineText: "abc") {
    requireEqual(repeatedFrames.count, 2, "words that start together share one frame")
    requireEqual(repeatedFrames[0].revealedCharacters, 2, "the shared frame lights both words")
} else {
    failures += 1
    print("  FAIL repeated start times should still produce frames")
}

// MARK: - ⑤ 对唱叠句：两张帧表并成一张

let lineTable = [
    LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 2),
    LockScreenKaraokeFrame(offsetMs: 400, revealedCharacters: 5),
    LockScreenKaraokeFrame(offsetMs: 1_200, revealedCharacters: 6),
]
// 另一位歌手先开口：换算到当前句起点之后偏移是负的。
let companionTable = [
    LockScreenKaraokeFrame(offsetMs: -300, revealedCharacters: 1),
    LockScreenKaraokeFrame(offsetMs: 100, revealedCharacters: 4),
    LockScreenKaraokeFrame(offsetMs: 800, revealedCharacters: 6),
]

if let pair = LockScreenKaraoke.combinedFrames(line: lineTable, companion: companionTable) {
    requireEqual(pair.count, 5, "the pair table is the union of both timelines")
    requireEqual(pair[0].offsetMs, 0, "the pair table starts at zero")
    requireEqual(pair[0].lineCharacters, 2, "the current line keeps its first frame at zero")
    requireEqual(
        pair[0].companionCharacters,
        1,
        "words the companion sang before this line started count as revealed at zero"
    )
    requireEqual(pair[1].offsetMs, 100, "the companion's later frame stays in the union")
    requireEqual(pair[1].lineCharacters, 2, "the current line is unchanged at the companion's offset")
    requireEqual(pair[1].companionCharacters, 4, "the companion reveals its second word")
    requireEqual(pair[2].offsetMs, 400, "the current line's second frame is kept")
    requireEqual(pair[2].lineCharacters, 5, "the current line accumulates its characters")
    requireEqual(pair[3].offsetMs, 800, "the companion's last frame is kept")
    requireEqual(pair[3].companionCharacters, 6, "the companion is fully revealed")
    requireEqual(pair[4].offsetMs, 1_200, "the last offset comes from the current line")
    requireEqual(pair[4].lineCharacters, 6, "the current line is fully revealed at the end")
} else {
    failures += 1
    print("  FAIL two frame tables should merge into one pair table")
}

require(
    LockScreenKaraoke.combinedFrames(
        line: lineTable,
        companion: [LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 1)]
    ) == nil,
    "a companion without word-by-word frames does not produce a pair table"
)
require(
    LockScreenKaraoke.combinedFrames(line: [], companion: companionTable) == nil,
    "an empty current line does not produce a pair table"
)

// MARK: - ⑥ 空格分隔的语言：整词一帧，不是按音节

let syllableWords = [
    LyricsWordDto(text: "Dar", startMs: 1_000),
    LyricsWordDto(text: "ling", startMs: 1_200),
    LyricsWordDto(text: " take", startMs: 1_400),
    LyricsWordDto(text: " my", startMs: 1_600),
]
if let grouped = LockScreenKaraoke.frames(words: syllableWords, lineText: "Darling take my") {
    requireEqual(grouped.count, 3, "syllables of one word share a frame")
    requireEqual(grouped[0].offsetMs, 0, "the first word starts the clip")
    requireEqual(grouped[0].revealedCharacters, 7, "the whole first word lights at its first syllable")
    requireEqual(grouped[1].offsetMs, 400, "the next word keeps its own start")
    requireEqual(grouped[1].revealedCharacters, 12, "the second frame reveals through the second word")
    requireEqual(grouped[2].revealedCharacters, 15, "the last frame reveals the whole line")
} else {
    failures += 1
    print("  FAIL space-delimited words should group syllables into one frame")
}

// 已经按整词切分的源不受影响。
let wholeWords = [
    LyricsWordDto(text: "Take", startMs: 0),
    LyricsWordDto(text: " my", startMs: 200),
    LyricsWordDto(text: " hand", startMs: 500),
]
if let wholeFrames = LockScreenKaraoke.frames(words: wholeWords, lineText: "Take my hand") {
    requireEqual(wholeFrames.count, 3, "whole-word sources keep one frame per word")
    requireEqual(wholeFrames[1].offsetMs, 200, "each word keeps its own start")
    requireEqual(wholeFrames[2].revealedCharacters, 12, "the last whole word reveals the line")
} else {
    failures += 1
    print("  FAIL whole-word sources should still produce frames")
}

// MARK: - Spaced CJK phrases retain their source syllables

let spacedJapanese = [
    LyricsWordDto(text: "ず", startMs: 1_000),
    LyricsWordDto(text: "っと ", startMs: 1_200),
    LyricsWordDto(text: "ず", startMs: 1_400),
    LyricsWordDto(text: "っと", startMs: 1_600),
]
if let result = LockScreenKaraoke.frames(words: spacedJapanese, lineText: "ずっと ずっと") {
    requireEqual(result.count, 4, "spaces in Japanese do not collapse a phrase into one reveal")
    requireEqual(result[0].revealedCharacters, 1, "Japanese starts with the source syllable only")
    requireEqual(result[2].offsetMs, 400, "the second phrase keeps its source timing")
} else {
    require(false, "spaced Japanese produces a source-aligned frame table")
}
let separatedSpaces = [
    LyricsWordDto(text: "Take", startMs: 0),
    LyricsWordDto(text: " ", startMs: 100),
    LyricsWordDto(text: "my", startMs: 500),
    LyricsWordDto(text: " ", startMs: 600),
    LyricsWordDto(text: "hand", startMs: 900),
]
if let result = LockScreenKaraoke.frames(words: separatedSpaces, lineText: "Take my hand") {
    requireEqual(result.count, 3, "standalone spaces add no reveal")
    requireEqual(result[1].offsetMs, 500, "a space cannot reveal the following word early")
    requireEqual(result[2].offsetMs, 900, "the final word starts at its own timestamp")
} else {
    require(false, "standalone spaces retain the word frame table")
}
if let delayed = LockScreenKaraoke.frames(words: words, lineText: "夜に駆ける君", lineStartMs: 9_500) {
    requireEqual(delayed[0].revealedCharacters, 0, "line pre-roll remains unhighlighted")
    requireEqual(delayed[1].offsetMs, 500, "first syllable offset is relative to actual line start")
} else {
    require(false, "line-start offset produces a valid timeline")
}

// MARK: - ⑦ 回锁屏/暂停恢复：把帧表挪到"现在唱到哪"

let fullTable = [
    LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 2),
    LockScreenKaraokeFrame(offsetMs: 400, revealedCharacters: 5),
    LockScreenKaraokeFrame(offsetMs: 1_200, revealedCharacters: 6),
]

requireEqual(
    LockScreenKaraoke.revealedCharacters(atMs: 0, in: fullTable),
    2,
    "at the line start the first word is already lit"
)
requireEqual(
    LockScreenKaraoke.revealedCharacters(atMs: 399, in: fullTable),
    2,
    "just before the second word only the first one is lit"
)
requireEqual(
    LockScreenKaraoke.revealedCharacters(atMs: 400, in: fullTable),
    5,
    "the word lights up exactly at its own start"
)
requireEqual(
    LockScreenKaraoke.revealedCharacters(atMs: 9_999, in: fullTable),
    6,
    "after the last word the whole line stays lit"
)

if let rebased = LockScreenKaraoke.rebased(fullTable, fromMs: 500) {
    requireEqual(
        rebased,
        [
            LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 5),
            LockScreenKaraokeFrame(offsetMs: 700, revealedCharacters: 6),
        ],
        "a clip requested mid-line starts at the word that is already lit"
    )
} else {
    failures += 1
    print("  FAIL a mid-line rebase should produce frames, not nil")
}

require(
    LockScreenKaraoke.rebased(fullTable, fromMs: 1_200) == nil,
    "a clip requested after the last word is a frozen frame, not a replay from the first character"
)
if let untouched = LockScreenKaraoke.rebased(fullTable, fromMs: 0) {
    requireEqual(untouched, fullTable, "a clip requested at the line start keeps the original table")
} else {
    failures += 1
    print("  FAIL a clip requested at the line start must keep the original table")
}
requireEqual(
    LockScreenKaraoke.frozen(revealedCharacters: 3),
    [LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 3)],
    "a frozen frame is a single frame so the system cannot loop the highlight"
)
requireEqual(
    LockScreenKaraoke.frozen(revealedCharacters: -1),
    [LockScreenKaraokeFrame(offsetMs: 0, revealedCharacters: 0)],
    "a negative reveal count clamps to zero"
)
if let alreadyFrozen = LockScreenKaraoke.rebased(
    LockScreenKaraoke.frozen(revealedCharacters: 2),
    fromMs: 900
) {
    requireEqual(alreadyFrozen.count, 1, "a single-frame table is already frozen and stays as is")
} else {
    failures += 1
    print("  FAIL a frozen single frame must not be dropped by a rebase")
}

if failures == 0 {
    print("LockScreenKaraoke: all assertions passed")
} else {
    print("LockScreenKaraoke: \(failures) failure(s)")
    exit(1)
}
