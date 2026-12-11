import Foundation

// Shared by SPTDataLoaderServiceHook and HttpClientURLSessionHook. Lyrics is
// kept in each caller because its async fetch doesn't fit a sync transform.
enum SpotifyResponsePatcher {

    // Patched customize body, replayed for 304s and post-startup re-fetches
    // so ad flags can't re-enable mid-session. Touched from two hook classes on
    // URLSession's concurrent delegate queues — all access is lock-guarded.
    private static let lock = NSLock()
    private static var _cachedCustomizeData: Data?
    private static var _handledCustomizeTasks = Set<Int>()

    static var cachedCustomizeData: Data? {
        get { lock.lock(); defer { lock.unlock() }; return _cachedCustomizeData }
        set {
            lock.lock(); defer { lock.unlock() }
            _cachedCustomizeData = newValue
            // （对齐上游 `EeveeSpotifyReincarnated`）：**同时落盘**。
            // 上游 `SpotifyResponsePatcher.swift:26` 就是这么写的，而它每处读取都
            // `?? UserDefaults.cachedCustomizeData` —— 为的是**新进程刚起、随包快照没拿到、
            // 服务器又回 304** 那一次仍然有 body 可交（交不出 = App 拿到空配置 =
            // premium/可播放性降级 = 歌单发灰/歌曲消失/放不动）。
            guard !isSeeding else { return }
            UserDefaults.cachedCustomizeData = newValue
            UserDefaults.cachedCustomizeVersion = newValue == nil ? nil : currentSpotifyVersion
        }
    }

    /// 种子装配期间为真 ⇒ setter 不落盘（种子只活在内存里）。
    private static var isSeeding = false

    /// 进程启动时刻 / "真 body 到了"是否报过（`patch` 里那行"过了一会"的判据）。
    private static let launchAt = Date()
    private static var didReportBodyArrival = false

    /// 当前 App 的版本（就是 customize 快照对应的那个版本）。
    private static var currentSpotifyVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// 304 回放该用哪一份 —— **同版本的落盘真 body 优先**，种子兜底。
    ///
    /// 返回 nil 表示真的没有可回放的东西。
    static var customizeReplay: (data: Data, source: String)? {
        let current = currentSpotifyVersion
        if let stored = UserDefaults.cachedCustomizeData,
           !current.isEmpty,
           UserDefaults.cachedCustomizeVersion == current {
            return (stored, "the last real body from Spotify \(current)")
        }
        if let seeded = cachedCustomizeData {
            return (seeded, "the bundled seed")
        }
        if let stored = UserDefaults.cachedCustomizeData {
            return (stored, "a stored body from another Spotify version (\(UserDefaults.cachedCustomizeVersion ?? "unknown"))")
        }
        return nil
    }

    static func markCustomizeTaskHandled(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        _handledCustomizeTasks.insert(id)
    }

    // Returns true exactly once per id (the task that synthesized the replay).
    static func consumeCustomizeTask(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _handledCustomizeTasks.remove(id) != nil
    }

    // MARK: - customize 种子
    //
    // 启动时用随包 `.bnk` 快照喂一份 `cachedCustomizeData`。
    //
    // 冷启动第一个 `customize` 往往是 **304、没有 body**（Spotify 自己的 HTTP 缓存里
    // 已有配置）。没有 body 就进不了 `patch`，而 `cachedCustomizeData` **唯一**的写入点
    // 就在 `patch` 的 customize 分支 —— 路径自我死锁：304 兜底没有可回放的东西，
    // `modifyRemoteConfiguration` 一次都不跑，所有 flag 替换静默失效。
    //
    // `.bnk` 是 `ResolveConfiguration` 的序列化（`BundleHelper.resolveConfiguration`
    // 本来就这么读），经 `UcsResponse+Extension` 桥接后包成 `CustomizeMessage(response:)`。
    //
    // 只填 `response`，种子里**不带 `attributes`** —— 那是账号态（Premium / 国家），
    // 必须由线上响应说了算。幂等：只填空位，真 body 一到就被 `patch` 覆盖。
    static func seedCustomizeDataIfNeeded() {
        lock.lock()
        let alreadySeeded = _cachedCustomizeData != nil
        lock.unlock()
        guard !alreadySeeded else {
            eeveeSanitizedNSLog("[CustomizeSeed] already have a body — no seed needed")
            return
        }

        let spotifyVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? ""
        let resourceName = BundledConfigurationPolicy.resourceName(for: spotifyVersion)

        guard let bundle = BundleHelper.shared.configurationBundle,
              let url = bundle.url(forResource: resourceName, withExtension: "bnk") else {
            eeveeSanitizedNSLog("[CustomizeSeed] \u{26a0}\u{fe0f} \(resourceName).bnk is not in the bundle — seed absent")
            return
        }

        do {
            let configuration = try ResolveConfiguration(serializedBytes: try Data(contentsOf: url))

            var resolved = ResolveResponse()
            resolved.configuration = configuration

            var response = UcsResponse()
            response.resolve = resolved

            // ⚠️ 关键一步：种子**在落袋之前**就要先过一遍 flag 改写。
            //
            // 为什么：304 的回放路径（`didReceiveResponse` 里那两个分支）是**直接投递
            // 缓存字节**、不经过 `patch` 的 —— 所以如果种子里装的是"原始配置"，
            // 回放出去的就是一份**没有我们任何替换**的配置：Spotify 能正常拿到配置，
            // 但 `[Flags]` 一行不打、所有 flag 替换失效，现象和没修一模一样。
            //
            // 在这里跑一次既安全又省事：`modifyRemoteConfiguration` 是纯函数级的改写
            // （只动 assign 列表 + attributes 里的账号态），不碰网络；而且它对
            // `.setBool` / `.remove` 这类"命中才改"是幂等的 —— 之后真 body 到了再走一遍
            // `patch` 也不会叠加出问题。
            var message = CustomizeMessage()
            message.response = response

            // 先打种子那一行，再跑改写：`modifyRemoteConfiguration` 会顺带把
            // `[Flags] …` 那批取证行打出来，顺序反了的话日志会读成"flag 是服务端下发的"。
            eeveeSanitizedNSLog(
                "[CustomizeSeed] seeded cachedCustomizeData from \(resourceName).bnk"
                    + " — \(configuration.assignedValues.count) assignedValues (spotify \(spotifyVersion))"
            )
            writeDebugLog(
                "[CustomizeSeed] seed ready \(resourceName).bnk — \(configuration.assignedValues.count) flags"
                    + " (bundled snapshot, not what the server currently sends). The [Flags] lines below are printed when the rewrite runs **off this seed**."
            )

            modifyRemoteConfiguration(&message.response)

            let data = try message.serializedData()
            // 种子**只进内存**：落盘那一份要留给"上一场真抓到的 body"（见 setter 的注释）。
            isSeeding = true
            cachedCustomizeData = data
            isSeeding = false

            eeveeSanitizedNSLog("[CustomizeSeed] seed assembled, \(data.count) bytes")
            writeDebugLog(
                "[CustomizeSeed] seed rewritten and stored: \(data.count) bytes."
                    + " A body-less 304 replays it as-is; the real body replaces it as soon as it arrives."
            )
        } catch {
            eeveeSanitizedNSLog("[CustomizeSeed] \u{26a0}\u{fe0f} assembly failed: \(error)")
        }
    }

