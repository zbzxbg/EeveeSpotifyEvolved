import Foundation

extension UserDefaults {
    static var container: UserDefaults = .standard
    
    private static let musixmatchTokenKey = "musixmatchToken"
    private static let darkPopUpsKey = "darkPopUps"
    private static let patchTypeKey = "patchType"
    private static let trueShuffleEnabledKey = "trueShuffleEnabled"
    private static let overwriteConfigurationKey = "overwriteConfiguration"
    private static let lyricsColorsKey = "lyricsColors"
    private static let lyricsOptionsKey = "lyricsOptions"
    /// 歌词系统翻译（Apple `Translation` 框架，纯本地），见 `LyricsAutoTranslation`。
    private static let lyricsAutoTranslateKey = "lyricsAutoTranslate"
    /// 歌词预取（与 Spotify 同一次取词窗口里先取一步），见 `LyricsPrefetch`。
    private static let lyricsPrefetchKey = "lyricsPrefetch"
    private static let hasShownCommonIssuesTipKey = "hasShownCommonIssuesTip"
    private static let hasShownExternalLyricsYieldNoticeKey = "hasShownExternalLyricsYieldNotice"
    /// iPad 上的一次性回退跑过没有（见 `IPadFallback`）：跑过之后尊重用户后来重新打开的开关。
    private static let ipadFallbackHandledKey = "ipadFallbackHandled"
    private static let hasPatchedBootstrapKey = "eeveeHasPatchedBootstrap"
    private static let iconNamePrettifyKey = "iconNamePrettify"
    private static let cleanShareLinksKey = "cleanShareLinks"
    private static let enableLogRecordingKey = "enableLogRecording"
    private static let redactSharedLogKey = "redactSharedLog"
    private static let blockTelemetryKey = "blockTelemetry"
    private static let telemetryObserveOnlyKey = "telemetryObserveOnly"
    private static let telemetryExtraKeywordsKey = "telemetryExtraKeywords"
    private static let blockRatingPromptsKey = "blockRatingPrompts"
    private static let lockScreenArtworkEnabledKey = "lockScreenAnimatedArtwork"
    private static let lockScreenArtworkCanvasKey = "lockScreenAnimatedArtworkCanvas"
    /// 锁屏全屏封面区的逐行歌词（独立于动态封面：它自己就是一对动画键的使用者）。
    private static let lockScreenLyricsKey = "lockScreenLyrics"
    private static let lockScreenWordByWordKey = "lockScreenWordByWord"
    /// 睡眠定时器上次选的时长（分钟）。定时器本身是运行态，不落盘。
    private static let sleepTimerMinutesKey = "sleepTimerMinutes"
    private static let hapticsEnabledKey = "hapticsEnabled"
    private static let hapticsStrengthKey = "hapticsStrength"
    private static let hapticsSurfaceKeywordsKey = "hapticsSurfaceKeywords"
    private static let hapticsLogControlsKey = "hapticsLogControls"
    /// 音频驱动功能的两颗开关与强度档（同一份只读音频特征，见 `AudioReactiveEngine`）。
    private static let coverPulseEnabledKey = "coverPulseEnabled"
    private static let musicHapticsEnabledKey = "musicHapticsEnabled"
    private static let musicHapticsStrengthKey = "musicHapticsStrength"
    /// 「歌词 → 导入歌词」：匹配到用户的文件时优先用它。
    private static let importedLyricsEnabledKey = "importedLyricsEnabled"
    /// AirPods 点头/摇头切歌（见 `HeadGestureControls`），默认关。
    private static let headGestureControlsEnabledKey = "headGestureControlsEnabled"
    /// 音频效果（十段 EQ + 前置增益，见 `AudioDSP`），默认关。
    private static let dspEnabledKey = "dspEnabled"
    private static let dspPreampDbKey = "dspPreampDb"
    private static let dspBandGainsDbKey = "dspBandGainsDb"
    private static let dspPresetKey = "dspPreset"
    /// 「低音 / 清晰度」两颗架式增益、压缩器强度、耳机交叉馈送档位（见 `AudioDSP`）。
    private static let dspLowShelfDbKey = "dspLowShelfDb"
    private static let dspHighShelfDbKey = "dspHighShelfDb"
    private static let dspCompanderAmountKey = "dspCompanderAmount"
    /// 压缩器速度（0…1，0.5 = 3 ms / 120 ms）。
    private static let dspCompanderSpeedKey = "dspCompanderSpeed"
    private static let dspCrossfeedLevelKey = "dspCrossfeedLevel"
    /// 导入的 AutoEq 参数均衡档：文本原样存，启动时重新解析（见 `AudioDSPAutoEq`）。
    /// 图形均衡（15 段）：开关与那条曲线。
    private static let dspGraphicEQEnabledKey = "dspGraphicEQEnabled"
    private static let dspGraphicEQGainsKey = "dspGraphicEQGains"
    /// 按输出设备分开存的效果设置（JSON）与它的开关。
    private static let dspDeviceProfilesEnabledKey = "dspDeviceProfilesEnabled"
    private static let dspDeviceProfilesKey = "dspDeviceProfiles"
    /// 左右平衡（−1…1，0 居中）。
    private static let dspBalanceKey = "dspBalance"
    private static let dspAutoEqTextKey = "dspAutoEqText"
    private static let dspAutoEqNameKey = "dspAutoEqName"
    /// 导入的脉冲响应（卷积）：开关、显示名、湿/干比。波形本身在容器里，不在键里。
    private static let dspImpulseEnabledKey = "dspImpulseEnabled"
    private static let dspImpulseNameKey = "dspImpulseName"
    private static let dspImpulseMixKey = "dspImpulseMix"
    private static let dumpViewTreeKey = "dumpViewTree"
    /// 「更详细的日志记录」的总键：合并「转储视图树」与「转储 customize 响应体」两颗旧开关。
    private static let detailedLoggingKey = "detailedLogging"
    private static let hideMiniPlayerBarKey = "hideMiniPlayerBar"
    private static let hideSingalongLineKey = "hideSingalongLine"
    private static let hideNowPlayingPillsKey = "hideNowPlayingPills"
    private static let hideHomeHeaderKey = "hideHomeHeader"
    private static let hideConnectButtonKey = "hideConnectButton"
    private static let hideAddToButtonKey = "hideAddToButton"
    private static let blockedArtistsEnabledKey = "blockedArtistsEnabled"
    private static let blockedArtistsKey = "blockedArtists"
    private static let dumpCustomizeBodyKey = "dumpCustomizeBody"
    private static let libraryLargeTitleKey = "libraryLargeTitle"
    private static let homeLargeTitleKey = "homeLargeTitle"
    private static let tabBarSystemGlassKey = "tabBarSystemGlass"
    private static let tabBarHideLabelsKey = "tabBarHideLabels"
    private static let tabBarHideCreateKey = "tabBarHideCreate"
    private static let miniBarGlassKey = "miniBarGlass"
    private static let playlistSingleCoverKey = "playlistSingleCover"
    /// 「修改 Spotify 听歌页布局」总开关，见 `nowPlayingLayout`。
    private static let nowPlayingLayoutKey = "nowPlayingLayout"
    /// 「iOS 27 听歌页」：满屏封面那一版布局，见 `NowPlayingIOS27`。
    private static let nowPlayingIOS27Key = "nowPlayingIOS27"
    /// 「横屏歌词」：横过来把歌词铺满整页（封面缩成缩略图），见 `NowPlayingLandscape`。
    ///
    /// 只在 AM 布局（`nowPlayingIOS27`）下有意义 —— 那一版是我们自己排的；旧那版是
    /// Spotify 原生版式，转过去只是一张被拉长的竖屏。
    private static let nowPlayingLandscapeLyricsKey = "nowPlayingLandscapeLyrics"
    /// 「听歌页整页取色底」：把整页底色换成封面取色渐变，见 `nowPlayingBackdrop`。
    private static let nowPlayingBackdropKey = "nowPlayingBackdrop"
    private static let nowPlayingOneScreenKey = "nowPlayingOneScreen"
    private static let nowPlayingLyricsInPlayerKey = "nowPlayingLyricsInPlayer"
    private static let nowPlayingLyricsExpandedKey = "nowPlayingLyricsExpanded"
    private static let entityPageDissolveKey = "entityPageDissolve"
    private static let entityPageHideChromeKey = "entityPageHideChrome"
    private static let amoledThemeKey = "amoledTheme"
    private static let accentColorRGBKey = "accentColorRGB"
    private static let entityPageAMHeaderKey = "entityPageAMHeader"
    /// 艺人页那两格（听众数 / 标签栏）的开关，见 `EntityPageHeaderManager.applyToArtistPage`。
    private static let artistHideListenersKey = "artistHideListeners"
    private static let artistHideTabsKey = "artistHideTabs"
    /// 歌手标识：Apple Music 有这位艺人的设计字标时替换页头那行名字（见 `ArtistLogoSource`）。
    private static let artistLogoKey = "artistLogo"
    /// 艺人页的「巡演」卡片（数据来自 Songkick，见 `ArtistConcertsSource`）。
    private static let artistConcertsKey = "artistConcerts"
    /// 歌词逐行释义（Genius 标注，见 `LyricsMeaningsSource`）。
    private static let lyricsMeaningsKey = "lyricsMeanings"
    private static let homeTileTintKey = "homeTileTint"
    private static let miniBarRoundArtworkKey = "miniBarRoundArtwork"

