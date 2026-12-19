import SwiftUI
import Combine

class EeveeLyricsSettingsViewModel: ObservableObject {
    @Published var lyricsSource = UserDefaults.lyricsSource
    
    @Published var lyricsOptions = UserDefaults.lyricsOptions {
        didSet { UserDefaults.lyricsOptions = lyricsOptions }
    }
    
    @Published var chineseRomanization = UserDefaults.standard.bool(forKey: "ngzhwm_chineseRomanization") {
        didSet { UserDefaults.standard.set(chineseRomanization, forKey: "ngzhwm_chineseRomanization") }
    }
    @Published var japaneseRomanization = UserDefaults.standard.bool(forKey: "ngzhwm_japaneseRomanization") {
        didSet { UserDefaults.standard.set(japaneseRomanization, forKey: "ngzhwm_japaneseRomanization") }
    }
    @Published var koreanRomanization = UserDefaults.standard.bool(forKey: "ngzhwm_koreanRomanization") {
        didSet { UserDefaults.standard.set(koreanRomanization, forKey: "ngzhwm_koreanRomanization") }
    }
    
    @Published var wordByWordLyrics = NgzhwmSettingsViewModel.isWordByWordLyricsEnabled {
        didSet {
            UserDefaults.standard.set(
                wordByWordLyrics,
                forKey: NgzhwmSettingsViewModel.wordByWordLyricsKey
            )
            InlineLyricsHostLocator.lyricsDidChange()
        }
    }
    
    /// 「歌词外观 → 逐词歌词样式」：一份数值同时决定字号、行距、模糊、辉光和波浪。
    ///
    /// 写盘之后**不用重启**：渲染层重算排版 / 动画时直接读 `LyricsLookStore.current`
    /// （见 `NgzhwmSettingsViewModel.lyricsTextScale` 与 `AppleMusicLyricsMotionProfile`）。
    @Published var lyricsLook = LyricsLookStore.current {
        didSet {
            guard oldValue != lyricsLook else { return }
            LyricsLookStore.set(lyricsLook)
            // 锁屏歌词的片段是按字号渲出来的：让当前这一行立刻重渲，否则要等到下一句。
            LockScreenLyricsController.shared.typographyDidChange()
        }
    }

    /// 字号 / 行距滑杆继续用原来的名字，读写都落在整份 `lyricsLook` 上。
    var lyricsTextScale: Double {
        get { lyricsLook.textScale }
        set {
            var next = lyricsLook
            next.textScale = min(max(newValue, 0.8), 1.3)
            lyricsLook = next
        }
    }

    var lyricsLineSpacingScale: Double {
        get { lyricsLook.spacingScale }
        set {
            var next = lyricsLook
            next.spacingScale = min(max(newValue, 0.7), 1.5)
            lyricsLook = next
        }
    }

    /// 非焦点行的模糊强度，0…2（1 = Apple Music 原值）。
    var lyricsBlurScale: Double {
        get { lyricsLook.blur }
        set {
            var next = lyricsLook
            next.blur = min(max(newValue, 0), 2)
            lyricsLook = next
        }
    }

    /// 正在唱的字 / 词的辉光强度，0…2（1 = Apple Music 原值）。
    var lyricsGlowScale: Double {
        get { lyricsLook.glow }
        set {
            var next = lyricsLook
            next.glow = min(max(newValue, 0), 2)
            lyricsLook = next
        }
    }

    /// 正在唱的字 / 词的上抬幅度，0…2（1 = Apple Music 原值）。
    var lyricsWaveScale: Double {
        get { lyricsLook.wave }
        set {
            var next = lyricsLook
            next.wave = min(max(newValue, 0), 2)
            lyricsLook = next
        }
    }

    /// 当前数值正好等于某个预设就显示那个预设；被滑杆改过则显示「自定义」。
    var lyricsLookPreset: LyricsLookPreset {
        LyricsLookPreset.matching(lyricsLook) ?? .custom
    }

    func selectLyricsLookPreset(_ preset: LyricsLookPreset) {
        guard let look = preset.look else { return }
        lyricsLook = look
    }

    func resetLyricsLook() {
        lyricsLook = .appleMusic
    }

