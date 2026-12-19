import Foundation
import Combine

class NgzhwmSettingsViewModel: ObservableObject {
    // 已删除一个 key：`ngzhwm_removeMxmInterludeSymbol` ——「删除间奏符号 ♪」。
    //
    // 为什么删：那颗开关对应的行为**早已是常态**——间奏行现在无条件整行丢弃
    // （网易云 `isInterludeRow` / MxM `isMxmInterludeRow`，见两个仓库里各自的说明），
    // 开关开着关着结果一样 ⇒ 它只是个"按了没反应"的空壳，UI 行只会让人白按一次。
    // 键、Toggle、绑定日志与 l10n 一起摘掉（漏一处引用是编译错，不拆半拉子）。
    // ⚠️ 它从来没进过 `ownedKeys`，所以备份/重置那三处**不用**改。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    static let disableLyricsFeatureKey = "ngzhwm_disableLyricsFeature"
    // 已删除一个 key：`ngzhwm_neteaseRomajiLocal` ——「修改 NetEase 日语罗马字的展示方式」。
    //
    // 为什么删：它打开时会让仓库**不存**网易云下发的 `romalrc`，改走本地 CFS 转换。
    // 而 `romalrc` 是人工整理的行级罗马字，汉字读音明显比本地那条管线准 ⇒
    // 开关的默认值（关 = 用官方）本来就是对的，打开只会降级，是个能被误按的空壳。
    // 键、Toggle、绑定日志与 l10n 一起摘掉。
    // ⚠️ 它从来没进过 `ownedKeys`，所以备份/重置那三处**不用**改。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    /// 键名里的 `netease` 是历史：这一项早先只管网易云的翻译按钮，现在对**所有源**生效。
    /// 字符串值不能跟着改名 —— 它已经在用户盘上，改了等于把所有人的选择重置。
    static let hideLyricsTranslationKey = "ngzhwm_neteaseHideTranslation"
    static let wordByWordLyricsKey = "ngzhwm_wordByWordLyrics"
    // 已删除一个 key：`lyricsDuetLayout` ——「对唱布局」。
    //
    // 为什么删：分边只对带 `ttm:agent` 的 TTML 源有意义（AMLL / Apple 官方 TTML），
    // 其它源上没有歌手信息、这颗开关本来就不起作用；而数据里真有两边时，"谁站哪边"
    // 就是歌词本身的一部分（Apple Music 也没有这个开关）。现在改成**有数据就分边**，
    // 不再让用户为一件没得选的事按一次。Toggle、页脚、getter 与 l10n 一起摘掉。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    /// 「AMLL 优先」的 UserDefaults 键。
    ///
    /// ⚠️**恢复**：曾因用户一句"感觉没什么用"把整条链删掉
    /// （提交 `50528cd`，8 个文件），用户随后要求加回来。键名沿用旧名
    /// （`ngzhwm_amllPreferred`），设备上可能还留着上次的值。
    static let amllPreferredKey = "ngzhwm_amllPreferred"
    // 已移除一个 key：`ngzhwm_syntheticLineTiming` —— 「补全歌词时间轴」。
    //
    // 为什么删：真机 A/B（用户关掉它跑了一整场）结论是"差不多、或略好一点"，而**给本来就
    // 没有时间轴的源（Genius / Petit 纯文本）伪造一层时间轴本身就不合语义** ——
    // 估算出来的 offset 只会让整首都不准。现在：
    // · **真实歌词源一律不再合成时间轴**（`LyricsDto.toSpotifyLyricsData` 里那段已删）；
    // · 只有**占位文案**仍然补（`makeUnavailableLyrics` 里写死）——
    // 那是"未找到歌词"这一行能不能显示出来的前提，不是给某个源伪造时间轴。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    // 已删除两个 key：`ngzhwm_injectLyricsCardElement` / `ngzhwm_lyricsEntryPointFlag` ——
    // 它们对应的两段行为现在**写死为开**（补卡片元素见文件底部那个 getter；歌词入口那条
    // 替换见 `DynamicPremium+ModifyingFunctions.lyricsEntryPointFlagName` 的说明），不再是开关。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    // 已移除一个 key：`ngzhwm_hideOfficialLyrics` ——
    // 它对应的行为已在下面**写死启用**，不再读 UserDefaults。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    static let blurredLyricsBackdropKey = "ngzhwm_blurredLyricsBackdrop"
    static let lyricsBackdropMaterialKey = "ngzhwm_lyricsBackdropMaterial"

    static var isLyricsFeatureDisabled: Bool {
        UserDefaults.standard.bool(forKey: disableLyricsFeatureKey)
    }

