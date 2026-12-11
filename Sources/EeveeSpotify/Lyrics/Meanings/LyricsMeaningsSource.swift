import Foundation

/// 「歌曲 id → 标注」的取数：先搜歌，再读 referents。纯 Foundation（`Tests/LyricsMeanings` 会把它编进来跑）。
///
/// 两个请求都走 Genius 的公开 Web API（与歌词源同源、不需要令牌）：
/// ① `GET /api/search/song?q=<歌名 艺人>` —— 结果是**按相关度**排的，所以要自己核对歌名；
/// ② `GET /api/referents?song_id=<id>` —— 解析在 `LyricsMeanings` 里。
enum LyricsMeaningsSource {

    static var isEnabled: Bool { UserDefaults.lyricsMeanings }

    // MARK: - 缓存

    private struct Entry {
        let meanings: [LyricMeaning]
        let fetchedAt: Date
    }

    private static var cache: [String: Entry] = [:]
    private static var inFlight: Set<String> = []
    private static let lock = NSLock()
    /// 有标注：半小时；没有：十分钟（新歌的标注可能刚写出来）。
    private static let hitTTL: TimeInterval = 30 * 60
    private static let missTTL: TimeInterval = 10 * 60

    static func cached(trackID: String) -> [LyricMeaning]? {
        guard !trackID.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[trackID] else { return nil }
        let ttl = entry.meanings.isEmpty ? missTTL : hitTTL
        guard Date().timeIntervalSince(entry.fetchedAt) < ttl else {
            cache[trackID] = nil
            return nil
        }
        return entry.meanings
    }

    /// - Note: 回调**一定**在主队列上；没有标注时给空数组而不是 nil。
    static func load(
        trackID: String,
        title: String,
        artist: String,
        completion: @escaping ([LyricMeaning]) -> Void
    ) {
        guard isEnabled, !trackID.isEmpty, !title.isEmpty else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        if let cached = cached(trackID: trackID) {
            DispatchQueue.main.async { completion(cached) }
            return
        }

        lock.lock()
        let alreadyRunning = !inFlight.insert(trackID).inserted
        lock.unlock()
        // 有请求在飞：它回来会把结果推给页面（同一首歌不会有两个页面同时挂着）。
        guard !alreadyRunning else { return }

        searchSongID(title: title, artist: artist) { songID in
            guard let songID else {
                writeDebugLog("[Meanings] \(title) — \(artist): no Genius song match")
                finish(trackID: trackID, meanings: [], completion: completion)
                return
            }
            getJSON("https://genius.com/api/referents?song_id=\(songID)") { data in
                let meanings = data.map(LyricsMeanings.meanings(fromReferents:)) ?? []
                writeDebugLog(
                    "[Meanings] \(title) — \(artist): song \(songID), \(meanings.count) annotation(s)"
                )
                finish(trackID: trackID, meanings: meanings, completion: completion)
            }
        }
    }

    private static func finish(
        trackID: String,
        meanings: [LyricMeaning],
        completion: @escaping ([LyricMeaning]) -> Void
    ) {
        lock.lock()
        inFlight.remove(trackID)
        cache[trackID] = Entry(meanings: meanings, fetchedAt: Date())
        lock.unlock()
        DispatchQueue.main.async { completion(meanings) }
    }

    // MARK: - 搜歌

    private static func searchSongID(title: String, artist: String, completion: @escaping (Int?) -> Void) {
        // 搜索词也用去掉括号段/`feat.` 尾巴的那一份：Genius 上正主的标题通常没有这些后缀，
        // 带着它们搜出来的前排全是译文/罗马音条目。
        let query = [LyricsMeanings.searchTitle(title), artist]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        getJSON("https://genius.com/api/search/song?q=\(encoded)") { data in
            guard let data else {
                completion(nil)
                return
            }
            completion(LyricsMeanings.songID(fromSearch: data, title: title, artist: artist))
        }
    }

    // MARK: - HTTP

    private static var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9"]
        return URLSession(configuration: configuration)
    }()

    private static func getJSON(_ urlString: String, completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var request = URLRequest(url: url)
        request.setValue("EeveeSpotify", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard let data, status == 200 else {
                writeDebugLog("[Meanings] HTTP \(status) \(urlString)")
                completion(nil)
                return
            }
            completion(data)
        }
        .resume()
    }
}
