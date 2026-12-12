import Foundation

/// LRC.RED（`lrc.red/api/v1`）—— 社区 TTML 歌词库，按 ISRC 或名字检索。
///
/// ⚠️ 类型名 `BiniLyricsRepository` 与枚举 case `.bini` 保持不变：来源排序与歌词偏移
/// 按 `bini` 这个键存档（见 `LyricsSource.offsetStorageKey`），改名等于清掉用户的设置。
///
/// GET /api/v1?track=<曲名>&artist=<艺人>[&duration=<秒>][&album=<专辑>]
/// → {"results": [{"track_name", "artist_name", "duration"(秒), "isrc",
///   "lyricsUrl", "timing_type": "word" | "line" | "none"}], "total": N}
/// → 再 GET `lyricsUrl` 拿 TTML 正文（实际就是 `https://lrc.red/s/<isrc>.ttml`）
///
/// 不带参数打根路径时服务回 `{"detail":"provide one of: q / isrc / track(+artist)"}`，
/// 这就是它的接口说明。它接受 `isrc=`，但 `LyricsSearchQuery` 里没有 ISRC
/// （Spotify 的播放器元数据不保证带），所以这里只走名字搜索。
///
/// ── 为什么必须自己比标题和歌手
/// 这个库是**模糊搜索**，一次回 20 条，里面混着大量同曲异人的翻唱；只按时长挑的话，
/// 4 秒容差足够让某首翻唱混进来，用户会拿到**另一首歌的词**。判据是三道闸，缺一不可：
/// ① 曲名：去标点后**全等**（`LyricsMatch.key`；`晴天` 与 `晴天 (Live)` 因此不同）。
///    唯一放宽的是合作署名：`Song (feat. X)` 与 `Song` 视为同一首（见 `titlesMatch`）；
/// ② 歌手：互相包含（`LyricsMatch.sameArtist`，认 `feat.` 之后的主艺人）；
/// ③ 时长：±4 秒（`LyricsMatch.lengthMatches`，任一方缺数据就不否决）。
///
/// ①② 的代价是**漏配**而不是错配：Spotify 与 Apple 的标题偶尔差一个后缀
/// （`- Remastered 2011`）就会整条落空。这是有意的 —— 漏了还有下一个源，
/// 配错了用户是看不出来的。
///
/// ── 挑哪一条
/// 过闸的候选按 `(逐字优先, 时长差更小)` 排序取第一条。`timing_type` 只参与**排序**，
/// 不改写 dto：最终逐字还是逐行由 `hasUsableWordLevelData` 按解析出来的行判 ——
/// 那是自动优选与渲染层共用的唯一口径（声明 "word" 而 TTML 里只有 `<p begin>` 确实存在）。
final class BiniLyricsRepository: LyricsRepository {

    static let shared = BiniLyricsRepository()
    private init() {}

    private static let endpoint = "https://lrc.red/api/v1"

    /// 秒。翻唱/伴奏与原版通常差得比这多；同曲异名的不同母带差得比这少。
    private static let lengthToleranceSeconds = 4

    /// 正文站点。lrc.red 既给索引也给正文：`/api/v1` 回候选，TTML 正文按 ISRC 在
    /// `/s/<isrc>.ttml`。
    ///
    /// lrc.red 的条款要求「凡是展示其数据的地方都要有可见的、带链接的署名」，
    /// 所以正文来自它时要署名成它，见 `creditedForLyricsBody`。
    ///
    /// ⚠️ 用它的数据还要求每次请求带**标识性 User-Agent**（应用名 + 仓库链接），
    /// 由 `LyricsSourceHTTP.userAgent(for:)` 按主机名决定；所以 `endpoint` 必须是
    /// lrc.red 自己的域名，走别的域名中转会把浏览器 UA 带到它那边。
    static let lyricsBodySiteURL = URL(string: "https://lrc.red")
    static let lyricsBodyProviderName = "lrc.red"

    // MARK: - 取词

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = query.primaryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !artist.isEmpty else {
            writeDebugLog("[LRC] search skipped — empty title or artist")
            throw LyricsError.noSuchSong
        }

        // 有 ISRC 就先按它查：这个索引按 ISRC 建，命中即**这一条录音**，
        // 不用再过"标题 + 歌手 + 时长"三道闸（那三道闸本来就是为了补名字搜索的模糊性）。
        if let byISRC = try? Self.lyrics(byISRC: query) {
            return byISRC
        }

        guard let searchURL = Self.searchURL(title: title, artist: artist, query: query) else {
            throw LyricsError.decodingError
        }

        guard let payload = LyricsSourceHTTP.getJSON(searchURL, tag: "LRC"),
              let rows = LyricsSourceHTTP.dig(payload, ["results"]) as? [Any] else {
            writeDebugLog("[LRC] search returned no results array")
            throw LyricsError.noSuchSong
        }