    /// 设置页那块实时预览用的排版：把两档倍率套到全屏那一档上。
    ///
    /// 套全屏档而不是播放器档：全屏页和设置页预览用的是同一份分档口径，
    /// 用户在这里见到的相对大小，和点开全屏歌词见到的一致。
    var previewTypography: LyricsTypographyScale {
        LyricsTypographyScale.fullscreen.applyingUserScale(
            text: lyricsTextScale,
            spacing: lyricsLineSpacingScale
        )
    }
    
    /// 「AMLL 优先」开关。
    @Published var amllPreferred = NgzhwmSettingsViewModel.isAmllPreferred {
        didSet {
            UserDefaults.standard.set(
                amllPreferred,
                forKey: NgzhwmSettingsViewModel.amllPreferredKey
            )
        }
    }

    /// 「AMLL 模糊搜索」—— 原「实验」页的一项，已搬到歌词来源一处；精确查不到时按歌名再搜一次。
    ///
    /// 存储仍在 `UserDefaults.experimentsOptions` 那份 JSON 里（键名与 UI 位置无关）：
    /// 下面三个属性都改一份副本再整份写回，不新增独立的 UserDefaults 键 ——
    /// 否则同一条设置会有两个来源，读的时候看不出哪个算数。
    /// 「逐行释义」：歌词页长按一行看 Genius 的标注。默认开；关掉一次网络都不发。
    @Published var lyricsMeanings = UserDefaults.lyricsMeanings {
        didSet {
            guard UserDefaults.lyricsMeanings != lyricsMeanings else { return }
            UserDefaults.lyricsMeanings = lyricsMeanings
        }
    }

    @Published var amllFuzzySearch = UserDefaults.experimentsOptions.amllFuzzySearch {
        didSet {
            guard UserDefaults.experimentsOptions.amllFuzzySearch != amllFuzzySearch else { return }
            var options = UserDefaults.experimentsOptions
            options.amllFuzzySearch = amllFuzzySearch
            UserDefaults.experimentsOptions = options
        }
    }

    /// 「伪逐字填充」—— 跟在「逐词歌词」主开关下面（它是逐字的一个来源策略）。
    ///
    /// 只对没有作者词轴的行走作用；`timingKind` 不变，间奏判定不受影响。
    @Published var pseudoWordByWordLyrics = UserDefaults.experimentsOptions.pseudoWordByWordLyrics {
        didSet {
            guard UserDefaults.experimentsOptions.pseudoWordByWordLyrics != pseudoWordByWordLyrics else { return }
            var options = UserDefaults.experimentsOptions
            options.pseudoWordByWordLyrics = pseudoWordByWordLyrics
            UserDefaults.experimentsOptions = options
        }
    }

    /// 「更激进的删除歌词标注术语」—— 只对 Genius 生效，所以 UI 挂在 Genius 那一节。
    @Published var aggressiveMarkerRemoval = UserDefaults.experimentsOptions.aggressiveMarkerRemoval {
        didSet {
            guard UserDefaults.experimentsOptions.aggressiveMarkerRemoval != aggressiveMarkerRemoval else { return }
            var options = UserDefaults.experimentsOptions
            options.aggressiveMarkerRemoval = aggressiveMarkerRemoval
            UserDefaults.experimentsOptions = options
        }
    }

    // 已**删除**两个开关：`injectLyricsCardElement` / `lyricsEntryPointFlag`
    // —— 它们先从这一页挪到「调试」页，随后整体写死为开（见 `NgzhwmSettingsViewModel`
    // 与 `DynamicPremium+ModifyingFunctions` 里对应的说明），属性、绑定与 l10n 都已摘掉。
    // UserDefaults 里的旧键不再被读、也不会被清；`[Settings] ... -> ON/OFF` 那两行日志
    // 随绑定一起消失。
    // 同批**删除**：`syntheticLineTiming` ——「补全歌词时间轴」验证完毕
    // （关掉后观感差不多或略好，且给纯文本源伪造时间轴不合语义），开关、key、l10n
    // 与那段合成代码一起去掉；只剩占位文案写死补时间轴。
    //
    // 已移除一个开关：`hideOfficialLyrics` —— 它对应的行为已经在
    // `NgzhwmSettingsViewModel` 里**写死启用**（见那个 getter 的说明），
    // 设置页不再暴露、也不再写 UserDefaults。
    //
    // 注：背景相关（模糊封面 / 系统材质）**没有** Published 属性 ——
    // 它们不是更好的逐词歌词自动启用。
    // 见 NgzhwmSettingsViewModel.isLyricsBlurredBackdropEnabled。
    
