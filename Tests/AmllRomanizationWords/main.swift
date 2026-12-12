import Foundation

// MARK: - AMLL 整行罗马字 → 逐词组（`AmllRomanizationWords`）
//
// 跑法（CI 里就是这条）：
//   swiftc Sources/EeveeSpotify/Lyrics/Models/LyricsWordDto.swift \
//          Sources/EeveeSpotify/Lyrics/Models/Amll/AmllRomanizationWords.swift \
//          Tests/AmllRomanizationWords/main.swift -o amll-romanization-words-tests
//
// 钉住的是：
//   ① 分词与官方整行字母一致时，按分词切回逐词组，文本仍用官方那份（空格/大小写不丢）；
//   ② 一个分词覆盖多个音节时，文本挂到第一个音节，其余组留空，但拼起来仍等于官方整行；
//   ③ 没有分词时退化成"按空格切词、词数相等才用"；对不上就返回 nil（保持静态）；
//   ④ 侧轨自带逐片计时（`<span begin end>`）时按重叠贴词，不依赖本地读音；
//   ⑤ 读音与 token 边界都对不上时，按"整段对齐 + 段内按音拍比例切"兜底（切不准就不硬切）。

var failures = 0

func require(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message)")
    }
}

func requireEqual(_ actual: [String]?, _ expected: [String], _ message: String) {
    guard let actual else {
        failures += 1
        print("  FAIL \(message) — got nil")
        return
    }
    if actual == expected {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message) — got \(actual), expected \(expected)")
    }
}

// MARK: - ① 日文分词：官方整行 → 逐词组

let japaneseWords = [
    LyricsWordDto(text: "今", startMs: 0, endMs: 500),
    LyricsWordDto(text: "も", startMs: 500, endMs: 800),
    LyricsWordDto(text: "思", startMs: 800, endMs: 1_300),
    LyricsWordDto(text: "い", startMs: 1_300, endMs: 1_500),
    LyricsWordDto(text: "出", startMs: 1_500, endMs: 1_900),
    LyricsWordDto(text: "す", startMs: 1_900, endMs: 2_200),
    LyricsWordDto(text: "ん", startMs: 2_200, endMs: 2_400),
    LyricsWordDto(text: "だ", startMs: 2_400, endMs: 2_800),
]
let japaneseChunks: [AmllRomanizationWords.Chunk] = [
    .init(range: NSRange(location: 0, length: 1), romaji: "ima"),
    .init(range: NSRange(location: 1, length: 1), romaji: "mo"),
    .init(range: NSRange(location: 2, length: 2), romaji: "omoi"),
    .init(range: NSRange(location: 4, length: 2), romaji: "dasu"),
    .init(range: NSRange(location: 6, length: 1), romaji: "n"),
    .init(range: NSRange(location: 7, length: 1), romaji: "da"),
]
let japaneseGroups = AmllRomanizationWords.groups(
    officialLine: "i ma mo o mo i da su n da",
    words: japaneseWords,
    chunks: japaneseChunks
)
requireEqual(
    japaneseGroups,
    ["i ma ", "mo ", "o mo i ", "", "da su ", "", "n ", "da"],
    "a Japanese chunk covering several syllables puts its text on the first one"
)
require(
    japaneseGroups?.joined() == "i ma mo o mo i da su n da",
    "the groups concatenate back to the official line"
)

// MARK: - ①½ 侧轨自带逐片计时：按时间贴词

// TTML 的音译侧轨（`<text for="L1"><span begin end>…`）每个片段都带时间，
// 与主词 span 同源。这条路由 `timedGroups` 走，不拿本地读音去对字母。
let timedWords = [
    LyricsWordDto(text: "流", startMs: 57_617, endMs: 58_107),
    LyricsWordDto(text: "れ", startMs: 58_107, endMs: 58_277),
    LyricsWordDto(text: "て", startMs: 58_277, endMs: 58_527),
    LyricsWordDto(text: "く", startMs: 58_527, endMs: 58_947)
]
let timedSpans = [
    AmllRomanizationWords.TimedSpan(text: "na ga ", startMs: 57_617, endMs: 58_107),
    AmllRomanizationWords.TimedSpan(text: "re ", startMs: 58_107, endMs: 58_277),
    AmllRomanizationWords.TimedSpan(text: "te ", startMs: 58_277, endMs: 58_527),
    AmllRomanizationWords.TimedSpan(text: "ku", startMs: 58_527, endMs: 58_947)
]
requireEqual(
    AmllRomanizationWords.timedGroups(words: timedWords, spans: timedSpans),
    ["na ga ", "re ", "te ", "ku"],
    "timed romanization spans land on the matching words"
)
require(
    AmllRomanizationWords.timedGroups(words: timedWords, spans: timedSpans)?.joined()
        == "na ga re te ku",
    "the timed groups concatenate back to the romanization line"
)