    /// **本仓库自己写进 `UserDefaults` 的全部键** —— 只给「备份与重置」用。
    ///
    /// 必须是白名单、不能遍历 `dictionaryRepresentation` 全导/全删：这个进程的
    /// `.standard` 同时就是 Spotify 自己的偏好存储（tweak 注进 Spotify.app），全删会把
    /// Spotify 的登录态周边与播放设置一起清掉 —— 那是 `FullResetHelper`（「重置 Spotify
    /// 状态」，另一个按钮）的语义，不是「重置本仓库的设置」。
    ///
    /// 加新键时记得往这里也加一行，否则它不会被导出/导入/重置。
    static let ownedKeys: [String] = [
        musixmatchTokenKey,
        darkPopUpsKey,
        patchTypeKey,
        trueShuffleEnabledKey,
        overwriteConfigurationKey,
        lyricsColorsKey,
        lyricsOptionsKey,
        lyricsAutoTranslateKey,
        hasShownCommonIssuesTipKey,
        hasShownExternalLyricsYieldNoticeKey,
        hasPatchedBootstrapKey,
        iconNamePrettifyKey,
        cleanShareLinksKey,
        enableLogRecordingKey,
        redactSharedLogKey,
        blockTelemetryKey,
        telemetryObserveOnlyKey,
        telemetryExtraKeywordsKey,
        blockRatingPromptsKey,
        lockScreenArtworkEnabledKey,
        lockScreenArtworkCanvasKey,
        lockScreenLyricsKey,
        lockScreenWordByWordKey,
        sleepTimerMinutesKey,
        hapticsEnabledKey,
        hapticsStrengthKey,
        hapticsSurfaceKeywordsKey,
        hapticsLogControlsKey,
        coverPulseEnabledKey,
        musicHapticsEnabledKey,
        musicHapticsStrengthKey,
        importedLyricsEnabledKey,
        headGestureControlsEnabledKey,
        dspEnabledKey,
        dspPreampDbKey,
        dspBandGainsDbKey,
        dspPresetKey,
        dspLowShelfDbKey,
        dspHighShelfDbKey,
        dspCompanderAmountKey,
        dspCompanderSpeedKey,
        dspCrossfeedLevelKey,
        dspBalanceKey,
        dspGraphicEQEnabledKey,
        dspGraphicEQGainsKey,
        dspDeviceProfilesEnabledKey,
        dspDeviceProfilesKey,
        dspAutoEqTextKey,
        dspAutoEqNameKey,
        dumpViewTreeKey,
        detailedLoggingKey,
        hideMiniPlayerBarKey,
        hideSingalongLineKey,
        hideNowPlayingPillsKey,
        hideHomeHeaderKey,
        hideConnectButtonKey,
        hideAddToButtonKey,
        blockedArtistsEnabledKey,
        blockedArtistsKey,
        dumpCustomizeBodyKey,
        libraryLargeTitleKey,
        homeLargeTitleKey,
        tabBarSystemGlassKey,
        tabBarSystemGlassDefaultMigratedKey,
        tabBarHideLabelsKey,
        tabBarHideCreateKey,
        miniBarGlassKey,
        playlistSingleCoverKey,
        nowPlayingLayoutKey,
        nowPlayingIOS27Key,
        nowPlayingBackdropKey,
        nowPlayingOneScreenKey,
        nowPlayingLyricsInPlayerKey,
        nowPlayingLyricsExpandedKey,
        entityPageDissolveKey,
        entityPageHideChromeKey,
        amoledThemeKey,
        accentColorRGBKey,
        entityPageAMHeaderKey,
        artistHideListenersKey,
        artistHideTabsKey,
        artistLogoKey,
        artistConcertsKey,
        lyricsMeaningsKey,
        homeTileTintKey,
        miniBarRoundArtworkKey,

        // 不在上面那批常量里、但同样属于我们的：
        // · 「艺人介绍从哪来」—— 常量在 `Artists/ArtistBioSourceKind.swift` 的扩展里
        // （与 `LyricsSource` 一样：**键由功能自己拥有**）；
        // · 「Flag 覆盖」表（`FlagOverrideStore` 用 `flagOverrides` 存 JSON Data）。
        "artistBioSource",
        "flagOverrides",

        // 歌词时间轴偏移（按「源 + 曲目」分开存，含旧网易云键）：键由功能自己拥有，
        // 见 `Lyrics/LyricsTimingOffset.swift`；默认偏移已取消，每个源/曲目各存各的。
        LyricsTimingOffset.offsetsKey,
        LyricsTimingOffset.titlesKey,
        // 「这首歌不用某些歌词源」：键由功能自己拥有，见
        // `Lyrics/Models/Settings/LyricsSongSourceExclusions.swift`。
        LyricsSongSourceExclusions.exclusionsKey,
        LyricsSongSourceExclusions.titlesKey,
        LyricsSongSourceExclusions.revisionKey,
    ]
    // 听歌页「卡片」那批（总开关 + 每张卡一个键）：键表由 `PlayerCard` / `PlayerCardsDeclutter`
    // 自己拥有 —— 加一张卡片只改那一处，这里跟着走，不会漏。
    + PlayerCardsDeclutter.allKeys
    // 老备份里还是 `ngzhwm_neteaseOffsetByTrack` / `...TrackTitles` 这两个旧键；
    // 不登记它们，「导入备份」会把那批网易云偏移静默丢掉（迁移只读已经落盘的旧键）。
    + LyricsTimingOffset.legacyOwnedKeys
    // 「自动优选的来源顺序」。键由 `LyricsSourceOrder` 自己拥有 ——
    // 不登记的话，导入备份时用户排好的顺序会被静默丢掉（备份只碰白名单）。
    + [LyricsSourceOrder.userDefaultsKey]
    // 听歌统计的开关：键由 `ListeningStatsSettings` 自己拥有。
    + ListeningStatsSettings.ownedKeys

    static var musixmatchToken: String {
        get {
            container.string(forKey: musixmatchTokenKey) ?? ""
        }
        set (token) {
            container.set(token, forKey: musixmatchTokenKey)
        }
    }

    static var darkPopUps: Bool {
        get {
            container.object(forKey: darkPopUpsKey) as? Bool ?? true
        }
        set (darkPopUps) {
            container.set(darkPopUps, forKey: darkPopUpsKey)
        }
    }

    /// 在与 Spotify 同一次取词窗口里先取一步（`LyricsPrefetch`）。默认开：关掉只是回到
    /// "等它的 `color-lyrics` 回来再算"，卡片第一次有内容会晚一拍。
    static var lyricsPrefetchEnabled: Bool {
        get {
            container.object(forKey: lyricsPrefetchKey) as? Bool ?? true
        }
        set (enabled) {
            container.set(enabled, forKey: lyricsPrefetchKey)
        }
    }

    static var patchType: EeveePatchType {
        get {
            if let rawValue = container.object(forKey: patchTypeKey) as? Int {
                return EeveePatchType(rawValue: rawValue) ?? .requests
            }

            // If the key is missing (fresh install / "reset data"), default to patching.
            // This avoids users silently falling back to Free tier.
            return .requests
        }
        set (patchType) {
            container.set(patchType.rawValue, forKey: patchTypeKey)
        }
    }

    static var trueShuffleEnabled: Bool {
        get {
            container.object(forKey: trueShuffleEnabledKey) as? Bool ?? false
        }
        set (isEnabled) {
            container.set(isEnabled, forKey: trueShuffleEnabledKey)
        }
    }
    
    static var overwriteConfiguration: Bool {
        get {
            container.bool(forKey: overwriteConfigurationKey)
        }
        set (overwriteConfiguration) {
            container.set(overwriteConfiguration, forKey: overwriteConfigurationKey)
        }
    }
    
    static var hasPatchedBootstrap: Bool {
        get { container.bool(forKey: hasPatchedBootstrapKey) }
        set { container.set(newValue, forKey: hasPatchedBootstrapKey) }
    }



    static var hasShownCommonIssuesTip: Bool {
        get {
            container.bool(forKey: hasShownCommonIssuesTipKey)
        }
        set (hasShownCommonIssuesTip) {
            container.set(hasShownCommonIssuesTip, forKey: hasShownCommonIssuesTipKey)
        }
    }

    static var hasShownExternalLyricsYieldNotice: Bool {
        get {
            container.bool(forKey: hasShownExternalLyricsYieldNoticeKey)
        }
        set (hasShownExternalLyricsYieldNotice) {
            container.set(hasShownExternalLyricsYieldNotice, forKey: hasShownExternalLyricsYieldNoticeKey)
        }
    }

    static var ipadFallbackHandled: Bool {
        get {
            container.bool(forKey: ipadFallbackHandledKey)
        }
        set (handled) {
            container.set(handled, forKey: ipadFallbackHandledKey)
        }
    }

    /// When true, icon names are prettified: underscores/hyphens become spaces,
    /// camelCase boundaries and numbers get spaces, and parentheses get a leading space.
    static var iconNamePrettify: Bool {
        get {
            container.object(forKey: iconNamePrettifyKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: iconNamePrettifyKey)
        }
    }

    /// When true, the `si` tracking parameter is stripped from shared Spotify links.
    static var cleanShareLinks: Bool {
        get {
            container.object(forKey: cleanShareLinksKey) as? Bool ?? false
        }
        set (cleanShareLinks) {
            container.set(cleanShareLinks, forKey: cleanShareLinksKey)
        }
    }

    /// 「阻止评分提示」：拦住 App Store 的系统评分弹窗，**默认关**。
    ///
    /// 拦的是 `SKStoreReviewController` 的两个类方法（系统弹窗，不是 Spotify 自己的 UI），
    /// 所以与 `UpsellPopupBlocker` 那套弹窗 hook 互不相干 —— 详见 `RatingPromptBlock.x.swift`。
    ///
    /// 只在启动时读一次（`RatingPromptBlock.launchEnabled`，hook 装不装是启动时定的）
    /// ⇒ 改完要重启，设置页那一行下面配了「立即重启」。
    static var blockRatingPrompts: Bool {
        get {
            container.object(forKey: blockRatingPromptsKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: blockRatingPromptsKey)
        }
    }