    // MARK: - customize 响应体抓取（只为替换种子）
    //
    // 抓取一次**原始** customize 响应体到调试日志（base64），供替换种子快照。
    //
    // 放在 `patch` 的 customize 分支入口 —— 必须在任何改写**之前**，
    // 否则抓到的是我们自己改过的版本。
    //
    // 为什么写进日志而不是写文件：日志是你已经在导出的那一份，不用再去容器里翻；
    // 用 base64 而不是 hex 是为了**减半**（100KB 的 body ≈ 133KB 文本）。
    // 取回后这样变成新的 `.bnk`（只需做一次）：
    //
    // $txt = Get-Content .\eeveespotify_debug_shared.log -Raw
    // $b64 = [regex]：Match($txt, '(?s)\[CustomizeBody\] base64-begin\r?\n(.*?)\r?\n\[CustomizeBody\] base64-end').Groups[1].Value
    // $msg = [Convert]：FromBase64String($b64)
    // # 前 N 字节是 CustomizeMessage 的字段头，跳过它才拿到 ResolveConfiguration：
    // # 这里用现成的提取脚本，别手抠（见 Tools/eevee-hookfinder/ 的说明）
    //
    // ⚠️ 一次性：抓到一次就够，别留在发布版里常开。
    private static var didDumpCustomizeBody = false

    /// 单次抓取上限。真实 customize body 约 100KB；超过这个数说明拿到的不是它
    /// （或结构变了），
    private static let customizeDumpLimit = 262_144

    static func dumpCustomizeBodyIfEnabled(_ buffer: Data) {
        guard UserDefaults.detailedLogging else { return }
        guard !didDumpCustomizeBody else { return }
        didDumpCustomizeBody = true

        guard buffer.count <= customizeDumpLimit else {
            writeDebugLog(
                "[CustomizeBody] \u{26a0}\u{fe0f} skipped: \(buffer.count) bytes exceeds the limit"
                    + " \(customizeDumpLimit) (the structure may have changed, check it by hand first)"
            )
            return
        }

        writeDebugLog(
            "[CustomizeBody] raw response, \(buffer.count) bytes"
                + " — it sits between the two lines below (base64); copy it out to replace the seed"
        )
        writeDebugLog("[CustomizeBody] base64-begin")
        writeDebugLog(buffer.base64EncodedString())
        writeDebugLog("[CustomizeBody] base64-end")
    }

    // MARK: - 9.2.0 的账户配置响应（排障用）
    //
    // 9.2.0 起客户端不再请求 `user-customization-service/v1/customize`：账户态与 flag
    // 改走 `remote-config-resolver/v3/configuration` 与
    // `nebula/v1/configuration/attributes`（两条都不匹配 `isCustomize`，所以改写链在
    // 9.2.0 上不触发）。这里把两条的原始 body 各抓一次（base64），用来确定新报文的
    // 字段结构 —— 抓到之前不改写：把 `CustomizeMessage` 的字节喂给新传输，App 会解析
    // 失败，配置空 = 歌单全灰。
    private static var dumpedConfigurationBodies = Set<String>()

    static func dumpConfigurationBodyIfNeeded(url: URL, buffer: Data) {
        guard UserDefaults.detailedLogging else { return }

        let path = url.path
        let key: String
        if path.contains("remote-config-resolver") && path.contains("configuration") {
            key = "resolver"
        } else if path.contains("nebula/v1/configuration") {
            key = "nebula"
        } else {
            return
        }

        lock.lock()
        let alreadyDumped = dumpedConfigurationBodies.contains(key)
        if !alreadyDumped { dumpedConfigurationBodies.insert(key) }
        lock.unlock()
        guard !alreadyDumped else { return }

        guard buffer.count <= self.customizeDumpLimit else {
            writeDebugLog(
                "[ConfigBody] \(key) — skipped: \(buffer.count) bytes exceeds the limit"
                    + " \(self.customizeDumpLimit)"
            )
            return
        }

        writeDebugLog(
            "[ConfigBody] \(key) — \(DebugLogSanitizer.logSafeURL(url)), raw \(buffer.count) bytes,"
                + " base64 between the two lines below"
        )
        writeDebugLog("[ConfigBody] \(key) base64-begin")
        writeDebugLog(buffer.base64EncodedString())
        writeDebugLog("[ConfigBody] \(key) base64-end")
    }

