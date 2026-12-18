import Foundation

// 传输层加固，移植自上游 `EeveeSpotifyReincarnated` 的同名文件。
// 移植的是**取词之前的那一段**，不是取词逻辑本身：
//
// ① `LrclibTLSDelegate` —— 用对端证书链**重建** trust 再按原域名验链。对"直连 IP"的
// 请求，直接复用 URLSession 给的那个 trust 对象做链构建会失败
// （errSSLXCertChainInvalid / -9802），哪怕证书本身没问题。
// ② `resolveIPv4` —— 有些网络到 lrclib.net 的 IPv6 路径是坏的（TCP 层 ETIMEDOUT），
// 显式解成 IPv4 直连，TLS 域名校验交给上面那个 delegate。
// ③ 会话：`ephemeral` + 10s 超时（LRCLIB 偶尔慢到 4s 都回不来）；直连失败还会
// **回退域名再试一次**。
// ④ `perform` 不再强解 `URL(...)!` / `data!`，并把解码失败时的响应体前 300 字节写进
// 日志 —— 否则只看得到 `decodingError`，分不清是"没这首歌"还是"回了个 HTML"。
//
// 取词语义（instrumental 的 `isInstrumental` 标记、逐条调试日志、plainLyrics 缺失即
// `decodingError`）**保持本仓库原样**，没有跟着上游改（见下面 `getLyrics` 里的说明）。
private class LrclibTLSDelegate: NSObject, URLSessionTaskDelegate {
    let expectedHost: String

    init(expectedHost: String) {
        self.expectedHost = expectedHost
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        // Build a fresh trust object from the peer's certificate chain, evaluated
        // against the original hostname. Re-using and mutating the trust object
        // supplied by URLSession for a raw-IP connection can fail chain building
        // (errSSLXCertChainInvalid / -9802) even when the certificate is valid.
        //
        // SecTrustGetCertificateAtIndex is deprecated in iOS 15 and returns nil on
        // iOS 16+ / iOS 26+. Use SecTrustCopyCertificateChain where available.
        //
        // FIX: SecTrustCopyCertificateChain returns a plain CFTypeRef/CFArray on
        // iOS 26; the Swift conditional cast `as? [SecCertificate]` can silently
        // return nil on some OS builds when the bridging isn't automatic.
        // Use CFArrayGetCount / CFArrayGetValueAtIndex to extract the chain safely.
        let certChain: [SecCertificate]
        if #available(iOS 15.0, *) {
            guard let chainRef = SecTrustCopyCertificateChain(serverTrust) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let count = CFArrayGetCount(chainRef)
            guard count > 0 else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            certChain = (0..<count).compactMap { i in
                CFArrayGetValueAtIndex(chainRef, i)
                    .map { Unmanaged<SecCertificate>.fromOpaque($0).takeUnretainedValue() }
            }
        } else {
            let count = SecTrustGetCertificateCount(serverTrust)
            guard count > 0 else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            certChain = (0..<count).compactMap { SecTrustGetCertificateAtIndex(serverTrust, $0) }
            guard !certChain.isEmpty else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
        }

        let policy = SecPolicyCreateSSL(true, expectedHost as CFString)

        var freshTrust: SecTrust?
        guard SecTrustCreateWithCertificates(certChain as CFArray, policy, &freshTrust) == errSecSuccess,
              let freshTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        var error: CFError?
        if SecTrustEvaluateWithError(freshTrust, &error) {
            completionHandler(.useCredential, URLCredential(trust: freshTrust))
        } else {
            writeDebugLog("[LRCLIB] TLS validation failed for \(expectedHost): \(String(describing: error))")
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// 显式解 IPv4。坏掉的 IPv6 路径在 TCP 层就超时，症状是"所有取词都超时"。
private func resolveIPv4(_ host: String) -> String? {
    var hints = addrinfo(
        ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
        ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil
    )
    var result: UnsafeMutablePointer<addrinfo>?

    guard getaddrinfo(host, nil, &hints, &result) == 0, let addr = result else {
        return nil
    }
    defer { freeaddrinfo(result) }

    var ipBuffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    let sockaddrIn = addr.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0 }
    var sinAddr = sockaddrIn.pointee.sin_addr

    guard inet_ntop(AF_INET, &sinAddr, &ipBuffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
        return nil
    }

    return String(cString: ipBuffer)
}

class LrclibLyricsRepository: LyricsRepository {
    var apiUrl: String
    private let session: URLSession