    /// When true, EeveeSpotify logs content at the debug level and mirrors it into the
    /// exportable eeveespotify_debug.log (ng / Reborn-ng behaviour).
    static var enableLogRecording: Bool {
        get {
            container.bool(forKey: enableLogRecordingKey)
        }
        set {
            container.set(newValue, forKey: enableLogRecordingKey)
        }
    }

    /// 「分享日志前脱敏」——导出时是否把听歌记录假名化（**默认 true**）。
    ///
    /// 默认 true：导出这个动作几乎总是为了把日志发给别人（issue / 群里），而日志主体
    /// 就是「你听了哪些歌」。要自己留档的可以关掉，关掉后导出的是原始文件（排查时需要
    /// 真实曲目才好复现）。
    ///
    /// 只影响**导出**。凭证 / 设备标识那一层是 `DebugLogSanitizer.sanitize`，在**写入口**
    /// 就生效、没有开关 —— 那种东西不该有「忘了打开脱敏」的机会。
    static var redactSharedLog: Bool {
        get {
            container.object(forKey: redactSharedLogKey) == nil
                ? true
                : container.bool(forKey: redactSharedLogKey)
        }
        set {
            container.set(newValue, forKey: redactSharedLogKey)
        }
    }

    // MARK: - 上报拦截（Privacy）
    //
    // 「拦截上报」总开关，**默认开**。
    //
    // 默认开：开箱就不把客户端日志与上报发出去，隐私上的默认值应当是"不发"。
    // 「哪些端点算上报」由 `TelemetryEndpointRules` 判定（功能白名单优先，命中的一律放行）；
    // 判据要扩，改那张表，不要在这里加特例。
    static var blockTelemetry: Bool {
        get {
            container.object(forKey: blockTelemetryKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: blockTelemetryKey)
        }
    }

    /// 「只观察不拦截」：把请求的 host+path 打进日志，但一条都不拦。默认关。
    ///
    /// 这是把「哪些是真的上报端点」从猜变成量出来的唯一手段。
    static var telemetryObserveOnly: Bool {
        get {
            container.object(forKey: telemetryObserveOnlyKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: telemetryObserveOnlyKey)
        }
    }

    /// 自加的上报主机 / 路径关键词（逗号、分号或空白分隔），默认空。
    static var telemetryExtraKeywords: String {
        get {
            container.string(forKey: telemetryExtraKeywordsKey) ?? ""
        }
        set {
            container.set(newValue, forKey: telemetryExtraKeywordsKey)
        }
    }

    // MARK: - 锁屏动态封面（Lock screen artwork）
    //
    // 总开关**默认关**。这条 hook 在 `EeveeSpotify.init` 里总是装上、每次系统写
    // `nowPlayingInfo` 时实时读它，所以开关**不需要重启**；只有下面那颗 Canvas 开关
    // 要重启（它改的是 Spotify 的远端配置，只在启动时的 customize 响应里生效）。
    static var lockScreenAnimatedArtwork: Bool {
        get {
            container.object(forKey: lockScreenArtworkEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: lockScreenArtworkEnabledKey)
        }
    }

    /// 让 Spotify 把 `canvas.url` 填进 track metadata。
    ///
    /// 默认开。关掉之后锁屏只剩 Apple Music 那条源 ——
    /// 不碰 Spotify 的 flag，也就不影响播放页里 Canvas 的表现。
    static var lockScreenAnimatedArtworkCanvas: Bool {
        get {
            container.object(forKey: lockScreenArtworkCanvasKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: lockScreenArtworkCanvasKey)
        }
    }

    // MARK: - 锁屏歌词（Lock screen lyrics）
    //
    // 锁屏全屏封面区显示当前这一句歌词（一行一段短片，见 `LockScreenLyrics`）。
    // 默认关。与「锁屏动态封面」相互独立：开着它时歌词优先，动态封面退到它没准备好
    // 或这一首没词的时候；两页各自有开关。
    static var lockScreenLyrics: Bool {
        get {
            container.object(forKey: lockScreenLyricsKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: lockScreenLyricsKey)
        }
    }

    /// 锁屏歌词要不要**逐字**亮（一行编成多帧，见 `LockScreenKaraoke`）。默认开。
    ///
    /// 只有带词级时间轴的源会有区别；词和行文本对不上、或词太少时照样按单帧画。
    static var lockScreenWordByWord: Bool {
        get {
            container.object(forKey: lockScreenWordByWordKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: lockScreenWordByWordKey)
        }
    }

    // MARK: - 睡眠定时器（Sleep timer）
    //
    // 只存"上次选的时长"。定时器本身是运行态：Spotify 被杀掉之后不该继续倒计时。
    static var sleepTimerMinutes: Int {
        get {
            let stored = container.object(forKey: sleepTimerMinutesKey) as? Int ?? 0
            return stored > 0 ? stored : 30
        }
        set {
            container.set(newValue, forKey: sleepTimerMinutesKey)
        }
    }

    // MARK: - 播放器触感（Haptics）
    //
    // 播放器控件触感，**默认关**。
    //
    // 这个开关在 `EeveeSpotify.init` 里被读一次（决定 hook 装不装），所以**改动需要重启
    // Spotify**，和 `darkPopUps` 那些一样。强度不受此限制。
    static var hapticsEnabled: Bool {
        get {
            container.object(forKey: hapticsEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: hapticsEnabledKey)
        }
    }

    /// 触感强度 0.2 – 1.0，默认 0.6。每次触发都重新读，**改动立即生效**。
    static var hapticsStrength: Double {
        get {
            container.object(forKey: hapticsStrengthKey) as? Double ?? 0.6
        }
        set {
            container.set(newValue, forKey: hapticsStrengthKey)
        }
    }

    /// 认为「属于播放器界面」的控件类名关键词，逗号分隔。
    ///
    /// 默认值覆盖 Spotify 命名里最常见的几种写法，但不保证对所有版本都对：对不上时
    /// 没有任何副作用（不震而已），用设置页的「记录被点控件的类名」抓真名再加进来。
    static var hapticsSurfaceKeywords: String {
        get {
            container.string(forKey: hapticsSurfaceKeywordsKey)
                ?? "player,nowplaying,now_playing,npv,transport,playback,scrubber,miniplayer"
        }
        set {
            container.set(newValue, forKey: hapticsSurfaceKeywordsKey)
        }
    }

    /// 记录被点控件的类名（用来找上面那串关键词），默认关。
    static var hapticsLogControls: Bool {
        get {
            container.object(forKey: hapticsLogControlsKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: hapticsLogControlsKey)
        }
    }

    // MARK: - 音频驱动（封面律动 / 音乐触感）
    //
    // 两颗都**默认关**：它们会改观感、会让手机震，凭空替用户打开是错的。
    // 真正干活的是 `AudioReactiveEngine` —— 它每 30Hz 直接读这三个键，所以改完立即生效，
    // 不必重启（唯一的延迟是音频 hook 的安装时机：单元已经在跑时要等下一次开始播放）。

    /// 「封面律动」：封面跟着低频轻微缩放，默认关。
    static var coverPulseEnabled: Bool {
        get {
            container.object(forKey: coverPulseEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: coverPulseEnabledKey)
        }
    }

    /// 「音乐触感」：底鼓 / 军鼓触发轻触，默认关。与 `hapticsEnabled`（界面触感）互不影响。
    static var musicHapticsEnabled: Bool {
        get {
            container.object(forKey: musicHapticsEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: musicHapticsEnabledKey)
        }
    }

    /// 音乐触感的强度档 1…3，默认 2（中档）。每次触发都重新读，改动立即生效。
    static var musicHapticsStrength: Int {
        get {
            let raw = container.object(forKey: musicHapticsStrengthKey) as? Int ?? 2
            return min(max(raw, 1), 3)
        }
        set {
            container.set(min(max(newValue, 1), 3), forKey: musicHapticsStrengthKey)
        }
    }

    /// AirPods 点头/摇头切歌，默认关。
    ///
    /// 这个开关只管"要不要起 CoreMotion 的头部姿态流"，真正的启动/停止由
    /// `HeadGestureControls.syncWithSettings()` 做（耳机断开、切歌都不需要重启）。
    static var headGestureControlsEnabled: Bool {
        get {
            container.object(forKey: headGestureControlsEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: headGestureControlsEnabledKey)
        }
    }

    // MARK: - 音频效果（十段 EQ / 前置增益，见 `AudioDSP`）

    /// 音频效果总开关，默认关。
    static var dspEnabled: Bool {
        get {
            container.object(forKey: dspEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: dspEnabledKey)
        }
    }

    /// 前置增益（dB）—— 抬 EQ 之后靠它把峰值压回不削波的位置。
    ///
    /// 默认 **0 dB**：十段全 0 时整条链逐位等于原声，方便 AB 判断"效果链有没有染色"。
    static var dspPreampDb: Double {
        get {
            let raw = container.object(forKey: dspPreampDbKey) as? Double ?? 0
            return min(max(raw, -12), 6)
        }
        set {
            container.set(min(max(newValue, -12), 6), forKey: dspPreampDbKey)
        }
    }

    /// 十段增益（dB）。缺省 = 全 0（直通）。
    ///
    /// `UserDefaults` 里存的是 `[NSNumber]`，`as? [Double]` 拿不到，要逐项转。
    static var dspBandGainsDb: [Double] {
        get {
            let stored = (container.array(forKey: dspBandGainsDbKey) as? [NSNumber])?
                .map(\.doubleValue) ?? []
            if stored.count == AudioDSPBands.count {
                return stored.map { min(max($0, AudioDSPBands.minGainDb), AudioDSPBands.maxGainDb) }
            }
            return Array(repeating: 0, count: AudioDSPBands.count)
        }
        set {
            let clamped = newValue
                .prefix(AudioDSPBands.count)
                .map { min(max($0, AudioDSPBands.minGainDb), AudioDSPBands.maxGainDb) }
            container.set(clamped, forKey: dspBandGainsDbKey)
        }
    }

