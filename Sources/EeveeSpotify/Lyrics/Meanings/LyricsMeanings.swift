import Foundation

/// 一条 Genius 标注：被标注的原文片段、正文、作者、以及"是不是艺人本人/编辑认可"。
struct LyricMeaning: Equatable {
    let identifier: String
    let fragment: String
    let body: String
    let author: String?
    /// 艺人本人写的，或「艺人认可」的 —— 与普通用户写的分两档显示（气泡 vs 下划线）。
    let artistVerified: Bool
}

/// 歌词逐行释义：Genius 的 referents 响应 → 每行的标注。
///
/// 纯解析 + 纯匹配，没有网络也没有 UI（`Tests/LyricsMeanings` 直接编进来跑）。
/// 两件事都宁可少认也不要错认：正文抓不出来就丢、片段对不上任何一行就丢 ——
/// 把别人的释义挂到这一行上比没有释义更糟。
enum LyricsMeanings {

    // MARK: - 解析

    /// `GET https://genius.com/api/referents?song_id=<id>` 的响应体。
    ///
    /// 结构：`response.referents[]`，每条带 `fragment`（被高亮的原文）、`annotations[]`
    /// （`body.dom`、`authors[].user.name`、`verified`）。一条 referent 没有可读正文
    /// 就整条丢（Genius 里存在只有 fragment、annotation 还没写出来的条目）。
    static func meanings(fromReferents data: Data) -> [LyricMeaning] {
        page(fromReferents: data).meanings
    }

    /// 一页 referents 的两样东西：能显示的标注 + 这一页**原始** referent 条数。
    ///
    /// 条数给调用方判断"还有没有下一页"—— Genius 的 referents 响应里没有分页字段，
    /// 只能按"这一页取满了没有"来判（见 `LyricsMeaningsSource`）。
    ///
    /// 每条 referent 的**全部** annotation 都收：同一句常常挂着好几条解释，取第一条会丢掉
    /// 别的作者的注解。被删 / 被社区否决的整条跳过。
    static func page(fromReferents data: Data) -> (meanings: [LyricMeaning], referentCount: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let referents = response["referents"] as? [[String: Any]] else { return ([], 0) }

        var result: [LyricMeaning] = []
        var seen = Set<String>()
        for (index, referent) in referents.enumerated() {
            let fragment = fragmentText(referent["fragment"] as? String ?? "")
            guard !fragment.isEmpty else { continue }

            guard let annotations = referent["annotations"] as? [[String: Any]] else { continue }
            for (annotationIndex, annotation) in annotations.enumerated() {
                guard !isHidden(annotation) else { continue }
                guard let text = annotationText(of: annotation), !text.isEmpty else { continue }

                let identifier = (annotation["id"] as? Int).map(String.init)
                    ?? (referent["id"] as? Int).map { "r\($0)-\(annotationIndex)" }
                    ?? "i\(index)-\(annotationIndex)"
                guard seen.insert(identifier).inserted else { continue }

                let author = ((annotation["authors"] as? [[String: Any]])?.first?["user"] as? [String: Any])?["name"] as? String
                let verified = (annotation["verified"] as? Bool) ?? false

                result.append(LyricMeaning(
                    identifier: identifier,
                    fragment: fragment,
                    body: text,
                    author: author,
                    artistVerified: verified
                ))
            }
        }
        return (result, referents.count)
    }

    /// 被删 / 被社区否决的标注：Genius 会一起下发，但它的列表页不显示。
    private static func isHidden(_ annotation: [String: Any]) -> Bool {
        if (annotation["deleted"] as? Bool) == true { return true }
        if let state = annotation["state"] as? String, state == "rejected" { return true }
        return false
    }

    /// 一条 referent 的正文。
    ///
    /// `body.dom` 有两种形态：旧版是 HTML 串（`"<p>…<br>…</p>"`），现在给的是**富文本树**
    /// （`{"tag": "root", "children": [...]}`）。只认字符串会让每一条标注都被丢掉 ——
    /// 线上拿到的全是后者。
    private static func annotationText(of annotation: [String: Any]) -> String? {
        guard let body = annotation["body"] as? [String: Any], let dom = body["dom"] else {
            return nil
        }
        let text: String
        if let html = dom as? String {
            text = plainText(html)
        } else {
            text = richTextPlainText(dom)
        }
        return text.isEmpty ? nil : text
    }