        let candidates = rows.compactMap { Self.candidate(from: $0) }
        let fittingCandidates = Self.fitting(candidates, for: query)
        guard let pick = fittingCandidates.first else {
            writeDebugLog(
                "[LRC] \"\(title)\" — \(artist): \(candidates.count) candidate(s),"
                    + " none passed title / artist / length"
            )
            throw LyricsError.noSuchSong
        }

        writeDebugLog(
            "[LRC] \"\(title)\" — \(artist): \(fittingCandidates.count)/\(candidates.count) passed,"
                + " picking \(pick.label)"
        )

        guard let ttml = LyricsSourceHTTP.getText(pick.url, tag: "LRC"), !ttml.isEmpty else {
            writeDebugLog("[LRC] \(pick.label): TTML came back empty")
            throw LyricsError.noSuchSong
        }

        guard let dto = Self.makeDto(fromTTML: ttml) else {
            writeDebugLog("[LRC] \(pick.label): TTML parsed to no lines")
            throw LyricsError.noSuchSong
        }

        let credited = Self.creditedForLyricsBody(dto, source: pick.url)

        writeDebugLog("[LRC] \(pick.label): \(credited.lines.count) line(s)")
        return credited
    }

    /// 按**正文来自哪一家**写署名。
    ///
    /// 搜索结果里的 `lyricsUrl` 指向 lrc.red 的 `/s/<isrc>.ttml` —— 索引与正文是同一家。
    /// lrc.red 的条款要求「凡是展示其数据的地方都要有可见的、带链接的署名」，
    /// 而署名位置只有两处（听歌页歌手行 / 注入 payload 的 `providedBy`），都读
    /// `providerName` 与 `providerURL` ⇒ 正文来自它时这两项必须写它，否则屏幕上
    /// 一个 lrc.red 的字都没有。
    ///
    /// `lyricsUrl` 指向别的主机时保持原样：那种情况没有这条义务，
    /// 而把署名改写成 lrc.red 等于给一家没提供数据的站点署名。
    private static func creditedForLyricsBody(_ dto: LyricsDto, source: URL) -> LyricsDto {
        guard LyricsSourceHTTP.isLrcRed(host: source.host) else { return dto }

        var credited = dto
        credited.providerName = lyricsBodyProviderName
        credited.providerURL = lyricsBodySiteURL
        credited.providerCredit = lyricsBodyProviderName
        return credited
    }

    // MARK: - 按 ISRC 直查

    /// 用 ISRC 直查这一条录音的词。
    ///
    /// 接口认 `isrc=`（不带参数打根路径时它自己会回 `provide one of: q / isrc /
    /// track(+artist)`），回包形状与按名字搜**完全一样**，所以候选处理走同一套。
    ///
    /// ⚠️ 这里**不跑** `fitting` 那三道闸：ISRC 相等就是同一条录音，再拿标题去比
    /// 只会因为一个后缀把它挡掉。但 `timing_type` 那一档排序照旧（同一份录音可能有
    /// 逐字与逐行两条记录）。
    private static func lyrics(byISRC query: LyricsSearchQuery) throws -> LyricsDto {
        guard let isrc = query.isrc?.trimmingCharacters(in: .whitespacesAndNewlines),
              !isrc.isEmpty else {
            throw LyricsError.noSuchSong
        }

        guard var components = URLComponents(string: endpoint) else {
            throw LyricsError.decodingError
        }
        components.queryItems = [URLQueryItem(name: "isrc", value: isrc)]

        guard let url = components.url else { throw LyricsError.decodingError }

        guard let payload = LyricsSourceHTTP.getJSON(url, tag: "LRC"),
              let rows = LyricsSourceHTTP.dig(payload, ["results"]) as? [Any] else {
            writeDebugLog("[LRC] isrc \(isrc): search returned no results array")
            throw LyricsError.noSuchSong
        }

        let candidates = rows.compactMap { candidate(from: $0) }
        // 逐字优先，其次保持接口给的顺序 —— 同一份录音可能同时有逐字与逐行两条记录。
        guard let pick = candidates.first(where: { $0.wordTimed }) ?? candidates.first else {
            writeDebugLog("[LRC] isrc \(isrc): no candidate")
            throw LyricsError.noSuchSong
        }

        writeDebugLog("[LRC] isrc \(isrc): picking \(pick.label)")

        guard let ttml = LyricsSourceHTTP.getText(pick.url, tag: "LRC"), !ttml.isEmpty else {
            writeDebugLog("[LRC] isrc \(isrc) \(pick.label): TTML came back empty")
            throw LyricsError.noSuchSong
        }

        guard let dto = makeDto(fromTTML: ttml) else {
            writeDebugLog("[LRC] isrc \(isrc) \(pick.label): TTML parsed to no lines")
            throw LyricsError.noSuchSong
        }

        writeDebugLog("[LRC] isrc \(isrc) \(pick.label): \(dto.lines.count) line(s)")
        return creditedForLyricsBody(dto, source: pick.url)
    }

    // MARK: - 搜索

    private static func searchURL(title: String, artist: String, query: LyricsSearchQuery) -> URL? {
        var components = URLComponents(string: endpoint)
        var items = [
            URLQueryItem(name: "track", value: title),
            URLQueryItem(name: "artist", value: artist)
        ]

        // `duration` 是**秒**（接口的 `duration` 字段也是秒）。
        if let durationMs = query.durationMs, durationMs > 0 {
            items.append(URLQueryItem(name: "duration", value: String(durationMs / 1000)))
        }
        if let album = query.albumTitle, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }

        components?.queryItems = items
        return components?.url
    }

    // MARK: - 候选
    //
    // 一条搜索结果。`seconds` 为 nil 表示接口没给时长（排序时当作最不接近）。
    private struct Candidate {
        let url: URL
        let trackName: String
        let artistName: String
        let seconds: Int?
        let wordTimed: Bool
        let isrc: String?

        /// 没有就用 URL 最后一段。
        var label: String { isrc ?? url.lastPathComponent }
    }

    private static func candidate(from row: Any) -> Candidate? {
        guard let entry = row as? [String: Any],
              let raw = entry["lyricsUrl"] as? String,
              !raw.isEmpty,
              let url = URL(string: raw) else { return nil }

        let seconds = (entry["duration"] as? NSNumber)?.intValue

        return Candidate(
            url: url,
            trackName: entry["track_name"] as? String ?? "",
            artistName: entry["artist_name"] as? String ?? "",
            seconds: (seconds ?? 0) > 0 ? seconds : nil,
            wordTimed: (entry["timing_type"] as? String) == "word",
            isrc: entry["isrc"] as? String
        )
    }

    /// 过三道闸，再按 (逐字优先, 时长差更小) 排好。第一条就是最该用的那条。
    private static func fitting(_ candidates: [Candidate], for query: LyricsSearchQuery) -> [Candidate] {
        let wantedTitles = Set(
            ([query.title] + query.titleVariants)
                .map { LyricsMatch.key($0) }
                .filter { !$0.isEmpty }
        )
        let artists = query.allArtistNames
        let trackMs = query.durationMs

        let passing = candidates.filter { candidate in
            guard Self.titlesMatch(LyricsMatch.key(candidate.trackName), wanted: wantedTitles) else {
                return false
            }
            guard artists.contains(where: { LyricsMatch.sameArtist(candidate.artistName, $0) }) else {
                return false
            }
            let candidateMs = candidate.seconds.map { $0 * 1000 }
            return LyricsMatch.lengthMatches(
                candidateMs,
                trackMs,
                slackMs: lengthToleranceSeconds * 1000
            )
        }

        return passing.sorted { lhs, rhs in
            if lhs.wordTimed != rhs.wordTimed { return lhs.wordTimed }
            return offset(lhs, trackMs) < offset(rhs, trackMs)
        }
    }

    /// 曲名是否同一首。
    ///
    /// 主判据是**全等**（去标点后）。唯一的放宽是合作署名：Apple 常把 `feat.` 写进标题
    /// （`Song (feat. X)`），Spotify 有时只在艺人字段里写 —— 归一化后是 `songfeatx` 与
    /// `song`，全等会把同一首歌判成两首。所以允许"多出来的一段以 `feat` / `ft` 开头"。
    ///
    /// 不放宽版本后缀：`Song (Live)` / `Song (Remix)` 归一化后多出来的是 `live` / `remix`，
    /// 那正是最常配错的一类，必须挡在外面。
    private static func titlesMatch(_ candidateKey: String, wanted: Set<String>) -> Bool {
        guard !candidateKey.isEmpty else { return false }
        if wanted.contains(candidateKey) { return true }

        for key in wanted {
            let longer = key.count >= candidateKey.count ? key : candidateKey
            let shorter = key.count >= candidateKey.count ? candidateKey : key
            guard longer.hasPrefix(shorter), longer.count > shorter.count else { continue }

            let extra = longer.dropFirst(shorter.count)
            if extra.hasPrefix("feat") || extra.hasPrefix("ft") { return true }
        }
        return false
    }

    /// 与曲目的时长差（毫秒）。缺任一侧就是 `.max`，排在所有能算出差值的候选后面。
    private static func offset(_ candidate: Candidate, _ trackMs: Int?) -> Int {
        guard let seconds = candidate.seconds, let trackMs, trackMs > 0 else { return .max }
        return abs(seconds * 1000 - trackMs)
    }

    // MARK: - 解析
    //
    // TTML → dto。解析与映射与 AMLL / Apple Music 官方那两条线**共用同一套**代码。
    private static func makeDto(fromTTML ttml: String) -> LyricsDto? {
        guard let parsed = try? AmllTtmlParser.parse(ttml) else { return nil }
        let dto = AmllLyricsMapper.makeDto(parsed, logTag: "LRC")
        return dto.lines.isEmpty ? nil : dto
    }
}
