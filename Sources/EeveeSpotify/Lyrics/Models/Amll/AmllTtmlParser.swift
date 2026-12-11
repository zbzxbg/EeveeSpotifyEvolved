import Foundation

// MARK: - AMLL 歌词解析
//
// 把 TTML 正文解析成与项目既有模型对齐的中间结构（LyricsDto / LyricsLineDto / LyricsWordDto）。
//
// ── 转换规则
// <p begin/end itunes:key> → LyricsLineDto（offsetMs = p.begin，行级时间以此为准）
// <p> 内有序的计时 <span> → LyricsWordDto（startMs/endMs）
// <p> 内 span 之间的空白文本节点 → 并入前一个词的 text（承载英文词间空格）
// <p> 内其它正文 → 完整保留；计时词无法覆盖正文时整行退回行级
// ttm:role="x-translation" → 抽走，成为 LyricsTranslationDto.lines[行索引]
// ttm:role="x-roman" → 抽走，成为行级官方罗马音
// ttm:role="x-bg" → 抽成**独立的背景人声子树**（见下）
// iTunesMetadata 的 <text for="L1"> → 侧挂翻译/音译，按 itunes:key 关联
// 音译侧轨里每个 span 的 begin/end → 罗马音那一行的逐词组（不丢，见 AmllTtmlLine.romanizationSyllables）
// body dur / 末行 end → 交给 repository 做身份复核
//
// ── x-bg（背景人声）的处理
// 背景人声在 TTML 里是嵌在同一个 <p> 内的独立计时子树，和主词时间重叠（对唱/和声）。
// 解析层把它单独取出来（`AmllTtmlBackgroundVocal`：文本、音节、是否有自己的翻译、
// 出现在主词之前还是之后），**不**并进主行文本 —— 合并会把"同时演唱"退化成
// "先唱完主歌再唱副唱"，而且主行的 `content == words 拼接` 不变量也会被打破。
// 渲染层（`SynchronizedLyricText`）把它画成主行上方/下方的一小行，时间轴独立。
// 同一 <p> 里的 x-translation 只取 <p> 直接子级的那个（背景人声内部的翻译优先级更低）。

struct AmllTtmlSyllable {
    var text: String
    var startMs: Int
    var endMs: Int
}

struct AmllTtmlBackgroundVocal {
    var text: String
    var syllables: [AmllTtmlSyllable]
    var translation: String?
    /// true = 背景人声出现在主词之前（用于决定拼到行首还是行尾）。
    var isBeforePrimary: Bool
}

/// TTML 里的歌手声明（`<ttm:agent xml:id="v1" type="person"><ttm:name>…`）。
///
/// 行上的 `ttm:agent="v1"` 只是**引用**，名字与"个人 / 合唱"在 `<head>` 里那张表里 ——
/// 所以只读行属性的话，`AmllTtmlLine.agent` 永远只有一串 id（v1 / v2），
/// 不知道是谁、也不知道谁跟谁对唱。
struct AmllTtmlAgent {
    var identifier: String
    var displayName: String
    var isGroup: Bool
    /// 这一位歌手唱的行要不要排到另一端（对唱左右分边）。
    ///
    /// 规则与 Apple Music 一致：**恰好两位个人歌手、且文件里没有合唱 agent** 时，
    /// 第二位（按声明顺序）排到另一端；其余情况（三位以上、或有合唱 agent）一律不翻 ——
    /// 只有两边时"左右"才有意义，三个人的歌把后两位都推右边只会让每行都在乱跳。
    var isFlipped: Bool
}

struct AmllTtmlLine {
    var key: String?
    /// 行级时间（毫秒），来自 <p begin>。
    var offsetMs: Int
    var endMs: Int?
    /// 主词（含空白词），排除 x-translation / x-roman / x-bg。
    var syllables: [AmllTtmlSyllable]
    /// 独立提取的完整主词正文，是计时词覆盖校验与行级降级的基准。
    var plainText: String
    var translation: String?
    var translationLanguage: String?
    /// 官方行级罗马音/音译。
    var romanization: String?
    /// 官方罗马音**逐片**（侧轨 `<text for="L1"><span begin end>`），与主词时间同源。
    ///
    /// 侧轨的每个 span 自带 begin/end，时间与主词的 span 一一对应；用它贴逐词组是
    /// 精确映射，不需要再拿本地读音去猜（见 `AmllRomanizationWords.timedGroups`）。
    /// 行内 `x-roman`（整行一条、没有时间）时为空。
    var romanizationSyllables: [AmllTtmlSyllable] = []
    var backgroundVocal: AmllTtmlBackgroundVocal?
    var agent: String?

