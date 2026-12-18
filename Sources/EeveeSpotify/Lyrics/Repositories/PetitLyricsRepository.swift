import Foundation

class PetitLyricsRepository: LyricsRepository {
    private let url = "https://p1.petitlyrics.com/api/GetPetitLyricsData.php"
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpAdditionalHeaders = [
            "Content-Type": "application/x-www-form-urlencoded"
        ]
        
        session = URLSession(configuration: configuration)
    }
    
    private func perform(_ data: [String: Any]) throws -> PetitResponse {
        var finalData = data

        finalData["clientAppId"] = "p1110417"
        finalData["terminalType"] = 10
        
        var request = URLRequest(url: URL(string: url)!)
        
        request.httpMethod = "POST"
        request.httpBody = finalData.queryString.data(using: .utf8)

        let semaphore = DispatchSemaphore(value: 0)
        var payload: Data?
        var statusCode = 0
        var error: Error?

        let task = session.dataTask(with: request) { responseData, response, err in
            error = err
            payload = responseData
            statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            semaphore.signal()
        }

        task.resume()
        semaphore.wait()

        if let error = error {
            throw error
        }

        if statusCode == 429 {
            writeDebugLog("[Petit] rate limited (HTTP 429)")
            throw LyricsRequestLimitError()
        }

        guard let responseData = payload else {
            throw LyricsError.decodingError
        }

        guard let response = try? XMLDecoder().decode(PetitResponse.self, from: responseData) else {
            throw LyricsError.decodingError
        }

        return response
    }
    
    
    /// 回包这条是不是我们要的那首。
    ///
    /// Petit 的服务端搜索比较严（标题与歌手是 AND），但它的答案以前是**原样采用**的。
    /// 现在歌名必须同录音（版本描述词算身份），否则按未命中处理。
    ///
    /// **歌手不当门**：服务端已经按 `key_artist` 筛过；而 `sameArtist` 是"去掉标点后
    /// 互相包含"，跨文字的同一个人（`周杰伦` / `Jay Chou`）会被判成不同。
    private func songMatchesQuery(_ song: PetitSong, query: LyricsSearchQuery) -> Bool {
        guard LyricsMatch.sameRecording(song.title, query.title) else { return false }
        guard let durationMs = song.duration, durationMs > 0 else { return true }
        return LyricsMatch.durationsCompatible(
            querySeconds: query.durationSeconds,
            candidateSeconds: durationMs / 1000
        )
    }

    private func songIsQueryRecording(_ song: PetitSong, query: LyricsSearchQuery) -> Bool {
        guard let wanted = query.isrc, !wanted.isEmpty,
              let candidate = song.isrc, !candidate.isEmpty else {
            return false
        }
        return candidate.caseInsensitiveCompare(wanted) == .orderedSame
    }

    private func songVerifiedForAdoption(_ song: PetitSong, query: LyricsSearchQuery, adoptedByIsrc: Bool) -> Bool {
        if songMatchesQuery(song, query: query) {
            return true
        }
        guard adoptedByIsrc, query.title.isEmpty else {
            return false
        }
        return songIsQueryRecording(song, query: query)
    }

    private func searchSongByIsrc(_ query: LyricsSearchQuery) throws -> PetitSong? {
        let response = try perform(["key_isrc": query.isrc ?? ""])
        return response.songs.first {
            songIsQueryRecording($0, query: query)
                && songVerifiedForAdoption($0, query: query, adoptedByIsrc: true)
        }
    }

    private func searchSong(_ query: LyricsSearchQuery) throws -> PetitSong {
        let response = try perform(
            ["key_title": query.title, "key_artist": query.primaryArtist, "max_count": 1]
        )
        
        guard let song = response.songs.first else {
            throw LyricsError.noSuchSong
        }

        guard songMatchesQuery(song, query: query) else {
            writeDebugLog(
                "[Petit] Search result \"\(song.title)\" / \(song.artist ?? "?") failed verification"
                    + " against \"\(query.title)\" / \(query.primaryArtist) — treating as a miss"
            )
            throw LyricsError.noSuchSong
        }
        
        return song
    }
    
    
    private func getSong(_ lyricsId: Int, availableLyricsType: PetitLyricsType) throws -> PetitSong {
        var lyricsType: PetitLyricsType
        
        if availableLyricsType == .linesSynced {
            lyricsType = .plain
        }
        else {
            lyricsType = availableLyricsType
        }
        
        let response = try perform(
            ["key_lyricsId": lyricsId, "lyricsType": lyricsType.rawValue]
        )
        
        guard let song = response.songs.first else {
            throw LyricsError.noSuchSong
        }
        
        return song
    }
    
    
    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        writeDebugLog("[Petit] Fetching lyrics for \"\(query.title)\" - \(query.primaryArtist)")
        var adoptedByIsrc = false
        let searchResult: PetitSong

        if let isrc = query.isrc, !isrc.isEmpty, let hit = try searchSongByIsrc(query) {
            searchResult = hit
            adoptedByIsrc = true
            writeDebugLog("[Petit] ISRC lookup adopted lyricsId \(hit.lyricsId) for \(isrc)")
        } else {
            searchResult = try searchSong(query)
        }

        let song = try getSong(
            searchResult.lyricsId,
            availableLyricsType: searchResult.availableLyricsType
        )

        // 取回来的那条要**再核对一次**：下面交出去的是它的词，不是搜索命中那一条。
        guard songVerifiedForAdoption(song, query: query, adoptedByIsrc: adoptedByIsrc) else {
            writeDebugLog(
                "[Petit] Fetched song \"\(song.title)\" / \(song.artist ?? "?") failed verification"
                    + " against \"\(query.title)\" / \(query.primaryArtist) — treating as a miss"
            )
            throw LyricsError.noSuchSong
        }

        let credits = Self.contributors(searchResult: searchResult, song: song)
        
        guard let lyricsData = Data(base64Encoded: song.lyricsData) else {
            throw LyricsError.decodingError
        }
        
        switch song.lyricsType {
            
        case .wordsSynced:
            guard let lyrics = try? XMLDecoder().decode(PetitLyricsData.self, from: lyricsData) 
            else {
                throw LyricsError.decodingError
            }

            if !Self.didDumpRawXml {
                Self.didDumpRawXml = true
                if let xml = String(data: lyricsData, encoding: .utf8) {
                    writeDebugLog("[Petit] raw XML head: \(xml.prefix(1000))")
                }
            }
            
            // Petit 的 starttime/endtime 单位不稳定：行起始时间永远是毫秒（首词 starttime 即绝对 ms），
            // 但词时间在「厘秒格式」下是「相对行首的厘秒差」（存的整数值 = 行首 + 厘秒差，未 ×10）。
            //
            // **单位是逐行混用的**。
            // 同一份 XML 里第 1 行每字 80（毫秒，80ms/字），第 2 行起每字 15 / 5（厘秒，
            // 150ms / 50ms/字）。旧代码拿**整首**所有词间隔的中位数（5）判成"厘秒"，
            // 于是第 1 行被 ×10 拉成 11.3 秒，压过第 2 行的 7.88 秒 ⇒ 两行同时亮、
            // 逐词前沿也整体错位。单位必须**按行**判，行首始终按毫秒。
            let timedLines = lyrics.lines.filter { line in
                if !line.linestring.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                // `linestring` 空、但词元素里真有字（异常形态）⇒ 保留，别误删一句。
                return line.words.contains { word in
                    !(word.wordstring ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            }
            // 把"压在前一行尾巴上的短句"并回前一行。
            //
            // yanaginagi「終わりの世界から」里第 2 行「よ」被单独成行、起点写成 8120ms，
            // 而第 1 行按厘秒换算要到 10280ms 才唱完 ⇒ 两行同时亮。这种"≤3 字、≤2 词、
            // 且起点落在前一行内部超过 0.5s"的行几乎都是上传者拆句/起点填错，
            // 并回前一行后逐词时间轴正好接上（前一行末尾 = 短句起点），也不会再有两行同亮。
            let mergedLines = Self.mergeShortOverlaps(timedLines)
            let mergedCount = timedLines.count - mergedLines.count
            if mergedCount > 0 {
                writeDebugLog("[Petit] merged \(mergedCount) short overlapping line(s) into the previous line")
            }
            let centiLineCount = mergedLines.filter { Self.isCentiseconds($0) }.count
            if centiLineCount > 0 {
                writeDebugLog(
                    "[Petit] time unit: \(centiLineCount)/\(mergedLines.count) line(s) use centiseconds"
                        + " (decided per line; line starts stay in milliseconds)"
                )
            } else {
                writeDebugLog("[Petit] time unit: milliseconds (all \(mergedLines.count) line(s))")
            }

            // 诊断：首末行时间跨度（行起始 = 毫秒，不乘任何系数）
            if let firstLine = mergedLines.first?.words.first?.starttime,
                let lastLine = mergedLines.last?.words.first?.starttime
            {
                writeDebugLog("[Petit] line span: first=\(firstLine)ms last=\(lastLine)ms (\(lyrics.lines.count) lines)")
            }

            let wordByWordEnabled = NgzhwmSettingsViewModel.isWordByWordLyricsEnabled
            // 这一首的词轴值不值得用：见 `wordTimingCoverage`。不可信就整首退回行级 ——
            // 否则逐字高亮一两秒扫完，剩下的时间被间奏判定当成"没人唱"，
            // 每两句之间都冒出呼吸点。
            //
            // 退回行级只是把作者给的词轴丢掉，不等于整首失去逐字：开着「伪逐字」时
            // `LyricLinesAdapter` 只看"这一行有没有作者音节"，没有就按估算重新铺一遍。
            let coverage = Self.wordTimingCoverage(mergedLines)
            let unreliable = coverage < Self.minimumWordTimingCoverage
            let preserveWords = wordByWordEnabled && !unreliable
            if wordByWordEnabled && unreliable {
                writeDebugLog(
                    "[Petit] word timing covers \(Int(coverage * 100))% of a line (median) — line-level fallback"
                )
            }
            // 「Petit 会返回空白行歌词 ⇒ AM 呼吸灯过后（间奏）
            // 是一行空白而不是下一行歌词」。
            //
            // Petit 的 wordsSynced 里，间奏/段落之间常夹着 `linestring` 为空（或纯空白）的
            // **行**；这些行通常还带一个 word 时间戳 ⇒ `LyricsLineDto.isBlankForDisplay`
            // 认不出它们（它只在"没有词级数据"时才算空白行），DTO 那层的统一筛空行也就漏过去了。
            // 这里在**源头**按 `linestring` 丢掉：间奏交给 AM 那边按"行与行之间的时间间隙"
            // 推出来的三个呼吸点，不交给一行空白。
            let droppedBlankLines = lyrics.lines.count - mergedLines.count - mergedCount
            if droppedBlankLines > 0 {
                writeDebugLog("[Petit] dropped \(droppedBlankLines) blank line(s) (no text)")
            }
            writeDebugLog("[Petit] Words-synced lyrics — \(mergedLines.count) line(s)\(preserveWords ? " (word-by-word preserved)" : "")")
            var dto = LyricsDto(
                lines: mergedLines.map {
                    LyricsLineDto(
                        content: $0.linestring,
                        offsetMs: $0.words.first?.starttime,
                        words: preserveWords ? Self.wordDto(for: $0) : nil
                    )
                },
                timeSynced: true,
                romanization: mergedLines.map { $0.linestring }.canBeRomanized
                    ? .canBeRomanized
                    : .original
            )
            dto.providerContributors = credits
            return dto
            
        case .plain:
            let stringLyrics = String(data: lyricsData, encoding: .utf8)!
            // 同上 —— 纯文本也先丢掉空白行（DTO 那层也会做，这里顺手
            // 一起做，保证"空白行不进 payload"这条在源头就成立）。
            let lines = stringLyrics.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            writeDebugLog("[Petit] Plain lyrics — \(lines.count) line(s)")
            var dto = LyricsDto(
                lines: lines.map { LyricsLineDto(content: $0) },
                timeSynced: false,
                romanization: lines.canBeRomanized ? .canBeRomanized : .original
            )
            dto.providerContributors = credits
            return dto
            
        default:
            throw LyricsError.decodingError
        }
    }

    // MARK: - 署名
    //
    // `<song>` 节点里有两条**曲目元信息**，与"这份词条是谁做的"必须分开：
    // · `writer` = 作詞者（词是谁写的）—— 曲目元信息，**不参与署名**；
    // · `postUserName` = 把词条投到 PetitLyrics 的账号 ⇒ `.uploader`。
    //
    // 搜索与取词两个接口回的节点形状相同，但**取词那一次可能缺字段** ⇒ 逐字段回退到搜索结果。
    // 官方词条的投稿者固定写作 `PetitLyrics`（那一栏不是一个真人）⇒ 按名字过滤掉，
    // 否则每一首官方 J-POP 词下面都会挂一个"上传者 PetitLyrics"。
    private static let officialPosterName = "PetitLyrics"

    private static func contributors(
        searchResult: PetitSong,
        song: PetitSong
    ) -> [LyricsContributor] {
        var contributors: [LyricsContributor] = []

        let poster = (searchResult.postUserName ?? song.postUserName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !poster.isEmpty, poster != Self.officialPosterName {
            contributors.append(LyricsContributor(role: .uploader, name: poster, url: nil))
        }

        writeDebugLog(
            "[Petit] credits — poster=\(poster.isEmpty ? "nil" : poster),"
                + " \(contributors.count) kept"
        )
        return contributors
    }

    private static var didDumpRawXml = false
    private static var didLogDegenerate = false
    private static var didLogTextMismatch = false

    /// 检测**这一行**词级时间轴的单位：部分行是厘秒(1/100s)，部分行是毫秒。
    ///
    /// 原来按整首所有词的间隔中位数判，而 Petit 的上传数据**会在同一首里
    /// 逐行混用单位**（yanaginagi「終わりの世界から」第 1 行 80ms/字，第 2 行起 15/5，
    /// 即 150ms / 50ms/字）。整首判成厘秒会把第 1 行拉长 10 倍、压到下一行上。
    ///
    /// 依据仍然只有一条：毫秒解释下中位数 < 50ms 相当于 >20 字/秒，人声不可能 ⇒ 实为厘秒。
    /// 单词行没有间隔可判，按毫秒（行首本身就是绝对毫秒，至少不会错到 10 倍）。
    private static func isCentiseconds(_ line: PetitLyricsLine) -> Bool {
        // 合并过的行：词时间已经是绝对毫秒，不能再按原始单位换算。
        guard !line.isNormalized else { return false }
        let starts = line.words.map { $0.starttime }
        guard starts.count > 1 else { return false }
        var gaps: [Int] = []
        for index in 1..<starts.count {
            let gap = starts[index] - starts[index - 1]
            if gap > 0 { gaps.append(gap) }
        }
        guard !gaps.isEmpty else { return false }
        let sorted = gaps.sorted()
        return sorted[sorted.count / 2] < 50
    }

    /// 把一个词的时间换算成绝对毫秒（按它所在行的单位）。
    private static func absoluteWord(
        _ word: PetitLyricsWord,
        in line: PetitLyricsLine
    ) -> PetitLyricsWord {
        let base = line.words.first?.starttime ?? 0
        let centi = isCentiseconds(line)
        func convert(_ raw: Int) -> Int {
            centi ? base + (raw - base) * 10 : raw
        }
        return PetitLyricsWord(
            starttime: convert(word.starttime),
            endtime: word.endtime.map { convert($0) },
            chanum: word.chanum,
            wordstring: word.wordstring
        )
    }

    /// 这一行按自己的单位换算后，最后一个词结束的绝对毫秒。
    private static func lineEndMs(_ line: PetitLyricsLine) -> Int {
        guard let first = line.words.first else { return 0 }
        guard let last = line.words.last else { return first.starttime }
        let base = first.starttime
        let raw = last.endtime ?? last.starttime
        return isCentiseconds(line) ? base + (raw - base) * 10 : raw
    }

    /// 把"压在前一行尾巴上的短句"并回前一行（判据见调用点）。
    ///
    /// 只处理 **≤3 字 / ≤2 词 / 起点落在前一行内部超过 0.5s** 的行 —— 这是上传者拆句
    /// 或把行首填成上一句开头的典型形态。并入时把短句的每个词平移到前一行末尾，
    /// 逐词时间轴正好接上，`linestring` 也拼成完整的一句。
    private static func mergeShortOverlaps(_ lines: [PetitLyricsLine]) -> [PetitLyricsLine] {
        var result: [PetitLyricsLine] = []
        for line in lines {
            guard let previous = result.last else {
                result.append(line)
                continue
            }
            let previousEnd = lineEndMs(previous)
            guard let lineStart = line.words.first?.starttime,
                  lineStart < previousEnd,
                  previousEnd - lineStart > 500 else {
                result.append(line)
                continue
            }
            let text = line.linestring.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 3, line.words.count <= 2 else {
                result.append(line)
                continue
            }

            let shift = previousEnd - lineStart
            var merged = previous
            merged.isNormalized = true
            merged.linestring += line.linestring
            // 先把两边都换成绝对毫秒，再平移短句 —— 合并后的行只保留一套单位。
            merged.words = previous.words.map { absoluteWord($0, in: previous) }
                + line.words.map { absoluteWord($0, in: line) }.map { word in
                    var copy = word
                    copy.starttime += shift
                    if let end = copy.endtime { copy.endtime = end + shift }
                    return copy
                }
            result[result.count - 1] = merged
        }
        return result
    }

    /// 这一首的逐词时间轴「每行的词轴占行间距多少」的中位数。
    ///
    /// Petit 有一部分 `wordsSynced` 是**等距编出来的**：每行每个词固定同一个 step，
    /// 而 step 的大小（80 / 15 / 5 / 2 …）与这首歌的行间距毫无关系 ⇒ 整行词轴只占
    /// 行间距的一小截。真点出来的词时间这一比值在 65% 以上；等距编出来的只有 15% 上下。
    ///
    /// 单位换算救不了这一类：`isCentiseconds` 修的是"整行被乘/除以 10"的错位，
    /// 而等距数据换算完仍然是等距 —— 上传者填的是「字数 × 常数」，与这首歌怎么唱无关。
    /// 唯一的例外是词轴确实只占行首一小段（比如一句里最后几个词拖长音），
    /// 那种情况覆盖率同样低，所以判据取的是**中位数**而不是任何一行。
    ///
    /// 只统计「≥2 个词、行间距为正、词轴跨度为正」的行 —— 单词行（间奏/语气词）没有
    /// 跨度可量；可比行不足 3 组时返回 1（不判，宁可照用）。
    private static func wordTimingCoverage(_ lines: [PetitLyricsLine]) -> Double {
        var ratios: [Double] = []
        for index in lines.indices.dropLast() {
            let line = lines[index]
            let next = lines[index + 1]
            guard line.words.count > 1,
                  let start = line.words.first?.starttime,
                  let nextStart = next.words.first?.starttime,
                  nextStart > start else {
                continue
            }
            let span = lineEndMs(line) - start
            guard span > 0 else { continue }
            ratios.append(Double(span) / Double(nextStart - start))
        }
        guard ratios.count >= 3 else { return 1 }
        return ratios.sorted()[ratios.count / 2]
    }

    /// 覆盖率中位数低于这个值 ⇒ 认为这一首的词轴不可信，整首退回行级。
    ///
    /// 阈值取在两端的中间：点出来的词时间 65%–98%，等距编的 15% 上下。
    /// 这是一道数据可信度闸门，不是可选偏好 —— 它永远生效。
    private static let minimumWordTimingCoverage = 0.5

    /// Petit 的 wordsSynced 词元素带 `wordstring`（词文本，含空格 token）+ starttime + endtime。
    ///
    /// 渲染层的逐词文本是**用 syllables 拼出来的**
    /// （`TimedLyricTextBuilder` 的 `characters.map(\.text).joined`），不是用 `line.content`。
    /// 所以只要词文本拼起来与 `linestring` 差一个字符，屏幕上就会**真的少一个字**
    /// （不是高亮没跟上）。这里立一条硬约束：拼出来的文本必须与 `linestring` 逐字相同；
    /// 不同就返回 nil，让这一行走行级同步、由 `content` 完整显示。
    private static func wordDto(for line: PetitLyricsLine) -> [LyricsWordDto]? {
        let words = line.words
        guard !words.isEmpty else { return nil }

        // 行起始 = 首词 starttime（毫秒，绝对时间）
        let lineOffsetMs = words[0].starttime

        // 退化检测：多词行里所有词 starttime 相同 = 该行无逐字时间轴（Petit 对某些歌返回伪 wordsSynced）。
        // 单词行（words.count == 1）不能判退化：allSatisfy 对单元素数组恒为真，会误丢单词行的时间轴。
        if words.count > 1 && words.allSatisfy({ $0.starttime == lineOffsetMs }) {
            if !Self.didLogDegenerate {
                Self.didLogDegenerate = true
                writeDebugLog("[Petit] degenerate wordsSynced (all words same starttime \(lineOffsetMs)) — fall back to line-level")
            }
            return nil
        }

        // 厘秒格式：词时间是「相对行首的厘秒差」（整数值 = 行首 + 厘秒差，未 ×10），换算成绝对毫秒；
        // 毫秒格式：词时间本身就是绝对毫秒。
        let centi = Self.isCentiseconds(line)
        func convert(_ raw: Int) -> Int {
            centi ? lineOffsetMs + (raw - lineOffsetMs) * 10 : raw
        }

        func makeWord(_ text: String, _ word: PetitLyricsWord) -> LyricsWordDto {
            LyricsWordDto(
                text: text,
                startMs: convert(word.starttime),
                endMs: word.endtime.map { convert($0) }
            )
        }

        // ① 首选：wordstring 齐全且拼起来与 linestring **逐字相同**。
        if words.allSatisfy({ $0.wordstring != nil }) {
            let texts = words.map { word -> String in
                let raw = word.wordstring ?? ""
                // 空格 token 的 wordstring 是纯空白（可能被解码器 trim 成空串），恢复为空格，
                // 否则英文词与词会挤在一起
                return raw.isEmpty ? " " : raw
            }
            if texts.joined() == line.linestring {
                return zip(texts, words).map { makeWord($0, $1) }
            }
        }

        // ② 兜底：按 `linestring` 的**字符**逐个对齐（含空格与标点）。
        //
        // 只在字符数正好等于词数时用 —— 这样拼出来的文本与 linestring 必然逐字相同，
        // 不会缺字；词边界与上传者的分词不同时，只是把时间按字数均分，仍比整行强。
        let characters = Array(line.linestring)
        if characters.count == words.count {
            return zip(characters, words).map { makeWord(String($0), $1) }
        }

        if !Self.didLogTextMismatch {
            Self.didLogTextMismatch = true
            writeDebugLog(
                "[Petit] word text does not match the line — chars \(characters.count) vs words \(words.count)"
                    + ", line-level only: \"\(line.linestring.prefix(60))\""
            )
        }
        return nil
    }
}
