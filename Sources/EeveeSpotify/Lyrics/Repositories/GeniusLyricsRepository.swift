import Foundation

class GeniusLyricsRepository: LyricsRepository {
    private let jsonDecoder: JSONDecoder
    private let apiUrl = "https://api.genius.com"
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpAdditionalHeaders = [
            "X-Genius-iOS-Version": "6.21.0",
            "X-Genius-Logged-Out": "true",
            "User-Agent": "Genius/1109 \(URLSessionHelper.CFNetworkVersion) \(URLSessionHelper.DarwinVersion)"
        ]

        session = URLSession(configuration: configuration)

        jsonDecoder = JSONDecoder()
        jsonDecoder.keyDecodingStrategy = .convertFromSnakeCase
    }

    /// 一次请求的产物。
    ///
    /// 为什么要带着 `statusCode` / `bodyHead` 一起回传：`Search returned 0 hit(s)`
    /// 这一句以前既可能是"Genius 真没这首歌"，也可能是"接口根本没答上来（401/429/5xx）
    /// 或返回了别的形状"。
    /// 就没法判断是哪一种 —— 只有状态码能分开这两件事。
    private struct GeniusHTTPResult {
        let response: GeniusDataResponse?
        let statusCode: Int
        let bodyHead: String
    }

    private func perform(
        _ path: String,
        query: [String:Any] = [:]
    ) throws -> GeniusHTTPResult {
        var stringUrl = "\(apiUrl)\(path)"

        if !query.isEmpty {
            let queryString = query.queryString
            stringUrl += "?\(queryString)"
        }

        // 以前这里是 `URL(string:)!` —— 查询里带空格/特殊字符时崩在设备上，
        // 改成显式抛错，至少留一行。
        guard let url = URL(string: stringUrl) else {
            writeDebugLog("[Genius] Invalid URL for \(path): \(stringUrl)")
            throw LyricsError.decodingError
        }

        let request = URLRequest(url: url)

        let semaphore = DispatchSemaphore(value: 0)
        var data: Data?
        var httpResponse: HTTPURLResponse?
        var error: Error?

        let task = session.dataTask(with: request) { body, response, err in
            error = err
            data = body
            httpResponse = response as? HTTPURLResponse
            semaphore.signal()
        }

        task.resume()

        // Bound every request so a hung Genius connection cannot stall lyrics
        // loading forever (and, with candidate fallback, never yields lyrics).
        if semaphore.wait(timeout: .now() + 10) == .timedOut {
            task.cancel()
            writeDebugLog("[Genius] \(path) timed out after 10s")
            throw LyricsError.unknownError
        }

        if let error = error {
            writeDebugLog("[Genius] \(path) transport error: \(error)")
            throw error
        }

        let statusCode = httpResponse?.statusCode ?? 0
        let bodyHead = data.flatMap {
            String(data: $0.prefix(300), encoding: .utf8)
        } ?? "<no body>"

        // 非 200 一定要留痕（断言被限流 / 需要 token / 网关错误都长这样）。
        if statusCode != 200 {
            writeDebugLog(
                "[Genius] \(path) HTTP \(statusCode) len=\(data?.count ?? 0) body=\(bodyHead)"
            )
        }

        if statusCode == 429 {
            writeDebugLog("[Genius] \(path) rate limited (HTTP 429)")
            throw LyricsRequestLimitError()
        }

        guard let data = data,
              let rootResponse = try? jsonDecoder.decode(GeniusRootResponse.self, from: data) else {
            writeDebugLog(
                "[Genius] \(path) decode failed — HTTP \(statusCode) len=\(data?.count ?? 0) body=\(bodyHead)"
            )
            throw LyricsError.decodingError
        }

        return GeniusHTTPResult(
            response: rootResponse.response,
            statusCode: statusCode,
            bodyHead: bodyHead
        )
    }


    private func searchSong(_ query: String) throws -> [GeniusHit] {
        let result = try perform("/search/song", query: ["q": query])

        guard case .sections(let sectionsResponse)? = result.response else {
            writeDebugLog(
                "[Genius] /search/song returned a non-sections shape — HTTP \(result.statusCode) body=\(result.bodyHead)"
            )
            throw LyricsError.decodingError
        }

        // Genius may return more than one section. Do not discard hits from later sections.
        return sectionsResponse.sections.flatMap(\.hits)
    }

    private func getSongInfo(_ songId: Int) throws -> GeniusSong {
        let result = try perform("/songs/\(songId)", query: ["text_format": "plain"])

        guard case .song(let songResponse)? = result.response else {
            writeDebugLog(
                "[Genius] /songs/\(songId) returned a non-song shape — HTTP \(result.statusCode) body=\(result.bodyHead)"
            )
            throw LyricsError.decodingError
        }

        return songResponse.song
    }

    /// 从命中池里挑一条**核对得上**的，挑不到就是没命中。
    ///
    /// 以前这里是"标题包含就取第一个命中的，否则取第一个结果"（信任 Genius 相关度）。
    /// 那等于把"搜到过什么"当成"这首歌叫什么" —— 一首没人唱词的歌（纯音乐 / 还没填词）
    /// 会因此拿到**别人的词**，而且用户看不出来。
    ///
    /// 两道判据的强弱是**故意不同**的：
    /// · **标题同录音**是硬门 —— 版本描述词不一致（纯音乐 / Live / 伴奏）就不是这首歌，
    ///   这正是"去括号再搜一次"最容易拿错的那一类；
    /// · **歌手**只用来排优先级。Genius 的署名常与 Spotify 不同文字
    ///   （`周杰伦` vs `Jay Chou`），拿它当硬门会让这一整个语种的歌取不到词。
    private func mostRelevantHitResult(
        hits: [GeniusHit],
        query: LyricsSearchQuery
    ) -> GeniusHitResult? {
        let results = hits.map { $0.result }

        let byTitle = results.filter { LyricsMatch.sameRecording($0.title, query.title) }

        guard !byTitle.isEmpty else {
            writeDebugLog(
                "[Genius] No hit is the same recording as \"\(query.title)\""
                    + " (\(results.count) hit(s)) — noSuchSong"
            )
            return nil
        }

        // 歌手对得上的优先；一条都没有就用标题对得上的那批（并留一行，便于判读）。
        let artistVerified = byTitle.filter { LyricsMatch.sameArtist($0.artistNames, query.primaryArtist) }

        if artistVerified.isEmpty {
            writeDebugLog(
                "[Genius] \(byTitle.count) hit(s) match the title, none matches the artist"
                    + " \"\(query.primaryArtist)\" — taking the title match"
            )
        }

        let pool = artistVerified.isEmpty ? byTitle : artistVerified

        // 同样过核对的候选里，优先"标题逐字相同"的那一条（`sameRecording` 允许
        // `(Explicit)` / `(2020 Remaster)` 这类发行标签不同）。
        let exact = pool.filter {
            LyricsMatch.key($0.title) == LyricsMatch.key(query.title)
        }

        return exact.first ?? pool.first
    }

    /// 第一枪（`标题 + 歌手`）0 命中时的第二枪：只拿标题搜，但**必须有一条命中歌手名**
    /// 才采用。
    ///
    /// 依据：`标题 + 歌手`这种拼接查询在
    /// Genius 上会整条 0 命中 —— `Notes of Color / Yono`、`Inferno Rise / IKAN`、
    /// `MONTAGEM NUAR / LXNGVX` 都是这样，而 0 命中当前就等于"这首歌没词"（直接占位）。
    /// 所以只在这一枪已经失败的分支上
    /// 多打一次请求，不影响任何现在能出词的歌。
    ///
    /// 为什么要卡歌手：Genius 只按标题对齐会张冠李戴（同名歌太多），
    /// 与仓库里其它源的口径一致 ——"猜错比没有更糟"
    /// （见 `AmllTtmlLyricsRepository` 顶部注释）。
    private func titleOnlyHits(
        strippedTitle: String,
        primaryArtist: String
    ) throws -> [GeniusHit] {
        guard !strippedTitle.isEmpty, !primaryArtist.isEmpty else { return [] }

        let hits = try searchSong(strippedTitle)
        writeDebugLog("[Genius] Title-only retry returned \(hits.count) hit(s)")

        let artistMatched = hits.filter {
            $0.result.artistNames.containsInsensitive(primaryArtist)
        }

        guard !artistMatched.isEmpty else {
            writeDebugLog(
                "[Genius] Title-only retry matched no artist — ignored (a wrong match is worse than nothing)"
            )
            return []
        }

        return artistMatched
    }

    /// 日志用：把 `lyrics.plain` 的开头压成**一行**（换行转义），空串给 `<empty>`。
    ///
    /// 只用于 `No usable lyrics` 那条诊断 —— 要能一眼看出是"空词"、"只有标注"还是"别的歌"。
    private static func romanizationWanted(for language: String) -> Bool {
        let defaults = UserDefaults.standard
        if language == "ja" {
            return defaults.bool(forKey: NgzhwmSettingsViewModel.japaneseRomanizationKey)
        }
        if language == "ko" {
            return defaults.bool(forKey: NgzhwmSettingsViewModel.koreanRomanizationKey)
        }
        if language == "z1" || language.contains("zh") {
            return defaults.bool(forKey: NgzhwmSettingsViewModel.chineseRomanizationKey)
        }
        return false
    }

    private func plainHeadForLog(_ plain: String, limit: Int = 120) -> String {
        guard !plain.isEmpty else { return "<empty>" }

        let head = String(plain.prefix(limit))
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")

        return plain.count > limit ? "\(head)…" : head
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        writeDebugLog("[Genius] Fetching lyrics for \"\(query.title)\" - \(query.primaryArtist)")
        let strippedTitle = query.title.strippedTrackTitle
        let keyword = "\(strippedTitle) \(query.primaryArtist)"
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 第一枪：`标题 + 歌手`（既有行为，不动）。
        var hits = try searchSong(keyword)
        writeDebugLog("[Genius] Search returned \(hits.count) hit(s)")

        if hits.isEmpty {
            // 第二枪：只拿标题再搜（必须命中歌手）。见 `titleOnlyHits` 的说明。
            hits = try titleOnlyHits(
                strippedTitle: strippedTitle,
                primaryArtist: query.primaryArtist
            )
        }

        guard !hits.isEmpty else {
            writeDebugLog("[Genius] No usable hits for either query — noSuchSong")
            throw LyricsError.noSuchSong
        }

        guard let song = mostRelevantHitResult(hits: hits, query: query) else {
            throw LyricsError.noSuchSong
        }

        // 选中的是哪一条 —— **成功与否都打**。
        //
        // 以前只有成功路径的 `[Genius] Using "…" — N line(s)` 留下标题，失败路径什么都不留：
        // （`No usable lyrics`），看不出那条命中**是不是这首歌**、也看不出它的词页是不是空的。
        writeDebugLog(
            "[Genius] Chosen hit: id=\(song.id)"
                + " title=\"\(song.title)\" artist=\"\(song.artistNames)\""
        )

        let songInfo = try getSongInfo(song.id)

        // 取到的那份词页要**再核对一次标题**：下面交出去的是它，不是搜索命中那一条。
        // 歌手不再当硬门（理由见 `mostRelevantHitResult`），所以这里只核标题；
        // 两个字段都是可选的 —— 响应没带就跳过这一道，带了就必须对得上。
        if let songTitle = songInfo.title,
           !LyricsMatch.sameRecording(songTitle, query.title) {
            writeDebugLog(
                "[Genius] Fetched song \"\(songTitle)\" is a different recording of"
                    + " \"\(query.title)\" — noSuchSong"
            )
            throw LyricsError.noSuchSong
        }

        // When romanization is wanted, the fetched song's edition links name its
        // romanization directly. The link comes from an already-verified song, so
        // following it cannot attach another track's lyrics.
        var lyricsInfo = songInfo
        var hasFoundRomanizedLyrics = false
        if Self.romanizationWanted(for: songInfo.language),
           let link = songInfo.translationSongs?.first(where: {
               $0.language == "romanization" && $0.lyricsState == "complete"
           }),
           let romanizedInfo = try? getSongInfo(link.id) {
            lyricsInfo = romanizedInfo
            hasFoundRomanizedLyrics = true
            writeDebugLog("[Genius] Followed translation_songs to the romanized edition \(link.id) for \(query.title)")
        }

        let plainLines = lyricsInfo.lyrics.plain.components(separatedBy: .newlines)
        // 「更激进的删除歌词标注术语」（歌词页 Genius 一节的开关，默认关）：
        // 打开后凡是整行被 `[]` 包住的都删，不再要求括号里落在白名单上。
        // **只有这一处**传 true —— 别的源的 `[]` 是时间轴 / 转写标记。
        let mappedLines = LyricsMarkerFilter.mapLyricsLines(
            plainLines,
            aggressive: UserDefaults.experimentsOptions.aggressiveMarkerRemoval
        )

        // 不把上游「空歌词 → 纯音乐占位」的 bug 带过来：无有效歌词就抛查无此歌。
        guard !mappedLines.isEmpty else {
            // 三种情况以前共用同一句 `No usable lyrics`，没法区分：
            // · `plain` 是空串（Genius 有页面但没填词）；
            // · 整页只有 `[Instrumental]` / `[Chorus]` 这类标注，被 mapLyricsLines 全过滤掉；
            // · 匹配到的压根是另一首同名歌。
            // 原始字符数 / 原始行数 / 开头 120 字符一起打出来，一次复现就能定性。
            writeDebugLog(
                "[Genius] No usable lyrics — plain \(lyricsInfo.lyrics.plain.count) char(s),"
                    + " raw \(plainLines.count) line(s), kept \(mappedLines.count),"
                    + " head=\(plainHeadForLog(lyricsInfo.lyrics.plain))"
            )
            throw LyricsError.noSuchSong
        }

        var romanization = LyricsRomanizationStatus.original
        if hasFoundRomanizedLyrics {
            romanization = .romanized
        } else if lyricsInfo.language.isCanBeRomanizedLanguage {
            romanization = .canBeRomanized
        }

        writeDebugLog("[Genius] Using \"\(song.title)\" — \(mappedLines.count) line(s)")
        var dto = LyricsDto(
            lines: mappedLines.map { LyricsLineDto(content: $0) },
            timeSynced: false,
            romanization: romanization,
            languageCode: lyricsInfo.language
        )
        // Genius 的词页开头偶有「作词 : X」这类制作信息行 —— 那是曲目元信息，
        // 正文那边由 `LyricsMarkerFilter` 统一剔掉，不拿来当署名。
        return dto
    }
}
