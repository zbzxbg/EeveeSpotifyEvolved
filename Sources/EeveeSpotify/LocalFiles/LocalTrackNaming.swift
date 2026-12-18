import Foundation

/// 本地文件（`spotify:local:`）在 Spotify 侧几乎没有可用信息：`metadata()` 的 `title`
/// 是**文件名整串**、`artist_name` 为空、`image_url` 为空、`trackIdentifier` 为空。
///
/// 这里只放不碰文件系统的纯函数：从文件名拆「艺人 / 歌名」、给本地曲目造一个稳定的合成
/// id、给要导入的文件挑不撞名的名字。读标签与内嵌封面的那部分在 `LocalTrackMetadata`
/// （要 AVFoundation）。
///
/// 合成 id 的用处是**缓存键**：歌词缓存、封面缓存、"还是同一首吗"的判定都拿
/// `trackIdentifier` 当键 —— 本地曲目的那个值是空串，等于所有本地文件挤在同一个键上，
/// 第二首会直接读到第一首的歌词。
enum LocalTrackNaming {

    /// 从文件名里拆「艺人 - 歌名」。
    ///
    /// 顺序按最常见的一侧：**左边是艺人**。只认两侧都非空的**单层**分隔，遇到
    /// `A - B - C` 直接放弃 —— 歌名自带连字符时拆错比不拆更糟（凭空缩小了搜索范围），
    /// 调用方拿到 nil 就继续用整串去搜。
    static func splitArtistTitle(_ raw: String) -> (artist: String, title: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 全角与各种破折号都出现过（文件来自不同平台的导出）。
        let separators = [" – ", " — ", " - ", " － "]
        guard let separator = separators.first(where: { trimmed.contains($0) }) else {
            return nil
        }

        let parts = trimmed.components(separatedBy: separator)
        guard parts.count == 2 else { return nil }

        let artist = parts[0].trimmingCharacters(in: .whitespaces)
        let title = parts[1].trimmingCharacters(in: .whitespaces)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        return (artist: artist, title: title)
    }

    /// 本地曲目的合成 id：**22 个纯 base62 字符**，与 Spotify 自己的 id 同形。
    ///
    /// 22 位对齐 Spotify 的 id 长度（缓存键与日志输出看起来一样）；字符集刻意只用
    /// `[0-9a-zA-Z]` —— 这个 id 会出现在 `spotify:track:` URI 与 CDN/歌词请求的路径里，
    /// 带上 `-` `_` `+` `/` 会让 Spotify 自己那几条解析路径多出没必要的分支。
    ///
    /// 哈希用两条 FNV-1a 拼 128 位：这不是防碰撞的密码学哈希，但 128 位对"一台设备上
    /// 几十上百个本地文件"绰绰有余，而且纯 Swift、不引入 CryptoKit。
    static func syntheticIdentifier(for key: String) -> String {
        var high = UInt64(0xcbf2_9ce4_8422_2325)
        var low = UInt64(0x8422_2325_cbf2_9ce4)
        for byte in key.utf8 {
            high = (high ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            low = (low ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }

        var bytes = [UInt8]()
        bytes.reserveCapacity(16)
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: high >> UInt64(shift)))
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: low >> UInt64(shift)))
        }

        // 16 字节的 base64 是 24 个字符（末两个是 `==`），去掉填充正好 22 个；
        // 再把每个字符按 ASCII 取模折进 base62 —— 确定性、无外部依赖。
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var identifier = ""
        identifier.reserveCapacity(22)
        for scalar in Data(bytes).base64EncodedString().unicodeScalars where scalar != "=" {
            identifier.append(alphabet[Int(scalar.value) % alphabet.count])
        }
        return identifier
    }

    /// 给要拷进 Spotify `Documents` 的导入文件挑一个**不撞名**的文件名。
    ///
    /// 已经有同名文件时依次试 `名字 2.m4a`、`名字 3.m4a`……；没有扩展名的名字
    /// 就把序号接在末尾（`名字 2`）。序号放在扩展名前面，Spotify 按扩展名识别
    /// 格式的那一路才不会被 `名字.m4a 2` 这种名字卡住。
    ///
    /// `exists` 只回答"目标目录里有没有这个名字"，文件系统访问留给调用方 ——
    /// 这一段保持为纯逻辑，`Tests/LocalTrackNaming` 能直接真跑。
    static func uniqueImportFileName(for originalName: String, exists: (String) -> Bool) -> String {
        if !exists(originalName) { return originalName }

        let url = URL(fileURLWithPath: originalName)
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var suffix = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            if !exists(candidate) { return candidate }
            suffix += 1
        }
    }
}