    // MARK: - `has_lyrics` 线上来源探针（排障用）
    //
    // 找出 track 元数据里的 `has_lyrics` 到底搭**哪个 HTTP 响应**过来。
    //
    // 为什么要去线上找它：
    // · **面 B**（与「关于艺人」并列的「歌词」预览卡片）的门控**够不着** ——
    // `SPTPlayerTrackHook.metadata` 那个覆写**每次都被调用**、也**确实返回了**
    // `has_lyrics = "true"`，可面 B 依然只有 SECRET 出现。说明门控读的是 Swift 内部
    // 字段、走静态派发，ObjC 侧 getter 的改写到不了它那里（与取证报告证据 6 一致）。
    // · 而 `has_lyrics` 出现在一个 `[String: String]` 字典里，同字典里还有
    // `image_url` / `title` / `duration` / `popularity` —— 这些都是**服务端下发的**。
    // 取证时在 IPA 的 `__cstring` 里搜不到 `has_lyrics`，也符合"键名来自服务端 JSON"。
    //
    // 所以：**如果它在线上，就能在响应里改** —— 那样 Swift 解析出来的字段一开始就是
    // `true`，门控自然通过。这跟 hook getter 完全是两回事。
    //
    // 本函数**只读、只打日志、不修改任何字节**。
    private static var _probeReportedPaths = Set<String>()
    /// 每个 task 上一块数据的尾巴：关键字可能正好被 chunk 边界切断，
    /// 不带上这个尾巴就会漏报，进而把"在线上"误判成"不在线上"。
    private static var _probeCarry: [Int: Data] = [:]
    /// **存活信号**。没有它，
    /// 栽在这里：唯一的输出只在命中时打，于是空日志既可能是"不在线上"，也可能是"没构建"。
    private static var _probeAnnounced = false
    private static var _probeScanned = 0
    /// 见过哪些端点（最多 40 条）。没命中时靠它判断"覆盖面够不够" ——
    /// 如果连播放器状态类的端点都没扫到，就不能下"不在线上"的结论。
    private static var _probeSeenPaths = Set<String>()

    // MARK: `scrollsita` 专用：服务器下发的"正在播放页元素列表"
    //
    // 要验证的推论：**"歌词卡片"这个元素，是不是服务器决定放不放的。**
    //
    // `scrollsita/v1/scroll/spotify:track:<id>` 是按曲目返回**正在播放页元素**的接口。
    // 若推论成立，SECRET（Spotify 有词）的响应里会出现歌词相关元素，
    // 而最後の希望（Spotify 没词）的不会 —— 一发就能把判据钉在服务器侧，
    // 也就能给"本地无解、只剩自绘"下最终结论。
    //
    // 实现要点：
    // · **累积整条响应体**（chunk 会切碎，只看单块必然漏），512KB 封顶兜底；
    // · 关键字用 `yric`，一次覆盖 Lyric / lyric / Lyrics / lyrics（线上用哪种大小写未知）；
    // · 同一 path 每发现一个**新**关键字才报一次，不刷屏；
    // · 一个关键字都没命中也把**可打印字符串**前 25 条打出来 —— 否则"没命中"和
    // "这个接口根本不含字符串"分不清，又是一次白跑。
    private static var _probeScrollBody: [Int: Data] = [:]
    private static var _probeScrollSeen: [String: Set<String>] = [:]

    /// hex 报告。**用来修正上面那条推论的证据等级**：`no needle`（扫不到 "yric"）
    /// **不能**当成"服务器没下发歌词元素"——
    /// · scrollsita 是 protobuf，元素类型极可能是**枚举整数**，字符串永远不会出现；
    /// · 3 条 scrollsita（含 Spotify 有词的 SECRET 与没词的 最後の希望）都是
    /// `no needle`，body 里只有 artist/track/section/concert URI。
    /// 所以额外把响应体前 512 字节按 hex 打出来（每 path 最多 3 次、只在体积变大时），
    /// 让"两条响应到底差在哪个字段"可以离线比对，而不是只能比可打印字符串。
    private static var _probeScrollHex: [String: (size: Int, reports: Int)] = [:]

    private static func printableRuns(_ d: Data, limit: Int) -> [String] {
        var runs: [String] = []
        var current = ""
        for byte in d {
            if byte >= 0x20 && byte < 0x7F {
                current.append(Character(UnicodeScalar(byte)))
            } else {
                if current.count >= 5 {
                    runs.append(current)
                    if runs.count >= limit { return runs }
                }
                current = ""
            }
        }
        if current.count >= 5 && runs.count < limit { runs.append(current) }
        return runs
    }