    /// 设备主语言是否为中文（简体/繁体）。
    static var isChineseDevice: Bool {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
    }

    /// 读取带默认值的布尔开关：key 尚未写入时返回 defaultValue，否则返回已存值。
    private static func bool(forKey key: String, defaultValue: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil
            ? defaultValue
            : UserDefaults.standard.bool(forKey: key)
    }

    static var isWordByWordLyricsEnabled: Bool {
        bool(forKey: wordByWordLyricsKey, defaultValue: true)
    }

    // MARK: -逐语言罗马化 / 译文的键
    //
    // 三颗**逐语言**罗马化开关（设置 → 歌词 那一页）—— 与 `LyricLinesAdapter
    // .romanizationSwitchesFingerprint`、`LyricsDto`、`AmllLyricsMapper`、
    // `NeteaseLyricsRepository` / `MusixmatchLyricsRepository` 里读的**是同一批键**。
    //
    // ⚠️ 那几处目前仍是**字面量**（本轮没一起改，避免把一次"加开关"扩成一次全仓重构）。
    // 这里的三颗都只为写默认值/迁移用：日/韩的默认值是开，中文是关（见下面两个
    // `apply…IfNeeded`）。
    static let japaneseRomanizationKey = "ngzhwm_japaneseRomanization"
    static let chineseRomanizationKey = "ngzhwm_chineseRomanization"
    static let koreanRomanizationKey = "ngzhwm_koreanRomanization"

    /// 我们自己绘制的歌词层要不要画译文行（**不分来源**）。
    ///
    /// 默认跟随设备语言：中文（简/繁都算）设备默认**显示**，其余默认**隐藏** ——
    /// 这些源给的译文基本都是中文，英文用户看到只会是噪声。
    static var isHideLyricsTranslationEnabled: Bool {
        bool(forKey: hideLyricsTranslationKey, defaultValue: !isChineseDevice)
    }

    /// （**日/韩罗马化与歌词翻译默认开启，中文罗马化默认关闭**）——
    /// 一次性把这两类默认值**写进键里**，且**只对从没写过的键**动手。
    ///
    /// 中文不写：华语歌词本来就是汉字，多出来的拼音行会把当前行挤下一格，观感代价大于收益；
    /// 日/韩的罗马字则是多数人真需要的。
    ///
    /// ⚠️ 为什么不是"把读取处的默认值改成 true"就完事：这几颗开关在别处是**按字面量键**
    /// 读的（`LyricLinesAdapter` / `LyricsDto` / 两个歌词源，见上面「逐语言罗马化 / 译文的键」
    /// 那段说明），只改扩展页那个合成 getter 会做出一个**骗人的开关**（显示开着、歌词里却没有
    /// 罗马音）✗。写键才是"真开"。
    ///
    /// 做法与 `LyricsOptions.applyGeniusFallbackDefaultIfNeeded` /
    /// `UserDefaults.applyTabBarSystemGlassDefaultIfNeeded` **完全一致**：
    /// 只跑一次（marker 记着），之后**尊重用户自己的开关** —— 已经手动关过的键不动。
    static func applyRomanizationAndTranslationDefaultsIfNeeded() {
        let marker = "ngzhwm_romanizationTranslationDefaultsApplied"
        guard !UserDefaults.standard.bool(forKey: marker) else { return }
        UserDefaults.standard.set(true, forKey: marker)

        // 「展示罗马化歌词」：日/韩两颗，只有**从没写过**的才写成开。
        for key in [japaneseRomanizationKey, koreanRomanizationKey]
        where UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(true, forKey: key)
        }

        // 「展示歌词翻译」与「隐藏译文」是**同一个键的反相**。
        // 写的是**设备相关**的默认值（与 getter 里的 `!isChineseDevice` 同口径）：
        // 中文设备写 false（显示），其余写 true（隐藏）—— 这些源给的译文基本都是中文。
        // ⚠️ 旧版本这里写死 false，等于把"英文设备默认隐藏"那条 getter 默认值架空了。
        // 已经跑过旧迁移的设备（键已被写成 false）保持原样：分不清那是迁移写的还是用户关的。
        if UserDefaults.standard.object(forKey: hideLyricsTranslationKey) == nil {
            UserDefaults.standard.set(!isChineseDevice, forKey: hideLyricsTranslationKey)
        }

