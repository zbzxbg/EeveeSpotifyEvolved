import AVFoundation
import UIKit

/// 本地文件的标签与内嵌封面。
///
/// Spotify 对导入的本地曲目只给了 `local_file_path` / `is_local` 和一份**由文件名生成**的
/// 元数据：没有艺人、没有封面、没有曲目 id。文件本身是带标签的（m4a 的 `©nam`/`©ART`/
/// `covr`，mp3 的 ID3v2，flac 的 Vorbis comment），用 `AVURLAsset` 读一次就都有 ——
/// 歌词检索、封面、锁屏、播放页都靠这一份。
///
/// 三条纪律：
/// · **每个路径只读一次**：`SPTPlayerTrack.metadata()` 在热路径上（一次会话几百次调用），
///   不能每次去解析文件头；
/// · **读不到就当没有**：没有标签、路径不存在、格式不支持一律退回文件名拆分，
///   不抛错、不阻塞；
/// · **不猜艺人**：文件名里的 `A - B` 只在**完全没有标签**时才拆，拆出来的是
///   「左=艺人、右=歌名」（见 `LocalTrackNaming.splitArtistTitle`）。
final class LocalTrackMetadata {

    struct Info {
        let path: String
        /// 合成 id（22 位 base64url）：本地曲目在 Spotify 侧没有 id，缓存与"同一首歌吗"
        /// 的判定需要一个稳定键，见 `LocalTrackNaming.syntheticIdentifier`。
        let identifier: String
        let title: String?
        let artist: String?
        let album: String?
        let artwork: UIImage?
        /// 标题与艺人来自文件自身的标签（而不是文件名拆分）。界面上的歌名只由这种覆盖。
        let fromTags: Bool
    }

    static let shared = LocalTrackMetadata()

    private let lock = NSLock()
    private var cache: [String: Info] = [:]
    /// 上限只是防长跑会话里越攒越多；命中率靠"同一个文件重复播放"。
    private let cacheLimit = 32

    private init() {}

    // MARK: - 入口

    /// 从曲目对象取；非本地曲目返回 nil。
    ///
    /// ⚠️ 不能在 `SPTPlayerTrackHook.metadata()` 里调这个：它内部会再调 `metadata()`，
    /// 那是同一个 hook，直接递归。hook 里用 `info(metadata:)` 传原始字典。
    ///
    /// 文件名兜底用的是 `trackTitle()` 而不是 metadata 里的 `title`：导入的曲目两者
    /// 可能不同（前者是「艺人 - 歌名」整串，后者已经是干净歌名），拆错了就等于把
    /// 一个不存在的艺人塞进检索。
    func info(for track: SPTPlayerTrack?) -> Info? {
        guard let track else { return nil }
        guard var info = info(metadata: track.metadata()) else { return nil }
        guard info.artist == nil, info.title == nil, !info.fromTags else { return info }

        guard let split = LocalTrackNaming.splitArtistTitle(track.trackTitle()) else {
            return info
        }
        info = Info(
            path: info.path,
            identifier: info.identifier,
            title: split.title,
            artist: split.artist,
            album: info.album,
            artwork: info.artwork,
            fromTags: false
        )
        return info
    }

    /// 从 metadata 字典取；非本地曲目返回 nil。
    func info(metadata: [String: String]) -> Info? {
        guard Self.isLocal(metadata: metadata) else { return nil }

        let path = metadata["local_file_path"] ?? ""
        let rawTitle = metadata["title"] ?? ""

        if !path.isEmpty {
            if let cached = cachedInfo(forPath: path) {
                return cached
            }
            if let read = readTags(at: path) {
                store(read)
                if read.title != nil || read.artist != nil {
                    return read
                }
                return read.addingFilenameFallback(rawTitle)
            }
        }

        // 没有可用路径（或文件已经不在了）：只能按文件名拆。
        return Info(
            path: path,
            identifier: LocalTrackNaming.syntheticIdentifier(for: path.isEmpty ? rawTitle : path),
            title: nil,
            artist: nil,
            album: nil,
            artwork: nil,
            fromTags: false
        ).addingFilenameFallback(rawTitle)
    }

    /// 本地曲目 URI（`spotify:local:…`）的合成 id。
    ///
    /// 整串 URI 当键：同一条 URI 逐字对应一个文件，比按 `:` 拆字段再拼更稳 ——
    /// 文件名里的冒号会让手写解析错位。
    func identifier(forLocalURI uri: String) -> String {
        LocalTrackNaming.syntheticIdentifier(for: uri)
    }

    /// 本地文件路径的合成 id。`metadata["local_file_path"]` 与 URI 是两条来源，
    /// 两边算出来的 id 必须一致，否则同一条曲目在"按路径缓存"和"按 URI 缓存"的地方
    /// 会变成两首。
    func identifier(forLocalPath path: String) -> String {
        LocalTrackNaming.syntheticIdentifier(for: path)
    }

    /// 是不是本地文件。
    ///
    /// 判据取 `is_local` / `local_file_path` 两个键：导入的曲目两个都有；只看 URI 不行 ——
    /// `SPTURL` 协议不暴露 `absoluteString`（见 `SPTPlayerTrack+Extension.swift`）。
    static func isLocal(metadata: [String: String]) -> Bool {
        if let flag = metadata["is_local"], flag == "true" || flag == "1" {
            return true
        }
        if let path = metadata["local_file_path"], !path.isEmpty {
            return true
        }
        return false
    }

    // MARK: - 读标签

    private func cachedInfo(forPath path: String) -> Info? {
        lock.lock()
        defer { lock.unlock() }
        return cache[path]
    }

    private func store(_ info: Info) {
        lock.lock()
        if cache.count >= cacheLimit {
            cache.removeAll(keepingCapacity: true)
        }
        cache[info.path] = info
        lock.unlock()
    }

    private func readTags(at path: String) -> Info? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        var title: String?
        var artist: String?
        var album: String?
        var artwork: UIImage?

        for item in asset.commonMetadata {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyTitle {
                title = Self.nonEmpty(item.stringValue)
            } else if key == .commonKeyArtist {
                artist = Self.nonEmpty(item.stringValue)
            } else if key == .commonKeyAlbumName {
                album = Self.nonEmpty(item.stringValue)
            } else if key == .commonKeyArtwork {
                let data = item.dataValue ?? (item.value as? Data)
                if let data, let image = UIImage(data: data) {
                    artwork = image
                }
            }
        }

        return Info(
            path: path,
            identifier: LocalTrackNaming.syntheticIdentifier(for: path),
            title: title,
            artist: artist,
            album: album,
            artwork: artwork,
            fromTags: true
        )
    }
}

// MARK: - 文件名兜底

private extension LocalTrackMetadata.Info {

    /// 标签缺失时用文件名补「艺人 / 歌名」。已经读到的字段不覆盖。
    func addingFilenameFallback(_ rawTitle: String) -> LocalTrackMetadata.Info {
        guard title == nil || artist == nil else { return self }

        let split = LocalTrackNaming.splitArtistTitle(rawTitle)
        return LocalTrackMetadata.Info(
            path: path,
            identifier: identifier,
            title: title ?? split?.title,
            artist: artist ?? split?.artist,
            album: album,
            artwork: artwork,
            fromTags: false
        )
    }
}

private extension LocalTrackMetadata {

    /// 标签值去空白；空串与全空白都算"没有这个标签"。
    static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