    static func probeHasLyricsKey(url: URL, taskID: Int, data: Data) {
        // 探针：只在「更详细的日志记录」打开时跑 —— 它每块响应都要拼窗检索一次，
        // 而"`has_lyrics` 从哪个接口下发"这个问题早就有答案了。日常链路里它零动作。
        guard UserDefaults.detailedLogProbes, !data.isEmpty else { return }

        // 两种拼法都扫：字典里的键是 `has_lyrics`，但**线上**未必是蛇形 ——
        // 服务端 JSON / protobuf 都可能用 `hasLyrics`。
        let needles = ["has_lyrics", "hasLyrics"].compactMap { $0.data(using: .ascii) }
        guard !needles.isEmpty else { return }

        let isScrollsita = url.path.contains("/scrollsita/")
        let scrollNeedles = isScrollsita ? ["yric", "lement", "ard"] : []

        lock.lock()
        let carry = _probeCarry[taskID] ?? Data()
        var window = Data()
        window.reserveCapacity(carry.count + data.count)
        window.append(carry)
        window.append(data)

        let hit = needles.contains { window.range(of: $0) != nil }

        // 只留够拼上下一块开头的那几个字节。
        _probeCarry[taskID] = Data(data.suffix(9))
        if _probeCarry.count > 128 { _probeCarry.removeAll() }   // 兜底：别让它无限长

        _probeScanned += 1
        let announce = !_probeAnnounced
        if announce { _probeAnnounced = true }

        var newPath: String?
        if _probeSeenPaths.count < 40, _probeSeenPaths.insert(url.path).inserted {
            newPath = url.path
        }

        let isNewHit = hit && _probeReportedPaths.insert(url.path).inserted
        let hitCount = _probeReportedPaths.count
        let scanned = _probeScanned

        // ── scrollsita：累积整条响应体，报告新出现的关键字 ──
        var newlyMatched: [String] = []
        var printable: [String] = []
        var hexDump: String?
        var bodySize = 0
        if isScrollsita {
            var body = _probeScrollBody[taskID] ?? Data()
            body.append(data)
            if body.count > 512 * 1024 { body = Data(body.suffix(512 * 1024)) }
            _probeScrollBody[taskID] = body
            if _probeScrollBody.count > 32 {
                _probeScrollBody.removeAll()
                _probeScrollHex.removeAll()
            }
            bodySize = body.count

            // hex：同一 path 只在"体积变大"时报，最多 3 次（首块往往不完整）。
            let previous = _probeScrollHex[url.path]
            if previous?.size != body.count, (previous?.reports ?? 0) < 3 {
                _probeScrollHex[url.path] = (body.count, (previous?.reports ?? 0) + 1)
                hexDump = body.prefix(512).map { String(format: "%02x", $0) }.joined()
            }

            for name in scrollNeedles where body.range(of: Data(name.utf8)) != nil {
                if _probeScrollSeen[url.path, default: []].insert(name).inserted {
                    newlyMatched.append(name)
                }
            }
            // 一条关键字都没有时，先把可打印字符串亮出来，避免"看不到就等于没有"。
            if newlyMatched.isEmpty, _probeScrollSeen[url.path] == nil {
                printable = printableRuns(body, limit: 25)
                if !printable.isEmpty { _probeScrollSeen[url.path] = ["<no-needle>"] }
            }
        }
        lock.unlock()

        if announce {
            writeDebugLog("[HasLyricsProbe] active — scanning response chunks")
        }
        if let newPath {
            writeDebugLog("[HasLyricsProbe] seen path=\(newPath)")
        }
        if isNewHit {
            writeDebugLog(
                "[HasLyricsProbe] HIT — host=\(url.host ?? "?") path=\(url.path)"
                    + " chunk=\(data.count)B"
            )
        }
        if !newlyMatched.isEmpty {
            writeDebugLog(
                "[ScrollProbe] path=\(url.path) body=\(bodySize)B"
                    + " matched=\(newlyMatched.joined(separator: ","))"
            )
        }
        if !printable.isEmpty {
            writeDebugLog(
                "[ScrollProbe] path=\(url.path) body=\(bodySize)B no needle —"
                    + " printable=\(printable.joined(separator: " | "))"
            )
        }
        if let hexDump = hexDump {
            writeDebugLog(
                "[ScrollProbe] path=\(url.path) body=\(bodySize)B"
                    + " hex\(hexDump.count / 2)B=\(hexDump)"
            )
        }
        if scanned % 500 == 0 {
            writeDebugLog("[HasLyricsProbe] scanned=\(scanned) chunks, hits=\(hitCount)")
        }
    }

    // MARK: 歌词响应的**原始**状态码与响应头
    //
    // 诊断：记录 `color-lyrics` 响应的原始状态与响应头。
    //
    // 为什么盯这个 —— 它是**最后一个没查过的本地变量**：
    //
    // · 我们的 `didReceiveResponse` 钩子对**非 200**（404）会**合成**一个 200 交付，
    // 而且 `headerFields: [:]` —— **响应头是空的**；
    // · 对**200** 则是**原样放行**原始响应，**带真实响应头**，只在后面替换 body。
    //
    // 于是"200 + 空歌词"的歌，客户端看到的是**原始的**头；而 SECRET（有词）看到的是
    // "200 + 真实体 + 真实头"。**如果客户端是看响应头（或体长）决定建不建卡片，这份
    // 日志就能看出来 —— 而且我们能改成"合成一份有歌词的响应头"交付，那就是原生修复。**
    //
    // 反过来，如果两者头一样，头部就不是判据，那这篇排查就该收尾去做自绘兜底了。
    //
    // 只读、只打日志；同一 path 只报一次。
    private static var _probeHeaderReported = Set<String>()