    /// 上一次选中的预设（只用于把选择器显示回来，`custom` = 自己调过）。
    static var dspPreset: String {
        get { container.string(forKey: dspPresetKey) ?? AudioDSPPreset.flat.rawValue }
        set { container.set(newValue, forKey: dspPresetKey) }
    }

    /// 「低音」低频架增益（dB），默认 0。
    static var dspLowShelfDb: Double {
        get {
            let raw = container.object(forKey: dspLowShelfDbKey) as? Double ?? 0
            return min(max(raw, AudioDSPShelves.minGainDb), AudioDSPShelves.maxGainDb)
        }
        set {
            container.set(
                min(max(newValue, AudioDSPShelves.minGainDb), AudioDSPShelves.maxGainDb),
                forKey: dspLowShelfDbKey
            )
        }
    }

    /// 「清晰度」高频架增益（dB），默认 0。
    static var dspHighShelfDb: Double {
        get {
            let raw = container.object(forKey: dspHighShelfDbKey) as? Double ?? 0
            return min(max(raw, AudioDSPShelves.minGainDb), AudioDSPShelves.maxGainDb)
        }
        set {
            container.set(
                min(max(newValue, AudioDSPShelves.minGainDb), AudioDSPShelves.maxGainDb),
                forKey: dspHighShelfDbKey
            )
        }
    }

    /// 压缩器强度：0 = 关，1 = 最重（阈值 -24 dB、4:1）。
    static var dspCompanderAmount: Double {
        get {
            let raw = container.object(forKey: dspCompanderAmountKey) as? Double ?? 0
            return min(max(raw, 0), 1)
        }
        set {
            container.set(min(max(newValue, 0), 1), forKey: dspCompanderAmountKey)
        }
    }

    /// 压缩器速度：0 = 最慢（7 ms / 240 ms），0.5 = 3 ms / 120 ms，1 = 最快（1.2 ms / 60 ms）。
    static var dspCompanderSpeed: Double {
        get {
            let raw = container.object(forKey: dspCompanderSpeedKey) as? Double ?? 0.5
            return min(max(raw, 0), 1)
        }
        set {
            container.set(min(max(newValue, 0), 1), forKey: dspCompanderSpeedKey)
        }
    }

    /// 耳机交叉馈送档位：0 = 关，1…3 逐级加强。
    static var dspCrossfeedLevel: Int {
        get {
            let raw = container.object(forKey: dspCrossfeedLevelKey) as? Int ?? 0
            return min(max(raw, 0), AudioDSPCrossfeed.levelCount - 1)
        }
        set {
            container.set(
                min(max(newValue, 0), AudioDSPCrossfeed.levelCount - 1),
                forKey: dspCrossfeedLevelKey
            )
        }
    }

    /// 图形均衡开关：打开时它的曲线优先于 AutoEq 档。
    static var dspGraphicEQEnabled: Bool {
        get {
            container.object(forKey: dspGraphicEQEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: dspGraphicEQEnabledKey)
        }
    }

    /// 15 段曲线（dB）。缺省或长度不对时按全 0 处理。
    static var dspGraphicEQGains: [Double] {
        get {
            let stored = (container.array(forKey: dspGraphicEQGainsKey) as? [NSNumber])?
                .map(\.doubleValue) ?? []
            if stored.count == AudioDSPGraphicEQ.count {
                return stored.map { min(max($0, AudioDSPGraphicEQ.minGainDb), AudioDSPGraphicEQ.maxGainDb) }
            }
            return AudioDSPGraphicEQ.flat
        }
        set {
            let clamped = newValue
                .prefix(AudioDSPGraphicEQ.count)
                .map { min(max($0, AudioDSPGraphicEQ.minGainDb), AudioDSPGraphicEQ.maxGainDb) }
            container.set(Array(clamped), forKey: dspGraphicEQGainsKey)
        }
    }

    /// 按输出设备分开记住设置，默认关（关着时换设备不改任何东西）。
    static var dspDeviceProfilesEnabled: Bool {
        get {
            container.object(forKey: dspDeviceProfilesEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: dspDeviceProfilesEnabledKey)
        }
    }

    /// 每个设备桶的设置快照（JSON，见 AudioDSPDeviceProfiles）。
    static var dspDeviceProfilesJSON: String? {
        get {
            let value = container.string(forKey: dspDeviceProfilesKey)
            return value?.isEmpty == false ? value : nil
        }
        set {
            if let newValue, !newValue.isEmpty {
                container.set(newValue, forKey: dspDeviceProfilesKey)
            } else {
                container.removeObject(forKey: dspDeviceProfilesKey)
            }
        }
    }

    /// 左右平衡：−1 = 只剩左，0 = 居中，+1 = 只剩右。
    static var dspBalance: Double {
        get {
            let raw = container.object(forKey: dspBalanceKey) as? Double ?? 0
            return min(max(raw, -1), 1)
        }
        set {
            container.set(min(max(newValue, -1), 1), forKey: dspBalanceKey)
        }
    }

    /// 导入的 AutoEq `ParametricEQ.txt` 原文；空 = 没装。
    ///
    /// 存原文而不是解析结果：解析规则以后会改，存原文能用新规则重读；真读不出来就当没装。
    static var dspAutoEqText: String? {
        get {
            let value = container.string(forKey: dspAutoEqTextKey)
            return value?.isEmpty == false ? value : nil
        }
        set {
            if let newValue, !newValue.isEmpty {
                container.set(newValue, forKey: dspAutoEqTextKey)
            } else {
                container.removeObject(forKey: dspAutoEqTextKey)
            }
        }
    }

    /// 导入时用的文件名（或粘贴时给的标题），只用来在设置页显示。
    static var dspAutoEqName: String? {
        get {
            let value = container.string(forKey: dspAutoEqNameKey)
            return value?.isEmpty == false ? value : nil
        }
        set {
            if let newValue, !newValue.isEmpty {
                container.set(newValue, forKey: dspAutoEqNameKey)
            } else {
                container.removeObject(forKey: dspAutoEqNameKey)
            }
        }
    }

    /// 卷积（导入的脉冲响应）开关，默认关。
    static var dspImpulseEnabled: Bool {
        get {
            container.object(forKey: dspImpulseEnabledKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: dspImpulseEnabledKey)
        }
    }

    /// 导入的 IR 文件名，只用来在设置页显示；波形在容器里（见 `AudioDSPImpulseStore`）。
    static var dspImpulseName: String? {
        get {
            let value = container.string(forKey: dspImpulseNameKey)
            return value?.isEmpty == false ? value : nil
        }
        set {
            if let newValue, !newValue.isEmpty {
                container.set(newValue, forKey: dspImpulseNameKey)
            } else {
                container.removeObject(forKey: dspImpulseNameKey)
            }
        }
    }

    /// 湿/干比：0 = 只留原声，1 = 只留卷积结果（校正类 IR 通常要 1）。
    static var dspImpulseMix: Double {
        get {
            let raw = container.object(forKey: dspImpulseMixKey) as? Double ?? 1
            return min(max(raw, 0), 1)
        }
        set {
            container.set(min(max(newValue, 0), 1), forKey: dspImpulseMixKey)
        }
    }

    // MARK: - 视图树转储（Diagnostics）
    // MARK: - 导入歌词（见 ImportedLyricsStore）

    /// 「优先使用导入的歌词」，默认开：有匹配文件就这一首用它。
    static var importedLyricsEnabled: Bool {
        get {
            container.object(forKey: importedLyricsEnabledKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: importedLyricsEnabledKey)
        }
    }

    //
    // 「转储视图树」：把当前屏幕的视图结构每 2s 写一行进调试日志，默认关。
    //
    // 设置页不再单独露这一颗 —— 它与 `dumpCustomizeBody` 合并成「更详细的日志记录」
    // （`detailedLogging`）。这个键保留作**迁移与备份**用，`detailedLogging` 的 setter 会一起写。
    //
    // 用途只有一个：给还没写的界面 hook（AMOLED / 隐藏区块 / 播放器手势）先拿到类名与层级。
    // 三条纪律见 `ViewTreeDumper` 的说明 —— 只读、有界、不做类枚举。
    static var dumpViewTree: Bool {
        get {
            container.object(forKey: dumpViewTreeKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: dumpViewTreeKey)
        }
    }

    // MARK: - 外观（Appearance）
    //
    // 已删除的「深色栏底色」(amoledEnabled)：新设计语言下它每次布局都主动让位，是个纯空操作。
    //
    // 另一个 AMOLED 用下面那个键（键名刻意不同）—— 它是全局换色而不是给某条栏涂底，
    // 机制在 `Sources/EeveeSpotifyC/ColorSwap.m`。
    //
    // 「AMOLED 纯黑」：把 Spotify 的 #121212 底色换成纯黑（保留 alpha）。默认关。
    //
    // 与已删除的 `amoledEnabled` 不是一回事：那个只给旧设计语言的导航 / 标签栏涂底。
    // 键名换成新的，就是为了避免设备上存量的旧值把纯黑主题悄悄打开。
    //
    // 只在启动时读一次（`Theme.launchAmoled`，C 侧还是 `dispatch_once`）⇒ 改完要重启，
    // 设置页那颗开关下面配了「立即重启」。
    static var amoledTheme: Bool {
        get {
            container.object(forKey: amoledThemeKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: amoledThemeKey)
        }
    }

    /// 「强调色」（`0xRRGGBB`）：把 Spotify 的品牌绿换成它。`-1` = 不换（保持 Spotify 绿）。
    ///
    /// 与 `amoledTheme` 同样**只在启动时读一次** ⇒ 改完要重启。
    static var accentColorRGB: Int {
        get {
            container.object(forKey: accentColorRGBKey) as? Int ?? -1
        }
        set {
            if newValue < 0 {
                container.removeObject(forKey: accentColorRGBKey)
            } else {
                container.set(newValue, forKey: accentColorRGBKey)
            }
        }
    }

