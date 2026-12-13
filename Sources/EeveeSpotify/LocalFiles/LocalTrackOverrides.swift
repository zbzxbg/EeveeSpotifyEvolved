import Foundation

/// 用户手填的本地曲目元数据（按文件路径存一条）。
///
/// 导入的本地文件可能既没有标签也没有封面，Spotify 那一份元数据只有文件名（"艺人 - 歌名"
/// 整串、艺人为空），按标题硬配很容易落到翻唱版上。这里让用户补**艺人 / 歌名**，
/// 并可选填 **Spotify 曲目 id** ——
///
/// · 填了 id：取词链路把它当真正的曲目（只认 id 的源才有机会命中），ISRC 也能按它问；
/// · 不填 id：退回到"艺人 + 歌名"的检索，和普通曲目走同一套源。
struct LocalTrackOverride: Codable, Equatable {
    var title: String?
    var artist: String?
    var spotifyTrackID: String?

    /// 三个字段都空时不该留在存储里。
    var hasAnything: Bool {
        [title, artist, spotifyTrackID].contains { value in
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// 手填元数据的存储（UserDefaults 里一段 JSON，按文件路径索引）。
///
/// 为什么按**路径**而不是曲目 id：本地文件没有 Spotify id，而路径在导入之后是稳定的；
/// 同一个路径被换掉文件内容的情况（重新导入）本来就该重新填。
enum LocalTrackOverrides {

    private static let defaultsKey = "localTrackOverrides"
    private static let lock = NSLock()
    private static var cache: [String: LocalTrackOverride]?

    static func override(for path: String) -> LocalTrackOverride? {
        guard !path.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()[path]
    }

    static func set(_ override: LocalTrackOverride?, for path: String) {
        guard !path.isEmpty else { return }
        lock.lock()
        var map = loadLocked()
        if let override, override.hasAnything {
            map[path] = override
        } else {
            map.removeValue(forKey: path)
        }
        saveLocked(map)
        lock.unlock()
    }

    static func remove(for path: String) {
        set(nil, for: path)
    }

    /// 全部条目，按文件路径排序（设置页列表用）。
    static func all() -> [(path: String, override: LocalTrackOverride)] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
            .filter { !$0.key.isEmpty }
            .sorted { $0.key < $1.key }
            .map { (path: $0.key, override: $0.value) }
    }

    /// 校验用户填的 Spotify id：22 位 base62。空串当成"没填"，非法返回 nil。
    static func validSpotifyID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 22 else { return nil }
        let alphanumerics = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        guard trimmed.unicodeScalars.allSatisfy({ alphanumerics.contains($0) }) else { return nil }
        return trimmed
    }

    // MARK: - 存储

    private static func loadLocked() -> [String: LocalTrackOverride] {
        if let cache { return cache }
        let loaded: [String: LocalTrackOverride]
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode([String: LocalTrackOverride].self, from: data) {
            loaded = decoded
        } else {
            loaded = [:]
        }
        cache = loaded
        return loaded
    }

    private static func saveLocked(_ map: [String: LocalTrackOverride]) {
        cache = map
        guard let data = try? JSONEncoder().encode(map) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