// 官方读音与本地读音不同（官方 `nan`、本地会给 `nani`）不影响贴词：这条只认时间。
requireEqual(
    AmllRomanizationWords.timedGroups(
        words: [LyricsWordDto(text: "何", startMs: 998, endMs: 1_184)],
        spans: [AmllRomanizationWords.TimedSpan(text: "nan", startMs: 998, endMs: 1_184)]
    ),
    ["nan"],
    "timed groups do not depend on the local reading"
)

// 标点词在音译侧轨里没有片段 ⇒ 留空组，组数仍等于词数。
let punctWords = timedWords + [LyricsWordDto(text: "？", startMs: 58_947, endMs: 59_087)]
requireEqual(
    AmllRomanizationWords.timedGroups(words: punctWords, spans: timedSpans),
    ["na ga ", "re ", "te ", "ku", ""],
    "a punctuation word keeps its slot with no text"
)

// 片段与词完全对不上 ⇒ nil，调用方退回整行那条路。
require(
    AmllRomanizationWords.timedGroups(
        words: [LyricsWordDto(text: "流", startMs: 0, endMs: 100)],
        spans: [AmllRomanizationWords.TimedSpan(text: "na ga", startMs: 5_000, endMs: 6_000)]
    ) == nil,
    "spans that do not overlap any word return nil"
)

// 没有片段（行内 x-roman 那种）⇒ nil。
require(
    AmllRomanizationWords.timedGroups(words: timedWords, spans: []) == nil,
    "no timed spans returns nil"
)

// 分词字母与官方对不上：退回按空格切词；词数对不上就 nil。
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "ho",
        words: [LyricsWordDto(text: "ほ", startMs: 0, endMs: 100)],
        chunks: [.init(range: NSRange(location: 0, length: 1), romaji: "hi")]
    ),
    ["ho"],
    "a chunk mismatch falls back to one token per word when the counts line up"
)
require(
    AmllRomanizationWords.groups(
        officialLine: "ho ho ho",
        words: [LyricsWordDto(text: "ほ", startMs: 0, endMs: 100)],
        chunks: [.init(range: NSRange(location: 0, length: 1), romaji: "hi")]
    ) == nil,
    "a token count that does not match the word count returns nil"
)

// MARK: - ② 拼写对不上时按音拍数切

require(AmllRomanizationWords.moraCount("ima") == 2, "ima has two mora")
require(AmllRomanizationWords.moraCount("mo") == 1, "mo has one mora")
require(AmllRomanizationWords.moraCount("omoi") == 3, "omoi has three mora")
require(AmllRomanizationWords.moraCount("dasu") == 2, "dasu has two mora")
require(AmllRomanizationWords.moraCount("n") == 1, "a standalone n is one mora")
require(AmllRomanizationWords.moraCount("kitte") == 3, "a geminate consonant adds one mora")
require(AmllRomanizationWords.moraCount("onna") == 3, "the first n of nn is a mora")
require(AmllRomanizationWords.moraCount("gakkou") == 4, "gakkou keeps its long vowel as a mora")

let moraWords = [
    LyricsWordDto(text: "あ", startMs: 0, endMs: 200),
    LyricsWordDto(text: "の", startMs: 200, endMs: 400),
    LyricsWordDto(text: "日", startMs: 400, endMs: 600),
    LyricsWordDto(text: "見", startMs: 600, endMs: 1_000),
]
// 本地读音拼写故意与官方不同（aho / miwata），但音拍数仍然对得上。
let moraChunks: [AmllRomanizationWords.Chunk] = [
    .init(range: NSRange(location: 0, length: 1), romaji: "aho"),
    .init(range: NSRange(location: 1, length: 1), romaji: "hi"),
    .init(range: NSRange(location: 2, length: 1), romaji: "miwata"),
    .init(range: NSRange(location: 3, length: 1), romaji: "shi"),
]
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "a no hi mi wa ta shi",
        words: moraWords,
        chunks: moraChunks
    ),
    ["a no ", "hi ", "mi wa ta ", "shi"],
    "when spellings differ, the official tokens are split by mora counts"
)

