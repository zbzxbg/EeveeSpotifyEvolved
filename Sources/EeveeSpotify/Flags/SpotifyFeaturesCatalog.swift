import Foundation

// 「Spotify 功能」页的数据。
//
// 与 `KnownFlagCatalog` 的分工：那张表是「减少打扰」页的条目来源（扫到的已知 flag，
// 带人话文案），这里只列 Spotify 自己那几个开关的标题与键名。
// 这张只放**写好文案、并且在这个 Spotify 版本里确实存在**的那几条 —— 一行一个真开关，
// 一页翻完，不用记 scope。
//
// 键的形态是 `<scope>.<name>`：scope 只含小写字母、数字与 `-`（没有点），所以按**第一个点**
// 切分即可。这条规则同时被 `SpotifyFeaturesSettingsView`（写覆盖）与
// `Tools/eevee-hookfinder/check_spotify_features_l10n.py`（查词典）依赖。
//
// 刻意**没有**收进来的三条：
// · `ios-feature-lockscreen.animated_artwork_enabled` —— 本仓库「锁屏封面」页已经用
//   Canvas + 账号属性那条路管着同一件事，这里再放一条就是两个开关管一个现象；
// · `ios-home-evopage-impl.idj_show_dj_button` —— DJ 入口不提供；
// · `ios-feature-yourlibaryx.shake_to_random_enabled` 与
//   `…recently_updated_artists_sort_enabled` —— 9.2.2 的主二进制里已经没有这两个 flag
//   （上游那批 18 条里有，8.x 时代的残留）。
//
// 数据来源：9.2.2 主二进制的 flag 表（`Payload/Spotify.app/Spotify` 里的
// `<scope>.<name>` 连续字符串），逐条核对过存在性 —— 不存在的条目上屏就是"点了没反应"。
//
// ⚠️ 那张表**不是 flag 存在性的权威来源**：它只收"二进制里以 `<scope>.<name>` 连续形态
// 出现"的字面量，而运行时读到的 flag 可以完全不在这个形态里（`ios-feature-ontour` 就是
// 三条在跑、表里只有一条）。所以"表里查不到"不能当成"已经没了"。
// 收一条新版本才有的 flag 时，用 `minimumSpotifyVersion` 加门槛，别指望表来挡。

/// 一条可读的 Spotify 开关。
struct SpotifyFeatureFlag: Hashable {
    /// `scope.name`。
    let key: String
    let labelKey: String

    /// 需要额外提醒的行；`nil` = 名字已经够清楚。
    var noteKey: String? = nil

    /// 这条 flag 从哪个 Spotify 版本起才存在；`nil` = 一直都在。
    ///
    /// 写进去要能命中才有意义：`FlagOverride` 的 `.forceBool` 在 flag 不存在时是**追加**
    /// 而不是报错，所以旧版本上写出去不崩、只是永远不生效，只在 `[Flags] override …`
    /// 那一行里体现为 `0 match(es)`。收一条新版本的 flag 就必须带上这个门槛，
    /// 否则旧版本用户看到的是一个点了没反应的开关。
    var minimumSpotifyVersion: String? = nil

    var scope: String { SpotifyFeaturesCatalog.scope(of: key) }
    var name: String { SpotifyFeaturesCatalog.name(of: key) }

    /// 当前这版 Spotify 上有没有这条 flag。
    func isAvailable(on version: String) -> Bool {
        guard let minimum = minimumSpotifyVersion,
              let required = SpotifyVersion(minimum),
              let current = SpotifyVersion(version) else { return true }
        return current >= required
    }
}

struct SpotifyFeatureSection: Hashable {
    let titleKey: String
    let flags: [SpotifyFeatureFlag]
}

enum SpotifyFeaturesCatalog {