    static func probeLyricsResponseHeaders(url: URL, response: HTTPURLResponse) {
        guard UserDefaults.detailedLogProbes, url.isLyrics else { return }

        lock.lock()
        let isNew = _probeHeaderReported.insert(url.path).inserted
        lock.unlock()
        guard isNew else { return }

        let headers = response.allHeaderFields
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .joined(separator: " | ")
        let length = response.value(forHTTPHeaderField: "Content-Length") ?? "-"
        writeDebugLog(
            "[LyricsHeader] status=\(response.statusCode) len=\(length)"
                + " path=\(url.path) headers=[\(headers)]"
        )
    }

    // MARK: 正在播放页的「旁路模块」接口
    //
    // 除 `scrollsita` 的元素列表之外，正在播放页还会**单独请求**几个"模块"接口。
    //
    // 起因：的那张**过期**的
    // 「即将发布 / 已预收藏」卡，**不来自元素列表** —— 那份响应只有 `2/3/4`（没有 `12`），
    // 而下面这三个请求**恰好在"卡在场"的那一次出现、"卡消失"的重进那一次全都没有**：
    //
    // · `/cultural-moments-entrypoints/v1/entrypoint?entityUri=…` ← 按时间点出卡，最像
    // · `/spotify.liveeventdistribution.v1.EventCardInfoService/EventCardInfo`
    // · `/merch-npv-service/v1/merch/track/<id>`
    //
    // 对照组：那张**正常**的预热卡（"在 6 天内发布" +
    // "预收藏 +"）来自元素列表里的类型 `12`，而那一整段**没有任何旁路请求**。
    // 另外把 `12` 那个元素拆开看，它里面只有 album URI + section URI，**没有日期字段** ——
    // 所以日期与"已收藏"状态都是客户端从别处取来的，元素列表这条路解释不了坏卡。
    //
    // 本探针只做一件事：把这三个接口的响应原样亮出来（状态 + 可打印串 + hex）。
    // **只读、只打日志、不修改任何字节**，也不参与 `shouldModify`。
    static func isNPVModuleEndpoint(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.contains("/cultural-moments-entrypoints/")
            || path.contains("eventcardinfoservice")
            || path.contains("/merch-npv-service/")
    }

    private static var _moduleProbeBody: [Int: Data] = [:]
    private static var _moduleProbeDumps: [String: Int] = [:]
    private static var _moduleProbeStatus: [String: Int] = [:]

    /// 由 `didReceiveResponse` 调用：记下状态码与 Content-Type（同一 path 只报一次）。
    static func probeNPVModuleHeaders(url: URL, response: HTTPURLResponse) {
        guard UserDefaults.detailedLogProbes, isNPVModuleEndpoint(url) else { return }

        lock.lock()
        let isNew = _moduleProbeStatus[url.path] == nil
        _moduleProbeStatus[url.path] = response.statusCode
        lock.unlock()

        guard isNew else { return }
        let type = response.value(forHTTPHeaderField: "Content-Type") ?? "-"
        let length = response.value(forHTTPHeaderField: "Content-Length") ?? "-"
        writeDebugLog(
            "[NPVModule] status=\(response.statusCode) len=\(length) type=\(type) path=\(url.path)"
        )
    }

    /// 由 `didReceiveData` 调用：累积整条响应体，**体积变大时最多 dump 3 次**。
    ///
    /// 为什么累积而不是只看第一块：这几个接口的体可能是分块到达的，
    /// 而"过期日期 / 错误状态"这种字符串完全可能跨块。
    static func probeNPVModuleBody(url: URL, taskID: Int, data: Data) {
        guard UserDefaults.detailedLogProbes, isNPVModuleEndpoint(url), !data.isEmpty else { return }

        lock.lock()
        var body = _moduleProbeBody[taskID] ?? Data()
        body.append(data)
        if body.count > 256 * 1024 { body = Data(body.suffix(256 * 1024)) }
        _moduleProbeBody[taskID] = body
        if _moduleProbeBody.count > 64 { _moduleProbeBody.removeAll() }

        let dumps = _moduleProbeDumps[url.path] ?? 0
        var printable: [String] = []
        var hexDump: String?
        if dumps < 3 {
            _moduleProbeDumps[url.path] = dumps + 1
            printable = printableRuns(body, limit: 30)
            hexDump = body.prefix(256).map { String(format: "%02x", $0) }.joined()
        }
        let size = body.count
        lock.unlock()

        guard dumps < 3 else { return }
        writeDebugLog(
            "[NPVModule] body path=\(url.path) \(size)B"
                + " printable=\(printable.joined(separator: " | "))"
        )
        if let hexDump {
            writeDebugLog("[NPVModule] hex path=\(url.path) \(hexDump.count / 2)B=\(hexDump)")
        }
    }

    // MARK: 「预热 / 预发行」关键字探针
    //
    // 扫**所有**响应字节，找"这张专辑还没发行 / 可以预收藏"这类字样的来源。
    //
    // 为什么需要：坏卡的两条路已经排除掉了 ——
    // · **元素列表**：坏卡出现在元素列表里**没有 `12`** 的曲目上（Fade Away 只有 2/3/4、
    // Notes of Color 只有 5/2/3/4），而且 `12` 那个元素里**只有 album URI + section URI**，
    // 没有任何日期字段；
    // 体里只有
    // "No entrypoint is defined…" 和 "No artists with merch…"。
    //
    // 而同一首歌两次加载的 HTTP 数据**完全一样**，
    // 卡却只在第一次出现 ⇒ 数据要么在本次会话**更早的某个响应**里（比如启动时的
    // `casita/v1/home` 或播放列表页），要么在客户端本地。本探针负责前者。
    //
    // 命中就打一行（同一 `path + needle` 只报一次），并带命中处前后各 80 字节的可打印上下文。
    // **只读、只打日志、不改任何字节。**
    private static let preReleaseNeedles: [[UInt8]] = [
        "prerelease", "pre_release", "pre-release",
        "presave", "pre_save", "pre-save",
        "preorder", "pre-order",
        "upcoming",
        "release_date", "releasedate",
    ].map { Array($0.lowercased().utf8) }