    /// 把富文本树拼成一行文字（块级标签之间留空格，免得两段的首尾粘成一个词）。
    private static func richTextPlainText(_ node: Any) -> String {
        var pieces: [String] = []
        appendRichText(node, into: &pieces)
        return pieces
            .joined()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func appendRichText(_ node: Any, into pieces: inout [String]) {
        if let text = node as? String {
            pieces.append(text)
            return
        }
        if let array = node as? [Any] {
            for child in array { appendRichText(child, into: &pieces) }
            return
        }
        guard let object = node as? [String: Any] else { return }
        let tag = (object["tag"] as? String)?.lowercased() ?? ""
        let breaksLine = richTextBlockTags.contains(tag)
        if breaksLine { pieces.append(" ") }
        if let children = object["children"] {
            appendRichText(children, into: &pieces)
        }
        if breaksLine { pieces.append(" ") }
    }

    private static let richTextBlockTags: Set<String> = [
        "p", "br", "div", "li", "ul", "ol", "blockquote", "h1", "h2", "h3", "h4",
    ]

    // MARK: - 搜歌

    /// 搜到了就核对歌名：Genius 的第一条常常是现场版 / 翻唱 / 同名的另一首，
    /// 而标题里带 `(feat. …)`、`(Live)` 的那些在 Genius 上通常**没有**这段后缀。
    ///
    /// 判据分两档：
    /// · 原样歌名完全相等（120 分）—— 最可靠，优先于任何去掉后缀的命中；
    /// · 去掉括号段 / `feat.` 尾巴后的**歌名键**相等（100 分），或候选键包含它（70 分往下）。
    ///
    /// 译文 / 罗马音条目先整条剔掉：它们的标题里确实带着原歌名，光看"包含"会选中
    /// 塞尔维亚语翻译那种条目，之后每一行都对不上（`-` 起的骨架来自 Genius 的
    /// `Genius Romanizations` / `… Traducciones …` 这批账号）。
    static func songID(fromSearch response: Data, title: String, artist: String = "") -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let body = root["response"] as? [String: Any],
              let sections = body["sections"] as? [[String: Any]] else { return nil }

        let rawWanted = LyricsMeanings.normalized(title)
        let keyWanted = LyricsMeanings.titleKey(title)
        guard !rawWanted.isEmpty, !keyWanted.isEmpty else { return nil }
        let artistKey = LyricsMeanings.normalized(artist)

        var best: (score: Int, id: Int)?
        for section in sections {
            for hit in (section["hits"] as? [[String: Any]] ?? []) {
                guard let result = hit["result"] as? [String: Any],
                      let identifier = result["id"] as? Int else { continue }
                let hitTitle = result["title"] as? String ?? ""
                let hitArtist = (result["primary_artist"] as? [String: Any])?["name"] as? String ?? ""
                guard !LyricsMeanings.isTranslationLike(title: hitTitle, artist: hitArtist) else { continue }

                var score = 0
                if LyricsMeanings.normalized(hitTitle) == rawWanted { score = 120 }
                for key in LyricsMeanings.candidateKeys(hitTitle) where !key.isEmpty {
                    if key == keyWanted {
                        score = max(score, 100)
                    } else if key.contains(keyWanted), keyWanted.count >= 3 {
                        score = max(score, 70 - min(30, key.count - keyWanted.count))
                    }
                }
                guard score > 0 else { continue }

                // 同名不同人的翻唱：艺人能对上就加分，对不上也不排除（Spotify 的写法常不同）。
                let hitArtistKey = LyricsMeanings.normalized(hitArtist)
                if artistKey.count >= 3, !hitArtistKey.isEmpty,
                   hitArtistKey.contains(artistKey) || artistKey.contains(hitArtistKey) {
                    score += 15
                }
                if best == nil || score > best!.score {
                    best = (score, identifier)
                }
            }
        }
        return best?.id
    }

    /// 送给 Genius 的搜索词：只去掉括号段与 `feat.` 尾巴，保留可读的空格。
    static func searchTitle(_ raw: String) -> String {
        cleanedTitle(raw)
    }

    /// 歌名键：去掉括号段 / `feat.` 尾巴之后再归一化（只留字母数字）。
    static func titleKey(_ raw: String) -> String {
        normalized(cleanedTitle(raw))
    }

