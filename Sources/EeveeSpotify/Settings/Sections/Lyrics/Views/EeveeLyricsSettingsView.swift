import Foundation
import SwiftUI

struct EeveeLyricsSettingsView: View {
    @StateObject var viewModel = EeveeLyricsSettingsViewModel()
    @State private var lyricsPrefetch = UserDefaults.lyricsPrefetchEnabled

    var body: some View {
        List {
            wordByWordLyricsSection()

            // 「伪逐字填充」只对逐字有意义：它补的是"没有作者词轴"的行。
            // 主开关没开时整项不展示（与下面 NetEase 那几项同一套写法）。
            if viewModel.wordByWordLyrics {
                pseudoWordByWordLyricsSection()
            }

            lyricsSourceSection()
            
            // 「禁用歌词功能」作为「禁用歌词替换功能」的二级菜单：
            // 仅当「禁用歌词替换功能」开启（lyricsSource == .notReplaced）时显示，
            if viewModel.lyricsSource == .notReplaced {
                disableLyricsSection()
            }
            
            // （设置页里面放个可点击进去的页面吧）：歌词偏移
            // 从本页拆出去成了独立页（`EeveeLyricsOffsetSettingsView`，起
            // 对所有源生效），入口在根设置页「播放与歌词」组里，与「歌词 / 听歌页 /
            // 补丁」那些并排。
            
            if viewModel.lyricsSource != .notReplaced {
                // 「歌词预取」：在与 Spotify 同一次取词窗口里先取一步，
                // 让歌词卡片第一次拿到内容就是真词（见 `LyricsPrefetch`）。
                lyricsPrefetchSection()

                // 译文行的开关放在通用区最前面：它对**所有源**生效
                // （`showsTranslationNow` 不看 source），不是网易云专属。
                lyricsHideTranslationSection()

                // 「AMLL 优先」需要有一个「用户自己选的源」作为回退目标，
                // 所以来源为 Genius / 自动优选 / LRCLIB / AMLL 时不展示。
                // （曾整段删除，已恢复）。
                if viewModel.lyricsSource != .genius
                    && viewModel.lyricsSource != .autoSelect
                    && viewModel.lyricsSource != .lrclib
                    && viewModel.lyricsSource != .amllTtml {
                    amllPreferredSection()
                }

                // 「AMLL 模糊搜索」只在 AMLL 真会被问到的三种情形下有话可说：
                // 来源就是 AMLL、自动优选链路、或勾了「AMLL 优先」。
                // 原「实验」页的一项，搬回它真正生效的位置。
                if viewModel.lyricsSource == .amllTtml
                    || viewModel.lyricsSource == .autoSelect
                    || viewModel.amllPreferred {
                    amllFuzzySearchSection()
                }
                
                // Genius 回退保持原有条件：自动优选链路本身以 Genius 收尾，
                // 不再重复提供该开关；来源为 Genius 时自己回退给自己没有意义。
                if viewModel.lyricsSource != .genius && viewModel.lyricsSource != .autoSelect {
                    geniusFallbackSection()
                }

                // 「更激进的删除歌词标注术语」只改 Genius 的正文：来源是 Genius、
                // 自动优选（链路以 Genius 收尾）、或开了 Genius 回退时才有意义。
                // 原「实验」页的一项，搬回 Genius 这一节。
                if viewModel.lyricsSource == .genius
                    || viewModel.lyricsSource == .autoSelect
                    || viewModel.lyricsOptions.geniusFallback {
                    aggressiveMarkerRemovalSection()
                }

                // 「逐行释义」和歌曲来源无关（读的是 Genius 的标注），所以不挂在上面那几个条件下。
                lyricsMeaningsSection()
                
                // 「补时间轴」/「补卡片元素」/「强制歌词入口」三个**排查型**开关
                // 已挪到「调试」页（见 `EeveeDebugSettingsViewModel`）：
                // 它们验证完就该写死或删掉，放在用户偏好旁边只会让人面对一堆不该动的东西。
                // ⚠️ 它们的 UserDefaults key 没有变，设备上已设的值原样保留。
                // 「隐藏官方歌词」已写死启用（见 `NgzhwmSettingsViewModel` 里那个
                // getter），不再有开关。
                romanizationSection()

                // 源没给译文时，用 Apple 的翻译框架
                // 在手机上翻一遍（纯本地）。只处理"每行都有时间轴"的歌词。
                lyricsAutoTranslateSection()
                
                // 自动优选链路包含 Musixmatch，其语言项同样可配置。
                if viewModel.lyricsSource == .musixmatch || viewModel.lyricsSource == .autoSelect {
                    musixmatchLanguageSection()
                }

            }
            
            // 已移除一节：「删除间奏符号 ♪」那颗 Toggle。
            // 它的行为已经无条件生效（间奏行整行丢弃），开关留着只是个空壳 ——
            // 键、属性、绑定日志与 l10n 一起摘掉，理由见 `NgzhwmSettingsViewModel` 顶部。
            
            NonIPadSpacerView()
        }
        // 令牌这一块**没有弹窗**：手填输入框就在来源选择器下面
        // （`musixmatchTokenField`），没填或不合法时那一栏自带「请求匿名令牌」按钮。
        // 早先那套 `musixmatchTokenInputAlertPublisher`（全工程无人 `send` 的死订阅）
        // 与"选中 Musixmatch 那一刻弹窗"都已删除，别照旧注释再把它接回来。
        // inset-grouped（胶囊卡片）—— 为什么、怎么做的见 `EeveeSettingsView` 顶部那段
        .listStyle(InsetGroupedListStyle())
        .animation(.default, value: viewModel.animationValues)
    }
    