    static let sections: [SpotifyFeatureSection] = [
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_playback",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-playbackcontrol-playbackspeed-impl.enable_trim_silence",
                    labelKey: "spotify_features_trim_silence"
                ),
            ]
        ),
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_library",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-feature-yourlibaryx.recents_enabled",
                    labelKey: "spotify_features_recents"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-yourlibaryx.recents_sort_order_enabled",
                    labelKey: "spotify_features_recents_sort"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-yourlibaryx.recently_updated_playlists_sort_enabled",
                    labelKey: "spotify_features_sort_playlists"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-yourlibaryx.library_settings_enabled",
                    labelKey: "spotify_features_library_settings"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-yourlibaryx.your_library_pro_enabled",
                    labelKey: "spotify_features_library_pro"
                ),
            ]
        ),
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_lockscreen",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-feature-lockscreen.like_dislike_enabled",
                    labelKey: "spotify_features_lock_like"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-lockscreen.skip_button_on_podcasts",
                    labelKey: "spotify_features_lock_podcast_skip"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-lockscreen.enable_chapter_skip_controls",
                    labelKey: "spotify_features_lock_chapters"
                ),
            ]
        ),
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_lyrics",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-feature-lyrics.enable_vocal_removal",
                    labelKey: "spotify_features_vocal_removal",
                    noteKey: "spotify_features_vocal_removal_note",
                    minimumSpotifyVersion: "9.1.90"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-lyrics.vocal_removal_mask_v2_enabled",
                    labelKey: "spotify_features_vocal_removal_mask_v2",
                    noteKey: "spotify_features_vocal_removal_mask_v2_note",
                    minimumSpotifyVersion: "9.2.6"
                ),
            ]
        ),
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_sleep_timer",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-feature-sleeptimer.enable_fade_out",
                    labelKey: "spotify_features_sleep_fade"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-sleeptimer.enable_one_minute_option",
                    labelKey: "spotify_features_sleep_one_minute"
                ),
                SpotifyFeatureFlag(
                    key: "ios-moments.sleep_timer_suggestion_enabled",
                    labelKey: "spotify_features_sleep_suggestion",
                    minimumSpotifyVersion: "9.2.10"
                ),
            ]
        ),
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_home",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-home-evopage-impl.dj_mdc_beta_badge_enabled",
                    labelKey: "spotify_features_dj_badge"
                ),
            ]
        ),
        SpotifyFeatureSection(
            titleKey: "spotify_features_section_other",
            flags: [
                SpotifyFeatureFlag(
                    key: "ios-feature-localfiles.documents_enabled",
                    labelKey: "spotify_features_local_files"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-settings-appearancepageplugin-impl.is_page_enabled",
                    labelKey: "spotify_features_appearance_page",
                    minimumSpotifyVersion: "9.2.10"
                ),
                SpotifyFeatureFlag(
                    key: "ios-feature-userprofile.profile_v2_enabled",
                    labelKey: "spotify_features_profile_v2",
                    minimumSpotifyVersion: "9.2.10"
                ),
            ]
        ),
    ]

    /// 「隐藏 AI 徽章」一条开关 = 这一组全部写 off。
    ///
    /// 六条徽章/标注（艺人页三条、搜索两条、列表行一条）+ Instant Mix 分区的 AI 品牌位
    /// 一条。7 条是同一个产品语义（"在内容上标注这是不是 AI"），所以只给一条开关；
    /// 想单独改某一条走「Flag 覆盖」。
    static let aiBadgeFlags: [String] = [
        "ios-creator-impl.is_ai_attribution_enabled",
        "ios-creator-impl.is_ai_persona_badge_enabled",
        "ios-creator-impl.is_likely_ai_persona_badge_enabled",
        "ios-feature-search.ai_persona_badge_enabled",
        "ios-feature-search.likely_ai_persona_badge_enabled",
        "ios-listuxplatformconsumers-defaultrowslotplugins.ai_persona_badge_enabled",
        "ios-feature-search.instant_mix_section_ai_branding_enabled",
    ]

    /// 这一页会写的全部 flag 键（重置按钮与检查脚本都从这里取）。
    static var allKeys: [String] {
        sections.flatMap { section in section.flags.map(\.key) } + aiBadgeFlags
    }

    /// 这一版 Spotify 上真的存在的那些分区。
    ///
    /// 一条都没有的分区整段不渲染：只剩一个标题的分组比不显示更让人困惑。
    /// `allKeys` 刻意**不**过滤 —— 重置按钮要能把旧版本写过的覆盖也删干净，
    /// 否则换回旧版本后那几条覆盖会永远留在表里。
    static func sections(on version: String) -> [SpotifyFeatureSection] {
        sections.compactMap { section in
            let available = section.flags.filter { $0.isAvailable(on: version) }
            guard !available.isEmpty else { return nil }
            return SpotifyFeatureSection(titleKey: section.titleKey, flags: available)
        }
    }

    /// `scope.name` → `scope`。没有点就原样返回（那种键在页面上会被检查脚本抓出来）。
    static func scope(of key: String) -> String {
        guard let dot = key.firstIndex(of: ".") else { return key }
        return String(key[key.startIndex..<dot])
    }

    /// `scope.name` → `name`。
    static func name(of key: String) -> String {
        guard let dot = key.firstIndex(of: ".") else { return "" }
        return String(key[key.index(after: dot)...])
    }
}
