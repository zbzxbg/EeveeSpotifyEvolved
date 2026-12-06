import Foundation
import UIKit

/// 「歌手标识」：Apple Music 给一部分艺人做过**设计字标**，有就用它替换艺人页头那行名字。
///
/// 取法：按名字在 AM 目录里搜艺人（`types=artists` + `extend=editorialArtwork`），
/// **归一化后严格相等**才算命中 —— `types=artists` 里同名翻唱号很多，取第一条就会把
/// 别人的字标放到这一页上；命中后读 `attributes.editorialArtwork.musicContentColorLogoTrimmed`，
/// 按"页头可用宽度 × scale"把图取下来。
///
/// 那张图的地址带 `{w}` / `{h}` 两个占位，且**模板给 `.jpg` 时要换成 `.png`**：
/// 字标是透明底，jpg 会带一圈白边。
///
/// 缓存：内存一层、`Caches/ArtistLogos/<hash>.png` 一层；**搜过但没有字标的艺人也记一笔**，
/// 否则每次进页面都要再搜一遍。开关是 `UserDefaults.artistLogo`，关掉时页头保持原文。
enum ArtistLogoSource {

    private static let logTag = "ArtistLogo"
    private static let apiBase = "https://amp-api.music.apple.com"
    private static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"
        + " (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    /// 一次搜索的上限：同名号最多也就几条，5 条够用。
    private static let searchLimit = 5
    /// 取图的超时。字标是一张小图，超过这个时间基本就是网络不通。
    private static let downloadTimeout: TimeInterval = 8

    // MARK: - 当前页
    //
    // 页头的 `apply` 每拍都会调，只有**换了一位艺人**才需要重新搜；同一张图也只画一次。

    private static var currentName = ""
    private static var currentImage: UIImage?
    private static var task: Task<Void, Never>?

    /// 切页 / 关开关：把"这一页已经画过一张"的账清掉，下一次 `apply` 会重取。
    static func reset() {
        task?.cancel()
        task = nil
        currentName = ""
        currentImage = nil
    }

    /// 页头读到艺人名之后调一次（每拍都调，幂等）。同一个名字只在第一次发请求。
    static func apply(to headerView: EntityPageHeaderView, name: String) {
        guard UserDefaults.artistLogo else {
            headerView.setTitleLogo(nil)
            return
        }

        if currentName == name {
            // 同一个名字：把已知结果再喂一次（`nil` 就是"没字标"），不发请求。
            headerView.setTitleLogo(currentImage)
            return
        }

        currentName = name
        currentImage = nil
        headerView.setTitleLogo(nil)

        task?.cancel()
        let pixels = UIScreen.main.bounds.width * UIScreen.main.scale
        task = Task { @MainActor in
            let image = await logo(named: name, pixels: pixels)
            guard !Task.isCancelled, currentName == name else { return }
            currentImage = image
            headerView.setTitleLogo(image)
            if let image {
                writeDebugLog(
                    "[\(logTag)] using Apple Music's logo for \(name)"
                        + " (\(Int(image.size.width))×\(Int(image.size.height)))"
                )
            }
        }
    }

    // MARK: - 缓存

    /// 已经取到 / 已经确认没有字标的艺人（归一化名）。
    private static var memory: [String: UIImage] = [:]
    private static var withoutLogo: Set<String> = []

    private static func logo(named name: String, pixels: CGFloat) async -> UIImage? {
        let key = LockScreenArtwork.normalized(name)
        guard !key.isEmpty else { return nil }

        if let cached = memory[key] { return cached }
        if withoutLogo.contains(key) { return nil }
        if let disk = diskImage(for: key) {
            memory[key] = disk
            return disk
        }

        guard let token = try? AppleMusicOfficialTtmlLyricsRepository.webDeveloperToken() else {
            writeDebugLog("[\(logTag)] no Apple Music token — keeping Spotify's name")
            return nil
        }

        for storefront in storefronts(for: name) {
            if let image = await search(
                name: name,
                key: key,
                storefront: storefront,
                token: token,
                pixels: pixels
            ) {
                memory[key] = image
                writeDisk(image, for: key)
                return image
            }
        }

        withoutLogo.insert(key)
        return nil
    }

