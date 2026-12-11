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
    /// （`body.dom` 是 HTML、`authors[].user.name`、`verified`）。一条 referent 没有可读正文
    /// 就整条丢（Genius 里存在只有 fragment、annotation 还没写出来的条目）。
    static func meanings(fromReferents data: Data) -> [LyricMeaning] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let referents = response["referents"] as? [[String: Any]] else { return [] }

        var result: [LyricMeaning] = []
        var seen = Set<String>()
        for (index, referent) in referents.enumerated() {
            let fragment = plainText(referent["fragment"] as? String ?? "")
            guard !fragment.isEmpty else { continue }

            guard let annotations = referent["annotations"] as? [[String: Any]] else { continue }
            // 每一条 referent 取第一条有正文的 annotation（Genius 里同一片段常挂多条，
            // 列表页只展示第一条，点开才看别的 —— 这里跟列表页一致）。
            guard let annotation = annotations.first(where: { annotationText(of: $0) != nil }),
                  let text = annotationText(of: annotation), !text.isEmpty else { continue }

            let identifier = (annotation["id"] as? Int).map(String.init)
                ?? (referent["id"] as? Int).map { "r\($0)" }
                ?? "i\(index)"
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
        return result
    }

    private static func annotationText(of annotation: [String: Any]) -> String? {
        guard let body = annotation["body"] as? [String: Any],
              let dom = body["dom"] as? String else { return nil }
        let text = plainText(dom)
        return text.isEmpty ? nil : text
    }

    // MARK: - 搜歌

    /// 搜到了就核对歌名：Genius 的第一条常常是现场版 / 翻唱 / 同名的另一首。
    static func songID(fromSearch response: Data, title: String) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let body = root["response"] as? [String: Any],
              let sections = body["sections"] as? [[String: Any]] else { return nil }

        let wanted = LyricsMeanings.normalized(title)
        guard !wanted.isEmpty else { return nil }

        var fallback: Int?
        for section in sections {
            for hit in (section["hits"] as? [[String: Any]] ?? []) {
                guard let result = hit["result"] as? [String: Any],
                      let identifier = result["id"] as? Int else { continue }
                let hitTitle = result["title"] as? String ?? ""
                if LyricsMeanings.normalized(hitTitle) == wanted { return identifier }
                if fallback == nil,
                   LyricsMeanings.normalized(hitTitle).contains(wanted) || wanted.contains(LyricsMeanings.normalized(hitTitle)) {
                    fallback = identifier
                }
            }
        }
        return fallback
    }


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
            let fragment = normalized(meaning.fragment)
            guard fragment.count >= 2 else { continue }

            // 先找"整行相等"，再退到"行里包含片段"：同一片段在一首歌里常重复出现，
            // 整行相等那一档不会把释义挂到副歌的每一遍上（只挂第一处）。
            var target: Int?
            if let exact = normalizedLines.firstIndex(of: fragment) {
                target = exact
            } else if let contains = normalizedLines.firstIndex(where: { $0.contains(fragment) }) {
                target = contains
            }
            guard let target else { continue }
            byLine[target, default: []].append(meaning)
        }
        return byLine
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
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