    /// 首字节分派表：只有 b ∈ {p, r, u} 的位置才需要逐个 needle 比较。
    private static let preReleaseNeedlesByFirstByte: [UInt8: [[UInt8]]] = {
        var map: [UInt8: [[UInt8]]] = [:]
        for needle in preReleaseNeedles { map[needle[0], default: []].append(needle) }
        return map
    }()

    private static var _preReleaseCarry: [Int: Data] = [:]
    private static var _preReleaseHits = Set<String>()
    /// 单块超过这个大小就不扫（图片/音频之类的大 blob）。
    private static let preReleaseScanLimit = 256 * 1024
    /// 每个 task 保留的尾巴长度：刚好够拼上下一块开头的那几个字节。
    private static let preReleaseCarryLength = 16

    static func probePreReleaseNeedles(url: URL, taskID: Int, data: Data) {
        // 扫的是**每一条**响应字节（≤256 KB 逐字节），只在「更详细的日志记录」打开时做。
        guard UserDefaults.detailedLogProbes,
              !data.isEmpty, data.count <= preReleaseScanLimit else { return }

        lock.lock()
        let carry = _preReleaseCarry[taskID] ?? Data()
        var window = Data()
        window.reserveCapacity(carry.count + data.count)
        window.append(carry)
        window.append(data)
        _preReleaseCarry[taskID] = Data(data.suffix(preReleaseCarryLength))
        if _preReleaseCarry.count > 128 { _preReleaseCarry.removeAll() }
        lock.unlock()

        let bytes = [UInt8](window)
        guard !bytes.isEmpty else { return }

        var hits: [(needle: String, context: String)] = []
        var index = 0

        while index < bytes.count {
            guard let candidates = preReleaseNeedlesByFirstByte[asciiLowerByte(bytes[index])] else {
                index += 1
                continue
            }

            for needle in candidates where index + needle.count <= bytes.count {
                guard matchesASCIIInsensitive(bytes, at: index, needle: needle) else { continue }
                let needleText = String(decoding: needle, as: UTF8.self)

                lock.lock()
                let isNew = _preReleaseHits.insert("\(url.path)|\(needleText)").inserted
                lock.unlock()

                if isNew {
                    hits.append((needleText, printableContext(bytes, around: index)))
                }
                break   // 同一块里同一种 needle 只报一次
            }

            index += 1
        }

        for hit in hits {
            writeDebugLog(
                "[PreRelease] HIT path=\(url.path) needle=\(hit.needle) ctx=\(hit.context)"
            )
        }
    }

    private static func asciiLowerByte(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }

    /// 大小写不敏感的 ASCII 比较（needle 已经全部小写）。
    private static func matchesASCIIInsensitive(_ bytes: [UInt8], at index: Int, needle: [UInt8]) -> Bool {
        for k in 0..<needle.count where asciiLowerByte(bytes[index + k]) != needle[k] {
            return false
        }
        return true
    }

    /// 命中处前后各 `radius` 字节的可打印上下文（不可打印字符换成 `·`）。
    /// 默认 80 —— `[PreRelease]` 探针原本就是这个半径，行为不变；
    /// 新增的日期串扫描用 60（日期上下文通常更短，短一点一行才放得下）。
    private static func printableContext(_ bytes: [UInt8], around index: Int, radius: Int = 80) -> String {
        let start = max(0, index - radius)
        let end = min(bytes.count, index + radius)
        var out = ""
        out.reserveCapacity(end - start)
        for byte in bytes[start..<end] {
            if byte >= 0x20, byte < 0x7F {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append("·")
            }
        }
        return out
    }

    // MARK: - 「禁用歌词功能」
    //
    // 「禁用歌词功能」是否生效。
    //
    // 选项说明原话（`ngzhwm_disable_lyrics_feature_description`）："禁用有关于自定义歌词的
    // 所有功能，**还会阻止 Spotify 返回其自带的歌词**"。也就是说这个开关必须**主动拦掉**两份数据：
    //
    // 1. 我们自己那份 —— `getLyricsDataForCurrentTrack` 已经在抛 `.invalidSource` ✔；
    // 2. **Spotify 自带那份** —— 以前两条路都漏了：
    // · 200 那条：取词抛错后走 `lyricsPayload = buffer`，把官方歌词**原样放行**；
    // · 404 那条：`didReceiveResponse` **无条件**合成 200 + 我们的占位。
    // 结果就是"开关打开后歌词照旧显示"，观感即"选项不生效"。
    static var isLyricsFeatureDisabled: Bool {
        NgzhwmSettingsViewModel.isLyricsFeatureDisabled
    }

    /// 禁用时交给 Spotify 的「没有歌词」payload —— 用它挡住 Spotify 自带的那份。
    ///
    /// 用既有的占位（"未找到歌词" + 提示行）而不是空 payload：它是本模块唯一一条
    /// "必须给出可解析响应"的既有路径，文案与其它失败路径一致，也不会让客户端拿到空数据。
    static func disabledLyricsPayload(original: Lyrics?) -> Data {
        unavailableLyricsBytes(original: original) ?? Data()
    }