    /// 「Apple Music 式页头」（**歌单页**）：标题 / 创建者 / 长度居中，下面一行
    /// shuffle + **白色 Play 胶囊** + 尾随按钮。
    ///
    /// **默认开**（页面 AM 化是默认外观，不需要用户去发现）。
    ///
    /// 认不出页头时这一颗不会做任何事（一个视图都不藏）⇒ 失败的表现是「没生效」，
    /// 不是「页面坏了」。只作用于歌单页：专辑页用同一个布局类，但头部结构不同。
    ///
    /// 出处与判断见 `Screens/EntityPageHeader.swift` 文件头（借鉴 spoti.pw v0.21.1，
    /// GPL-3.0；v0.22.0 起那份已改为 PolyForm Strict，不可复制）。
    static var entityPageAMHeader: Bool {
        get {
            container.object(forKey: entityPageAMHeaderKey) == nil
                ? true
                : container.bool(forKey: entityPageAMHeaderKey)
        }
        set {
            container.set(newValue, forKey: entityPageAMHeaderKey)
        }
    }

    /// 艺人页的「每月有 x 名听众」那一行要不要藏。默认**不藏**（保留信息）。
    ///
    /// 只影响我们自绘的 AM 页头：原生那一行本来就被 `blankArtistChrome` 藏掉了，
    /// 页头里显示的是我们从 `Components.Header.UI.Metadata` 读出来再画的一份。
    static var artistHideListeners: Bool {
        get {
            container.object(forKey: artistHideListenersKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: artistHideListenersKey)
        }
    }

    /// 艺人页的 Music / Video / Merch 标签栏要不要藏（并让下面的列表上移）。默认 **true**。
    ///
    /// 关掉时 `applyToArtistPage` 会把原 `alpha` / 点击 / 分页滚动位置逐个写回
    /// （见 `restoreArtistStrip`）。
    static var artistHideTabs: Bool {
        get {
            container.object(forKey: artistHideTabsKey) == nil
                ? true
                : container.bool(forKey: artistHideTabsKey)
        }
        set {
            container.set(newValue, forKey: artistHideTabsKey)
        }
    }

    /// 歌手标识：艺人页头那行名字换成 Apple Music 的设计字标。默认 **true**。
    ///
    /// AM 只有一部分艺人有字标（`editorialArtwork.musicContentColorLogoTrimmed`）；
    /// 没有的那位保持 Spotify 的名字，这一页看不出任何区别。取图与缓存见 `ArtistLogoSource`。
    static var artistLogo: Bool {
        get {
            container.object(forKey: artistLogoKey) == nil
                ? true
                : container.bool(forKey: artistLogoKey)
        }
        set {
            container.set(newValue, forKey: artistLogoKey)
        }
    }

    /// 艺人页的「巡演」卡片（页头下面第二格，数据来自 Songkick 公开页）。默认 **true**。
    ///
    /// 关掉时**一次网络都不发**（`EntityPageHeaderConcerts.schedule` 先看这一颗）。
    /// 只有艺人页会读它，不影响专辑 / 歌单页。
    static var artistConcerts: Bool {
        get {
            container.object(forKey: artistConcertsKey) == nil
                ? true
                : container.bool(forKey: artistConcertsKey)
        }
        set {
            container.set(newValue, forKey: artistConcertsKey)
        }
    }

    /// 歌词逐行释义（Genius 标注）。默认 **true**。
    ///
    /// 关掉时**一次网络都不发**（`LyricsMeaningsSource.load` 先看这一颗）；
    /// 只在歌词页真的打开、且这一首有歌词时才会去取。
    static var lyricsMeanings: Bool {
        get {
            container.object(forKey: lyricsMeaningsKey) == nil
                ? true
                : container.bool(forKey: lyricsMeaningsKey)
        }
        set {
            container.set(newValue, forKey: lyricsMeaningsKey)
        }
    }

    /// Home 顶部那排**小卡片**的底色从各自的封面取色（出处见 `Screens/HomeShortcutTiles.x.swift`，
    /// 借鉴 spoti.pw v0.21.1 的 `HomeTiles.m`，GPL-3.0）。**默认开**。
    ///
    /// 认不出卡片形状就什么都不做 ⇒ 失败的表现是「没生效」，不是「首页坏了」。
    static var homeTileTint: Bool {
        get {
            container.object(forKey: homeTileTintKey) == nil
                ? true
                : container.bool(forKey: homeTileTintKey)
        }
        set {
            container.set(newValue, forKey: homeTileTintKey)
        }
    }

    /// 迷你播放器左边那张封面做成**圆形**。**默认开**（上游同款开关叫 `npb_round_artwork`，
    /// 见 `Player/MiniBarArtwork.swift`）。
    ///
    /// 与 `miniBarGlass` 互不影响：关掉玻璃，封面照样是圆的。
    static var miniBarRoundArtwork: Bool {
        get {
            container.object(forKey: miniBarRoundArtworkKey) == nil
                ? true
                : container.bool(forKey: miniBarRoundArtworkKey)
        }
        set {
            container.set(newValue, forKey: miniBarRoundArtworkKey)
        }
    }

    // MARK: - 清爽（Declutter）
    //
    // 隐藏标签栏上方的迷你播放条。默认关，实时读。
    static var hideMiniPlayerBar: Bool {
        get {
            container.object(forKey: hideMiniPlayerBarKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: hideMiniPlayerBarKey)
        }
    }

    /// 隐藏封面与歌名之间那行跟唱单行歌词（`id=singalong-lyrics-view`）。默认**开**。
    ///
    /// 只把那一行 `hidden` 掉不够：Spotify 的「抬高封面」是另一个功能，藏视图只去得掉内容、
    /// 封面仍然被抬上去。要的是功能真的关掉，所以分两层：
    /// ① `DeclutterChrome.applySingalongLine` 当场把那一行的视图 `hidden`
    /// （屏幕上立刻没有那一行）；
    /// ② 把远端配置 `lyrics_under_cover_art_enabled` 换成 `false`
    /// （`DynamicPremium+ModifyingFunctions`）—— 连「封面被抬起来」的布局后果一起从根上
    /// 关掉，**下次启动**生效。
    /// ③ 那两颗胶囊（「切换至视频」/「显示歌词」）不归这个开关，归
    /// `hideNowPlayingPills`（见下）。
    static var hideSingalongLine: Bool {
        get {
            container.object(forKey: hideSingalongLineKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: hideSingalongLineKey)
        }
    }

    /// 隐藏听歌页底部那排**胶囊**：「切换至视频」+「显示/隐藏歌词」。默认**开**。
    ///
    /// 两颗是同一排、同一类（`Encore.Button.Primary`），都有稳定的无障碍 id，一起给一个开关：
    ///
    /// ```
    /// 13.Primary@0,0,26,32,hidden,id=nowplaying-npv-musicvideos-switch    ← 「切换至视频」（无视频时 hidden）
    /// 13.Primary@0,0,104,32,id=lyrics-npv-switch-button                   ← 「显示/隐藏歌词」（104pt = 图标 + 文字）
    /// ```
    ///
    /// 关掉开关 ⇒ 写回 `alpha`（**不用 `hidden`**：Encore / OverflowStack 那类栈里写
    /// `hidden` 会崩）。
    static var hideNowPlayingPills: Bool {
        get {
            container.object(forKey: hideNowPlayingPillsKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: hideNowPlayingPillsKey)
        }
    }

    /// 隐藏首页顶部那条（问候语 + 筛选胶囊）。默认关，实时读。
    ///
    /// 它只在首页出现，类名 `HomeHeaderView@0,0,414,50`。
    static var hideHomeHeader: Bool {
        get {
            container.object(forKey: hideHomeHeaderKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: hideHomeHeaderKey)
        }
    }

    /// 隐藏设备 / 输出切换按钮（「连接」）。默认关，实时读。
    ///
    /// 它在迷你播放条和播放器里**共用**，所以关掉是「所有传输条上都不显示」，
    /// 不是只在播放器页。
    static var hideConnectButton: Bool {
        get {
            container.object(forKey: hideConnectButtonKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: hideConnectButtonKey)
        }
    }

    /// 隐藏播放器里的"加号"按钮。默认关，实时读。
    static var hideAddToButton: Bool {
        get {
            container.object(forKey: hideAddToButtonKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: hideAddToButtonKey)
        }
    }

    // MARK: - 播放器双击手势（Gestures）—— 已整体删除
    //
    // 删掉的是 `playerGestureNowPlaying` / `playerGestureFullscreenLyrics` /
    // `playerGestureBehavior` 三个键与它们的 getter（含 `ownedKeys` 里的三行）。
    // 原因：① 手势挂在页面根视图上 ⇒ **在播放键上方双击也会跳歌**；② 最该起作用的全屏
    // 歌词那一面默认关、从没验过；
    //
    // MARK: - 屏蔽的艺人（Blocked artists）
    //
    // 「屏蔽的艺人」总开关。**默认开** —— 名单空着时什么都不做（`BlockedArtists.match`
    // 先判名单是否为空），所以开着没有副作用；而名单一旦有内容，用户显然就是要它生效。
    // 这个开关的用处是"临时全停"，不用去把名单清空。
    static var blockedArtistsEnabled: Bool {
        get {
            container.object(forKey: blockedArtistsEnabledKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: blockedArtistsEnabledKey)
            BlockedArtistSkip.settingsDidChange()
        }
    }

    /// 名单。存用户输入时的原样（只去掉首尾空白），**匹配时才转小写** ——
    /// 这样设置页里显示的是 "MIMI" 而不是 "mimi"。
    static var blockedArtists: [String] {
        get {
            container.stringArray(forKey: blockedArtistsKey) ?? []
        }
        set {
            container.set(newValue, forKey: blockedArtistsKey)
            BlockedArtistSkip.settingsDidChange()
        }
    }

