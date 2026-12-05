import Foundation

struct LrclibSong: Decodable {
    var name: String
    /// 这条记录的歌手署名与时长。
    ///
    /// 为什么要解码它们：`/get` 是按名字查的，回的是**候选**，不核对就等于
    /// "拿这条记录的歌名当这首歌的歌名"。LRCLIB 的匹配里 `duration` 是硬条件
    /// （±2s），但我们还带"去括号再查一次"这一枪 —— 那一枪对
    /// `Our Memories (Instrumental)` 会回**人声版**的记录，只有核对才能挡住。
    ///
    /// 可选是为了兼容不返回这两个字段的镜像：缺字段 ⇒ 那条校验不成立 ⇒ 按未命中处理，
    /// 而不是解码失败（解码失败会把"镜像少了字段"变成"所有歌都没词"）。
    var artistName: String?
    var duration: Double?
    var plainLyrics: String?
    var syncedLyrics: String?
    var instrumental: Bool

    /// 这条记录是否带**逐词**时间轴。逐词不在 `syncedLyrics`（那永远是行级 LRC）里，
    /// 而在下面的 `lyricsfile` 里。
    var hasWordSync: Bool?

    /// 记录的 Lyricsfile：一份 YAML，行带 start/end，词带各自的 start。
    var lyricsfile: String?
}