    /// 完整主词正文（已 trim），不能由可能不完整的计时词反推。
    var primaryText: String {
        plainText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AmllTtmlResult {
    var lines: [AmllTtmlLine]
    /// <tt xml:lang>
    var language: String?
    /// <body dur>（毫秒）。注意这是「最后一个歌词时间戳」，不等于音频时长。
    var declaredDurationMs: Int?
    /// 所有行的最大 end（毫秒），用于身份复核。
    var lastLineEndMs: Int?
    var title: String?
    var artists: String?
    var album: String?
    /// <amll:meta key="spotifyId"> 全部取值，用于校验「这个文件确实登记了本曲的 Spotify ID」。
    var spotifyIds: [String]
    var ncmMusicIds: [String]
    var authorLogin: String?
    /// `<ttm:agent>` 声明表：id → 名字 / 个人还是合唱 / 是否排到另一端。
    ///
    /// 空表 ⇒ 这份 TTML 没有歌手声明，行上的 agent id 认不出来，对唱布置整首不做。
    var agents: [String: AmllTtmlAgent] = [:]

    /// 是否含官方罗马音/音译。
    var hasRomanization: Bool {
        lines.contains { !($0.romanization ?? "").isEmpty }
    }
}

enum AmllTtmlParser {

    /// 解析 TTML 正文。输入为空、XML 非法、或没有任何有效歌词行时抛错。
    ///
    /// - Parameter translationLanguage: 用户想看的译文语言（`zh` / `en` / `ja`…，空 = 自动）。
    ///   TTML 允许同一行挂**多种语言**的翻译（`<translation xml:lang="zh-Hans">` +
    ///   `<translation xml:lang="en">`，或同一 `<p>` 里多个 `x-translation` span），
    ///   以前这里**写死**按「简中 → 其他中文 → 英文 → 其他」挑一个，其余语言直接丢掉。
    ///   现在指定语言时先在候选里找它；**找不到就退回原来那套优先级** ——
    ///   文件里没有这门语言时，显示"别的语言"比显示空白好（与 Musixmatch 那条
    ///   "服务端要不到就退默认"的口径一致）。
    static func parse(_ source: String, translationLanguage: String? = nil) throws -> AmllTtmlResult {
        guard !source.isEmpty else { throw LyricsError.decodingError }
        guard let root = AmllTtmlDocument.parse(source) else {
            writeDebugLog("[AMLL] XMLParser failed — malformed TTML")
            throw LyricsError.decodingError
        }

        let preferredTranslationLanguage = normalizedLanguagePreference(translationLanguage)
        let metadata = parseMetadata(in: root)
        let agents = parseAgents(in: root)
        let sidecarTranslations = parseSidecar(named: "translation", in: root)
        let sidecarTransliterations = parseSidecar(named: "transliteration", in: root)

        let paragraphNodes = root.descendants { $0.localName == "p" }
        guard !paragraphNodes.isEmpty else {
            writeDebugLog("[AMLL] no <p> element in TTML")
            throw LyricsError.noSuchSong
        }

        var parsed: [AmllTtmlLine] = []
        var skippedTrackParagraphs = 0
        for node in paragraphNodes {
            // （Q6 清点第 ③ 条）：**整轨的译文/罗马音不能当主歌词**。
            //
            // TTML 允许把译文放在**另一个 `<div>`** 里，那时每一个 `<p>` 自己就带
            // `ttm:role="x-translation"` / `"x-roman"`；而这里原本把文档里**所有** `<p>`
            // 摊平、按时间排序后当主歌词 ⇒ 那种文档会被**重复一遍**（原文轨 + 译文轨交替出现）。
            // 译文/罗马音的收集本来就走 `parseLine` 里的 role 扫描与 `<iTunesMetadata>` 旁挂，
            // 不依赖这一条 —— 所以这里跳过它们不会丢译文。
            if node.hasRole("x-translation") || node.hasRole("x-roman") {
                skippedTrackParagraphs += 1
                continue
            }
            guard let line = parseLine(
                node,
                translations: sidecarTranslations,
                transliterations: sidecarTransliterations,
                translationLanguage: preferredTranslationLanguage
            ) else { continue }
            // 纯副唱行也要保留，与 mapper 的保留规则一致。
            guard !line.primaryText.isEmpty || line.backgroundVocal != nil else { continue }
            if !line.primaryText.isEmpty,
               LyricsMarkerFilter.isNonLyricLine(line.primaryText) { continue }
            parsed.append(line)
        }
        if skippedTrackParagraphs > 0 {
            writeDebugLog(
                "[AMLL] skipped \(skippedTrackParagraphs) <p> node(s) from a translation/romanization track"
            )
        }

        guard !parsed.isEmpty else {
            writeDebugLog("[AMLL] TTML parsed but no usable lyric line (paragraphs=\(paragraphNodes.count))")
            throw LyricsError.noSuchSong
        }

        let sorted = parsed.sorted { $0.offsetMs < $1.offsetMs }
        let lastEnd = sorted.compactMap { $0.endMs }.max()

        return AmllTtmlResult(
            lines: sorted,
            language: root.attribute("lang"),
            declaredDurationMs: root.descendants { $0.localName == "body" }
                .first
                .flatMap { parseTimeMs($0.attribute("dur")) },
            lastLineEndMs: lastEnd,
            title: metadata.title,
            artists: metadata.artists,
            album: metadata.album,
            spotifyIds: metadata.spotifyIds,
            ncmMusicIds: metadata.ncmMusicIds,
            authorLogin: metadata.authorLogin,
            agents: agents
        )
    }

    // MARK: - 歌手声明（ttm:agent）

    /// 解析 `<ttm:agent>` 声明表，并按**声明顺序**决定谁排到另一端。
    ///
    /// 读的是 `<ttm:agent xml:id="v1" type="person"><ttm:name type="full">…</ttm:name>`；
    /// `type="group"` 是合唱（「合唱」「两人」这类），不参与左右分边。
    ///
    /// 判定"对唱"的门槛故意收紧到**恰好两位个人歌手、且没有合唱 agent**：
    /// 三位以上歌手的歌里，Apple Music 也不会把第二、第三位都推右边 —— 那是合唱/群唱，
    /// 每行乱跳比不翻更糟。没有 `type` 的声明按个人处理（AMLL 社区文件常省略）。
    private static func parseAgents(in root: AmllTtmlNode) -> [String: AmllTtmlAgent] {
        var declarations: [(identifier: String, name: String?, isGroup: Bool)] = []

        for node in root.descendants(where: { $0.localName == "agent" }) {
            let identifier = (node.attribute("id") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty,
                  !declarations.contains(where: { $0.identifier == identifier }) else { continue }

            let rawType = node.attribute("type")?.lowercased() ?? ""
            let name = node.descendants(where: { $0.localName == "name" })
                .first?
                .text()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            declarations.append((
                identifier: identifier,
                name: (name?.isEmpty ?? true) ? nil : name,
                isGroup: rawType == "group"
            ))
        }

        guard !declarations.isEmpty else { return [:] }

        let persons = declarations.filter { !$0.isGroup }
        let isDuet = persons.count == 2 && !declarations.contains(where: { $0.isGroup })
        let flippedIdentifier = isDuet ? persons[1].identifier : nil

        var result: [String: AmllTtmlAgent] = [:]
        for declaration in declarations {
            result[declaration.identifier] = AmllTtmlAgent(
                identifier: declaration.identifier,
                displayName: declaration.name ?? declaration.identifier,
                isGroup: declaration.isGroup,
                isFlipped: declaration.identifier == flippedIdentifier
            )
        }

        writeDebugLog(
            "[AMLL] agent declarations: \(declarations.count) "
                + "(person \(persons.count), group \(declarations.count - persons.count)) — "
                + (flippedIdentifier == nil ? "single-sided layout" : "duet layout, second voice on the other side")
        )
        return result
    }

    // MARK: - 元数据

    private struct Metadata {
        var title: String?
        var artists: String?
        var album: String?
        var spotifyIds: [String] = []
        var ncmMusicIds: [String] = []
        var authorLogin: String?
    }

    private static func parseMetadata(in root: AmllTtmlNode) -> Metadata {
        var metadata = Metadata()
        var artistValues: [String] = []

        for node in root.descendants(where: { $0.localName == "meta" }) {
            guard let key = node.attribute("key"),
                  let value = node.attribute("value")?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { continue }

            switch key {
            case "musicName": metadata.title = metadata.title ?? value
            case "artists": artistValues.append(value)
            case "album": metadata.album = metadata.album ?? value
            case "spotifyId": metadata.spotifyIds.append(value)
            case "ncmMusicId": metadata.ncmMusicIds.append(value)
            case "ttmlAuthorGithubLogin": metadata.authorLogin = metadata.authorLogin ?? value
            default: break
            }
        }

        metadata.artists = artistValues.isEmpty ? nil : artistValues.joined(separator: ", ")
        return metadata
    }

    /// `<text for="L1">` 里的一条侧轨：整行文本 + 它的逐片计时。
    ///
    /// 计时片只在**罗马字**侧轨上有意义（翻译侧轨用不到）；`syllables` 为空时
    /// 调用方退回整行文本那条路。
    struct SidecarTrack {
        var language: String?
        var text: String
        var syllables: [AmllTtmlSyllable]
    }

    /// 解析 <iTunesMetadata> 下的侧挂翻译/音译：`<text for="L1">…</text>`。
    /// 同一 key 可能有多语言，全部收下，取值时按语言优先级挑。
    ///
    /// （Apple Music 官方 TTML 那条线）：苹果的写法有**两种**——
    /// ① `<translation xml:lang="zh-Hans"><text for="L1">你好</text></translation>`
    /// （AMLL 与大多数文件用的是这种，`for` 在 `<text>` 上）；
    /// ② `<translation xml:lang="zh-Hans" for="L1">你好</translation>`
    /// （`for` 在**容器自己**身上，没有 `<text>` 子节点）。
    /// 只认 ① 的话，② 那种文件里译文会整首丢失（"官方 TTML 有译文却看不到"）。
    /// 现在：一个容器里**没收到任何 `<text for>`** 时，才退回读容器自己的 `for` + 正文。
    private static func parseSidecar(
        named containerName: String,
        in root: AmllTtmlNode
    ) -> [String: [SidecarTrack]] {
        var result: [String: [SidecarTrack]] = [:]

        for container in root.descendants(where: { $0.localName == containerName }) {
            let inheritedLanguage = container.attribute("lang")
            var collectedFromTextNodes = false

            for textNode in container.descendants(where: { $0.localName == "text" }) {
                guard let key = textNode.attribute("for") else { continue }
                let syllables = parseTimedSpans(in: textNode)
                let raw = textNode.text(
                    excludingRoles: ["x-bg"],
                    ignoringFormattingWhitespace: !syllables.isEmpty
                )
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                result[key, default: []].append(
                    SidecarTrack(
                        language: textNode.attribute("lang") ?? inheritedLanguage,
                        text: text,
                        syllables: syllables
                    )
                )
                collectedFromTextNodes = true
            }

            // ② `for` 在容器上、正文直接是子文本节点。
            guard !collectedFromTextNodes, let key = container.attribute("for") else { continue }
            let raw = container.text(excludingRoles: ["x-bg"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            result[key, default: []].append(
                SidecarTrack(language: inheritedLanguage, text: raw, syllables: [])
            )
        }

        return result
    }

    // MARK: - 单行解析

    private static func parseLine(
        _ node: AmllTtmlNode,
        translations: [String: [SidecarTrack]],
        transliterations: [String: [SidecarTrack]],
        translationLanguage: String?
    ) -> AmllTtmlLine? {
        var syllables = parseTimedSpans(in: node)
        let backgroundVocal = parseBackgroundVocal(in: node, translationLanguage: translationLanguage)

        let paragraphBegin = parseTimeMs(node.attribute("begin"))
        let paragraphEnd = parseTimeMs(node.attribute("end"))
        // 显式给出的非法行时间不能伪装成“缺失”并从词级时间兜底。
        if node.attribute("begin") != nil, paragraphBegin == nil {
            writeDebugLog("[AMLL] dropped line with unparsable begin")
            return nil
        }
        if node.attribute("end") != nil, paragraphEnd == nil {
            writeDebugLog("[AMLL] dropped line with unparsable end")
            return nil
        }

        // 行级时间：`<p begin>` 优先；缺失时取主词最早 begin，纯副唱行取副唱时间。
        //
        // （Apple Music 官方 TTML 那条线）：Apple 的 `syllable-lyrics` 里
        // `<p>` **有时不带 begin/end**，时间只挂在 span 上（`dropcreations/Manzana...`
        // 的转换器就是被迫从首个/末个 span 反推行时间的）。以前的硬判据是
        // `guard let startMs = parseTimeMs(node.attribute("begin"))` ⇒ 那种文件会被
        // **整首丢光**（"没有 <p> 能解析" → noSuchSong），表现为"实验打开了却永远没词"。
        let startMs = paragraphBegin ?? syllables.map(\.startMs).min()
            ?? backgroundVocal?.syllables.map(\.startMs).min()
        guard let startMs else { return nil }

        // ⚠️ `end` 的回退**只在 `<p>` 完全没有行级时间时**才做：带 `<p begin>` 的文件
        // （AMLL 与绝大多数老文件）行为保持**逐字不变** —— 它们本来就没有 end 的那些行
        // 仍然没有 end，不会因为这次改动突然多出一个"行尾"。
        let endMs = paragraphEnd
            ?? (paragraphBegin == nil
                ? (syllables.map(\.endMs).max() ?? backgroundVocal?.syllables.map(\.endMs).max())
                : nil)

        if let endMs, endMs < startMs {
            writeDebugLog("[AMLL] dropped line with end < begin (\(startMs)ms > \(endMs)ms)")
            return nil
        }

        let plainText = node.text(
            excludingRoles: ["x-translation", "x-roman", "x-bg"],
            ignoringFormattingWhitespace: !syllables.isEmpty
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        // 用独立提取的完整正文校验计时覆盖；缺字时保留整行，退回行级。
        if !syllables.isEmpty,
           syllables.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) != plainText {
            writeDebugLog("[AMLL] incomplete timed text — keeping full text with line-level timing")
            syllables.removeAll()
        }

        let key = node.attribute("key")

        // 行内翻译优先于侧挂；行内的只认 <p> 直接子级，避免误取背景人声内部的翻译。
        // 两者都按用户指定的语言挑（没指定时是原来那套优先级）。
        let inlineTranslation = preferredAuxiliary(
            role: "x-translation",
            in: node,
            includeNested: false,
            translationLanguage: translationLanguage
        )
        let sidecarTranslation = key.flatMap {
            preferredSidecar(in: translations[$0] ?? [], preferring: translationLanguage)
        }

        // 罗马音/音译**不**跟着语言偏好走：那是读音，不是译文，多语言的情况也不存在。
        let inlineRomanization = preferredAuxiliary(
            role: "x-roman",
            in: node,
            includeNested: false
        )
        let sidecarRomanization = key.flatMap {
            preferredSidecar(in: transliterations[$0] ?? [])
        }

        let translationLanguage = inlineTranslation?.language ?? sidecarTranslation?.language

        return AmllTtmlLine(
            key: key,
            offsetMs: startMs,
            endMs: endMs,
            syllables: syllables,
            plainText: plainText,
            translation: normalized(inlineTranslation?.text ?? sidecarTranslation?.text),
            translationLanguage: translationLanguage,
            romanization: normalized(inlineRomanization?.text ?? sidecarRomanization?.text),
            romanizationSyllables: inlineRomanization == nil
                ? (sidecarRomanization?.syllables ?? [])
                : [],
            backgroundVocal: backgroundVocal,
            agent: node.attribute("agent")
        )
    }

    /// 收集 <p> 内有序的计时词，并把 span 之间的纯空白文本节点并入前一个词。
    ///
    /// 空白并入是必须的：TTML 里 `</span> <span>` 之间的空格是真实文本节点，
    /// 英文歌词靠它承载词间空格。剔掉它会导致行文本被拼成 "Yousaid"。
    private static func parseTimedSpans(in parent: AmllTtmlNode) -> [AmllTtmlSyllable] {
        var result: [AmllTtmlSyllable] = []
        let contents = parent.contents

        for index in contents.indices {
            guard case .child(let span) = contents[index], span.localName == "span" else { continue }
            // 角色与注音过滤必须先于 ruby 特判，辅助轨不能混入主词。
            guard !span.hasRole("x-translation"), !span.hasRole("x-roman"), !span.hasRole("x-bg"),
                  !AmllTtmlNode.rubyAnnotationStyles.contains(span.rubyStyle ?? "") else { continue }

            // 无计时包装节点：递归收集计时叶子，保留包装节点之后的词间空格。
            if span.rubyStyle != "container",
               span.attribute("begin") == nil, span.attribute("end") == nil {
                var nested = parseTimedSpans(in: span)
                if !nested.isEmpty {
                    nested[nested.count - 1].text += trailingSeparator(after: index, in: contents)
                }
                result.append(contentsOf: nested)
                continue
            }

            // **ruby 注音容器**（`tts:ruby="container"`）单独处理 ——
            // 它的正文（base）与注音都不带 begin/end，时间只挂在 `tts:ruby="text"` 上。
            // 见 `rubySyllable(in:)` 与 `AmllTtmlNode.rubyAnnotationStyles`。
            if span.rubyStyle == "container" {
                guard var syllable = rubySyllable(in: span) else { continue }
                syllable.text += trailingSeparator(after: index, in: contents)
                guard !syllable.text.isEmpty else { continue }
                result.append(syllable)
                continue
            }

            guard let startMs = parseTimeMs(span.attribute("begin")),
                  let endMs = parseTimeMs(span.attribute("end")),
                  endMs >= startMs else { continue }

            var text = span.text(
                excludingRoles: ["x-translation", "x-roman", "x-bg"],
                ignoringFormattingWhitespace: true
            )

            // 紧随其后的纯空白文本节点 → 并入本词（换行不算词间空格）。
            text += trailingSeparator(after: index, in: contents)

            guard !text.isEmpty else { continue }
            result.append(AmllTtmlSyllable(text: text, startMs: startMs, endMs: endMs))
        }

        return result
    }

    /// `index` 之后那个**纯空白文本节点**（换行不算词间空格，见 `parseTimedSpans`）。
    private static func trailingSeparator(
        after index: Int,
        in contents: [AmllTtmlNode.Content]
    ) -> String {
        guard index + 1 < contents.count,
              case .text(let separator) = contents[index + 1],
              !separator.contains("\n"),
              separator.allSatisfy(\.isWhitespace) else { return "" }
        return separator
    }

    /// 一个 ruby 容器（`tts:ruby="container"`）→ **一个词条**：正文取 base、时间取注音的并集。
    ///
    /// AMLL 的 ruby 是 `tts:ruby` 属性（不是 HTML 的 `<ruby>/<rt>`），官方文档
    /// <https://amll.dev/guides/lyric/ttml> 的「Ruby 注音」一节：
    /// ```
    /// <span tts:ruby="container">
    ///   <span tts:ruby="base">所</span>
    ///   <span tts:ruby="textContainer">
    ///     <span tts:ruby="text" begin="00:27.690" end="00:27.820">しょ</span>
    ///   </span>
    /// </span>
    /// ```
    /// ⚠️ 不特判的话：容器自己没有 begin/end ⇒ 整段被跳过（**正文丢了**），而有时间戳的
    /// `tts:ruby="text"` 注音又不在 `<p>` 的直接子级里、不会被当词条 —— 但 `plainText`
    /// 会把注音一起拼进来 ⇒ 所しょ詮せん这种正文混读音。
    private static func rubySyllable(in container: AmllTtmlNode) -> AmllTtmlSyllable? {
        // `text` 已经跳过 `textContainer` / `text` ⇒ 这里拿到的就是 base 的正文。
        let text = container.text(
            excludingRoles: ["x-translation", "x-roman", "x-bg"],
            ignoringFormattingWhitespace: true
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        var startMs = parseTimeMs(container.attribute("begin"))
        var endMs = parseTimeMs(container.attribute("end"))
        for node in container.descendants(where: { $0.rubyStyle == "text" }) {
            if let begin = parseTimeMs(node.attribute("begin")) {
                startMs = min(startMs ?? begin, begin)
            }
            if let end = parseTimeMs(node.attribute("end")) {
                endMs = max(endMs ?? end, end)
            }
        }
        guard let start = startMs, let end = endMs, end >= start else { return nil }
        return AmllTtmlSyllable(text: text, startMs: start, endMs: end)
    }

    /// 解析背景人声子树。v1 只负责把内容取出来，拼到行尾的决策在 mapper 里。
    private static func parseBackgroundVocal(
        in node: AmllTtmlNode,
        translationLanguage: String?
    ) -> AmllTtmlBackgroundVocal? {
        let entries = node.contents.enumerated().compactMap {
            index, content -> (index: Int, node: AmllTtmlNode)? in
            guard case .child(let child) = content,
                  child.localName == "span",
                  child.hasRole("x-bg") else { return nil }
            return (index, child)
        }
        guard let first = entries.first else { return nil }

        // 每段副唱独立校验完整正文。容器自己计时或子词覆盖不全时，
        // 用容器/行时间保留整段，不可仅输出那些恰好带时间的字。
        let syllables = entries.flatMap { entry -> [AmllTtmlSyllable] in
            let child = entry.node
            // 明确非法的副唱容器时间不可退回父行而伪装成有效时间。
            if child.attribute("begin") != nil, parseTimeMs(child.attribute("begin")) == nil { return [] }
            if child.attribute("end") != nil, parseTimeMs(child.attribute("end")) == nil { return [] }
            let timed = parseTimedSpans(in: child)
            let text = child.text(
                excludingRoles: ["x-translation", "x-roman"],
                ignoringFormattingWhitespace: true
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            if !timed.isEmpty,
               timed.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) == text {
                return timed
            }
            // 子词只覆盖了一部分正文时，它们的区间不能代表整段：用第一颗子词的开始、
            // 最后一颗的结束，会让这段副唱在句子还没唱完时提前熄灭。所以整段文本配
            // 整段的时间 —— 容器自己的 begin/end，没有再退回行；子词区间只在两者
            // 都没有时兜底。
            let start = parseTimeMs(child.attribute("begin"))
                ?? parseTimeMs(node.attribute("begin")) ?? timed.map(\.startMs).min()
            let end = parseTimeMs(child.attribute("end"))
                ?? parseTimeMs(node.attribute("end")) ?? timed.map(\.endMs).max()
            guard let start, let end, end >= start else { return [] }
            return [AmllTtmlSyllable(text: text, startMs: start, endMs: end)]
        }
        guard let text = normalized(syllables.map(\.text).joined()) else { return nil }

        // 背景人声内部的翻译（只在 <p> 直接子级没有翻译时才会被用到，这里先存下）。
        let translation = entries
            .compactMap {
                preferredAuxiliary(
                    role: "x-translation",
                    in: $0.node,
                    includeNested: true,
                    translationLanguage: translationLanguage
                )?.text
            }
            .first

        // 位置：背景人声出现在第一个「主词 span」之前还是之后。
        let firstPrimaryIndex = node.contents.firstIndex { content in
            guard case .child(let child) = content, child.localName == "span" else { return false }
            return !child.hasRole("x-translation")
                && !child.hasRole("x-roman")
                && !child.hasRole("x-bg")
        }
        let isBeforePrimary = firstPrimaryIndex.map { first.index < $0 } ?? false

        return AmllTtmlBackgroundVocal(
            text: text,
            syllables: syllables,
            translation: normalized(translation),
            isBeforePrimary: isBeforePrimary
        )
    }

    // MARK: - 辅助轨道取值

    private static func preferredAuxiliary(
        role: String,
        in node: AmllTtmlNode,
        includeNested: Bool,
        translationLanguage: String? = nil
    ) -> (language: String?, text: String)? {
        let candidates: [AmllTtmlNode]
        if includeNested {
            candidates = node.descendants {
                $0.localName == "span" && $0.hasRole(role)
            }
        } else {
            candidates = node.children.filter {
                $0.localName == "span" && $0.hasRole(role)
            }
        }

        let tracks = candidates.compactMap { candidate -> (language: String?, text: String)? in
            let text = candidate.text().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (candidate.attribute("lang"), text)
        }
        return preferredTrack(in: tracks, preferring: translationLanguage)
    }

    /// 同一行/同一 key 可能挂多语言翻译：**指定了语言就挑那门语言**，否则按
    /// 「简体中文 → 其他中文 → 英文 → 其他」挑一个。
    ///
    /// 语言比较是**前缀式**的（`zh` 命中 `zh-Hans` / `zh-Hans-CN`，反之亦然），
    /// 因为用户填的短码与文件里的 `xml:lang` 很少逐字相同（`zh` vs `zh-Hans`）。
    private static func preferredTrack<T>(
        in tracks: [(language: String?, text: T)],
        preferring preferredLanguage: String? = nil
    ) -> (language: String?, text: T)? {
        guard !tracks.isEmpty else { return nil }

        if let preferredLanguage {
            let matching = tracks.filter { languageCodeMatches($0.language, preferredLanguage) }
            if let best = matching.min(by: { languagePriority($0.language) < languagePriority($1.language) }) {
                return best
            }
            // 文件里没有这门语言 ⇒ 退回原来的优先级（显示别的语言好过显示空白）。
        }

        return tracks.min { languagePriority($0.language) < languagePriority($1.language) }
    }

    /// 侧轨（`<text for>`）的那条选择：复用同一套语言优先级，另外把**逐片计时**带出来。
    private static func preferredSidecar(
        in tracks: [SidecarTrack],
        preferring preferredLanguage: String? = nil
    ) -> SidecarTrack? {
        preferredTrack(
            in: tracks.map { (language: $0.language, text: $0) },
            preferring: preferredLanguage
        )?.text
    }

    /// `zh` / `zh-Hans` / `zh-Hans-CN` 视为同一门语言（下划线也归一成连字符）。
    private static func languageCodeMatches(_ candidate: String?, _ wanted: String) -> Bool {
        guard let candidate else { return false }
        let lhs = candidate.lowercased().replacingOccurrences(of: "_", with: "-")
        let rhs = wanted.lowercased().replacingOccurrences(of: "_", with: "-")
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        return lhs.hasPrefix(rhs + "-") || rhs.hasPrefix(lhs + "-")
    }

    /// 设置里填的语言码（空 / 全空白 = 自动）。
    private static func normalizedLanguagePreference(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func languagePriority(_ language: String?) -> Int {
        let value = language?.lowercased() ?? ""
        if value.contains("zh-hans") || value.contains("zh_cn") || value.contains("zh-cn") {
            return 0
        }
        if value == "zh" || value.hasPrefix("zh-") { return 1 }
        if value.hasPrefix("en") { return 2 }
        return 3
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - 时间解析
    //
    // 解析 TTML 时间值，返回毫秒。支持：
    // `12.3s` / `500ms` —— 带单位
    // `1:02.189` —— MM:SS.fff
    // `1:02:03.456` —— HH:MM:SS.fff
    // `12.345` —— 裸秒数
    // 统一走 Double 再 rounded，避免 Float 精度把 34.010 算成 34009。
    // 非负、有限，且毫秒值必须能装入 Spotify payload 的 Int32；其它 TTML 时间格式安全拒绝。
    static func parseTimeMs(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        // 只接受非负十进制，拒绝 NaN/Infinity、指数和不支持的帧/时钟格式。
        func decimal(_ raw: Substring) -> Double? {
            guard !raw.isEmpty,
                  raw.contains(where: { $0 >= "0" && $0 <= "9" }),
                  raw.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }),
                  let number = Double(raw), number.isFinite, number >= 0 else { return nil }
            return number
        }
        func milliseconds(_ value: Double) -> Int? {
            let rounded = value.rounded()
            // 最终 Spotify payload 使用 Int32；解析阶段就限制，避免后续窄化转换 trap。
            guard rounded.isFinite, rounded >= 0, rounded <= Double(Int32.max) else { return nil }
            return Int(rounded)
        }

        if value.hasSuffix("ms") {
            guard let ms = decimal(value.dropLast(2)) else { return nil }
            return milliseconds(ms)
        }
        if value.hasSuffix("s") {
            guard let seconds = decimal(value.dropLast()) else { return nil }
            return milliseconds(seconds * 1000)
        }

        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1 {
            guard let seconds = decimal(parts[0]) else { return nil }
            return milliseconds(seconds * 1000)
        }
        guard parts.count == 2 || parts.count == 3,
              parts.dropLast().allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0 >= "0" && $0 <= "9" }) }),
              let seconds = decimal(parts[parts.count - 1]), seconds < 60,
              let minutes = decimal(parts[parts.count - 2]) else { return nil }
        var hours = 0.0
        if parts.count == 3 {
            guard minutes < 60, let parsedHours = decimal(parts[0]) else { return nil }
            hours = parsedHours
        }
        return milliseconds((hours * 3600 + minutes * 60 + seconds) * 1000)
    }
}