    @Published var disableLyricsFeature = UserDefaults.standard.bool(
        forKey: NgzhwmSettingsViewModel.disableLyricsFeatureKey
    ) {
        didSet {
            UserDefaults.standard.set(
                disableLyricsFeature,
                forKey: NgzhwmSettingsViewModel.disableLyricsFeatureKey
            )
            ExternalLyricsYield.sync()
        }
    }
    
    // 已移除一个开关：`removeMxmInterludeSymbol` ——「删除间奏符号 ♪」。
    // 它读的那个键（`ngzhwm_removeMxmInterludeSymbol`）与 UI 行一起删了，拆除的完整清单
    // 见 `NgzhwmSettingsViewModel` 顶部；这里只剩这条墓碑，免得下一个人再去找。
    
    // 已移除一个开关：`neteaseRomajiLocal` ——「修改 NetEase 日语罗马字的展示方式」。
    // 键（`ngzhwm_neteaseRomajiLocal`）、Toggle、绑定日志与 l10n 一起删。
    // 为什么删：默认值本来就是"用官方 romalrc"，而那一条是人工整理的行级罗马字，
    // 比本地 CFS 管线准；开关唯一的作用是把它换成更差的那份 ⇒ 空壳。
    // 旧设备上残留的键不再被读、也不会被清（留着无害）。
    
    @Published var hideLyricsTranslation = NgzhwmSettingsViewModel.isHideLyricsTranslationEnabled {
        didSet {
            UserDefaults.standard.set(
                hideLyricsTranslation,
                forKey: NgzhwmSettingsViewModel.hideLyricsTranslationKey
            )
        }
    }

    /// **歌词系统翻译**（Apple `Translation` 框架，纯本地）。
    ///
    /// 只给"源自己没给译文"的歌词用；翻完在每行原文下面多一行译文。
    /// 默认关 —— 它要求设置 → App → 翻译 → 语言里下好两种语言。
    /// 机制见 `Lyrics/LyricsAutoTranslation.swift`。
    @Published var lyricsAutoTranslate = UserDefaults.lyricsAutoTranslate {
        didSet {
            guard UserDefaults.lyricsAutoTranslate != lyricsAutoTranslate else { return }
            UserDefaults.lyricsAutoTranslate = lyricsAutoTranslate
        }
    }
    
    /// Musixmatch 用户令牌（54 位 hex）。
    ///
    /// 两条路：
    /// · **手填** —— 从 Musixmatch App 的「设置 → 获取帮助 → 复制调试信息」里抠出来；
    /// · **匿名令牌** —— 设置页那颗按钮（`requestAnonymousMusixmatchToken`），不授权直接换一个。
    ///
    /// 匿名那条路**整块接回来了**（提交 `271de5b` 删过它，删的理由见下面那段
    /// 历史注释）。它回来的原因很实在：本仓库不再内置 SpicyLyrics 的默认密钥，没填密钥时
    /// 这一首会自动改用 Musixmatch —— 那条回退要成立，mxm 就必须能自己拿到令牌。
    /// 取词路径里还有一处**自动**换令牌（`MusixmatchLyricsRepository.ensureTokenIfNeeded`），
    /// 没来过设置页也能用。
    ///
    /// 与旧版的差别（删掉的东西**没有**全部带回来）：
    /// · `musixmatchTokenInputAlertPublisher` **不恢复** —— 它全工程没有任何地方 `send` 过
    /// （`EeveeLyricsSettingsView` 的 `.onReceive` 收不到东西），是死订阅；
    /// · `isRequestingMusixmatchToken` 恢复，但只用来给那颗按钮画转圈 + 禁用它自己，
    /// **不再整页 `.disabled`**（旧版会让用户在转圈期间连来源都改不了）。
    @Published var musixmatchToken = UserDefaults.musixmatchToken
    var isMusixmatchTokenValid: Bool { getMusixmatchToken(musixmatchToken) != nil }

    /// 正在向 Musixmatch 换匿名令牌（设置页那颗按钮画转圈、并禁用它自己）。
    ///
    /// 随 `requestAnonymousMusixmatchToken` 一起接回来（它当初被删的原因见
    /// `AnonymousTokenHelper` 文件头）。与旧版的差别：**只禁那颗按钮**，不再整页 `.disabled`
    /// —— 转圈期间用户仍然能改来源。
    @Published var isRequestingMusixmatchToken = false