    private init(apiUrl: String) {
        self.apiUrl = apiUrl

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = [
            "User-Agent": EeveeSpotify.identifyingUserAgent
        ]
        // LRCLIB 偶尔很慢：给 10s（原来用系统默认值，直连与回退两次尝试都会卡在同一拍上）。
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.waitsForConnectivity = false

        if let host = URL(string: apiUrl)?.host {
            session = URLSession(
                configuration: configuration,
                delegate: LrclibTLSDelegate(expectedHost: host),
                delegateQueue: nil
            )
        } else {
            // 设置页里填的 URL 解析不出 host：退回普通会话（请求会按原样子发出去，
            // 由 `perform` 的 `guard let url` 决定要不要报错）。
            session = URLSession(configuration: configuration)
        }
    }
    
    static let originalApiUrl = "https://lrclib.net/api"
    
    static let shared = LrclibLyricsRepository(
        apiUrl: UserDefaults.lyricsOptions.lrclibUrl
    )
    
    private func perform(
        _ path: String, 
        query: [String:Any] = [:]
    ) throws -> Data {
        var stringUrl = "\(apiUrl)\(path)"

        if !query.isEmpty {
            let queryString = query.queryString
            stringUrl += "?\(queryString)"
        }
        
        guard let url = URL(string: stringUrl) else {
            writeDebugLog("[LRCLIB] Bad URL: \(stringUrl)")
            throw LyricsError.decodingError
        }

        var request = URLRequest(url: url)

        // 能解出 IPv4 就直连它，并把原域名放进 `Host` 头；TLS 的域名校验由
        // `LrclibTLSDelegate` 按原域名完成。
        if let host = url.host, let ip = resolveIPv4(host) {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.host = ip
            if let ipUrl = components?.url {
                request = URLRequest(url: ipUrl)
                request.setValue(host, forHTTPHeaderField: "Host")
            }
        }

        let semaphore = DispatchSemaphore(value: 0)
        var data: Data?
        var error: Error?
        var statusCode = 0

        let task = session.dataTask(with: request) { responseData, response, err in
            error = err
            data = responseData
            statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            semaphore.signal()
        }

        task.resume()
        semaphore.wait()

        if error != nil, request.url != url {
            // 直连失败 ⇒ 用原域名再试一次（有些网络反过来：只认域名不认裸 IP）。
            writeDebugLog("[LRCLIB] IPv4-direct attempt failed (\(error!)), retrying via hostname")

            let fallbackSemaphore = DispatchSemaphore(value: 0)
            let fallbackRequest = URLRequest(url: url)

            let fallbackTask = session.dataTask(with: fallbackRequest) { responseData, response, err in
                error = err
                data = responseData
                statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                fallbackSemaphore.signal()
            }

            fallbackTask.resume()
            fallbackSemaphore.wait()
        }

        if let error = error {
            writeDebugLog("[LRCLIB] Request error for \(stringUrl): \(error)")
            throw error
        }

        if statusCode == 429 {
            writeDebugLog("[LRCLIB] \(stringUrl) rate limited (HTTP 429)")
            throw LyricsRequestLimitError()
        }

        guard let data else {
            writeDebugLog("[LRCLIB] No data returned for \(stringUrl)")
            throw LyricsError.decodingError
        }

        writeDebugLog("[LRCLIB] \(stringUrl) -> \(data.count) bytes")
        return data
    }
    
