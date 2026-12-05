import Foundation

/// `LyricsMatch.sameRecording`（主名 + 版本描述词）与 `LyricsfileParser` 的断言程序。
///
/// 为什么要钉这两件事：
/// · `sameRecording` 是"这条候选能不能当这首歌的词"的判据。它多否决一类候选，
///   就意味着**少一个配错词的机会**，但也可能多挡掉一份本来能用的词 —— 两边的行为
///   都得写下来，改判据时才知道自己动了什么。
/// · Lyricsfile 是手写的 YAML 子集解析器（LRCLIB 的逐词时间只在这里）。缩进语义
///   （顶格 `- ` 是行、缩进 `- ` 是词、`start_ms` 落在行还是词上）读反一次，
///   逐词高亮就会整首错位，而且不会报错。

var failures = 0

func require(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message)")
    }
}

// MARK: - sameRecording：主名

require(LyricsMatch.sameRecording("Our Memories", "Our Memories"), "identical titles are the same recording")
require(LyricsMatch.sameRecording("our memories", "Our Memories"), "case differences are the same recording")
require(LyricsMatch.sameRecording("Song (Explicit)", "Song"), "an explicit tag does not change the recording")
require(LyricsMatch.sameRecording("Song", "Song (2020 Remaster)"), "a dated remaster tag is packaging")
require(LyricsMatch.sameRecording("Song (feat. Guest)", "Song"), "a one-sided featuring credit still matches")
require(LyricsMatch.sameRecording("Song (from \"Some Movie\")", "Song (Deluxe)"),
        "release-only descriptors may differ on the two sides")

// MARK: - sameRecording：版本描述词

require(LyricsMatch.sameRecording("Our Memories (Instrumental)", "Our Memories") == false,
        "an instrumental query rejects the vocal record")
require(LyricsMatch.sameRecording("Our Memories", "Our Memories (Instrumental)") == false,
        "a plain query rejects the instrumental record")
require(LyricsMatch.sameRecording("Song - Live", "Song") == false, "a live tail is a different recording")
require(LyricsMatch.sameRecording("Song - Remastered 2011", "Song"),
        "a remaster tail is packaging, not a different recording")
require(LyricsMatch.sameRecording("Song - Part 1", "Song - Part 2") == false,
        "a numbered part is part of the title, not packaging")
require(LyricsMatch.sameRecording("ユリイカ English ver.", "ユリイカ") == false,
        "an unbracketed language tag is a different recording")
require(LyricsMatch.sameRecording("Song", "Song (Karaoke Version)") == false,
        "a karaoke record is a different recording")
require(LyricsMatch.sameRecording("Song (sped up)", "Song") == false, "a sped-up record is a different recording")
require(LyricsMatch.sameRecording("Song (Acoustic)", "Song") == false,
        "an acoustic version is a different recording")
require(LyricsMatch.sameRecording("Song (Instrumental)", "Song (Instrumental)"),
        "two instrumental records are the same recording")
require(LyricsMatch.sameRecording("晴天（伴奏）", "晴天") == false, "a CJK backing-track tag is a different recording")
require(LyricsMatch.sameRecording("Other Song", "Song") == false, "a different title is a different recording")

// MARK: - LyricsfileParser：形状

let record = #"""
version: '1.0'
metadata:
  title: Stand Out Fit In
  artist: ONE OK ROCK
  duration_ms: 215000
  instrumental: false
  language: en
lines:
- text: I know they don't like me that much
  start_ms: 14910
  end_ms: 18520
  words:
  - text: 'I '
    start_ms: 14910
  - text: 'know '
    start_ms: 15152
  - text: 'don''t '
    start_ms: 15583
  - text: much
    start_ms: 17490
- text: Guess that I don't dress how they want
  start_ms: 18680
  end_ms: 22448
  words:
  - text: 'Guess '
    start_ms: 18680
  - text: want
    start_ms: 21317
"""#

let parsed = LyricsfileParser.lines(from: record)

require(parsed.count == 2, "both lyric lines are read")
require(parsed[0].text == "I know they don't like me that much", "a plain line scalar is read verbatim")
require(parsed[0].startMs == 14910, "the line start is the line's own, not a word's")
require(parsed[0].words.count == 4, "all four word entries are read")
require(parsed[0].words[0].text == "I ", "a quoted word keeps its trailing space")
require(parsed[0].words[2].text == "don't ", "'' unescapes to a single apostrophe")
require(parsed[0].words[3].startMs == 17490, "the last word takes its own start_ms")
require(parsed[1].startMs == 18680, "the second line starts where the file says")
require(parsed[1].words.count == 2, "the second line's words are not merged with the first's")

// 逐行配对的比较形态：大小写与连续空白不算差别。
require(LyricsfileParser.normalizedText("I know they don't  like me") == "i know they don't like me",
        "normalized line text collapses case and whitespace")

// 没有 `words:` 的文件不是逐词（解析器照读，采用与否由仓库层判）。
let wordless = LyricsfileParser.lines(from: """
lines:
- text: One line only
  start_ms: 1000
  end_ms: 2000
""")
require(wordless.count == 1 && wordless[0].words.isEmpty, "a wordless file parses to lines without words")
require(wordless[0].startMs == 1000, "a line without words still keeps its start")

// 空输入是"没有"，不是崩溃。
require(LyricsfileParser.lines(from: "").isEmpty, "an empty file parses to nothing")
require(LyricsfileParser.lines(from: "version: '1.0'\n").isEmpty, "a file without a lines: list parses to nothing")

// 标量形态：单引号 / 双引号 / 裸文本。
require(LyricsfileParser.scalar("'it''s'") == "it's", "single quotes escape with ''")
require(LyricsfileParser.scalar("\"a\\\"b\"") == "a\"b", "double quotes honour backslash escapes")
require(LyricsfileParser.scalar("  plain text  ") == "plain text", "bare scalars are trimmed")

// MARK: - 结果

if failures == 0 {
    print("LyricsRecordingMatch: all assertions passed")
} else {
    print("LyricsRecordingMatch: \(failures) assertion(s) FAILED")
    exit(1)
}