// 单 Mora 的 token 数不等于音拍总数时仍然要能切：官方 `akuryō taisan`（4 + 4），
// 本地把「悪霊」读成 `akurei`（4）⇒ 字母对不上，音拍对得上。
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "akuryō taisan",
        words: [
            LyricsWordDto(text: "悪", startMs: 0, endMs: 200),
            LyricsWordDto(text: "霊", startMs: 200, endMs: 400),
            LyricsWordDto(text: "退", startMs: 400, endMs: 600),
            LyricsWordDto(text: "散", startMs: 600, endMs: 800),
        ],
        chunks: [
            .init(range: NSRange(location: 0, length: 2), romaji: "akurei"),
            .init(range: NSRange(location: 2, length: 2), romaji: "taisan"),
        ]
    ),
    ["akuryō ", "", "taisan", ""],
    "a macron line is split by mora even when the local reading differs"
)

// 音拍总和凑不出任何一种连续切分 ⇒ nil（保持静态，不硬猜）。
require(
    AmllRomanizationWords.groups(
        officialLine: "a no hi mi wa ta shi",
        words: moraWords,
        chunks: [
            .init(range: NSRange(location: 0, length: 1), romaji: "aho"),
            .init(range: NSRange(location: 1, length: 1), romaji: "hi"),
        ]
    ) == nil,
    "chunks whose mora cannot consume every token return nil"
)

// MARK: - ②¾ 读音与 token 边界都对不上：整段对齐

// 官方把「宴」读成 `utage`（3 拍）、本地读 `en`（2 拍）⇒ 前两条路都失败；
// 这一条应该按"一词一 token"把官方的每组词原样交出去。
let bestFitWords = (0 ..< 7).map { index in
    LyricsWordDto(text: ["此", "処", "は", "宴", "鋼", "の", "檻"][index],
                  startMs: index * 100, endMs: index * 100 + 100)
}
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "Koko wa utage hagane no ori",
        words: bestFitWords,
        chunks: [
            .init(range: NSRange(location: 0, length: 2), romaji: "koko"),
            .init(range: NSRange(location: 2, length: 1), romaji: "wa"),
            .init(range: NSRange(location: 3, length: 1), romaji: "en"),
            .init(range: NSRange(location: 4, length: 1), romaji: "kou"),
            .init(range: NSRange(location: 5, length: 1), romaji: "no"),
            .init(range: NSRange(location: 6, length: 1), romaji: "ori"),
        ]
    ),
    ["Koko ", "", "wa ", "utage ", "hagane ", "no ", "ori"],
    "a reading-only mismatch still splits the official tokens one per chunk"
)

// 官方一个 token `kanaiyo`、本地两个分词（`kana` + `iyo`）；同一行前面还有一个读音
// 不同的词（`紛` 官方 `magi`、本地 `fun`）⇒ 整行按字母对不上、按 token 又切不出来。
// 这一条应该按音拍把 `kanaiyo` 切回 `kana` + `iyo`，文本仍从官方串里取。
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "magi kanaiyo",
        words: [
            LyricsWordDto(text: "紛", startMs: 0, endMs: 100),
            LyricsWordDto(text: "カ", startMs: 100, endMs: 200),
            LyricsWordDto(text: "ナ", startMs: 200, endMs: 300),
            LyricsWordDto(text: "イ", startMs: 300, endMs: 400),
            LyricsWordDto(text: "ヨ", startMs: 400, endMs: 500),
        ],
        chunks: [
            .init(range: NSRange(location: 0, length: 1), romaji: "fun"),
            .init(range: NSRange(location: 1, length: 2), romaji: "kana"),
            .init(range: NSRange(location: 3, length: 2), romaji: "iyo"),
        ]
    ),
    ["magi ", "kana", "", "iyo", ""],
    "one official token shared by two chunks splits by mora, not mid-syllable"
)

// 同一条路的"切不准就不硬切"：官方 `sanzensekai` 一个 token、本地 `futarin` + `sha`
// 两个分词（读音完全不同）⇒ 音拍比例能凑出一刀，但切出来的两片开头字母和分词自己
// 的读音对不上 ⇒ 整段文本挂第一个词。
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "sanzensekai",
        words: [
            LyricsWordDto(text: "三", startMs: 0, endMs: 100),
            LyricsWordDto(text: "千", startMs: 100, endMs: 200),
            LyricsWordDto(text: "世", startMs: 200, endMs: 300),
            LyricsWordDto(text: "界", startMs: 300, endMs: 400),
        ],
        chunks: [
            .init(range: NSRange(location: 0, length: 1), romaji: "futarin"),
            .init(range: NSRange(location: 1, length: 1), romaji: "sha"),
        ]
    ),
    ["sanzensekai", "", "", ""],
    "pieces that do not start like the chunk put the whole token on the first chunk"
)