    private func getSong(trackName: String, artistName: String, durationSeconds: Int?) throws -> LrclibSong {
        // LRCLIB 的签名匹配把 `duration` 当硬条件：带上它时，只有时长对得上（±2s）
        // 的记录才会被返回。能带上就带上 —— 不带的话退回纯名字匹配，
        // 只剩下面 `recordMatchesQuery` 那道客户端核对。
        var parameters: [String: Any] = [
            "track_name": trackName,
            "artist_name": artistName
        ]

        if let durationSeconds, durationSeconds > 0 {
            parameters["duration"] = durationSeconds
        }

        let data: Data = try perform("/get", query: parameters)
        do {
            return try JSONDecoder().decode(LrclibSong.self, from: data)
        } catch {
            // 只报 decodingError 看不出是"没这首歌"还是"回了个 HTML/错误页" ⇒ 带上响应体。
            let body = String(data: data, encoding: .utf8) ?? "<non-utf8>"
            writeDebugLog("[LRCLIB] Decode error for \(trackName)/\(artistName): \(error). Body: \(body.prefix(300))")
            throw error
        }
    }

    /// 取一条**核对过**的 LRCLIB 记录：先按原样标题查，再按去括号标题查。
    ///
    /// 两次都要过 `recordMatchesQuery`。第二枪最需要它：LRCLIB 会按**去括号后的名字**
    /// 回记录 ⇒ `Our Memories (Instrumental)` 那一枪拿到的是**人声版**的记录，
    /// 而以前回包里的 `name` 从来没跟我们要的歌名比过。
    ///
    /// 核对不过的记录按**未命中**处理（与 404 同一条路），不是"退一步用别的"。
    private func getRecord(_ query: LyricsSearchQuery) throws -> LrclibSong {
        let attempts = [query.title, query.title.strippedTrackTitle]
        var sawRecord = false

        for (index, attemptTitle) in attempts.enumerated() {
            // 去括号之后与原样相同（本来就没有括号）⇒ 同一枪不重复打。
            if index > 0, attemptTitle == attempts[0] { continue }

            do {
                let song = try getSong(
                    trackName: attemptTitle,
                    artistName: query.primaryArtist,
                    durationSeconds: query.durationSeconds
                )
                sawRecord = true

                guard recordMatchesQuery(song, query: query) else {
                    writeDebugLog(
                        "[LRCLIB] Record for \"\(attemptTitle)\" failed verification"
                            + " (record: \"\(song.name)\" / \(song.artistName ?? "?")) — treating as a miss"
                    )
                    continue
                }

                return song
            } catch is LyricsRequestLimitError {
                throw LyricsRequestLimitError()
            } catch {
                continue
            }
        }

        writeDebugLog(
            "[LRCLIB] No record verified for \"\(query.title)\" - \(query.primaryArtist)"
                + (sawRecord ? " (records were returned, none matched)" : " (nothing returned)")
        )
        throw LyricsError.noSuchSong
    }

    /// 回包这条记录能不能当这首歌的词：歌名同录音（**含版本描述词** —— 纯音乐版不能
    /// 拿人声版的词）+ 时长对得上（两边都知道时）。
    ///
    /// **歌手不当门**：`/get` 本来就是按 `artist_name` 查的，服务端那边已经筛过一遍；
    /// 而我们的 `sameArtist` 是"去掉标点后互相包含"，`周杰伦` 与 `Jay Chou` 这种
    /// 跨文字的同一个人会被它判成不同 ⇒ 拿它当门等于让整个语种取不到词。
    /// 真正需要客户端挡住的是**歌名**：去括号再查那一枪会回**另一个版本**的记录。
    private func recordMatchesQuery(_ song: LrclibSong, query: LyricsSearchQuery) -> Bool {
        guard LyricsMatch.sameRecording(song.name, query.title) else {
            return false
        }

        guard let queryMs = query.durationMs, queryMs > 0,
              let candidateSeconds = song.duration, candidateSeconds > 0 else {
            // 任一边没时长 ⇒ 这条判据不成立，不算否决。
            return true
        }

        return abs(Double(queryMs) - candidateSeconds * 1000) <= 10_000
    }