    static func shouldBlock(_ url: URL) -> Bool {
        let elapsed = Date().timeIntervalSince(tweakInitTime)
        let path = url.path.lowercased()

        if url.isDeleteToken || url.isSessionInvalidation
            || path.contains("session/purge") || path.contains("token/revoke")
            || url.isAdRelated {
            return true
        }
        if path.contains("/dac/view/v1/") { return true }
        if path.contains("/esperanto/") && (path.contains("ad") || path.contains("slot")) {
            return true
        }

        // 上报 / 遥测（设置页「隐私与上报」，默认开）。判据与功能白名单都在
        // `TelemetryEndpointRules`，这里只是唯一那处接入点 —— 两条传输层
        // （`SPTDataLoaderService` 与 `HttpClientURLSession`）都会问到它。
        //
        // 刻意**不**放进下面那段 30s 宽限里：启动瞬间的上报正是要拦的东西。
        if TelemetryBlocker.shouldBlock(url) { return true }

        // 30s grace: signup/public is part of fresh-login; blocking pre-30s
        // breaks first-launch.
        if elapsed > 30 {
            return url.isAccountValidate || url.isOndemandSelector
                || url.isTrialsFacade || url.isPremiumMarketing || url.isPendragonFetchMessageList
                || url.isPushkaTokens
                || url.path.contains("signup/public")
                // ⚠️ **`apresolve` 不在这里拦** —— 见
                // `blockedResponseData` 里那段说明（它不是登出端点，是"音频接入点在哪"）。
                || url.path.contains("pses/screenconfig")
                || url.path.contains("v1/customize")
        }
        return false
    }

    static func shouldModify(_ url: URL) -> Bool {
        let shouldPatchPremium = BasePremiumPatchingGroup.isActive || PremiumBootstrapGroup.isActive
        let shouldReplaceLyrics = BaseLyricsGroup.isActive
        let isDAC = url.path.lowercased().contains("/dac/view/v1/")

        return (shouldReplaceLyrics && url.isLyrics)
            || (shouldPatchPremium && (
                url.isBootstrap || url.isCustomize ||
                url.isRemoteConfiguration || url.isAccountAttributes ||
                url.isPremiumPlanRow || url.isPremiumBadge || url.isPlanOverview ||
                isDAC
            ))
            || BrowsitaSectionStripper.shouldHandle(url)
            // 正在播放页元素列表：补卡片，或「禁用歌词功能」时**摘掉**卡片。
            // ⚠️ 注意 `BrowsitaSectionStripper.shouldHandle` 本身就覆盖 `/scrollsita/`，
            // 所以上一行已经让这个 URL 进入改写流程 —— 这一条只决定 `patch` 里
            // "要不要注入那个 5 元素"；`isLyricsCardElementInjectionEnabled` 现在恒为真。
            || ((NgzhwmSettingsViewModel.isLyricsCardElementInjectionEnabled
                 || isLyricsFeatureDisabled)
                && ScrollsitaLyricsElementInjector.shouldHandle(url))
    }

    static func blockedResponseData(for url: URL) -> Data {
        if url.isAccountValidate {
            return #"{"status":1,"country":"US","is_country_launched":true}"#.data(using: .utf8)!
        }
        if url.isTrialsFacade {
            return #"{"result":"NOT_ELIGIBLE"}"#.data(using: .utf8)!
        }
        if url.isPremiumMarketing {
            return #"{}"#.data(using: .utf8)!
        }
        if url.isSessionInvalidation
            || url.path.contains("session/purge")
            || url.path.contains("token/revoke")
            || url.path.contains("signup/public") {
            // Logout daemons parse the body; synthetic OK keeps them off the
            // actual logout codepath.
            return #"{"status":"OK"}"#.data(using: .utf8)!
        }
        // 症状：「退出重进 Spotify **大概率无法播放全部歌曲**（位置冻在 9.5s、时长却是
        // 238s）」「歌单里的歌**全部消失**，重进全是灰色；有时只显示一部分」。
        //
        // **`apresolve` 不该被拦**：`apresolve.spotify.com` **不是登出端点**，它回答的是
        // 「**音频/内容的接入点在哪**」（真响应形如 `{"accesspoint":[…]}`）。
        // 给它回 `{"status":"OK"}` + 30 秒后整条拦掉 ⇒ App 拿不到接入点 ⇒ 三件事一起出现：
        // · 播放位置冻住（`⚠️ position stalled at 9.5s for ~3s (dur=238.0s)`）；
        // · 内容请求打不到接入点 ⇒ **歌单列表空 / 只加载一部分**；
        // · 可播放性判不出来 ⇒ **整列表变灰**。
        // 这也解释了"换代理没用"（这是本地行为）与"退出重进后大概率"（30 秒后才开始拦）。
        // ⇒ 现在**原样放行**：让它自己去解析接入点。登出保护一个都没少
        // （`session/purge` / `token/revoke` / `DeleteToken` / `signup/public` 照旧拦）。
        // ⚠️ `[NET] Auth request: … apresolve …` 那行**保留**（它是有用的现场判据）。
        if url.path.contains("pses/screenconfig") {
            return #"{}"#.data(using: .utf8)!
        }
        if url.path.contains("v1/customize"), let replay = customizeReplay {
            return replay.data
        }
        return Data()
    }

    enum PatchTag: String {
        case bootstrap   = "bootstrap"
        case customize   = "customize"
        case remoteConfiguration = "RemoteConfiguration"
        case accountAttributes   = "AccountAttributes"
        case planRow     = "PremiumPlanRow"
        case planBadge   = "YourPremiumBadge"
        case planOverview = "PlanOverview"
        case dacEmpty    = "dac"
        case casitaStrip = "casitaStrip"
        case lyricsCardElement = "LyricsCardElement"
        case lyricsCardElementStripped = "LyricsCardElementStripped"
    }