    // 已删除的听歌页外观开关（`musicStyleNowPlaying` / `nowPlayingShellEnabled` /
    // `nowPlayingShellHeader` / `nowPlayingShellGlass` / `nowPlayingShellBackdrop`）：
    // 那几版 bug 太多，等导航栏这条线收干净再重做。
    //
    // MARK: - 标签栏玻璃
    //
    // 已删除的「**标签用液态玻璃**」（`tabBarGlass`，我们自己画的那条胶囊），连同实现一起删了。
    // 现在的标签栏玻璃只有一条路：`tabBarSystemGlass`（下面那个）—— 叠一条系统 `UITabBar`，
    // 玻璃由 iOS 26 自己画（折射 / 镜片 / 明暗自适应都是 UIKit 的）。
    // 旧键留在 `UserDefaults` 里无害，只是不再被读；「重置本仓库设置」也不再管它
    // （它已经不进 `ownedKeys`）。
    //
    // 「**标签栏改用系统玻璃**」。
    //
    // **默认开**。做法是照 pw（`Redesigned/Navbar/TabBar.x`）把 Spotify 的栏内容藏掉、
    // 在上面叠一条**系统 `UITabBar`** ⇒ iOS 26 直接画成真·液态玻璃（选中气泡会滑、
    // 折射、明暗自适应）。
    //
    // 关掉 = **完全不动**（连一次布局都不碰）：藏起来的内容与让出去的高度都**精确写回**
    // （见 `TabBarSystemGlass.remove(reason:)`）。
    // 它是**唯一**一条标签栏玻璃的路（自绘那条已删除）。
    // 实现与四步做法写在 `Chrome/TabBarSystemGlass.x.swift` 的文件头。
    //
    // 光改默认值不够：这个键只要被设置页写过一次，盘上就是一个具体的 `false`，
    // `?? true` 再也追不到它 ⇒ 配套的一次性迁移见下面
    // `applyTabBarSystemGlassDefaultIfNeeded`（只做一次，之后尊重用户在设置里的开关）。
    static var tabBarSystemGlass: Bool {
        get {
            container.object(forKey: tabBarSystemGlassKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: tabBarSystemGlassKey)
        }
    }

    /// 迁移标记（只认它一次，之后永远尊重用户在设置里的选择）。
    private static let tabBarSystemGlassDefaultMigratedKey = "tabBarSystemGlassDefaultOn"

    /// **一次性**把盘上的 `tabBarSystemGlass` 打开 —— 为「默认值从关改成开」补一刀。
    ///
    /// 为什么不能只改默认值：`UserDefaults.standard` 在这个进程里就是 Spotify 自己的偏好
    /// 存储，而设置页那颗开关只要被拨过一次，盘上就已经有一个具体的 `false`（旧默认值写
    /// 进去的），`?? true` 永远追不到它 —— 你根本没改。
    ///
    /// 只发生**一次**（标记键），并且照实打一行日志：这是「默认值变更」的补偿，
    /// 不是每次启动都覆盖。做法与 `LyricsOptions.applyGeniusFallbackDefaultIfNeeded` 一致。
    static func applyTabBarSystemGlassDefaultIfNeeded() {
        guard container.object(forKey: tabBarSystemGlassDefaultMigratedKey) == nil else { return }
        container.set(true, forKey: tabBarSystemGlassDefaultMigratedKey)

        guard container.object(forKey: tabBarSystemGlassKey) as? Bool == false else { return }
        container.set(true, forKey: tabBarSystemGlassKey)
        writeDebugLog(
            "[TabBar] system glass default turned on once (the stored switch said off)"
                + " — from here on the switch in the extras settings decides"
        )
    }

    // MARK: - customize 快照的**落盘**兜底（对齐上游）
    //
    // customize 响应体的**落盘缓存**。
    //
    // 上游（`EeveeSpotifyReincarnated`）里 `cachedCustomizeData` 每写一次就同步落盘，
    // 而且每处读取都 `?? UserDefaults.cachedCustomizeData`：
    //
    // ```
    // SpotifyResponsePatcher.swift:26   UserDefaults.cachedCustomizeData = newValue
    // DataLoaderServiceHooks.x.swift:61 if url.isCustomize, let cached = SpotifyResponsePatcher.cachedCustomizeData
    // DataLoaderServiceHooks.x.swift:62     ?? UserDefaults.cachedCustomizeData {
    // ```
    //
    // 我们这边原来只有内存那一份（+ 启动时用随包 `.bnk` 喂一份，见
    // `SpotifyResponsePatcher.seedCustomizeData`）。缺落盘那份的后果很具体：
    // 新进程刚起、随包快照没拿到或名字变了、而服务器对 customize 回 **304**（很常见）
    // ⇒ `cachedCustomizeData == nil` ⇒ 我们**交不出 body** ⇒ App 拿到空配置
    // ⇒ **premium / 可播放性降级 ⇒ 歌单发灰、歌曲消失、放不动**。
    //
    // 它**不进 `ownedKeys`**：这是**缓存**不是设置（不该进备份，也不该被「清空设置」连坐）；
    // 每次拿到 200 就会被覆盖，所以留着旧的也不会长期错。
    private static let cachedCustomizeDataKey = "eeveeCachedCustomizeData"
    private static let cachedCustomizeVersionKey = "eeveeCachedCustomizeVersion"

    static var cachedCustomizeData: Data? {
        get {
            container.data(forKey: cachedCustomizeDataKey)
        }
        set {
            if let newValue {
                container.set(newValue, forKey: cachedCustomizeDataKey)
            } else {
                container.removeObject(forKey: cachedCustomizeDataKey)
            }
        }
    }

    /// 那份落盘 body 是**哪个 Spotify 版本**抓到的。
    ///
    /// 新进程刚起、服务器对 customize 回 **304** 时，手上其实有两份 body：
    /// ① 内存里那份**随包种子**（旧版快照）；
    /// ② 磁盘上那份**上一场真抓到的 body**（同一版本、而且已经过我们的改写）。
    /// 内存优先的话回放的永远是旧快照，磁盘上更好的那一份**永远不会被用到**。
    /// 现在反过来：**同版本的落盘 body 优先**，种子只在「磁盘上那份是别的版本」或
    /// 「磁盘上没有」时兜底；而**种子本身不再落盘**（否则它会把真正的那份覆盖掉 ——
    /// 那就又回到「永远用旧快照」）。
    static var cachedCustomizeVersion: String? {
        get {
            container.string(forKey: cachedCustomizeVersionKey)
        }
        set {
            if let newValue {
                container.set(newValue, forKey: cachedCustomizeVersionKey)
            } else {
                container.removeObject(forKey: cachedCustomizeVersionKey)
            }
        }
    }

    // MARK: - 标签文字（默认藏）
    //
    // 隐藏四颗标签的**文字**。**默认开**。
    //
    // 这一条同时把「玻璃太扁」顺手解掉：内容带从「图标 + 文字 44pt」变成「只有图标 ~24pt」，
    // 胶囊自然收到 ~40pt，图标仍然居中。
    //
    // 来自 **spoti.pw** 的「Hide labels」—— 来源、许可与改动
    // 见「开源许可」页。
    static var tabBarHideLabels: Bool {
        get {
            container.object(forKey: tabBarHideLabelsKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: tabBarHideLabelsKey)
        }
    }

    /// 「**隐藏「创建」标签**」。
    ///
    /// **默认开**。做法：**保住它在 `UIStackView` 里的槽位、只把内容藏起来**
    /// （`alpha = 0` + 点不到；真机树里它是 `CreateMenu_TabBarItemImpl.CreateMenuTabBarItemView`，
    /// id `TabBar.Item.创建`）——
    /// ① 因为它**收不到点击**（UIKit 命中测试跳过 alpha < 0.01 的视图），「创建」这个入口真的没了；
    /// ② 而且**槽位还在** ⇒ 我们自己的几何与 UIKit 画的那块玻璃都照旧按四颗算，
    /// **宽度不随这颗开关变**（早先用 `isHidden = true` 会让另外三颗平分整条栏，
    /// 玻璃从 360 缩到 274）。
    ///
    /// 判据是**类名**而不是文字：文字随语言变（`创建` / `Create`）。
    /// 与 `tabBarHideLabels` 一样是**可撤销**的：关掉开关把它恢复成原来的 `alpha` 与交互开关
    /// （见 `TabBarGlassPlate.applyCreateTabVisibility`）。
    static var tabBarHideCreate: Bool {
        get {
            container.object(forKey: tabBarHideCreateKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: tabBarHideCreateKey)
        }
    }

    // 已删除的「**拖动胶囊切换标签**」（`tabBarDragCapsule`）：
    // 那个交互是**原生 iOS 26 标签栏自带的**（手指贴上玻璃就能横向滑，镜片立刻跟手、
    // 松手选中手指下那一颗 —— 见 `TabBarSystemGlass.x.swift` 第五片的两处外部来源）。
    // 自己装 pan 是**重复实现**，而且只会把触摸从系统手里抢走 ⇒ 一行都不该有。
    // 要做的事只有一件：让玻璃接管触摸（`probeForwardRoute`）。
    //
    // MARK: - 迷你播放条玻璃（默认开）
    // 迷你播放条也铺一层**液态玻璃胶囊**：与标签栏那条**同高、同圆角、同材质**，
    // 宽度贴它自己的内容（真机 398pt，因为要装封面 + 歌名 + 按钮）。**默认开**。
    //
    // 关掉即完全还原：玻璃撤掉，被我们清空的封面色底与放开过的裁剪都还回去
    // （见 `MiniBarGlassPlate.removePlate`）。
    static var miniBarGlass: Bool {
        get {
            container.object(forKey: miniBarGlassKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: miniBarGlassKey)
        }
    }

