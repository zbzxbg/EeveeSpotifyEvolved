import Foundation

/// 取词时的**候选匹配**判据（标题 / 歌手 / 时长）。
///
/// 为什么单独一个文件：QQ 音乐、酷狗、LRC.RED、Unison 都是"按名字搜、自己在结果里挑一条"。
/// 挑错的代价是把**别人的词**配到这首歌上（翻唱、同曲异名、Live 版），而且用户很难察觉。
/// 判据必须只有一份 —— 否则四个源会各飘一套，同一首歌在四个源里配到四个不同的录音。
///
/// 本文件**只依赖 Foundation**，所以能进 `Tests/` 单独编译。
enum LyricsMatch {

    /// 归一化：小写 + 去掉空白 / 标点 / 符号。
    ///
    /// 为什么去标点：`Don't Stop Me Now` / `Dont Stop Me Now` / `Don’t Stop Me Now`
    /// （直引号 vs 弯引号）在中日韩与西文曲库里都是同一个名字，但字符串不相等。
    /// CJK 的全角标点（`、` `！` ``）也在 `punctuationCharacters` 里，一并去掉。
    static func key(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        var dropped = CharacterSet.whitespacesAndNewlines
        dropped.formUnion(.punctuationCharacters)
        // ⚠️ 是 `.symbols`，不是 `.symbolCharacters` —— 后者不存在（编译现场）。
        dropped.formUnion(.symbols)
        return text.lowercased()
            .components(separatedBy: dropped)
            .joined()
    }

