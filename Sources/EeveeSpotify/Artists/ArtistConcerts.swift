import Foundation

/// 一场演出（艺人页「巡演」卡片的一行）。
struct ArtistConcert: Equatable {
    let identifier: String
    let name: String
    let venue: String?
    let city: String?
    let date: Date
    let ticketURL: URL?
    let cancelled: Bool
}

/// 艺人页「巡演」卡片的数据：从 Songkick 的公开页面读，不需要账号也不需要 key。
///
/// 两个请求：
/// ① `GET https://www.songkick.com/search?query=<艺人>&type=artists` —— 搜到这位艺人的 id；
/// ② `GET https://www.songkick.com/artists/<id>/calendar` —— 日历页里的 JSON-LD。
///
/// 这里是**纯解析**（没有网络、没有 UIKit），`Tests/ArtistConcerts` 直接编进来跑。
/// 网页结构变了只会让卡片空着，不会崩；所以宁可解析得保守（认不出就返回空，别猜）。
enum ArtistConcerts {

    /// 卡片最多画几行。
    static let maxRows = 3

    // MARK: - 搜索页 → 艺人 id

    /// 从搜索页 HTML 里挑出**名字对得上**的那位艺人。
    ///
    /// 判据是"归一化后完全相等"，不是"第一个结果"：同名/近似名的艺人在 Songkick 上一大把，
    /// 采信第一个会把别人的巡演画到这一页上。认不出就返回 nil（宁可不画）。
    static func artistID(inSearchHTML html: String, artist: String) -> String? {
        let wanted = normalized(artist)
        guard !wanted.isEmpty else { return nil }

        var fallbackID: String?
        var fallbackScore = Int.min
        for (identifier, name) in artistLinks(in: html) {
            let candidate = normalized(name)
            guard !candidate.isEmpty else { continue }
            if candidate == wanted { return identifier }
            // 退一步：名字里包含对方（"周杰伦" vs "周杰伦 Jay Chou"），取包含关系最短的那条。
            if candidate.contains(wanted) || wanted.contains(candidate) {
                let score = -abs(candidate.count - wanted.count)
                if score > fallbackScore {
                    fallbackScore = score
                    fallbackID = identifier
                }
            }
        }
        return fallbackID
    }