    // MARK: - 歌单封面：四宫格 → 单张（默认开）
    // 歌单封面默认是**服务端拼好的四宫格**：地址里串着歌单前四首歌的专辑封面 id
    // （`https://mosaic.scdn.co/<size>/<id1><id2><id3><id4>`，每张 40 位十六进制）。
    // 把这个地址截到**第一个 id**，服务端回的是一张正常的单张封面（640 与 300 的单 id
    // 地址都是 200 + `image/jpeg`）⇒ 不用换 host、不用自己裁图。**默认开**。
    //
    // 机制、以及「为什么不能写 `setURL:`」都在 `Screens/PlaylistSingleCover.x.swift` 文件头。
    //
    // 关掉即完全还原：钩子只在开关开着时改写（关着一行都不改）；已经加载过的那几张
    // 会留在图片缓存里，重开一次歌单页就是原来的四宫格。
    static var playlistSingleCover: Bool {
        get {
            container.object(forKey: playlistSingleCoverKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: playlistSingleCoverKey)
        }
    }

    // MARK: - 歌词系统翻译（默认关）
    //
    // 歌词**自动翻译**：源没给译文时，用 Apple 的 `Translation` 框架在手机上翻一遍，
    // 每行原文下面多一行译文（渲染层本来就有这条副行，见 `LyricLinesAdapter`）。
    //
    // **默认关** —— 它要设置 → App → 翻译 → 语言里先下好两种语言，
    // 而且是个会改变歌词版面观感的功能，不该悄悄替所有人打开。
    //
    // 机制、对齐条件（只处理"每行都有时间轴且已按时间升序"的歌词）见
    // `Lyrics/LyricsAutoTranslation.swift` 与 `Lyrics/OnDeviceLyricsTranslation.swift`。
    static var lyricsAutoTranslate: Bool {
        get {
            container.object(forKey: lyricsAutoTranslateKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: lyricsAutoTranslateKey)
        }
    }

    // MARK: - 页面取色底（AM 化：专辑页 / 歌单页）
    //
    // 「**Melox 风页面**」：模糊封面底 + 整页取色（原「封面下缘溶解」，名字是历史遗留，
    // 行为早已不止「下缘一条」）。
    //
    // **默认开** —— 页面 AM 化现在是**默认外观**，不再是需要用户去发现的开关。
    // 只改 fallback、**不动已存的值**：手动关过的设备保持关（与 AMLL 那条同一纪律）。
    static var entityPageDissolve: Bool {
        get {
            container.object(forKey: entityPageDissolveKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: entityPageDissolveKey)
        }
    }

    /// 「**藏掉 Spotify 自己的按键**」：每行的「+」「…」、头部的下载 / 加入 / 观看信息。
    /// **默认关**。
    ///
    /// **右上那颗「…」永远不碰**：pw 的整套做法就骑在它上面（把 ⋯ 里没有的 Sort/Mix
    /// 补进它的 sheet）⇒ 把它藏掉等于把要用的面板弄没了（见 `EntityPageAppearance` 里的名单）。
    /// **play / shuffle 也一律不碰**（那是真功能）。
    static var entityPageHideChrome: Bool {
        get {
            container.object(forKey: entityPageHideChromeKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: entityPageHideChromeKey)
        }
    }

    // MARK: - 听歌页（NPV）：仿 AM 的取色渐变底
    //
    // `nowPlayingLayout` —— **已删除的「沉浸式」档位留下的旧总开关**。
    //
    // 它当年把那五件**结构改动**收进一颗开关（原来各占一行）：
    // · `nowPlayingBackdrop` —— 整页封面取色底；
    // · `nowPlayingOneScreen` —— 隐藏 Spotify 的播放页模块（卡片折叠 + 钉住列表）；
    // · `hideSingalongLine` —— 隐藏 Spotify 官方的单行歌词（含 `lyrics_under_cover_art_enabled` 那条 flag）；
    // · `hideNowPlayingPills` —— 隐藏「切换至视频 / 显示歌词」两颗胶囊；
    // · `nowPlayingLyricsInPlayer`—— 把（我们自己的）歌词画进播放器中段。
    //
    // 沉浸式那一档删除之后，UI 上已经没有入口写这颗键；它现在只剩两件事：
    // ① 参与 `nowPlayingAnyLayout`（老设备上它还是 true，结构件照旧生效）；
    // ② 作为迁移信号 —— `normalizeNowPlayingLayoutKeys` 看到
    //    `nowPlayingLayout && !nowPlayingIOS27` 就把用户迁到 `.appleMusic`。
    static var nowPlayingLayout: Bool {
        get {
            container.object(forKey: nowPlayingLayoutKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: nowPlayingLayoutKey)
        }
    }

