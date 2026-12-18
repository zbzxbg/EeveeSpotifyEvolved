import Foundation

struct PetitSong: Codable {
    var lyricsId: Int
    var title: String

    /// 歌手署名。搜索与取词两个接口的 `<song>` 节点都带，但这个模型以前没解码它
    /// ⇒ 回包从来没跟我们要的歌比过。可选是为了让"响应少了这一栏"走**核对不过**，
    /// 而不是整个响应解码失败。
    var artist: String?

    /// 这条录音的 ISRC（搜索回包带）。`key_isrc` 查询用它核对回包。
    var isrc: String?

    /// 这条录音的时长（毫秒，搜索回包带）。两侧都知道时用于核对。
    var duration: Double?

    var availableLyricsType: PetitLyricsType
    var lyricsType: PetitLyricsType
    var lyricsData: String

    /// 作詞者（站点上「作詞：」那一栏）。搜索与取词两个接口的 `<song>` 节点都带，
    /// 但**可能为空元素**（有的歌这一栏就是空的）⇒ 一律当可选字符串读。
    var writer: String?

    /// 把这条词投到 PetitLyrics 的账号昵称。官方词条这一栏固定是 `PetitLyrics`，
    /// 那不是一个人，署名时跳过。
    var postUserName: String?
}