    /// 去掉 `(…)`、`（…）`、`[…]`、`【…】`、`{…}` 与 `feat./ft.` 尾巴。
    private static func cleanedTitle(_ raw: String) -> String {
        var text = raw
        let patterns = ["\\([^)]*\\)", "（[^）]*）", "\\[[^\\]]*\\]", "【[^】]*】", "\\{[^}]*\\}"]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression])
        }
        text = text.replacingOccurrences(
            of: "(?i)\\b(feat|ft|featuring)\\.?\\s+.*$",
            with: " ",
            options: [.regularExpression]
        )
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// 候选歌名键：整条 + `"艺人 - 歌名"` 里 `-` 之后那一段（Genius 的翻译条目就是这种形态）。
    private static func candidateKeys(_ raw: String) -> [String] {
        var keys: [String] = [titleKey(raw)]
        for separator in [" - ", " – ", " — "] {
            if let range = raw.range(of: separator) {
                keys.append(titleKey(String(raw[range.upperBound...])))
            }
        }
        return keys
    }

    /// 译文 / 罗马音条目：`Genius Romanizations`、`… (Srpski Prevod)`、`… (Traducción al Español)` 等。
    private static func isTranslationLike(title: String, artist: String) -> Bool {
        let artistKey = artist.lowercased()
        if artistKey.contains("genius"), artistKey.contains("romaniz")
            || artistKey.contains("tradu") || artistKey.contains("translat")
            || artistKey.contains("prevod") || artistKey.contains("übersetz")
            || artistKey.contains("ubersetz") {
            return true
        }
        let loweredTitle = title.lowercased()
        return translationMarkers.contains { loweredTitle.contains($0) }
    }

    private static let translationMarkers: [String] = [
        "romanized", "romanization", "romanizations",
        "translation", "translations", "translated",
        "prevod", "preveo", "перевод", "переклад",
        "übersetzung", "ubersetzung", "traduction", "traducción", "traduccion",
        "tradução", "traducao", "traduzione", "traducion",
        "çeviri", "ceviri", "çevirisi",
        "翻訳", "翻译", "翻譯", "번역", "tłumaczenie",
    ]


    // MARK: - 把标注对到行

    /// 行号 → 这一行的标注（一条行可以挂多条）。
    ///
    /// 判据是"归一化之后**包含**"：Genius 的 fragment 常常只是这一行的一部分
    /// （它按被选中的词组标注），所以不能要求整行相等；反过来，片段太短（归一化后 < 2）
    /// 就不认 —— 一个"我"字能匹配上半页。
    static func associate(_ meanings: [LyricMeaning], withLines lines: [String]) -> [Int: [LyricMeaning]] {
        guard !meanings.isEmpty, !lines.isEmpty else { return [:] }
        let normalizedLines = lines.map(normalized)

        var byLine: [Int: [LyricMeaning]] = [:]
        for meaning in meanings {
            guard let target = targetLine(for: meaning.fragment, in: normalizedLines) else { continue }
            byLine[target, default: []].append(meaning)
        }
        return byLine
    }

    /// 片段挂在哪一行。
    ///
    /// 先拿**整段**去对（跨行的 referent 归一化后是一条长串，基本只对得上单行标注），
    /// 对不上再**按换行拆开逐段试** —— Genius 的 referent 常覆盖两三行，整段在任一行里
    /// 都找不到，但其中每一行都能对上。
    ///
    /// 两种候选都先找"整行相等"，再退到"行里包含"，且只取第一处：
    /// 同一片段在一首歌里常重复出现，副歌不会被每一遍都标上。
    private static func targetLine(for fragment: String, in normalizedLines: [String]) -> Int? {
        var needles: [String] = []
        let whole = normalized(fragment)
        if whole.count >= 2 { needles.append(whole) }
        if fragment.contains("\n") {
            for part in fragment.split(whereSeparator: { $0.isNewline }) {
                let needle = normalized(String(part))
                if needle.count >= 2, !needles.contains(needle) { needles.append(needle) }
            }
        }
        guard !needles.isEmpty else { return nil }

        for needle in needles {
            if let exact = normalizedLines.firstIndex(of: needle) { return exact }
        }
        for needle in needles {
            if let contains = normalizedLines.firstIndex(where: { $0.contains(needle) }) { return contains }
        }
        return nil
    }

    /// 归一化：小写、去空白与标点、只留字母数字（含中日韩）。
    ///
    /// 与「最新发布」「巡演」那两处同名函数是同一套判据（都是"比较两段人写的文字")，
    /// 复用 `ArtistReleaseDisambiguation` 那一份，避免三处各写一套、各自漏不同的标点。
    static func normalized(_ text: String) -> String {
        ArtistReleaseDisambiguation.normalized(text)
    }

    /// 去标签 + 解实体 + 把连续空白折成一个空格（`body.dom` 里是 `<p>` / `<br>` / `<a>`）。
    static func plainText(_ raw: String) -> String {
        decodeMarkup(raw)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// referent 的 `fragment`：**保住换行**（后面要按行去对歌词），行内空白照常折叠。
    ///
    /// 单行的 fragment 占多数，但覆盖两三行的也很常见；把换行折掉之后它就成了一条
    /// 长串，既不等于任何一行、也不会被任何一行包含 ⇒ 这些标注一条都挂不上。
    static func fragmentText(_ raw: String) -> String {
        decodeMarkup(raw)
            .components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// 去标签、`<br>` / `</p>` 转换行、解 HTML 实体。换行保留给调用方决定怎么处理。
    private static func decodeMarkup(_ raw: String) -> String {
        var value = raw
        // `<br>` 当换行，其余标签当空格 —— 否则两段文字会粘成一个词。
        value = value.replacingOccurrences(of: "<br[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        value = value.replacingOccurrences(of: "</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
        value = value.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)

        let entities = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&#x27;": "'", "&apos;": "'", "&nbsp;": " ",
            "&hellip;": "…", "&mdash;": "—", "&ndash;": "–", "&rsquo;": "’", "&lsquo;": "‘",
        ]
        for (entity, replacement) in entities {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        return value
    }
}