    /// SpicyLyrics 官方 API 的**客户端密钥**（`sl_pk_…`）。
    ///
    /// **本仓库不内置默认密钥**，所以这一栏是"用 SpicyLyrics 的前提"。
    /// **留空时**这一首会自动改用 **Musixmatch**（见 `CustomLyrics.loadCustomLyricsForCurrentTrack`
    /// 里那一段替换）—— 不会去走 SpicyLyrics 那条被条款禁止的内部接口。
    ///
    /// 为什么要留这一栏（而不是像上游那样内置一个公开 key）：SL 条款 §3 明写 *"Do not share a key"*，
    /// 内置在公开仓库/分发的 IPA 里的 key 就是被所有人共用，被吊销时所有装机一起坏。
    @Published var spicyLyricsApiKey = UserDefaults.spicyLyricsApiKey {
        didSet { UserDefaults.spicyLyricsApiKey = spicyLyricsApiKey }
    }
    
    @Published var showMusixmatchInvalidLanguageWarning = false
    @Published var lrclibURLState = LrclibURLState.default
    
    var animationValues: [AnyHashable] {
        [
            lyricsSource,
            lyricsOptions,
            lyricsLook,
            wordByWordLyrics,
            amllPreferred,
            amllFuzzySearch,
            pseudoWordByWordLyrics,
            aggressiveMarkerRemoval,
            // ⚠️ `hideOfficialLyrics`（已写死启用）、`syntheticLineTiming`（已整体删除）、
            // `removeMxmInterludeSymbol`（已整体删除，间奏行改为无条件丢弃），
            // 以及 `injectLyricsCardElement` / `lyricsEntryPointFlag`（已写死启用、属性已删）
            // 都**不能**再列在这里 —— 属性本身没了，列着就是编译错误。
            disableLyricsFeature,
            hideLyricsTranslation,
            lyricsAutoTranslate,
            isMusixmatchTokenValid,
            isRequestingMusixmatchToken,
            lrclibURLState,
            showMusixmatchInvalidLanguageWarning
        ]
    }
    
    var cancellables = Set<AnyCancellable>()

    init() {
        setupBindings()
    }
    
    /// 向 Musixmatch 换一个**匿名令牌**并填进上面那个输入框（设置页那颗按钮调它）。
    ///
    /// 与 `AnonymousTokenHelper` 一起接回来。三个要点：
    /// · 换来的令牌存进**同一个字段**（`UserDefaults.musixmatchToken`），所以输入框会当场显示出来；
    /// · 同时把 `musixmatchTokenIsAnonymous` 置位 —— 401 时才知道"该丢掉重换"还是
    /// "该让用户自己去改"（见 `MusixmatchLyricsRepository.getMacroCalls` 的 401 分支）；
    /// · 失败只弹一次"获取失败"，不改任何状态（用户仍可手填）。
    func requestAnonymousMusixmatchToken() {
        guard !isRequestingMusixmatchToken else { return }
        isRequestingMusixmatchToken = true
        writeDebugLog("[Musixmatch] anonymous token: requested from the settings page")

        AnonymousTokenHelper.requestAnonymousMusixmatchToken()
            .receive(on: DispatchQueue.main)
            .sink(
                receiveCompletion: { [weak self] completion in
                    self?.isRequestingMusixmatchToken = false
                    if case .failure(let error) = completion {
                        writeErrorLog("[Musixmatch] anonymous token failed from settings: \(error)")
                        PopUpHelper.showPopUp(
                            delayed: false,
                            message: "anonymous_token_request_failed".localized,
                            buttonText: "OK".uiKitLocalized
                        )
                    }
                },
                receiveValue: { [weak self] token in
                    guard let self = self else { return }
                    self.musixmatchToken = token
                    UserDefaults.musixmatchTokenIsAnonymous = true
                    writeDebugLog("[Musixmatch] anonymous token stored from settings (len=\(token.count))")
                }
            )
            .store(in: &cancellables)
    }

    func getMusixmatchTokenFromDebugInfo(_ debugInfo: String) -> String? {
        if let match = debugInfo.firstMatch("\\[UserToken\\]: ([a-f0-9]+)"),
            let tokenRange = Range(match.range(at: 1), in: debugInfo) {
            return String(debugInfo[tokenRange])
        }
        
        return nil
    }
    
    func getMusixmatchToken(_ input: String) -> String? {
        if input ~= "^[a-f0-9]{54}$" {
            return input
        }
        
        return nil
    }
}
