import Foundation

enum LyricsSource: Int, CaseIterable, CustomStringConvertible {
    case genius
    case lrclib
    case musixmatch
    case petit
    case notReplaced
    // 新增分支追加在末尾，避免改变既有 rawValue 导致已存设置错位。
    case spicy
    case netease
    /// 自动优选：不是单一来源，而是按地区与时间轴质量排好序的一条链路。
    /// 作为来源选择器里的一项，与具体来源互斥。
    ///
    /// 取代原来的「多级回退」（`.multiLevel`）。
    /// **rawValue 保持 7 不变** —— 用户盘上存的就是这个整数，改名会把他们
    /// 已选的「多级回退」重置成默认来源。行为差异见 `LyricsAutoSelect` 文件头。
    case autoSelect
    /// AMLL：提供高质量逐词歌词与丰富的歌词结构（amll.dev）。
    /// 追加在末尾，避免改变既有 rawValue。
    case amllTtml
    /// Apple Music **官方** TTML（实验）。追加在末尾，避免改变既有 rawValue。
    ///
    /// **刻意不出现在 `allCases` 里** —— 它不是用户在来源选择器里挑的一项，
    /// 而是由「设置 → 实验 → 启用Apple Music官方TTML歌词」这个总开关**强制**启用的
    /// （那个开关的语义就是"忽略当前所有有关于歌词的设置"）。
    /// 所以它只会在 `CustomLyrics.loadCustomLyricsForCurrentTrack` 的覆盖分支里出现，
    /// rawValue 也永远不会被写进 `lyricsSource` 这个 UserDefault。
    case appleMusicOfficialTtml
    // 补上 Taurus 有、我们缺的四个源。同样**追加在末尾**，不改既有 rawValue。
    // LRC.RED：社区 TTML 歌词库，按 ISRC 或名字检索。
    case bini
    /// Unison：人工打轴的 TTML，曲库小、质量高。
    case unison
    /// QQ 音乐：中文曲库，**逐字**（QRC）；解不开、或该条目只有明文 LRC 时退回行级。
    case qqMusic
    /// 酷狗：中文曲库，**逐字**（KRC）。
    case kugou
    /// 用户自带的歌词文件（`Documents/EeveeSpotifyLyrics/`，见 `ImportedLyricsStore`）。
    ///
    /// **不进 `allCases`**：它不是来源选择器里的一项，而是"这一首有用户的文件"时的覆盖
    /// （入口在 `CustomLyrics` 取词链最前面，开关在「歌词 → 导入歌词」）。
    case imported
    
    static var allCases: [LyricsSource] {
        return [
            .genius, .lrclib, .amllTtml, .musixmatch, .petit,
            .bini, .unison, .spicy, .netease, .qqMusic, .kugou,
            .autoSelect
        ]
    }

    // swift 5.8 compatible
    var description: String {
    switch self {
    case .genius:
        return "Genius"
    case .lrclib:
        return "LRCLIB"
    case .musixmatch:
        return "Musixmatch"
    case .petit:
        return "PetitLyrics"
    case .notReplaced:
        return "Spotify"
    case .spicy:
        // 连写的那版 `SpicyLyrics` 全部改成官方写法 `Spicy Lyrics`。
        // 这一串有三个去处：来源选择器的标签、署名兜底（`toSpotifyLyricsData` 的
        // `providedBy`）、以及日志。SL 的站点 / 条款 / attribution 文档一律写两词；
        // API 里的 `spicy_lyrics` 是**字段值**（标识符），不是展示名。
        return "Spicy Lyrics"
    case .netease:
        return "NetEase"
    case .autoSelect:
        return "lyrics_source_auto".localized
    case .amllTtml:
        return "AMLL"
    case .bini:
        return "LRC.RED"
    case .unison:
        return "Unison"
    case .qqMusic:
        return "QQ Music"
    case .kugou:
        return "KuGou"
    case .imported:
        // 显示名（注入 payload 的 `providedBy` / 页脚署名兜底）。
        return "lyrics_source_imported".localized
    case .appleMusicOfficialTtml:
        // 这是**提供者署名**（注入 payload 的 `providedBy` / 页脚那一行），不是源选择器的标签。
        //
        // 「如果歌词来源是苹果官方，显示为 Apple Inc.」——
        // 刻意**不写** "Apple Music"：署名行要的是版权方（Apple Inc.），
        // 与服务/产品名（Apple Music）区分开。实验开关那一行的文案不受影响。
        return "Apple Inc."
    }
    }

