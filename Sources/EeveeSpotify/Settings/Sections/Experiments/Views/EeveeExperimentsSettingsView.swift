import SwiftUI
import UIKit

/// 「实验」页：只放**尚未真机定性**的功能（默认关，用户主动开）。
///
/// 准入三条：
/// ① 还没在真机上验证过效果；
/// ② 依赖会变的外部契约（服务端 flag / 私有类 / 第三方 App）；
/// ③ 改完要重启或清缓存才生效。
/// 三条里占一条才进来。**行为早已定性、只是"依赖外部"的开关不属于这里** ——
/// 「分享到 LiveContainer」因此搬到「杂项设定」（见 `EeveeMiscellaneousSettingsView`）。
///
/// 一批歌词类的开关也**毕业**到「歌词」页（`EeveeLyricsSettingsView`）：
/// 伪逐字填充、AMLL 模糊搜索、更激进的删除标注术语，以及已用样本定性的
/// 「PetitLyrics 回退逐行」——最后这条现在**无条件生效**，不再有开关。
/// 它们的问题不在于"依赖外部"，只是作用面在歌词本身，放在这一页等于让人去实验区找日常设置。
///
/// 这一页现在只剩四件：卡拉OK人声分离、Instagram 分享位、SpicyLyrics 交叉验证、
/// Apple Music 官方 TTML，四件都默认关、且都占准入的 ① 与 ②。
struct EeveeExperimentsSettingsView: View {
    @State var experimentsOptions = UserDefaults.experimentsOptions

    /// 卡拉OK模型的下载状态。与调试页共用一个单例：在哪一页下载，另一页都看得到，
    /// 切走再回来也不会丢进度（理由见 `KaraokeProbeModel` 的文件头）。
    @StateObject private var karaoke = KaraokeProbeModel.shared

    /// 「启用Apple Music官方TTML歌词」那一栏的令牌输入框（见 `appleMusicTokenField`）。
    ///
    /// 用 `@State` 而不是直接绑 `UserDefaults.appleMusicMediaUserToken`：那个 getter 带
    /// `trimmingCharacters`，绑定到 `TextField` 会**一边输入一边 trim**，光标位置跟着乱跳
    /// （粘贴含前后空格时尤其明显）。这里让输入框只认本地副本，落盘与"清 storefront 缓存"
    /// 都在 `onChange` 里做。
    @State private var appleMusicMediaUserToken = UserDefaults.appleMusicMediaUserToken