    /// 这条记录的 Lyricsfile 能不能拼出逐词时间轴；能就返回逐行 `words`。
    ///
    /// 只认**带词时间**的那种记录（`hasWordSync`）。行文本必须与 `syncedLyrics`
    /// 解析出来的行**逐行对上**才采用 —— 对不上的部分不猜：宁可整首退回行级，
    /// 也不能让逐词高亮跑到别的句子上。
    ///
    /// 行时间以 `syncedLyrics` 为准：歌词页的滚动、跳转都是按它 seek 的，
    /// 逐词必须跟着它走（Lyricsfile 的行起点常差几十到几百毫秒）。
    private func wordTimings(from song: LrclibSong, timedLines: [LyricsLineDto]) -> [[LyricsWordDto]]? {
        guard song.hasWordSync == true,
              let lyricsfile = song.lyricsfile,
              !lyricsfile.isEmpty else {
            return nil
        }

        let fileLines = LyricsfileParser.lines(from: lyricsfile)
        guard fileLines.contains(where: { !$0.words.isEmpty }) else { return nil }

        // 逐行按顺序配对（两边行数常不一样：一边多一句前奏、一边少一句重复）。
        var pairs: [Int: Int] = [:]
        var timedIndex = 0
        var fileIndex = 0

        while timedIndex < timedLines.count, fileIndex < fileLines.count {
            let timedText = LyricsfileParser.normalizedText(timedLines[timedIndex].content)
            let fileText = LyricsfileParser.normalizedText(fileLines[fileIndex].text)

            if timedText == fileText {
                pairs[timedIndex] = fileIndex
                timedIndex += 1
                fileIndex += 1
            } else if timedIndex + 1 < timedLines.count,
                      LyricsfileParser.normalizedText(timedLines[timedIndex + 1].content) == fileText {
                timedIndex += 1
            } else if fileIndex + 1 < fileLines.count,
                      timedText == LyricsfileParser.normalizedText(fileLines[fileIndex + 1].text) {
                fileIndex += 1
            } else {
                // 两边措辞不同：都不配对，一起往后走。
                timedIndex += 1
                fileIndex += 1
            }
        }

        // 不到一半的行配上了 ⇒ 不采用（整首退回行级），不拿半份逐词去猜。
        guard pairs.count * 2 >= timedLines.count else {
            writeDebugLog(
                "[LRCLIB] Lyricsfile paired only \(pairs.count)/\(timedLines.count) line(s)"
                    + " — not adopting word timings"
            )
            return nil
        }

        var result: [[LyricsWordDto]] = []

        for (index, line) in timedLines.enumerated() {
            guard let pairedIndex = pairs[index], !fileLines[pairedIndex].words.isEmpty else {
                result.append([])
                continue
            }

            let fileLine = fileLines[pairedIndex]
            let lineStartMs = line.offsetMs ?? 0
            let lineEndMs: Int
            if index + 1 < timedLines.count, let next = timedLines[index + 1].offsetMs {
                lineEndMs = next
            } else if let end = line.endOffsetMs {
                lineEndMs = end
            } else {
                lineEndMs = lineStartMs + 4_000
            }

            // 行起点用 LRC 的，词之间的相对位置用 Lyricsfile 的。
            let shiftMs = lineStartMs - fileLine.words[0].startMs
            var words: [LyricsWordDto] = []

            for (wordIndex, word) in fileLine.words.enumerated() {
                let text = word.text.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }

                let startMs = word.startMs + shiftMs
                let endMs = wordIndex + 1 < fileLine.words.count
                    ? fileLine.words[wordIndex + 1].startMs + shiftMs
                    : lineEndMs

                words.append(LyricsWordDto(text: text, startMs: startMs, endMs: max(endMs, startMs)))
            }

            result.append(words)
        }

        guard result.contains(where: { !$0.isEmpty }) else { return nil }
        writeDebugLog(
            "[LRCLIB] Lyricsfile word timings adopted — \(pairs.count)/\(timedLines.count) line(s) paired"
        )
        return result
    }

