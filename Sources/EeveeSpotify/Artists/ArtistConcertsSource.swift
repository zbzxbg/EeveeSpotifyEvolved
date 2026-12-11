import Foundation
import UIKit

/// 「巡演」卡片的取数：搜索页找 id → 日历页读 JSON-LD。
///
/// 两个请求都是**外部网页**，所以这里比歌词源更保守：只认归一化后名字对得上的艺人、
/// 解析失败就当没有、每次进页只发一次（有缓存与在飞去重）。
enum ArtistConcertsSource {

    /// 卡片上那一行日期（月/日，跟随系统语言）。不写星期：卡片那一栏只有 ~84pt。
    static let cardDateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    static var isEnabled: Bool { UserDefaults.artistConcerts }

    // MARK: - 缓存

    private struct Entry {
        let concerts: [ArtistConcert]
        let fetchedAt: Date
        let ttl: TimeInterval
    }

    private static var cache: [String: Entry] = [:]
    private static var inFlight: Set<String> = []
    private static let lock = NSLock()
    /// 有演出：半小时内不重复问；没演出：十分钟（艺人可能刚开票）。
    private static let hitTTL: TimeInterval = 30 * 60
    private static let missTTL: TimeInterval = 10 * 60

    /// 已经取到过的那一份（同步；`layoutSubviews` 那一拍要用）。
    static func cached(for artist: String) -> [ArtistConcert]? {
        let key = ArtistConcerts.normalized(artist)
        guard !key.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[key] else { return nil }
        guard Date().timeIntervalSince(entry.fetchedAt) < entry.ttl else {
            cache[key] = nil
            return nil
        }
        return entry.concerts
    }

    // MARK: - 取数

    /// - Note: 回调**一定**在主队列上；没有演出时给空数组而不是 nil。
    static func fetch(artist: String, completion: @escaping ([ArtistConcert]) -> Void) {
        let key = ArtistConcerts.normalized(artist)
        guard !key.isEmpty, isEnabled else {
            DispatchQueue.main.async { completion([]) }
            return
        }

        if let cached = cached(for: artist) {
            DispatchQueue.main.async { completion(cached) }
            return
        }

        lock.lock()
        let alreadyRunning = !inFlight.insert(key).inserted
        lock.unlock()
        guard !alreadyRunning else {
            // 有请求在飞：它回来会把结果推给页面，这里不再排一个回调。
            return
        }

        searchArtistID(artist: artist) { identifier in
            guard let identifier else {
                writeDebugLog("[ArtistConcerts] \(artist): no Songkick artist id on the search page")
                finish(key: key, concerts: [], completion: completion)
                return
            }
            let calendar = "https://www.songkick.com/artists/\(identifier)/calendar"
            fetchHTML(calendar) { body in
                let concerts = body.map { ArtistConcerts.concerts(inCalendarHTML: $0) } ?? []
                writeDebugLog(
                    "[ArtistConcerts] \(artist): id \(identifier), \(concerts.count) upcoming show(s)"
                )
                finish(key: key, concerts: concerts, completion: completion)
            }
        }
    }

    private static func finish(
        key: String,
        concerts: [ArtistConcert],
        completion: @escaping ([ArtistConcert]) -> Void
    ) {
        lock.lock()
        inFlight.remove(key)
        cache[key] = Entry(
            concerts: concerts,
            fetchedAt: Date(),
            ttl: concerts.isEmpty ? missTTL : hitTTL
        )
        lock.unlock()
        DispatchQueue.main.async { completion(concerts) }
    }

    // MARK: - 网页

    private static var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        configuration.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9"]
        return URLSession(configuration: configuration)
    }()

    private static func fetchHTML(_ urlString: String, completion: @escaping (String?) -> Void) {
        guard let url = URL(string: urlString) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        var request = URLRequest(url: url)
        request.setValue(UIDevice.current.safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { data, response, _ in
            // 网页并不全是 200：Songkick 对没有日历的艺人会给 304/404，
            // 那也算"没有演出"，只有非 2xx/3xx 才当成失败（一样当空）。
            guard let data, let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                writeDebugLog("[ArtistConcerts] GET \(urlString) -> \(status)")
                completion(nil)
                return
            }
            completion(String(decoding: data, as: UTF8.self))
        }
        .resume()
    }

    private static func searchArtistID(artist: String, completion: @escaping (String?) -> Void) {
        guard let query = artist.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        fetchHTML("https://www.songkick.com/search?query=\(query)&type=artists") { body in
            guard let body else {
                completion(nil)
                return
            }
            completion(ArtistConcerts.artistID(inSearchHTML: body, artist: artist))
        }
    }
}