// 这一条与其它几条同一道纪律：组文本拼起来必须正好是官方整行。
let bestFitJoined = AmllRomanizationWords.groups(
    officialLine: "Koko wa utage hagane no ori",
    words: bestFitWords,
    chunks: [
        .init(range: NSRange(location: 0, length: 2), romaji: "koko"),
        .init(range: NSRange(location: 2, length: 1), romaji: "wa"),
        .init(range: NSRange(location: 3, length: 1), romaji: "en"),
        .init(range: NSRange(location: 4, length: 1), romaji: "kou"),
        .init(range: NSRange(location: 5, length: 1), romaji: "no"),
        .init(range: NSRange(location: 6, length: 1), romaji: "ori"),
    ]
)?.joined()
require(
    bestFitJoined == "Koko wa utage hagane no ori",
    "the best-fit groups concatenate back to the official line"
)

// MARK: - ②½ 官方写法与本地写法的归一（macron / 拨音 m）

require(AmllRomanizationWords.moraCount("kōshin") == 4, "a macron vowel is two mora")
require(AmllRomanizationWords.moraCount("akuryō") == 4, "akuryō is four mora")
require(AmllRomanizationWords.moraCount("sembon") == 4, "a moraic m counts like n")
require(AmllRomanizationWords.moraCount("senbon") == 4, "senbon is four mora")
require(AmllRomanizationWords.moraCount("remma") == 3, "remma is three mora")
require(AmllRomanizationWords.moraCount("hyakusenremma") == 7, "hyakusenremma is seven mora")
require(AmllRomanizationWords.moraCount("maccha") == 3, "double c stays one geminate")

// AMLL 的官方行写 `hyakusenremma ... shōkō`，本地管线是 `hyakusenrenma ... shoukou`：
// 这是同一份罗马字的两套写法，归一之后仍走"按字母切"（精确，不需要音拍）。
let normalizedWords = (0 ..< 11).map { index in
    LyricsWordDto(text: ["百", "戦", "錬", "磨", "の", "見", "た", "目", "は", "将", "校"][index],
                  startMs: index * 100, endMs: index * 100 + 100)
}
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "hyakusenremma no mitame wa shōkō",
        words: normalizedWords,
        chunks: [
            .init(range: NSRange(location: 0, length: 4), romaji: "hyakusenrenma"),
            .init(range: NSRange(location: 4, length: 1), romaji: "no"),
            .init(range: NSRange(location: 5, length: 3), romaji: "mitame"),
            .init(range: NSRange(location: 8, length: 1), romaji: "wa"),
            .init(range: NSRange(location: 9, length: 2), romaji: "shoukou"),
        ]
    ),
    ["hyakusenremma ", "", "", "", "no ", "mitame ", "", "", "wa ", "shōkō", ""],
    "macron and moraic m normalize before the letter split"
)

// 千本桜 第 1 行（官方行没有 macron）作为整条路的回归：逐字词 + 官方 5 个 token。
let senbonWords = (0 ..< 11).map { index in
    LyricsWordDto(text: ["大", "胆", "不", "敵", "に", "ハ", "イ", "カ", "ラ", "革", "命"][index],
                  startMs: index * 100, endMs: index * 100 + 100)
}
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "daitan futeki ni haikara kakumei",
        words: senbonWords,
        chunks: [
            .init(range: NSRange(location: 0, length: 2), romaji: "daitan"),
            .init(range: NSRange(location: 2, length: 2), romaji: "futeki"),
            .init(range: NSRange(location: 4, length: 1), romaji: "ni"),
            .init(range: NSRange(location: 5, length: 4), romaji: "haikara"),
            .init(range: NSRange(location: 9, length: 2), romaji: "kakumei"),
        ]
    ),
    ["daitan ", "", "futeki ", "", "ni ", "haikara ", "", "", "", "kakumei", ""],
    "a per-character line puts each chunk on its first character"
)

// MARK: - ③ 没有日文分词：按空格切词

let englishWords = [
    LyricsWordDto(text: "Hello", startMs: 0, endMs: 500),
    LyricsWordDto(text: " world", startMs: 500, endMs: 900),
]
requireEqual(
    AmllRomanizationWords.groups(
        officialLine: "Hello world",
        words: englishWords,
        chunks: []
    ),
    ["Hello ", "world"],
    "without chunks, one whitespace token per word is used"
)

// MARK: - ③ 边界

require(
    AmllRomanizationWords.groups(officialLine: "", words: englishWords, chunks: []) == nil,
    "an empty official line produces no groups"
)
require(
    AmllRomanizationWords.groups(
        officialLine: "Hello world",
        words: [LyricsWordDto(text: "Hello", startMs: 0, endMs: 500)],
        chunks: []
    ) == nil,
    "a token count larger than the word count returns nil"
)

if failures == 0 {
    print("AmllRomanizationWords: all assertions passed")
} else {
    print("AmllRomanizationWords: \(failures) failure(s)")
    exit(1)
}
