import Foundation

/// 「实验」页的开关，以及三个从那一页**毕业**到「歌词」页的歌词开关。
///
/// 结构体名与 `experimentsOptions` 这个存储键不随 UI 位置变 —— 它们决定已落盘的数据
/// 能不能解开。三个歌词开关的 UI 在 `EeveeLyricsSettingsView` 里（伪逐字跟在「逐词歌词」
/// 主开关下面，AMLL 模糊搜索在来源一处，激进删标注在 Genius 一处），存储仍走这里，
/// 只是为了不动用户盘上那份 JSON。
struct ExperimentsOptions: Codable, Equatable {
    var liveContainerSharing: Bool
    /// 「显示 Instagram 分享位」——删过一次（它挂的 `SPTSharingSDK` /
    /// `SPTShare_FoundationImplProperties` 只在 Spotify 9.1.0 上存在），按
    /// **9.1.88 的真实形态**重做：不再 hook 类，改成强制三条服务端 flag（见
    /// `ExperimentFlagReplacements`，与Flag 覆盖走同一条管线）。
    var showInstagramDestination: Bool
    /// 「AMLL 模糊搜索」—— AMLL 的精确（spotifyId）查不到时，按歌名再搜一次
    /// （见 `AmllTtmlLyricsRepository.fuzzySearchItem`）。逐词质量闸门不受影响。
    var amllFuzzySearch: Bool
    /// 「SpicyLyrics 交叉验证」—— SpicyLyrics 的上游会把部分词和谐成
    /// 星号（`my **** line`）。打开后拿**同一首歌**在另一个源里的文本找回同一句，
    /// 只把星号那几段换掉（见 `LyricsCensorFill` / `LyricsUncensorFill`）。
    ///
    /// **默认关**：它会为每首"确实有星号"的歌多发 1~5 次请求。
    /// 旧检测正则 `\b\*{3,}\b` 只命中 `f***k` 那种写法，`my **** line` 一个都不命中 ——
    /// 所以"默认关"对绝大多数用户**不是行为倒退**。
    var spicyLyricsCrossValidation: Bool
    /// 「启用Apple Music官方TTML歌词」—— 直接接 **Apple Music 官方**的
    /// TTML（不是 AMLL 那份社区库）。
    ///
    /// 语义是**总覆盖**：打开后这一首只问 Apple Music，忽略「歌词来源」「AMLL 优先」
    /// 「Genius 回退」「多级回退」以及各来源自己的设置，失败也**不兜底**
    /// （见 `CustomLyrics.loadCustomLyricsForCurrentTrack` 顶部那一段）。
    ///
    /// ⚠️ 它需要用户在同一个设置页里粘一个 `media-user-token`（Apple 没有公开歌词 API，
    /// 见 `AppleMusicTtml+UserDefaults.swift`）。没填令牌时这一源直接抛
    /// `.missingAppleMusicToken`，界面上表现为"未找到歌词" + 一次提示弹窗。
    var appleMusicOfficialTtml: Bool
    /// 「伪逐字填充」—— 只有**行级**时间轴的来源（LRCLIB / PetitLyrics /
    /// 没有逐字档的网易云与 Musixmatch / QQ 与酷狗的 LRC 兜底），把整行按
    /// **估算演唱时长**逐字填亮，而不是一次亮起。
    ///
    /// 行内分布是估的，估偏了前沿就会提前/滞后，所以默认关。
    /// 实现见 `PseudoWordTiming`；接线在 `LyricLinesAdapter.toAppleMusicLyricLines()`。
    /// ⚠️ 它**不改变** `timingKind`（仍是 `.lineSynchronized`）—— 改了会让间奏判定
    /// 把估算值当作者时间轴。
    var pseudoWordByWordLyrics: Bool
    /// 「更激进的删除歌词标注术语」—— 打开后**凡是整行被 `[]` 包住**的行都删掉，
    /// 不再要求括号里是已知的章节名（`[Verse 1]` / `[Chorus]` / `[Produced by …]`）。
    ///
    /// 为什么需要它：`LyricsMarkerFilter` 的清单是**白名单**，Genius 上还有一堆白名单外的
    /// 标注（`[Refrain]`、`[Verse 3: X & Y]`、各种语言的自造段落名）会被当正文画到屏幕上。
    /// 白名单永远追不完，所以给一条"整行方括号就删"的粗规则，由用户自己决定要不要。
    ///
    /// ⚠️ **只对 Genius 生效**：Genius 的正文是纯文本、`[]` 在它那儿
    /// 基本只作段落标注；而 QQ / 酷狗 / 网易的 `[]` 里是时间轴或转写标记，一刀切会删掉真歌词。
    ///
    /// ⚠️ 它会误删"整行被方括号包住的真歌词"（`[I love you]` 这种写法确实存在，但极少）；
    /// 默认关，就是这个原因。
    var aggressiveMarkerRemoval: Bool
    /// 「卡拉OK人声分离」——本地跑分离模型，把正在播的这首拆成人声 + 伴奏，
    /// 听歌页收藏键上方多一颗键来开合它（见 `KaraokeEngine` / `KaraokeVocalPanel`）。
    ///
    /// **默认关，整个功能都挂在这个开关后面**（`KaraokeEngine.canActivate`）：
    /// 模型吃固定两秒窗、hop 1.5 秒，一个窗必须在这个时间内算完，
    /// 而只有较新的芯片做得到；老机型上表现为"原声照旧、一直准备中"，
    /// 更糟的是首窗特化的峰值内存可能让进程被系统按内存回收（没有 .ips）。
    /// 效果也没有在真机上定性过，所以由用户按自己的机型决定要不要开，
    /// 不是装好模型就自动出现。
    var karaokeVocalRemoval: Bool

