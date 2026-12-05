import Foundation

/// 曲目的 ISRC —— 按 Spotify 曲目 id 从 Web API 的**这一条**曲目响应里取。
///
/// ## 为什么要它
///
/// ISRC 是"这条录音"的全球标识，而曲目 id 只是 Spotify 的。按 id 搜歌词时，
/// 同一份录音的专辑版 / 单曲版 / 地区版是三个 id、三份缓存；而 lrc.red 这类
/// 按 ISRC 建索引的库，一次 ISRC 就能直接落到那份词上。
///
/// ## 为什么不是从播放器 metadata 里读
///
/// `SPTPlayerTrack.metadata()` 那份字典里**没有 ISRC**（`title` / `album_title` /
/// `artist_name:*` / `duration` / `image_url` / `has_lyrics` 是它的全部键）。
/// 唯一"确实属于这一条曲目"的来源是 `/v1/tracks/<id>` 的 `external_ids.isrc` ——
/// 这个请求按 id 问，回的必然是这一条。
///
/// ## 三条纪律
///
/// · **失败就当没有**：没有令牌、网络错、字段缺失一律返回 nil，调用方退回按名字搜。
///   这不是取词链路的一部分，不能因为它拖慢或挡住取词；
/// · **令牌绝不进日志**（与 `ArtistReleasesFromSpotify` 同一条）；
/// · **按 id 缓存**：ISRC 对一条曲目是常量，进程内记着就够，不必落盘。
enum TrackISRC {

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var inFlight: Set<String> = []

    /// 已经取到过的那一份（同步；取词链路在后台队列上跑，等一次网络不值得）。
    ///
    /// 空串是"问过了、这一条没有 ISRC"的标记，对外仍当没有。
    static func cached(for trackId: String) -> String? {
        guard !trackId.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let value = cache[trackId]
        return (value?.isEmpty == false) ? value : nil
    }

    /// 没有缓存时**后台**问一次；本次调用不等结果（下一次取词就有缓存了）。
    ///
    /// 为什么要"下一次"：`getLyrics` 是同步的、整条链路有预算（见 `LyricsAutoSelect`），
    /// 为 ISRC 多等一次往返会把本来够用的源挤出去。而曲目一旦播过，下一次
    /// （重播 / 切回来 / 锁屏那一路）就能命中缓存。
    static func prefetch(for trackId: String) {
        guard !trackId.isEmpty else { return }

        lock.lock()
        if cache[trackId] != nil || inFlight.contains(trackId) {
            lock.unlock()
            return
        }
        inFlight.insert(trackId)
        lock.unlock()

        // 令牌还没抓到（启动早期）**不缓存失败**：令牌通常几百毫秒内就到，
        // 这里记成"没有"会让这一首整个会话都拿不到 ISRC。
        guard let token = spotifyAccessTokenSnapshot(), !token.isEmpty else {
            lock.lock()
            inFlight.remove(trackId)
            lock.unlock()
            return
        }

        var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/tracks/\(trackId)")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0

            guard let data, error == nil, status == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let reason = error.map { String(describing: $0) } ?? "-"
                writeDebugLog("[ISRC] \(trackId): lookup failed, status \(status), \(reason)")
                finish(trackId, isrc: nil)
                return
            }

            let raw = (json["external_ids"] as? [String: Any])?["isrc"] as? String
            let isrc = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
            let usable = (isrc?.isEmpty == false) ? isrc : nil

            if let usable {
                writeDebugLog("[ISRC] \(trackId): \(usable)")
            } else {
                writeDebugLog("[ISRC] \(trackId): the response carries no isrc")
            }
            finish(trackId, isrc: usable)
        }.resume()
    }

    private static func finish(_ trackId: String, isrc: String?) {
        lock.lock()
        inFlight.remove(trackId)
        // 失败也记成"没有"，否则每一首歌都会重打一次请求。
        cache[trackId] = isrc ?? ""
        lock.unlock()
    }
}