    struct PatchResult {
        let data: Data
        let tag: PatchTag
    }

    static func patch(url: URL, buffer: Data) throws -> PatchResult? {
        // 9.2.0 的两条配置响应（9.1.x 上不会命中）。
        // 旧链路（customize/bootstrap）在这版已经不请求了，所以改写点搬到这里。
        if url.isRemoteConfiguration {
            var resolved = try ResolveResponse(serializedBytes: buffer)
            modifyResolvedConfiguration(&resolved.configuration)
            return PatchResult(data: try resolved.serializedData(), tag: .remoteConfiguration)
        }
        if url.isAccountAttributes {
            var attributes = try AccountAttributesResponse(serializedBytes: buffer)
            modifyAccountAttributes(&attributes)
            return PatchResult(data: try attributes.serializedData(), tag: .accountAttributes)
        }

        if url.isPremiumPlanRow {
            return PatchResult(
                data: try getPremiumPlanRowData(
                    originalPremiumPlanRow: try PremiumPlanRow(serializedBytes: buffer)
                ),
                tag: .planRow
            )
        }
        if url.isPremiumBadge {
            return PatchResult(data: try getPremiumPlanBadge(), tag: .planBadge)
        }
        if url.isBootstrap {
            var msg = try BootstrapMessage(serializedBytes: buffer)
            UserDefaults.hasPatchedBootstrap = true
            if UserDefaults.patchType == .requests {
                modifyRemoteConfiguration(&msg.ucsResponse)
            }
            return PatchResult(data: try msg.serializedBytes(), tag: .bootstrap)
        }
        if url.isCustomize {
            // 抓取必须在**任何改写之前**：这个 buffer 是服务器原样给的那份，
            // 下面 `serializedData` 之后就是我们的版本了。
            dumpCustomizeBodyIfEnabled(buffer)

            var msg = try CustomizeMessage(serializedBytes: buffer)
            modifyRemoteConfiguration(&msg.response)
            let data = try msg.serializedData()
            cachedCustomizeData = data

            // 补：症状是退出重进后歌曲全黑，过一会儿部分才恢复。
            // "过了一会"就是**这一行到启动之间的秒数** —— 服务器真 body 到达之前，
            // App 手上只有 304 回放的那一份（种子或上一场的 body），账号态也还没被改写。
            // 以前没有任何一行能量这个窗口的长短 ⇒ 这条链只能靠猜。现在只报一次。
            if !didReportBodyArrival {
                didReportBodyArrival = true
                // ⚠️ `launchAt` 是**非可选**的 `Date`（`private static let launchAt = Date`）
                // ⇒ 直接算差值，**不能写 `launchAt.map { … } ?? 0`**编译错：
                // `value of type 'Date' has no member 'map'`。
                let seconds = Date().timeIntervalSince(launchAt)
                writeDebugLog(
                    String(
                        format: "[CustomizeSeed] the real body arrived — %.1fs after launch."
                            + " Until this line, Spotify rendered whatever the 304 replay handed it"
                            + " (that is the window where lists come up empty or grey), and the account state below is the first one we could see.",
                        seconds
                    )
                )
            }
            return PatchResult(data: data, tag: .customize)
        }
        if url.isPlanOverview {
            return PatchResult(data: try getPlanOverviewData(), tag: .planOverview)
        }
        if url.path.lowercased().contains("/dac/view/v1/") {
            // Empty body = "no ad to render" to the DAC consumer.
            return PatchResult(data: Data(), tag: .dacEmpty)
        }
        // 诊断：scrollsita 的**每一条**响应都打一份元素清单 —— 与开关无关，永远打。
        //
        // 这是排查"预热卡时有时无 / 第一次进页面和退出重进不一样"的唯一直接证据：
        // 同一首歌在不同时刻拿到的元素列表**可能不是同一份**，而"没有注入日志"本身
        // 分不出"服务端本来就带那个元素"和"客户端走了缓存、我们没看到响应"。
        // 见 `ScrollsitaLyricsElementInjector.logElementManifest`。
        if ScrollsitaLyricsElementInjector.shouldHandle(url) {
            ScrollsitaLyricsElementInjector.logElementManifest(url: url, body: buffer)
            // 同一条响应里已经能读到曲目 id：趁 Spotify 还没来要歌词内容，先把词取回来。
            LyricsPrefetch.consider(scrollsitaURL: url)
        }

        // 「禁用歌词功能」时把服务端下发的「歌词卡片」元素**摘掉** —— 否则卡片照样在
        // （只是内容换成我们那份"未找到歌词"），用户会觉得开关没生效。
        if let stripped = ScrollsitaLyricsElementInjector.strippingLyricsElementIfNeeded(
            url: url,
            body: buffer
        ) {
            return PatchResult(data: stripped, tag: .lyricsCardElementStripped)
        }
        if NgzhwmSettingsViewModel.isLyricsCardElementInjectionEnabled,
           !isLyricsFeatureDisabled,
           ScrollsitaLyricsElementInjector.shouldHandle(url),
           let injected = ScrollsitaLyricsElementInjector.injectIfNeeded(url: url, body: buffer) {
            return PatchResult(data: injected, tag: .lyricsCardElement)
        }
        if BrowsitaSectionStripper.shouldHandle(url) {
            if let stripped = BrowsitaSectionStripper.strip(buffer, url: url) {
                return PatchResult(data: stripped, tag: .casitaStrip)
            }
            return nil
        }
        return nil
    }
}