    /// 搜索页里所有 `/artists/<id>` 链接及其锚文本。
    private static func artistLinks(in html: String) -> [(String, String)] {
        // 链接带 slug（`/artists/217815-taylor-swift`）：只认 `<id>"` 那种纯数字形态
        // 会一个链接都匹配不上，搜索页等于没解析。
        let pattern = #"<a[^>]*href="(?:https?://[^"]*)?/artists/(\d+)(?:-[^"]*)?"[^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }

        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let idRange = Range(match.range(at: 1), in: html),
                  let textRange = Range(match.range(at: 2), in: html) else { return nil }
            return (String(html[idRange]), text(in: String(html[textRange])))
        }
    }

    // MARK: - 日历页 → 演出列表

    /// 日历页 HTML 里 `@type` 含 `MusicEvent` 的 JSON-LD，只留**还没开始**的，按时间排。
    static func concerts(inCalendarHTML html: String, now: Date = Date()) -> [ArtistConcert] {
        var found: [String: ArtistConcert] = [:]
        for block in jsonLDBlocks(in: html) {
            guard let data = block.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) else { continue }
            for event in musicEvents(in: root) {
                guard let concert = concert(fromEvent: event), concert.date > now else { continue }
                // 同一天同一场地会被 JSON-LD 重复写一次（页面里两个 script 块），按 id 去重。
                if found[concert.identifier] == nil { found[concert.identifier] = concert }
            }
        }
        return found.values.sorted { lhs, rhs in
            lhs.date == rhs.date ? lhs.name < rhs.name : lhs.date < rhs.date
        }
    }

    private static func jsonLDBlocks(in html: String) -> [String] {
        let pattern = #"<script[^>]*type=["']application/ld\+json["'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let block = Range(match.range(at: 1), in: html) else { return nil }
            let raw = String(html[block]).trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }
    }

    /// JSON-LD 可以是单个对象、数组，或挂在 `@graph` 下面的数组。
    private static func musicEvents(in node: Any) -> [[String: Any]] {
        if let array = node as? [Any] {
            return array.flatMap { musicEvents(in: $0) }
        }
        guard let object = node as? [String: Any] else { return [] }

        var events: [[String: Any]] = []
        if types(of: object).contains(where: { $0.contains("MusicEvent") || $0.contains("Event") }) {
            events.append(object)
        }
        if let graph = object["@graph"] { events += musicEvents(in: graph) }
        if let items = object["itemListElement"] { events += musicEvents(in: items) }
        return events
    }

    private static func types(of object: [String: Any]) -> [String] {
        if let single = object["@type"] as? String { return [single] }
        if let list = object["@type"] as? [String] { return list }
        return []
    }

    private static func concert(fromEvent event: [String: Any]) -> ArtistConcert? {
        guard let rawDate = event["startDate"] as? String,
              let date = parseDate(rawDate) else { return nil }

        let name = text(in: event["name"] as? String ?? "")
        guard !name.isEmpty else { return nil }

        let location = event["location"] as? [String: Any]
        let venue = text(in: location?["name"] as? String ?? "")
        // 城市可能在 `address.addressLocality`，也可能整条 `address` 就是字符串。
        var city = text(in: (location?["address"] as? [String: Any])?["addressLocality"] as? String ?? "")
        if city.isEmpty, let address = location?["address"] as? String { city = text(in: address) }

        let status = (event["eventStatus"] as? String ?? "").lowercased()
        let cancelled = status.contains("cancel")

        var ticketURL: URL?
        for offer in offers(in: event["offers"]) {
            if let raw = offer["url"] as? String, let url = URL(string: raw), url.scheme != nil {
                ticketURL = url
                break
            }
        }

        let identifier = (event["url"] as? String)
            ?? (event["@id"] as? String)
            ?? [name, rawDate, venue, city].joined(separator: "|")

        return ArtistConcert(
            identifier: identifier,
            name: name,
            venue: venue.isEmpty ? nil : venue,
            city: city.isEmpty ? nil : city,
            date: date,
            ticketURL: ticketURL,
            cancelled: cancelled
        )
    }

    private static func offers(in node: Any?) -> [[String: Any]] {
        if let single = node as? [String: Any] { return [single] }
        if let list = node as? [Any] { return list.compactMap { $0 as? [String: Any] } }
        return []
    }

    // MARK: - 日期

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// 日历页里的 `startDate` 是**当地时间、不带时区**（既没有 `Z` 也没有 `+0800`）。
    /// `ISO8601DateFormatter` 的 `.withInternetDateTime` 要求时区，这种串它会返回 nil；
    /// 而 `dayFormatter` 又吃不下带 `T` 的整串 ⇒ 两条都落空，整页演出被丢光。
    ///
    /// 按设备时区解释：卡片只显示「几月几号」，跟页面写的那个日期保持一致比"换算到
    /// 观众所在地"更重要（场馆时区拿不到，猜反而会差一天）。
    private static let localDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    static func parseDate(_ raw: String) -> Date? {
        if let date = isoFormatter.date(from: raw) { return date }
        if let date = isoFractionalFormatter.date(from: raw) { return date }
        if let date = localDateTimeFormatter.date(from: raw) { return date }
        return dayFormatter.date(from: raw)
    }

    // MARK: - 文本

    /// 归一化：小写、去空白与标点、只留字母数字（含中日韩）。
    ///
    /// 与「最新发布」的消歧用同一套判据 —— 两张卡都在同一页上认这位艺人，
    /// 一处认得出、另一处认不出会很快变成"巡演是别人家的"。
    static func normalized(_ text: String) -> String {
        ArtistReleaseDisambiguation.normalized(text)
    }

    /// 去掉锚文本里的标签与 HTML 实体。
    static func text(in raw: String) -> String {
        var value = raw.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: "",
            options: .regularExpression
        )
        let entities = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&#x27;": "'", "&apos;": "'", "&nbsp;": " ",
        ]
        for (entity, replacement) in entities {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