    /// 标题的**主名**：去掉成对的括号段（`(Live)`、`（人狂热症）`、`[Explicit]`、`【…】`）。
    ///
    /// 曲库给同一个录音的写法差别极大：QQ 会用「人マニア (人狂热症) (Explicit)」，酷狗的 KRC
    /// 条目同样带后缀。只比 `key` 的话这些条目全部对不上，链路上就表现为「搜到了、但没一条算命中」。
    ///
    /// 括号段是**成对**的：嵌套的括号会整体跳过（`(a (b))` 只留空），落单的右括号按普通字符处理。
    static func baseTitle(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }
        var depth = 0
        var out = ""
        for character in text {
            switch character {
            case "(", "（", "[", "【", "〔", "｛", "{":
                depth += 1
            case ")", "）", "]", "】", "〕", "｝", "}":
                if depth > 0 { depth -= 1 }
            default:
                if depth == 0 { out.append(character) }
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 候选标题与目标标题是否指**同一首**。
    ///
    /// 判据：`key` 相等，或去掉括号段之后相等。两条**都不含"包含"**：
    /// `晴天` 与 `晴天 (Live)` 靠括号剥掉之后相等（时长闸门再挡一次），
    /// 而 `ユリイカ` 与 `ユリイカ (English ver.)` 也走同一条 —— 这类翻唱/改版主要靠时长区分。
    static func titlesMatch(_ candidate: String?, _ wanted: String?) -> Bool {
        let candidateKey = key(candidate)
        let wantedKey = key(wanted)
        guard !candidateKey.isEmpty, !wantedKey.isEmpty else { return false }
        if candidateKey == wantedKey { return true }
        let candidateBase = key(baseTitle(candidate))
        let wantedBase = key(baseTitle(wanted))
        return !candidateBase.isEmpty && candidateBase == wantedBase
    }

    /// 候选标题是否命中**任意一个**目标标题（曲目名 / 本地化名 / 用户榜单上的写法）。
    static func titlesMatch(_ candidate: String?, anyOf wanted: [String]) -> Bool {
        wanted.contains { titlesMatch(candidate, $0) }
    }

    /// 标题里的**版本描述词**：括号段与 `- …` 尾巴，按"会不会改变唱的是什么"筛过。
    ///
    /// 为什么需要它：`baseTitle` 把括号段整个丢掉 ⇒ `Song (Instrumental)` 与 `Song`
    /// 归一化成同一个名字。而这两条的词**根本不同**（一条压根没有词）——只比主名就等于
    /// 允许"拿人声版的词去回答纯音乐版"。同理 `(Live)`、`(Karaoke)`、`(sped up)`。
    ///
    /// 与"整段相等"的做法不同：这里只认**会换掉这个录音**的那批词
    /// （`performanceWords`）。`(from "Some Movie")`、`(Deluxe Edition)`、
    /// `(2020 Remaster)` 这类**只描述发行**的段落在两条上各写各的是常态，
    /// 拿它们做否决只会让带副标题的歌一条词都取不到。
    static func performanceTokens(_ title: String?) -> Set<String> {
        guard let title, !title.isEmpty else { return [] }
        var tokens = Set<String>()
        for segment in versionSegments(title) {
            let segmentWords = words(segment)
            guard let first = segmentWords.first else { continue }
            // 合作者署名不是版本差异：那一栏由 `sameArtist` / 标题主名各自管。
            if ["feat", "featuring", "ft"].contains(first) { continue }
            tokens.formUnion(segmentWords.filter(performanceWords.contains))
        }
        return tokens
    }

    /// 查询与候选的时长是否相容。任一侧不知道时长就不否决。
    static func durationsCompatible(querySeconds: Int?, candidateSeconds: Double?) -> Bool {
        guard let querySeconds, let candidateSeconds else { return true }
        return abs(Double(querySeconds) - candidateSeconds) <= 10
    }

    /// 候选标题与目标标题是否指**同一个录音** —— 主名相同，且版本描述词一致。
    ///
    /// 这是"要不要采用这条候选"的判据；`titlesMatch` 只比括号段，这一条比的是
    /// **录音身份**，所以它还认 `- …` 尾巴（`Song - Remastered 2011` 与 `Song`
    /// 是同一个录音）。两者分开是因为 `titlesMatch` 还有四个源在用，
    /// 动它等于同时改那四个源的命中率。
    static func sameRecording(_ candidate: String?, _ wanted: String?) -> Bool {
        let candidateBase = recordingBase(candidate)
        let wantedBase = recordingBase(wanted)

        guard !candidateBase.isEmpty, candidateBase == wantedBase else { return false }

        return performanceTokens(candidate) == performanceTokens(wanted)
    }

    /// 录音身份的主名：`baseTitle` 剥掉括号段之后，再把 `- …` 尾巴里**不是描述词**的
    /// 部分算进来。
    ///
    /// 尾巴为什么不能整段丢掉：`Song - Part 1` 与 `Song - Part 2` 是两首，
    /// 丢掉尾巴两者都归一成 `song`。反过来，`Song - Remastered 2011` 与 `Song`
    /// 是同一份词 —— 纯包装词（见 `packagingWords`）与纯数字不进主名，
    /// 否则带重制后缀的那条永远配不上。
    private static func recordingBase(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "" }

        var head = text
        var tail = ""
        if let range = head.range(of: " - ") {
            tail = String(head[range.upperBound...])
            head = String(head[head.startIndex..<range.lowerBound])
        }

        var parts = [key(baseTitle(head))]

        let tailWords = words(tail)
        // 纯包装词（重制 / 审核版 / 声道）不进主名：带这些后缀的条目与不带的是同一份词。
        let kept = tailWords.filter { !performanceWords.contains($0) && !packagingWords.contains($0) }
        // 数字只有在**旁边还有实词**时才算数：`Song - Part 1` / `- Part 2` 是两首，
        // 而 `Song - Remastered 2011` 里的 `2011` 只是年份（上面的过滤已经清掉了实词）。
        let substantive = kept.contains(where: { !$0.allSatisfy { $0.isNumber } })
            ? kept
            : kept.filter { !$0.allSatisfy { $0.isNumber } }

        if !substantive.isEmpty {
            parts.append(substantive.joined())
        }

        return parts.filter { !$0.isEmpty }.joined()
    }

    /// 会**换掉这个录音**的描述词：纯音乐 / 伴奏 / 现场 / 弹唱 / 翻唱 / 变速 …
    ///
    /// 只收单词（多词短语拆成词后逐个判断，`sped up` 靠 `sped`、`slowed + reverb`
    /// 靠 `slowed` 命中）。CJK 的那几个是整段一个词，原样列。
    private static let performanceWords: Set<String> = [
        "instrumental", "inst", "karaoke", "offvocal", "backing",
        "live", "acoustic", "unplugged", "demo", "remix", "remixed", "cover",
        "nightcore", "sped", "slowed", "reverb", "8d", "orchestral", "piano",
        "acappella", "vocal", "vocals", "duet", "reprise",
        "纯音乐", "伴奏", "カラオケ", "ライブ", "インスト"
    ]

    /// 只描述**发行**的词：重制、审核版、声道、厂牌。带这些后缀的条目与不带的是同一份词。
    private static let packagingWords: Set<String> = [
        "remaster", "remastered", "remastering", "remasters",
        "explicit", "clean", "dirty", "mono", "stereo",
        "deluxe", "edition", "version", "anniversary", "expanded"
    ]

    /// 一段文字拆成词：小写 + 去掉标点/符号后按空白与标点切。
    ///
    /// 与 `key` 的区别：那个把词直接粘起来（用来判"是不是同一个名字"），
    /// 这个**保留词边界**（用来判"这一段里有哪些词"）。
    private static func words(_ text: String) -> [String] {
        var dropped = CharacterSet.whitespacesAndNewlines
        dropped.formUnion(.punctuationCharacters)
        dropped.formUnion(.symbols)
        return text.lowercased()
            .components(separatedBy: dropped)
            .filter { !$0.isEmpty }
    }

    /// 括号段与 `- …` 尾巴的原文（成对括号，嵌套整体跳过，落单的右括号当普通字符）。
    ///
    /// 与 `baseTitle` 是同一套扫描，取的是**被丢掉的那部分**。
    private static func versionSegments(_ text: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var depth = 0
        for character in text {
            switch character {
            case "(", "（", "[", "【", "〔", "｛", "{":
                depth += 1
                if depth == 1 { current = "" } else { current.append(character) }
            case ")", "）", "]", "】", "〕", "｝", "}":
                if depth > 0 {
                    depth -= 1
                    if depth == 0 {
                        segments.append(current)
                        current = ""
                    } else {
                        current.append(character)
                    }
                }
            default:
                if depth > 0 { current.append(character) }
            }
        }
        // 与 `baseTitle` 不同：`baseTitle` 不认 `- …` 尾巴，`strippedTrackTitle` 认。
        // 描述词两边都要看，所以这里也取。
        if let range = text.range(of: " - ") {
            segments.append(String(text[range.upperBound...]))
        }
        return segments
    }

    /// 两个时长的差值（毫秒）。任一未知 ⇒ nil（调用方按"不参与排序"处理）。
    static func lengthGap(_ candidateMs: Int?, _ trackMs: Int?) -> Int? {
        guard let candidateMs, candidateMs > 0, let trackMs, trackMs > 0 else { return nil }
        return abs(candidateMs - trackMs)
    }

    /// 主艺人：`A feat. B` / `A ft. B` / `A & B` 都取 `A`。
    ///
    /// 曲库那边的歌手字段常常把合作者全塞进来（`米津玄師 feat. 菅田将暉`），
    /// 而我们要匹配的是**主艺人** —— 用整串去比会把大部分合作曲都判成"不是同一首"。
    static func leadArtist(_ artist: String?) -> String {
        guard let artist else { return "" }
        for marker in [" feat", " ft.", " ft ", " featuring", " & "] {
            if let range = artist.range(of: marker, options: .caseInsensitive) {
                let head = String(artist[artist.startIndex..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty { return head }
            }
        }
        return artist
    }

    /// 名单里的署名与我们的艺人是否指同一个人。
    ///
    /// 判据是**互相包含**（去掉标点后），不是相等：曲库会写 `周杰伦`、`Jay Chou`、
    /// `Jay Chou (周杰倫)`，我们手上可能只有其中一个。
    static func sameArtist(_ credited: String?, _ artist: String?) -> Bool {
        let name = key(credited)
        let lead = key(leadArtist(artist))
        guard !name.isEmpty, !lead.isEmpty else { return false }
        return name.contains(lead) || lead.contains(name)
    }

    /// 时长是否在容差内。
    ///
    /// ⚠️ **任一方没有时长就视为通过**：本地文件、某些源的搜索响应不带时长，
    /// 因为"缺数据"就把整条候选否掉，会让这些场景一条都匹配不上。
    static func lengthMatches(_ candidateMs: Int?, _ trackMs: Int?, slackMs: Int) -> Bool {
        guard let candidateMs, candidateMs > 0, let trackMs, trackMs > 0 else { return true }
        return abs(candidateMs - trackMs) <= slackMs
    }
}