    // MARK: - 目录搜索

    private static func search(
        name: String,
        key: String,
        storefront: String,
        token: String,
        pixels: CGFloat
    ) async -> UIImage? {
        var components = URLComponents(string: "\(apiBase)/v1/catalog/\(storefront)/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: name),
            URLQueryItem(name: "types", value: "artists"),
            URLQueryItem(name: "limit", value: String(searchLimit)),
            URLQueryItem(name: "extend", value: "editorialArtwork"),
        ]
        guard let url = components?.url,
              let root = await json(url, token: token),
              let results = root["results"] as? [String: Any],
              let artists = results["artists"] as? [String: Any],
              let items = artists["data"] as? [[String: Any]] else { return nil }

        for item in items {
            guard let attributes = item["attributes"] as? [String: Any],
                  let found = attributes["name"] as? String,
                  LockScreenArtwork.normalized(found) == key,
                  let editorial = attributes["editorialArtwork"] as? [String: Any],
                  let logo = editorial["musicContentColorLogoTrimmed"] as? [String: Any],
                  let logoURL = logoURL(from: logo, pixels: pixels) else { continue }
            if let image = await download(logoURL) { return image }
        }
        return nil
    }

    /// 设备区域优先；另一个只当兜底（同一张字标不一定每个店面都带，日文歌在 jp 店更常见）。
    private static func storefronts(for name: String) -> [String] {
        let primary = Locale.current.region?.identifier.lowercased() ?? "us"
        let fallback = containsKana(name) ? "jp" : "us"
        return fallback == primary ? [primary] : [primary, fallback]
    }

    private static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D:
                return true
            default:
                return false
            }
        }
    }

    /// 字标的实际地址：按原图宽高比把 `{w}` / `{h}` 填成这一屏要的像素，`.jpg` 换 `.png`。
    private static func logoURL(from artwork: [String: Any], pixels: CGFloat) -> URL? {
        guard let template = artwork["url"] as? String,
              let width = (artwork["width"] as? NSNumber)?.doubleValue,
              let height = (artwork["height"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }

        let w = max(1, Int(pixels.rounded()))
        let h = max(1, Int((pixels * height / width).rounded()))
        var filled = template
            .replacingOccurrences(of: "{w}", with: String(w))
            .replacingOccurrences(of: "{h}", with: String(h))
        if filled.hasSuffix(".jpg") {
            filled = String(filled.dropLast(4)) + ".png"
        }
        return URL(string: filled)
    }

    private static func json(_ url: URL, token: String) async -> [String: Any]? {
        var request = URLRequest(url: url)
        request.timeoutInterval = downloadTimeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return root
    }

    private static func download(_ url: URL) async -> UIImage? {
        var request = URLRequest(url: url)
        request.timeoutInterval = downloadTimeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200 else { return nil }
        return UIImage(data: data)
    }

    // MARK: - 磁盘缓存

    private static func cacheDirectory() -> URL? {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("ArtistLogos", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private static func diskImage(for key: String) -> UIImage? {
        guard let directory = cacheDirectory() else { return nil }
        let url = directory.appendingPathComponent(fileName(for: key))
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private static func writeDisk(_ image: UIImage, for key: String) {
        guard let directory = cacheDirectory(),
              let data = image.pngData() else { return }
        try? data.write(to: directory.appendingPathComponent(fileName(for: key)), options: .atomic)
    }

    /// 归一化名 → 文件名：FNV-1a。**不能**用 `hashValue` —— 它在每次启动时都变。
    private static func fileName(for key: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16) + ".png"
    }
}