    /// 「iOS 27 听歌页」—— Apple Music 那一版的播放页（满屏封面）。**默认开**。
    ///
    /// 两档 Picker 的唯一真值见 `NowPlayingStyle`：这一颗开着就是 `.appleMusic`。
    /// 它同时是旧那套「歌词进播放器」（`NowPlayingLyricsPlate.isEnabled`）的 `!` 门，
    /// 所以两版布局互斥、开着时旧那套自动让位。
    /// 结构类开关（取色底 / 一屏 / 隐藏官方单行歌词 / 两颗胶囊）两档**共用**，
    /// 统一看 `nowPlayingAnyLayout`。
    static var nowPlayingIOS27: Bool {
        get {
            container.object(forKey: nowPlayingIOS27Key) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: nowPlayingIOS27Key)
        }
    }

    /// 「横屏歌词」：横过来把歌词铺满整页（封面缩成缩略图、底部控件不收抬升）。
    ///
    /// 默认关。只在 AM 布局（`nowPlayingIOS27`）下生效 —— 旧那版是 Spotify 原生版式，
    /// 转过去只会得到一张被拉长的竖屏。方向的闸门见 `NowPlayingLandscape.x.swift`。
    static var nowPlayingLandscapeLyrics: Bool {
        get {
            container.object(forKey: nowPlayingLandscapeLyricsKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: nowPlayingLandscapeLyricsKey)
        }
    }

    /// 「听歌页任一 AM 布局」= 旧总开关 **或** iOS 27 版。
    /// 取色底 / 一屏 / 隐藏官方单行歌词 / 两颗胶囊这四件是**两版布局都需要**的，
    /// 所以它们的门写成 `nowPlayingAnyLayout && <子键>` —— 以后再加第三版布局时只需要改这一处。
    static var nowPlayingAnyLayout: Bool { nowPlayingLayout || nowPlayingIOS27 }


    /// 把五件结构改动的键统一成**总开关的值** —— 总开关是唯一真相。
    ///
    /// 为什么需要「每次启动都做」而不是只做一次迁移：
    /// · 这五颗键在设置页里已经没有单独的行了，它们唯一的合法来源就是总开关；
    /// · 但「备份与重置」的导入是**逐键写盘**的（五个键都在 `ownedKeys` 白名单里）——
    /// 一份旧备份带着 `hideSingalongLine=false` 导进来，就会变成「总开关显示开着、
    /// Spotify 官方单行歌词却还挂在那儿」，而页面上已经没有那颗开关可拨。
    /// ⇒ 启动时归一一次、导入备份之后再归一一次；挡不住「运行期间从外部写键」，
    /// 但下一次启动 / 导入就会收正，不会静默地把界面和总开关拆成两套。
    ///
    /// 只写「值不对」的那几颗（正常情况下一个字节都不写），并打一行日志说明改了几颗。
    ///
    /// - Returns: 这次真的写了几颗键（0 = 本来就一致）。设置页拿它决定要不要**当场重放**一遍
    /// —— 备份导入把单键写歪之后，用户再回到这一页时界面和听歌页才会一起收正。
    @discardableResult
    static func normalizeNowPlayingLayoutKeys() -> Int {
        // 「沉浸式」删除后的存量收口：
        // · 选过它的人盘上是 `nowPlayingLayout = true`、`nowPlayingIOS27 = false` ⇒ 补上
        //   `.appleMusic`（他们的意图是"我要改过的听歌页"，不是"我要 Spotify 原样"）；
        // · **任何人**盘上的 `nowPlayingLayout` 都清成 false —— 旧那套「歌词进播放器」
        //   （`NowPlayingLyricsPlate.isEnabled`）读它，留着 true 会和 AM 档同时挂载。
        if nowPlayingLayout {
            nowPlayingLayout = false
            if !nowPlayingIOS27 {
                nowPlayingIOS27 = true
            }
        }

        // 两档布局共用这四颗结构键 ⇒ 归一到「任一布局开着」。
        let enabled = nowPlayingAnyLayout
        let keys = [
            nowPlayingBackdropKey,
            nowPlayingOneScreenKey,
            nowPlayingLyricsInPlayerKey,
            hideSingalongLineKey,
            hideNowPlayingPillsKey,
        ]

        var changed = 0
        for key in keys where (container.object(forKey: key) as? Bool) != enabled {
            container.set(enabled, forKey: key)
            changed += 1
        }

        guard changed > 0 else { return 0 }
        writeDebugLog(
            "[Layout] now-playing layout keys normalised to \(enabled ? "ON" : "OFF")"
                + " (\(changed) of \(keys.count) key(s) disagreed with the master switch)"
        )
        return changed
    }

    /// 听歌页**整页底色**换成"封面取色"的三层渐变（AM 那种）。**默认开**。
    ///
    /// 取值来源与理由（含"为什么不模糊"）都写在 `NowPlayingBackdrop` 的文件头。
    /// 关掉即完全还原：把我们改过的那些视图的 `backgroundColor` 写回原值、删掉渐变层。
    static var nowPlayingBackdrop: Bool {
        get {
            container.object(forKey: nowPlayingBackdropKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: nowPlayingBackdropKey)
        }
    }

    /// 听歌页「**一屏**」：把播放器下面那些卡片全折起来 + 把列表钉在它的顶部
    /// —— kumone / Music app 那种「一屏一首歌、滚不动」。**默认开**。
    ///
    /// 默认开的两个前提：① 「歌词进播放器」（`NowPlayingLyricsPlate`）已经补上歌词入口，
    /// 折掉卡片不会没歌词看；② kumone 的对照里中间那块**没有任何卡片**，卡片堆着就永远
    /// 不像 ⇒ **卡片堆是「像不像」的唯一分水岭**，所以它必须是默认行为。
    ///
    /// 仍然可以一键关掉（关掉即完全还原：`restore` 把列表的 bottom inset 写回记下的原值）。
    ///
    /// 思路与算法借自 spoti.pw v0.21.1（GPL-3.0）的 `Redesigned/Player/PlayerCards.x` +
    /// `PlayerScroll.x`；为什么是「钉住」而不是「把滚动关掉」（关掉会让播放器划不掉）
    /// 写在 `NowPlayingOneScreen` 的文件头。
    static var nowPlayingOneScreen: Bool {
        get {
            container.object(forKey: nowPlayingOneScreenKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: nowPlayingOneScreenKey)
        }
    }

    /// 听歌页「**歌词进播放器**」。**默认开**。
    ///
    /// 把**我们自己的**逐词歌词画进播放器中段（`npv.bottomStackView` 之上那块），
    /// 这样「一屏」把卡片全折掉之后，页面上仍然有歌词可看 —— 它是「一屏」能默认开的**前置**。
    ///
    /// 需要**逐词**数据；没有逐词时这一层会自己收起来，而且现在**没有词就写一句说明 /
    /// 没有时间轴就静态列全文**（见 `NowPlayingLyricsPlate.noticeText`），
    /// 所以「收起来」不再是唯一结局。
    ///
    /// 渲染复用 `AppleMusicLyricsOverlayView`（内嵌那一档，背景透明），宿主是
    /// `NowPlayingLyricsPlate` 自己的一份 —— 不去抢全屏页那个单例宿主。
    static var nowPlayingLyricsInPlayer: Bool {
        get {
            container.object(forKey: nowPlayingLyricsInPlayerKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: nowPlayingLyricsInPlayerKey)
        }
    }

    /// 听歌页「**页面记忆**」：记不记「歌词是展开着的那一屏」这个状态。
    ///
    /// **默认 `false` = 「还没有偏好」**，不是「功能关着」：这个键**只由用户点那枚歌词键来写**
    /// （点开 ⇒ true，点收起 ⇒ false）。默认 false 的结果就是「用户没表过态时，行为与改动前
    /// 完全一样（每次进播放器都是大封面）」；他**第一次点开**之后，记忆才开始生效。
    /// 如果默认给 `true`，那「从没点开过」的用户一进播放器就会被自动展开 —— 那是错的。
    ///
    /// 背景：歌词展不展开原来只活在 `NowPlayingLyricsPlate.isOpen` 这个内存变量里，
    /// 而 `remove(reason:)`（页面 `viewWillDisappear`）会走 `closeEverything` 把它清成 `false`
    /// ⇒ **没有记忆**，重进必然是大封面。
    ///
    /// 语义（写死在 `NowPlayingLyricsPlate` 里，不另设开关）：
    /// · **用户点开**歌词键 ⇒ 记 `true`；**用户点收起** ⇒ 记 `false`。只有这两种动作会改它；
    /// · **离开页面 / 切歌 / 收起动画 / 切开关**都不动它（那正是「记忆」的含义）；
    /// · 重进页面时若记的是 `true`、且「歌词进播放器」开着、且这一首**有能画的东西**
    /// ⇒ 自动铺回去；没词就只打一行日志、保持大封面（不空转）；
    /// · **落盘**（`UserDefaults`）⇒ 杀掉 App 重开也还记得。
    static var nowPlayingLyricsExpanded: Bool {
        get {
            container.object(forKey: nowPlayingLyricsExpandedKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: nowPlayingLyricsExpandedKey)
        }
    }

    /// 调试页「**更详细的日志记录**」—— 把视图树与 customize 响应体两条转储合成一颗。**默认关**。
    ///
    /// `ViewTreeDumper` / `SpotifyResponsePatcher` 仍读原来的两个键，这里只是把它们
    /// **同一拍写成同一个值**，并给设置页一颗单一开关。
    ///
    /// 它同时是**只读探针的总闸**（见下面的 `detailedLogProbes`）：标签栏/页头/艺人页的
    /// 结构转储、图片加载器与 pw 目标类的一次性问答、响应体扫描都在它后面。
    /// 关着 ⇒ 那些探针不装、不扫、不写。
    ///
    /// 迁移：新键还没写过时，取旧两键的**或** —— 之前只开了其中一个的用户不会因为合并而丢状态。
    static var detailedLogging: Bool {
        get {
            if let stored = container.object(forKey: detailedLoggingKey) as? Bool {
                return stored
            }
            return dumpViewTree || dumpCustomizeBody
        }
        set {
            container.set(newValue, forKey: detailedLoggingKey)
            container.set(newValue, forKey: dumpViewTreeKey)
            container.set(newValue, forKey: dumpCustomizeBodyKey)
        }
    }

    /// 「探针」的总闸：`enableLogRecording` **且** `detailedLogging` 同时打开才成立。
    ///
    /// 探针都是"问一次就答完"的工具（页头长什么样、标签栏什么层级、图片加载器认不认
    /// 那几个选择器……）。答案落进代码之后，它留在**日常日志**里就只剩噪声 ——
    /// 一次 78 秒的正常使用能被打进上千行转储。所以：
    /// · 日常（只开「启用日志记录」）⇒ 探针一行都不写、树也不走；
    /// · 排查要看的那些（谁在播、哪条链路取到词、几何算错没有）是**功能日志**，不受这颗影响。
    static var detailedLogProbes: Bool {
        enableLogRecording && detailedLogging
    }

    // MARK: - 音乐库（改原生）
    //
    // 音乐库大标题 + 收掉顶部滚边渐隐。**默认开**。
    //
    // 这是"改原生"路线的第一个开关（区别于听歌页那条"加壳"路线）：
    // 它改的是 Spotify 自己的标题对齐与那层 `LiquidGlass.GradientView` 灰纱，
    // 关掉即把原值写回。
    static var libraryLargeTitle: Bool {
        get {
            container.object(forKey: libraryLargeTitleKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: libraryLargeTitleKey)
        }
    }

    // MARK: - 主页（改原生）
    //
    // 主页头部按 **Apple Music 的 Listen Now** 改：大标题贴左（自己画、文字取标签栏那一颗 ⇒ 跟随语言）、
    // 头像靠右、收掉「全部/音乐/播客」那排 pills 与顶部灰纱。**默认开**（与音乐库那颗同一个观感档）。
    //
    // 它与音乐库那颗**刻意相反**的一点：音乐库的筛选 chips **保留**（排序要用），
    // 而主页那排 pills 是**内容筛选**、AM 没有 ⇒ 收掉。理由写在 `HomeHeaderAppearance` 文件头。
    // 关掉即还原（标题移除、RTL 翻回、pills 与灰纱的原 alpha 写回）。
    static var homeLargeTitle: Bool {
        get {
            container.object(forKey: homeLargeTitleKey) as? Bool ?? true
        }
        set {
            container.set(newValue, forKey: homeLargeTitleKey)
        }
    }

    // MARK: - customize 响应体抓取（排障用）
    //
    // 「转储 customize 响应体」。**默认关**，只为**替换种子快照**而存在。
    //
    // flag 改写依赖 `customize` 的响应体，而我们只能改写**拿得到的** body。随包的 `.bnk`
    // 当种子够用、但不够**精确** —— 那份快照里没有新版本下发的条目（新设计那批 flag 就在其中）。
    //
    // 用法：打开这个开关 + 打开「覆盖配置」清一次缓存（逼出 200）→ 下一次启动把转储出来的
    // 转成新的 `.bnk` 换掉旧的（见 `SpotifyResponsePatcher.dumpCustomizeBodyIfEnabled`
    // 的说明，里面有解码命令）。
    //
    // 设置页不再单独露这一颗 —— 它与 `dumpViewTree` 合并成「更详细的日志记录」
    // （`detailedLogging`）。这个键保留作**迁移与备份**用。
    static var dumpCustomizeBody: Bool {
        get {
            container.object(forKey: dumpCustomizeBodyKey) as? Bool ?? false
        }
        set {
            container.set(newValue, forKey: dumpCustomizeBodyKey)
        }
    }

}

// 已移除：`forcedLyricsPayload` 排障开关（连同设置界面的 Picker 与
// `CustomLyrics.x.swift` 里那处短路）。
//
// 移除原因：加入之后出现**稳定复现的启动崩溃**（EXC_BREAKPOINT/SIGTRAP，
// `swift_unexpectedError`，崩在全局 userInitiated 队列上的一个 block 里，
// 我们 dylib 有 4 帧未符号化）。它挡住了后续所有真机测试，所以先回退。
//
// 回退不要把结论一起丢掉：
// · 卡片（与「关于艺人」并列那块）上显示的 provider 是 `EeveeForce…`
// —— 也就是我们自己写死的名字 ⇒ **卡片是被我们注入的 payload 驱动的**。
// Spotify 侧的「这首歌有没有词」（`has_lyrics` / 服务端判定 / 本地状态）
// **不是门控**。
// · `timeSynchronized = false` 的 payload → **建卡片**；
// `timeSynchronized = true` → Spotify 走「同步歌词」表现（单行）而**不建卡片**。
// 两个面看起来是**互斥**的。
// · 推论：「合成行级时间轴」默认开启，正是把卡片挤掉的那个东西。