    @ViewBuilder private func lyricsPrefetchSection() -> some View {
        Section(
            header: Text("lyrics_prefetch".localized),
            footer: Text("lyrics_prefetch_footer".localized)
        ) {
            Toggle("lyrics_prefetch".localized, isOn: $lyricsPrefetch)
                .onChange(of: lyricsPrefetch) { value in
                    UserDefaults.lyricsPrefetchEnabled = value
                }
        }
    }

    @ViewBuilder private func wordByWordLyricsSection() -> some View {
        Section(
            footer: Text(
                "word_by_word_lyrics_description".localized
                    + "\n\n" + "lyrics_appearance_hint".localized
            )
        ) {
            Toggle(
                "word_by_word_lyrics".localized,
                isOn: $viewModel.wordByWordLyrics
            )
        }
    }

    /// 「伪逐字填充」：只有行级时间轴的来源，按估算演唱时长把整行逐字填亮。
    ///
    /// 这是**估算**，所以默认关；`timingKind` 不变（仍算行级同步），间奏判定不会被
    /// 带偏。PetitLyrics 里被可信度闸门退回来的那一类整首也会落到这里
    /// （见 `PetitLyricsRepository.wordTimingCoverage`）。
    @ViewBuilder private func pseudoWordByWordLyricsSection() -> some View {
        Section(
            footer: Text("pseudo_word_by_word_lyrics_description".localized)
        ) {
            Toggle(
                "pseudo_word_by_word_lyrics".localized,
                isOn: $viewModel.pseudoWordByWordLyrics
            )
        }
    }

    @ViewBuilder private func disableLyricsSection() -> some View {
        Section(
            footer: Text("disable_lyrics_feature_description".localized)
        ) {
            Toggle(
                "disable_lyrics_feature".localized,
                isOn: $viewModel.disableLyricsFeature
            )
        }
    }
    
    @ViewBuilder private func geniusFallbackSection() -> some View {
        Section {
            Toggle(
                "genius_fallback".localized,
                isOn: $viewModel.lyricsOptions.geniusFallback
            )
            
        } footer: {
            Text("genius_fallback_description"
                .localizeWithFormat(viewModel.lyricsSource.description))
        }
    }
    
    /// 「更激进的删除歌词标注术语」：整行被 `[]` 包住就删，不再只认白名单里的章节名。
    ///
    /// 只对 Genius 生效（QQ / 酷狗 / 网易的 `[]` 里是时间轴与转写标记，一刀切会删真歌词），
    /// 代价是可能误删 `[I love you]` 这种整行带括号的真歌词，所以默认关。
    @ViewBuilder private func aggressiveMarkerRemovalSection() -> some View {
        Section(
            footer: Text("aggressive_marker_removal_description".localized)
        ) {
            Toggle(
                "aggressive_marker_removal".localized,
                isOn: $viewModel.aggressiveMarkerRemoval
            )
        }
    }
    
    /// 「AMLL 优先」：勾选后先向 AMLL 要逐词歌词，没正常返回再回退到
    /// 在来源选择器里设置的那个源。选项依赖逐词歌词，未开启时整体禁用。
    ///
    /// （曾整段删除、连带两个 l10n 键，已恢复）。
    @ViewBuilder private func amllPreferredSection() -> some View {
        Section {
            Toggle(
                "amll_preferred".localized,
                isOn: $viewModel.amllPreferred
            )
            .disabled(!viewModel.wordByWordLyrics)
        } footer: {
            Text("amll_preferred_description".localized)
        }
    }
    
