import Foundation

struct GeniusSong: Decodable {
    var lyrics: GeniusLyrics
    var language: String
    /// 这条记录自己的歌名与歌手署名。
    ///
    /// 为什么要解码它们：下面核对"取到的是不是这首歌"。可选 —— 响应里没这两个字段
    /// 就跳过那一道，而不是让整条解码失败。
    var title: String?
    var artistNames: String?

    /// Genius's edition links: the original, its translations and its
    /// romanization as sibling song records.
    var translationSongs: [GeniusTranslationSong]?
}

struct GeniusTranslationSong: Decodable {
    var id: Int
    var language: String?
    var lyricsState: String?
    var title: String?
}