    var body: some View {
        List {
            // （在**实验**这个模块的『显示 ins 分享目标』上面，写一行字：
            // 请注意，以下这些功能要么未经测试，要么有阻碍正常使用的 Bug……
            // 请谨慎开启此页面里面的任何功能）：
            // 这一页按文件头那三条准入收进来，本来就该先示警 —— 放在**第一格之前的独立 section**，
            // 用 footnote + 次要色（不抢标题，但一定看得见；inset-grouped 下自成一张卡片）。
            Section {
                Text("experiments_page_warning".localized)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 卡拉OK人声分离：本地跑 Core ML 分离模型，听歌页收藏键上方多一颗键
            // （单击开合、长按调人声量）。默认关，理由见
            // `ExperimentsOptions.karaokeVocalRemoval`。
            //
            // 打开后才展开模型管理：光给一个开关、模型只能去调试页下，等于这个功能
            // 对普通用户不存在；反过来，装好模型就自动出现也不对 —— 老机型上它只是
            // "原声照旧、一直准备中"，所以要先在这里表态（`KaraokeEngine.canActivate`）。
            Section(footer: Text(karaokeFooter)) {
                Toggle(
                    "karaoke_vocal_removal".localized,
                    isOn: $experimentsOptions.karaokeVocalRemoval
                )

                if experimentsOptions.karaokeVocalRemoval {
                    karaokeModelRows()
                }
            }

            // （「分享到 LiveContainer」搬到「杂项设定」。理由见文件头的准入三条：
            // 它的行为早就定死了 —— 链接打不开就转给 LC、失败就把 URL 复制到剪贴板；
            // 真正"没定性"的是 LC 那一侧的私有深链，不是这个开关。）
            //
            // 这个实验删过一次 —— 它当时挂的
            // `SPTSharingSDK` / `SPTShare_FoundationImplProperties` 只在 Spotify 9.1.0 上存在。
            // 这次按 **9.1.88** 的真实形态重做，两条腿一起上：
            // · 强制三条服务端 flag（`ExperimentFlagReplacements`，与「Flag 覆盖」同一条管线）；
            // · hook `Share_FoundationSwiftImpl…Properties` 的 init
            // （`Experiments/Instagram/ShowInstagramDestination.x.swift`，dump:26180）。
            // footer 的写法照上游：`%@` = 那句通用的"改完要重启"。
            Section(
                footer: Text("show_instagram_destination_description"
                    .localizeWithFormat("restart_is_required_description".localized))
            ) {
                Toggle(
                    "show_instagram_destination".localized,
                    isOn: $experimentsOptions.showInstagramDestination
                )
            }

            // SpicyLyrics 交叉验证（**默认关**）。
            // 补的是"上游把词和谐成星号"，判据在 `LyricsCensorFill`，
            // 接线在 `LyricsUncensorFill`（挂在 `SpicyLyricsRepository.parseLyricsData` 之后）。
            // 只有真的出现 `***` 时才发请求；一个源补完即停。
            Section(footer: Text("spicy_cross_validation_description".localized)) {
                Toggle(
                    "spicy_cross_validation".localized,
                    isOn: $experimentsOptions.spicyLyricsCrossValidation
                )
            }

            // Apple Music **官方** TTML（不是 AMLL 那份社区库）。
            // 这是本页唯一一个「**总覆盖**」型开关 —— 打开后忽略当前所有有关于歌词的设置
            // （来源选择 / AMLL 优先 / Genius 回退 / 多级回退），失败也不兜底。
            // 实现见 `AppleMusicOfficialTtmlLyricsRepository` 与
            // `CustomLyrics.loadCustomLyricsForCurrentTrack` 顶部那一段。
            //
            // ⚠️ 它**必须**配一个 `media-user-token`：苹果没有公开的歌词 API，
            // 搜索只要网页令牌（我们自动抓），但取词要用户自己的 Apple Music 登录态。
            // 所以开关打开时才展开输入框 —— 没开的时候不占版面。
            Section(footer: Text(appleMusicOfficialTtmlFooter)) {
                Toggle(
                    "apple_music_official_ttml".localized,
                    isOn: $experimentsOptions.appleMusicOfficialTtml
                )

                if experimentsOptions.appleMusicOfficialTtml {
                    appleMusicTokenField()
                }
            }
        }
        .onChange(of: experimentsOptions) { options in
            // ⚠️ 先抓旧值再写盘 —— 写完再比 `karaokeVocalRemoval` 就永远相等了。
            let previous = UserDefaults.experimentsOptions
            UserDefaults.experimentsOptions = options

            // （照上游 `EeveeSpotifyReincarnated` 的做法）：打开这一刻就把
            // Spotify 的 **PersistentCache + remote-config** 清掉 ⇒ 它会重新拉/重算配置，
            // 不必让用户手动重启。清不掉也只是"这次要重启"，不影响正确性
            // （`OfflineHelper.resetData` 里全是 `try?`）。
            if options.showInstagramDestination {
                OfflineHelper.resetData()
            }

            // 关掉卡拉OK开关的同一拍就把链路停掉：键本身会被下一帧 `place` 收走，
            // 但引擎还开着的话音频会继续走分离链路 —— 关一个开关却要等下一首歌才生效，
            // 用户只会当成没关掉。
            if previous.karaokeVocalRemoval, !options.karaokeVocalRemoval {
                onMainThreadSync {
                    if KaraokeEngine.isEnabled {
                        KaraokeEngine.setEnabled(false)
                    }
                    NowPlayingKaraokeButton.remove()
                }
            }
        }

                // inset-grouped（胶囊卡片）—— 为什么、怎么做的见 `EeveeSettingsView` 顶部那段
        .listStyle(InsetGroupedListStyle())
        .animation(.default, value: experimentsOptions)
        // 令牌落盘 + 缓存失效（见上面 `appleMusicMediaUserToken` 的说明）。
        .onChange(of: appleMusicMediaUserToken) { token in
            // ⚠️ 先把旧值抓出来再写盘 —— 写完再比就永远相等了。
            let previous = UserDefaults.appleMusicMediaUserToken
            UserDefaults.appleMusicMediaUserToken = token

            // 令牌变了 ⇒ 账号可能也变了（storefront / 默认语言都会变）：
            // 把 `accountContext` 那份缓存清掉，下一首重新问一次 `/v1/me/storefront`。
            if token != previous {
                writeDebugLog("[AMTTML] media-user-token changed — storefront cache dropped")
                AppleMusicOfficialTtmlLyricsRepository.invalidateAccountCache()
            }
        }
    }

    /// 开关下方那段说明：开关关闭时只讲"这是什么"，打开后再追加"怎么拿令牌"。
    ///
    /// ⚠️ 别用"按 doc 注释前缀切区间"的脚本改这一带：它认错过起点，
    /// 把本属性连带删掉过，CI 报 `cannot find 'appleMusicOfficialTtmlFooter' in scope`。
    /// 以后删别的 section 时别再按前缀切区间。
    private var appleMusicOfficialTtmlFooter: String {
        var text = "apple_music_official_ttml_description".localized

        if experimentsOptions.appleMusicOfficialTtml {
            text.append("\n\n")
            text.append("apple_music_official_ttml_token_hint".localized)
        }

        return text
    }

    /// `media-user-token` 输入框（开关打开时才出现）。
    ///
    /// ⚠️ 它是**账号级凭据**：不内置、不外传，只存在本机的 UserDefaults 里
    /// （见 `AppleMusicTtml+UserDefaults.swift` 开头那段"为什么必须用户自己粘"）。
    @ViewBuilder private func appleMusicTokenField() -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("apple_music_official_ttml_token".localized)

            TextField(
                "apple_music_official_ttml_token_placeholder".localized,
                text: $appleMusicMediaUserToken
            )
            .foregroundColor(.gray)
            .autocapitalization(.none)
            .disableAutocorrection(true)
            .lineLimit(1)

            if !UserDefaults.hasAppleMusicMediaUserToken {
                Label(
                    "apple_music_official_ttml_token_missing_inline".localized,
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 卡拉OK那一节的 footer：先讲清机型 / 版本要求与风险，开关打开后再补"怎么用"。
    ///
    /// 两段分开是因为打开开关前那段（哪里能开、老机型会怎样）**必须**先看到 ——
    /// 它决定用户要不要往下走；而"模型在哪、那颗键在哪"只有真要用了才有意义。
    private var karaokeFooter: String {
        var text = "karaoke_vocal_removal_description".localized

        if experimentsOptions.karaokeVocalRemoval {
            text.append("\n\n")
            text.append("karaoke_vocal_removal_usage".localized)
        }

        return text
    }

    /// 两种模型各一行：名字 + 装没装 + 下载 / 删除。
    ///
    /// 状态全部读 `KaraokeProbeModel`（`@Published`），不在这里当场问磁盘 ——
    /// 删完模型那一行不重算的话，看起来就像删除键没生效。
    @ViewBuilder private func karaokeModelRows() -> some View {
        ForEach(KaraokeModelStore.Kind.allCases, id: \.rawValue) { kind in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: kind.displayName)
                    Text(verbatim: karaoke.installed[kind] == true
                        ? "karaoke_model_downloaded".localized
                        : "karaoke_model_missing".localized)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                // 两颗键按状态**只出现一颗**：并排放的时候它们只差一个字，
                // 想删模型却点中"下载"会把整份重下一遍。
                if karaoke.installed[kind] == true {
                    Button("karaoke_remove".localized, role: .destructive) {
                        karaoke.remove(kind)
                    }
                    .disabled(karaoke.activity.isBusy)
                } else {
                    Button("karaoke_download".localized) {
                        karaoke.startDownload(kind)
                    }
                    .disabled(karaoke.activity.isBusy)
                }
            }
        }

        // 跑动期间给出口：209 MB 的模型在慢网络上要很久，没有取消等于逼用户杀 App。
        if karaoke.activity.isBusy {
            Button("karaoke_cancel".localized, role: .destructive) {
                karaoke.cancel()
            }

            if let fraction = karaoke.fraction {
                ProgressView(value: fraction) {
                    Text(verbatim: karaoke.status)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } currentValueLabel: {
                    Text(verbatim: "\(Int((fraction * 100).rounded()))%")
                        .font(.caption)
                        .monospacedDigit()
                }
            } else {
                // `fraction` 为 nil 时画不定态：这一段真的测不出比例，
                // 画一条假的确定进度只会骗人。
                ProgressView {
                    Text(verbatim: karaoke.status)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }

        // 失败原因只留一行（见 `KaraokeProbeModel.failureLine`）。
        if let failure = karaoke.failureLine {
            Text(verbatim: failure)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