    /// 歌词偏移的**存储键**（`LyricsTimingOffset` 用，起）。
    ///
    /// 为什么不直接用 `description`：那一串是**展示名**，`autoSelect` 那一项还是
    /// 本地化串（`lyrics_source_auto.localized`）—— 用户换一次语言，
    /// 已保存的偏移就会全部对不上号。这里给每个源一个写死的英文标识，只进存储、不进 UI。
    var offsetStorageKey: String {
        switch self {
        case .genius: return "genius"
        case .lrclib: return "lrclib"
        case .musixmatch: return "musixmatch"
        case .petit: return "petit"
        case .notReplaced: return "spotify"
        case .spicy: return "spicy"
        case .netease: return "netease"
        // ⚠️ 这个字符串**不许跟着枚举一起改名**：它是起写进
        // `ngzhwm_lyricsOffsetBySourceAndTrack` 的键，改了等于把用户已存的偏移全丢掉。
        // "multiLevel" 是旧名字，保留它就是保留那些数据。
        case .autoSelect: return "multiLevel"
        case .amllTtml: return "amll"
        case .appleMusicOfficialTtml: return "appleMusic"
        // 存档键与枚举 case 仍叫 `bini`（改了等于丢用户已存的偏移与排序）；
        // 对外的名字是 LRC.RED，见 `description`。
        case .bini: return "bini"
        case .unison: return "unison"
        case .qqMusic: return "qqmusic"
        case .kugou: return "kugou"
        case .imported: return "imported"
        }
    }

    /// 从 `offsetStorageKey` 反查（读已保存的偏移时用）。认不出就是脏数据 ⇒ nil。
    init?(offsetStorageKey key: String) {
        switch key {
        case "genius": self = .genius
        case "lrclib": self = .lrclib
        case "musixmatch": self = .musixmatch
        case "petit": self = .petit
        case "spotify": self = .notReplaced
        case "spicy": self = .spicy
        case "netease": self = .netease
        case "multiLevel": self = .autoSelect
        case "amll": self = .amllTtml
        case "appleMusic": self = .appleMusicOfficialTtml
        case "bini": self = .bini
        case "unison": self = .unison
        case "qqmusic": self = .qqMusic
        case "kugou": self = .kugou
        case "imported": self = .imported
        default: return nil
        }
    }
    
    /// 自动优选**排序页**用的键 —— 与 `offsetStorageKey` 同值，但语义独立：
    /// 那个是"歌词偏移存在哪个桶里"，这个是"用户在排序页里排的是谁"。
    /// 两者都必须是**写死的英文标识**：展示名会随语言变，存进去就成了脏数据。
    ///
    /// 不是"一个能取词的源"的三项返回 nil：`Spotify`（不替换）、`自动优选`（链路本身）、
    /// Apple Music 官方 TTML（实验开关，不进链路）。
    var orderKey: String? {
        switch self {
        case .notReplaced, .autoSelect, .appleMusicOfficialTtml, .imported:
            return nil
        default:
            return offsetStorageKey
        }
    }

    var isReplacingLyrics: Bool { self != .notReplaced }

    /// 「不展示部分歌词源的翻译」开着时，**这一家**的译文要不要隐藏。
    ///
    /// 名单只收译文基本都是中文的那几家 —— 这个开关存在的理由就是"非中文用户看到中文译文只是噪声"。
    /// MxM 的译文往往是用户自己的语言；LRC.RED 不下发译文轨；Unison 视文件而定。
    /// 三家都不在名单里。
    var hidesTranslationWhenToggled: Bool {
        switch self {
        case .amllTtml, .netease, .qqMusic, .kugou:
            return true
        case .genius, .lrclib, .musixmatch, .petit, .notReplaced, .spicy,
             .autoSelect, .appleMusicOfficialTtml, .bini, .unison, .imported:
            return false
        }
    }
    
    /// 没有存过来源时的默认值。
    ///
    /// 日本用 PetitLyrics（Musixmatch 的日文覆盖差，那边它才是主力）；其他地区用**自动优选**：
    /// 链路自己会跳过没填密钥的 Spicy Lyrics（见 `CustomLyrics` 里那条 `continue`），
    /// 并按"逐字优先、覆盖兜底"排好序，比钉死某一个单源更接近"点开就有最好的那份"。
    ///
    /// ⚠️ 自动优选只在 Apple Music 样式下可选，原生样式由 `stockStyleFallback` 接手。
    static var defaultSource: LyricsSource {
        isJapaneseRegion ? .petit : .autoSelect
    }

    /// 默认来源在**当前听歌页样式**下不可用时的兜底。
    ///
    /// 目前只有一种情况：自动优选 + 原生样式。兜底选 Musixmatch —— 覆盖最广、
    /// 有 richsync 逐字，且没填令牌时会自己换一个匿名令牌，开箱就能用。
    static var stockStyleFallback: LyricsSource {
        isJapaneseRegion ? .petit : .musixmatch
    }

    private static var isJapaneseRegion: Bool {
        Locale.isInRegion("JP", orHasLanguage: "ja")
    }
}