        writeDebugLog(
            "[INIT] romanization / translation defaults applied once"
                + " — only keys that had never been written; a device that chose otherwise keeps its choice"
        )
    }

    /// **一次性**把盘上的「中文罗马化」关掉 —— 为「默认值由开改成关」补一刀。
    ///
    /// 为什么要单独一条：上面那个迁移在旧版本里已经把 `true` 写进了这颗键，盘上是一个具体的
    /// 值，只改默认值追不到它（读处拿到的是 `true`，`?? false` 不会被用上）。
    ///
    /// 只发生一次（标记键），之后设置页那颗开关是唯一真相。做法与
    /// `UserDefaults.applyTabBarSystemGlassDefaultIfNeeded` 一致。
    static func applyChineseRomanizationOffDefaultIfNeeded() {
        let marker = "ngzhwm_chineseRomanizationDefaultOffApplied"
        guard !UserDefaults.standard.bool(forKey: marker) else { return }
        UserDefaults.standard.set(true, forKey: marker)

        guard UserDefaults.standard.bool(forKey: chineseRomanizationKey) else { return }
        UserDefaults.standard.set(false, forKey: chineseRomanizationKey)
        writeDebugLog(
            "[INIT] Chinese romanization switched off once (the stored switch said on)"
                + " — from here on the switch in Settings → Lyrics decides"
        )
    }

    /// 「AMLL 优先」：开启后先向 AMLL 要逐词歌词，没正常返回再回退到用户在来源选择器里
    /// 设置的那个源（连同它的相关设置）。
    ///
    /// 回退到「用户自己选的源」而不是硬编码一条回退链：哪个源适合兜底完全取决于地区与
    /// 语言 —— 日本用户设 PetitLyrics、大陆用户设网易云、其它地区设 SpicyLyrics，各自
    /// 回退到最合适的地方，不需要我们再维护地区判断。
    ///
    /// **默认开**。
    ///
    /// ⚠️ `bool(forKey:defaultValue:)` 只对**从没写过这个键**的设备用默认值 ⇒ 已经手动
    /// 关过它的设备保持他关的那一档（不覆盖）。
    static var isAmllPreferred: Bool {
        bool(forKey: amllPreferredKey, defaultValue: true)
    }

    /// 「隐藏 Spotify 官方歌词」：我方来源取不到词时，**不再把 Spotify 的原始响应放行**，
    /// 而是用我们自己的一小段「未找到歌词」占位顶上去。
    ///
    /// 为什么需要：钩子在取词失败时原本是 `customLyricsData ?? buffer`，于是界面上显示的是
    /// **Spotify 自己的歌词** —— 日区那批的来源写着「プチリリ」（Spotify 的日文歌词供应商，
    /// **不带 (EeveeSpotify) 后缀**），而且不会跟着我们的罗马化设置走，
    /// 看起来就像"来源设置没生效 / 罗马化设置失效"。
    ///
    /// ⚠️ **写死为 true**：这已经是修好的行为，不再是可选项 ——
    /// 选定了某个来源，预期就是"要么显示这个来源的词，要么什么都不显示"，
    /// 而不是"取不到就悄悄换成 Spotify 的"。
    /// 想明确看官方歌词的模式仍然在：来源里选「禁用歌词替换」（`.notReplaced`）。
    static var isOfficialLyricsHidden: Bool { true }

    /// 「模糊封面背景」是否生效。
    ///
    /// 新的 Apple Music 渲染层统一开着这两个背景效果；旧的「更好的逐词歌词」
    /// 开关已经并入「歌词外观」里的逐词样式（2026-12-19）。getter 保留给旧 UIKit
    /// overlay 与 Apple Music 支持视图共用。
    static var isLyricsBlurredBackdropEnabled: Bool { true }

    /// 逐词样式的字号倍率（0.8…1.3），整份样式存在 `LyricsLookStore`。
    static var lyricsTextScale: Double {
        LyricsLookStore.current.textScale
    }

    /// 逐词样式的行距倍率（0.7…1.5）。只作用于块间距与折行间距。
    static var lyricsLineSpacingScale: Double {
        LyricsLookStore.current.spacingScale
    }

    /// 是否在模糊封面之上再叠一层系统材质压色带。与上面同一条：统一启用。
    static var isLyricsBackdropMaterialEnabled: Bool { true }

    /// 「补充模块5」（往元素列表里补 `5` = 保留官方布局时那个歌词预览模块）。
    ///
    /// 背景：`scrollsita/v1/scroll/spotify:track:<id>`（正在播放页的**元素列表**）
    /// 只在"Spotify 自己有官方歌词"的曲目上多下发一个元素（内层字段号 5，只引用曲目 URI）。
    /// 补上之后，缺这一项的响应会被写入这一项（byte 级，只在能完整解析时动手，
    /// 任何异常都原样放行）。见 `ScrollsitaLyricsElementInjector`。
    ///
    /// **写死为 true**："404 曲目也有歌词卡片"是既有观感，关掉只会少一张卡。
    static var isLyricsCardElementInjectionEnabled: Bool { true }
}
