import UIKit

/// 本地曲目的封面来源里，除了「文件内嵌图」之外的两档。
///
/// 1. **用户填了 Spotify 曲目 id**：公开的 oembed 接口按 id 返回一张 640 档 CDN 封面，
///    取到之后交给现有封面管线（锁屏静帧、听歌页封面、歌词页模糊底用的是同一条链）。
///    没填 id 的文件拿不到这一档。
/// 2. **什么都没有**：按「歌名 + 艺人」算一组确定的颜色画渐变，替代整块黑 ——
///    同一首歌每次都是同一组色，换歌会换色，不会出现随机闪烁。
///
/// 两者都只在这个文件真的没有内嵌图时才用得上；内嵌图永远优先。
enum LocalTrackArtwork {

    // MARK: - 按 Spotify id 取 CDN 封面

    private static let lock = NSLock()
    /// 曲目 id → 封面地址（一次命中就长期记着；封面地址对一首曲目是常量）。
    private static var cache: [String: URL] = [:]
    /// 问过、确实没有封面的 id：不再重复请求。
    private static var misses = Set<String>()
    private static var inFlight = Set<String>()

    /// 已经取到过的封面地址；没有就返回 nil 并在后台问一次。
    ///
    /// 为什么不返回 Task：调用方是渲染路径（歌词背景、播放页），它们只认同步的 URL，
    /// 拿到 nil 就保持现状、下一拍再来问 —— 请求只发一次，之后都是缓存命中。
    static func coverURL(for trackID: String) -> URL? {
        guard !trackID.isEmpty else { return nil }
        lock.lock()
        let hit = cache[trackID]
        let knownMiss = misses.contains(trackID)
        let busy = inFlight.contains(trackID)
        lock.unlock()
        if hit == nil, !knownMiss, !busy {
            prefetch(trackID: trackID)
        }
        return hit
    }

    /// 后台问一次公开的 oembed 接口；失败也记成"没有"，免得每首歌重打。
    ///
    /// 为什么不是 Web API 的 `/v1/tracks/<id>`：那条要一个真正可用的 bearer，而播放器里
    /// 能拿到的那个 token 对它回 404（同一个 id 在 oembed 上能正常取到封面）。oembed 不需要
    /// 任何令牌，返回的头像就是 640 档的 CDN 地址。
    static func prefetch(trackID: String) {
        guard !trackID.isEmpty else { return }
        lock.lock()
        if cache[trackID] != nil || misses.contains(trackID) || inFlight.contains(trackID) {
            lock.unlock()
            return
        }
        inFlight.insert(trackID)
        lock.unlock()

        guard let encoded = "https://open.spotify.com/track/\(trackID)"
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://open.spotify.com/oembed?url=\(encoded)") else {
            finish(trackID, url: nil)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data, error == nil, status == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let reason = error.map { String(describing: $0) } ?? "-"
                writeDebugLog("[LocalArt] \(trackID): lookup failed, status \(status), \(reason)")
                finish(trackID, url: nil)
                return
            }

            let raw = (json["thumbnail_url"] as? String) ?? ""
            let cover = raw.isEmpty ? nil : URL(string: raw)
            finish(trackID, url: cover)
        }.resume()
    }

    private static func finish(_ trackID: String, url: URL?) {
        lock.lock()
        inFlight.remove(trackID)
        if let url {
            cache[trackID] = url
        } else {
            misses.insert(trackID)
        }
        lock.unlock()
        writeDebugLog(
            url == nil
                ? "[LocalArt] \(trackID): the response carries no cover"
                : "[LocalArt] \(trackID): cover from the Spotify id"
        )
    }

    /// 封面地址里的 Spotify 图片 hash（`.../image/ab67616d…` 的最后一段）。
    ///
    /// 拿到它就能拼出 `spotify:image:<hash>`，写进曲目 metadata 的 `image_url` ——
    /// Spotify 自己的图片视图（迷你播放条、库列表行、播放页壳）只认这几个键，
    /// 不认我们手里的 UIImage。
    static func imageID(for trackID: String) -> String? {
        guard let url = coverURL(for: trackID) else { return nil }
        let raw = url.lastPathComponent
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard raw.count >= 32,
              raw.unicodeScalars.allSatisfy({ hexDigits.contains($0) }) else {
            return nil
        }
        return raw
    }

    /// `spotify:image:` URI；还没取到封面时 nil。
    static func spotifyImageURI(for trackID: String) -> String? {
        guard let id = imageID(for: trackID) else { return nil }
        return "spotify:image:\(id)"
    }

    // MARK: - 没有封面时的占位

    /// 按「歌名 + 艺人」算一张渐变图。同一个键永远同一张，不同歌颜色不同。
    static func placeholder(title: String, artist: String, size: CGFloat = 600) -> UIImage? {
        let key = title + "|" + artist
        var hash = UInt64(0xcbf2_9ce4_8422_2325)
        for byte in key.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }

        let hueA = CGFloat(hash % 360) / 360
        let hueB = CGFloat((hash / 360 + 47) % 360) / 360
        let start = UIColor(hue: hueA, saturation: 0.52, brightness: 0.46, alpha: 1)
        let end = UIColor(hue: hueB, saturation: 0.62, brightness: 0.24, alpha: 1)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { context in
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [start.cgColor, end.cgColor] as CFArray,
                locations: [0, 1]
            ) else { return }
            context.cgContext.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: size, y: size),
                options: []
            )
        }
    }
}