    /// 「AMLL 模糊搜索」：精确（spotifyId）查不到时，按歌名再搜一次。
    ///
    /// 代价是每首精确查不到的曲目多一次请求；逐词质量闸门不受影响。
    /// **逐行释义**：歌词页长按有标注的行，弹出 Genius 的那条注解。
    @ViewBuilder private func lyricsMeaningsSection() -> some View {
        Section(footer: Text("lyrics_meanings_footer".localized)) {
            Toggle("lyrics_meanings_toggle".localized, isOn: $viewModel.lyricsMeanings)
        }
    }

    @ViewBuilder private func amllFuzzySearchSection() -> some View {
        Section(
            footer: Text("amll_fuzzy_search_description".localized)
        ) {
            Toggle(
                "amll_fuzzy_search".localized,
                isOn: $viewModel.amllFuzzySearch
            )
        }
    }
    
    @ViewBuilder private func romanizationSection() -> some View {
        // 三颗开关的标题本身就是"中文 / 日语 / 韩语罗马化"，不需要再加一句"分别设置每种语言"。
        Section {
            Toggle("chinese_romanization".localized, isOn: $viewModel.chineseRomanization)
            Toggle("japanese_romanization".localized, isOn: $viewModel.japaneseRomanization)
            Toggle("korean_romanization".localized, isOn: $viewModel.koreanRomanization)
        }
    }

    /// **歌词系统翻译**（Apple `Translation` 框架，纯本地）。
    ///
    /// 只对"源自己没给译文"的歌词生效，翻完在每行原文下面多一行译文。
    /// 要求：**iOS 26+**（`TranslationSession` 的公开初始化器从 26.0 才有，不是 18），
    /// 且设置 → App → 翻译 → 语言里下好两种语言。
    @ViewBuilder private func lyricsAutoTranslateSection() -> some View {
        Section {
            Toggle(
                "lyrics_auto_translate".localized,
                isOn: $viewModel.lyricsAutoTranslate
            )
            // ⚠️ iOS 26 以下这颗开关**什么都不做**（`TranslationSession` 没有公开构造入口）。
            // 置灰而不是藏起来：footer 已经写明版本要求，藏起来只会让人以为功能被删了。
            .disabled(!OnDeviceLyricsTranslation.isAvailable)
        } footer: {
            Text("lyrics_auto_translate_description".localized)
        }
    }

    // 已移除两个 Section：`injectLyricsCardElementSection` / `lyricsEntryPointFlagSection`
    // —— 这两颗排查/验证型开关先在「调试」页，随后写死为开（见 `NgzhwmSettingsViewModel`
    // 与 `DynamicPremium+ModifyingFunctions`），开关、key 与 l10n 一起摘掉了。
    // 同批**删除**的 `syntheticLineTimingSection`（「补全歌词时间轴」）是另一回事：
    // 验证完毕、功能整体删掉，key 与 l10n 也一起删了，不再有任何入口。
    //
    // 已移除一个 Section：`hideOfficialLyricsSection` ——
    // 它的开关价值只在"验证修复有没有用"那一步，验证完就写死启用了。
    // 那个 l10n 键也一并删除（见 en/zh-CN 的 Localizable.strings）。

    // 已删除一个 Section：`neteaseRomajiLocalSection`（「修改 NetEase 日语罗马字的展示方式」）。
    // 删它的理由与「补全歌词时间轴」那批不同：那个是"验证完就写死"，
    // 这个是**它的默认值本来就是对的** —— 官方 `romalrc` 是人工整理的行级罗马字，
    // 比本地 CFS 管线准；开关唯一的作用是把好的换成差的。键与 l10n 一起摘掉。

    /// 「隐藏歌词译文」——**对所有源生效**，不是网易云专属。
    ///
    /// 判据落在两个自绘层里（`AppleMusicLyricsOverlayView.showsTranslationNow` /
    /// `LyricsWordByWordOverlayView`），它们都不看来源。
    /// 交给 Spotify 原生页的那一份不受影响：只有逐行歌词才会把译文递出去，
    /// 那边由它自己的翻译按钮管。
    @ViewBuilder private func lyricsHideTranslationSection() -> some View {
        Section(
            footer: Text("lyrics_hide_translation_description".localized)
        ) {
            Toggle(
                "lyrics_hide_translation".localized,
                isOn: $viewModel.hideLyricsTranslation
            )
        }
    }

    @ViewBuilder private func musixmatchLanguageSection() -> some View {
        Section {
            HStack {
                Text("musixmatch_language".localized)
                
                Spacer()
                
                TextField("en", text: $viewModel.lyricsOptions.musixmatchLanguage)
                    .frame(maxWidth: 20)
                    .foregroundColor(.gray)
            }
            .icon(
                "exclamationmark.triangle.fill",
                color: .yellow,
                when: $viewModel.showMusixmatchInvalidLanguageWarning
            )
        } footer: {
            Text("musixmatch_language_description".localized)
        }
    }

}