    private func mapSyncedLyricsLines(_ lines: [String]) -> [LyricsLineDto] {
        return lines.compactMap { line in
            guard let match = line.firstMatch(
                "\\[(?<minute>\\d*):(?<seconds>\\d+\\.\\d+|\\d+)\\] ?(?<content>.*)"
            ) else {
                return nil
            }
            
            var captures: [String: String] = [:]
            
            for name in ["minute", "seconds", "content"] {
                let matchRange = match.range(withName: name)
                
                if let substringRange = Range(matchRange, in: line) {
                    captures[name] = String(line[substringRange])
                }
            }
            
            let minute = Int(captures["minute"]!)!
            let seconds = Float(captures["seconds"]!)!
            let content = captures["content"]!
            
            return LyricsLineDto(
                content: content.lyricsNoteIfEmpty,
                offsetMs: Int(minute * 60 * 1000 + Int(seconds * 1000))
            )
        }
    }

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        writeDebugLog("[LRCLIB] Fetching lyrics for \"\(query.title)\" - \(query.primaryArtist)")
        let song = try getRecord(query)

        if song.instrumental {
            writeDebugLog("[LRCLIB] Instrumental — returning empty lyrics")
            return LyricsDto(
                lines: [],
                timeSynced: false,
                romanization: .original,
                // 同上 —— 源明确判定过，听歌页据此写「此歌曲为纯音乐。」。
                isInstrumental: true
            )
        }

        // `!syncedLyrics.isEmpty`：LRCLIB 有时回一个**空字符串**的 syncedLyrics，
        // 那会做出一个"0 行但标记为 timeSynced"的结果（听歌页上就是一片空白），
        // 落到下面按 plainLyrics 取才是对的。
        if let syncedLyrics = song.syncedLyrics, !syncedLyrics.isEmpty {
            // 不能用 `components(separatedBy: "\n").dropLast` —— 那假定源以换行收束；
            // 没有尾换行的响应里**最后一行真歌词会被静默丢掉**（理由与判据见 `LyricsLineSplitting`）。
            let lines = LyricsLineSplitting.splitDroppingTrailingNewline(syncedLyrics)
            var mapped = mapSyncedLyricsLines(lines)

            // 解析出 0 行（整份只有 `[ar:]` 这类标签）不是结果 —— 落到纯文本那一支。
            if !mapped.isEmpty {
                // 逐词：记录带 Lyricsfile 时把词时间挂到对应的行上。
                if let wordTimings = wordTimings(from: song, timedLines: mapped) {
                    for index in mapped.indices where index < wordTimings.count {
                        guard !wordTimings[index].isEmpty else { continue }
                        mapped[index].words = wordTimings[index]
                    }
                }

                writeDebugLog("[LRCLIB] Synced lyrics — \(mapped.count) line(s)")
                return LyricsDto(
                    lines: mapped,
                    timeSynced: true,
                    romanization: lines.canBeRomanized ? .canBeRomanized : .original
                )
            }
        }

        guard let plainLyrics = song.plainLyrics, !plainLyrics.isEmpty else {
            // 记录在、但一个字都没有，而且没被标成纯音乐（那种在上面就返回了）。
            // 这是**未命中**，不是"这首没词"：交一份空 dto 出去，下游会把它当纯音乐占位画。
            throw LyricsError.noSuchSong
        }

        // 同上 —— 别再无条件 `dropLast`。
        let lines = LyricsLineSplitting.splitDroppingTrailingNewline(plainLyrics)

        // 整份只有空行（LRCLIB 确实有这种记录）不是词：它会过掉"行数非空"那道闸，
        // 被当成有词存下来再画出去。真词中间的空行不动，只有**全部**是空行才算没词。
        guard lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw LyricsError.noSuchSong
        }

        writeDebugLog("[LRCLIB] Plain lyrics — \(lines.count) line(s)")
        return LyricsDto(
            lines: lines.map { content in LyricsLineDto(content: content) },
            timeSynced: false,
            romanization: lines.canBeRomanized ? .canBeRomanized : .original
        )
    }
}