    init(
        liveContainerSharing: Bool,
        showInstagramDestination: Bool = false,
        amllFuzzySearch: Bool = false,
        spicyLyricsCrossValidation: Bool = false,
        appleMusicOfficialTtml: Bool = false,
        pseudoWordByWordLyrics: Bool = false,
        aggressiveMarkerRemoval: Bool = false,
        karaokeVocalRemoval: Bool = false
    ) {
        self.liveContainerSharing = liveContainerSharing
        self.showInstagramDestination = showInstagramDestination
        self.amllFuzzySearch = amllFuzzySearch
        self.spicyLyricsCrossValidation = spicyLyricsCrossValidation
        self.appleMusicOfficialTtml = appleMusicOfficialTtml
        self.pseudoWordByWordLyrics = pseudoWordByWordLyrics
        self.aggressiveMarkerRemoval = aggressiveMarkerRemoval
        self.karaokeVocalRemoval = karaokeVocalRemoval
    }

    /// 手写解码：`liveContainerSharing` 之外那些都是**后加的**字段，早期盘上根本没有它们。
    /// 合成解码器遇到缺字段会抛，而 `@UserDefault` 解失败会**整份回落到 defaultValue**
    /// —— 那等于一次升级把用户已经关掉的 `liveContainerSharing` 又打开。
    /// 口径与 `FlagOverride.init(from:)` 一致：缺的键取"默认值"。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        liveContainerSharing = try container.decodeIfPresent(Bool.self, forKey: .liveContainerSharing) ?? true
        showInstagramDestination = try container.decodeIfPresent(Bool.self, forKey: .showInstagramDestination) ?? false
        amllFuzzySearch = try container.decodeIfPresent(Bool.self, forKey: .amllFuzzySearch) ?? false
        spicyLyricsCrossValidation = try container.decodeIfPresent(Bool.self, forKey: .spicyLyricsCrossValidation)
            ?? false
        appleMusicOfficialTtml = try container.decodeIfPresent(Bool.self, forKey: .appleMusicOfficialTtml)
            ?? false
        pseudoWordByWordLyrics = try container.decodeIfPresent(Bool.self, forKey: .pseudoWordByWordLyrics)
            ?? false
        aggressiveMarkerRemoval = try container.decodeIfPresent(Bool.self, forKey: .aggressiveMarkerRemoval)
            ?? false
        karaokeVocalRemoval = try container.decodeIfPresent(Bool.self, forKey: .karaokeVocalRemoval)
            ?? false
    }
}
