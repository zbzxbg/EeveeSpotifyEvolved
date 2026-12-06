import SwiftUI
import UIKit

/// 「标签栏与迷你条」——底部标签栏那条玻璃 + 迷你播放条那条玻璃。
///
/// 拆页背景见 `NowPlayingSettingsView` 的文件头（设置页面有点乱了，
/// 方案 B：把「扩展」那个 627 行的杂物袋按页面拆成四页）。
///
/// 三节：
/// · `tab_bar_glass_section` —— 藏文字 / 藏「创建」/ 改用系统玻璃；
/// · `mini_bar_glass_section` —— 迷你条玻璃（与上面那条同高同材质）；
/// · `theme_section` —— 整页换色（纯黑 + 强调色）。原来在「定制」页，
///   那一页拆掉之后归到这里：本页管的就是"界面外壳"（两条栏与整页配色）。
///
/// ── 「迷你播放条那一族」五颗开关的分布（更新）
///
/// 这一族管的是同一条迷你播放条（以及它和播放器共用的那几颗控件），到今天仍**分散在两页**：
/// · `hide_mini_player_bar` —— **听歌页**「清爽」那一节（藏整条）；
/// · `hide_connect_button` —— **同一节**（藏设备/输出切换按钮 —— 它**迷你条与播放器共用**，
/// 所以是"所有传输条上都不显示"）；从「首页与音乐库」搬来；
/// · `hide_add_to_button` —— 同一节（藏加号，与设备按钮同级）；同一天一起搬来；
/// · `mini_bar_glass` —— **本页**第二节（那条胶囊换玻璃）；
/// · `mini_bar_round_artwork` —— **本页**第二节（左边封面改圆形，**独立于**玻璃那颗）。
///
/// 那轮登记族属时以"跨页搬 Toggle 会改掉用户找开关的路径"为由**不搬**；
/// 点名（"前三个有关于外观的设置"）之后只搬了**确实错位**的那两颗：
/// 设备按钮/加号管的是传输条上的两颗按钮，与"首页与音乐库"无关，而它们和
/// `hide_mini_player_bar` / `hide_singalong_line` / `hide_npv_pills` 走的是**同一套**
/// `DeclutterChrome.reconcileNow`、共用同一套 `DeclutterChrome` 判据
/// ⇒ 搬到那一节之后，"一类开关一处说明"成立（footer 已于删除）。
/// 剩下两页的分布（藏整条在听歌页、玻璃与圆封面在本页）**保持不动**：它们改的是
/// 迷你条的**材质与形状**，与"藏 chrome"不是一回事，搬过去反而会让本页只剩两行。
struct TabBarAndMiniBarSettingsView: View {

    @State private var shadow = Shadow()

    // 主题（AMOLED 纯黑 + 强调色）。两颗都是**启动时读一次**，
    // 所以下面配了 `RestartSection`（改完出现「立即重启」）。
    @State private var amoledTheme = UserDefaults.amoledTheme
    @State private var accentRGB = UserDefaults.accentColorRGB

    private struct Shadow {
        var tabBarHideLabels = UserDefaults.tabBarHideLabels
        var tabBarHideCreate = UserDefaults.tabBarHideCreate
        var tabBarSystemGlass = UserDefaults.tabBarSystemGlass
        var tabBarMinimizeOnScroll = UserDefaults.tabBarMinimizeOnScroll
        var miniBarGlass = UserDefaults.miniBarGlass
        var miniBarRoundArtwork = UserDefaults.miniBarRoundArtwork
    }

    var body: some View {
        List {
            // 底部标签栏：内容与玻璃都由「标签栏改用系统玻璃」那条路负责（见 TabBarSystemGlass）。
            //
            // ⛔「标签用液态玻璃」那颗开关（把整条栏铺一条自绘胶囊）已删除：它整盘被系统玻璃
            // 那条路取代（iOS 26 自己画的玻璃有折射/镜片/明暗自适应，我们自绘的只是
            // UIVisualEffectView）。自绘那套代码同时从 `TabBarGlass.x.swift` 删掉；那个文件现在
            // 只剩**共用的几何判据 + 标签内容的取舍**（藏文字 / 藏「创建」）。
            //
            // 本节原来的 footer 是「关于标签栏的一些设置。」—— 同义反复（标题就叫「标签栏」），
            // 同一批清掉的还有「关于迷你播放条的一些设置。」「效果可能不明显。」×3、
            // 「功能测试中。」「这些功能未测试。」。键已从全部 27 个语系的词典里删掉
            // （`Tools/l10n_lint.py` 现在只报 0 unused）。
            Section(header: Text("tab_bar_glass_section".localized)) {
                // 那条栏是**没有文字**的。
                // 来自 spoti.pw 的「Hide labels」（来源、许可与改动见「开源许可」页）。
                Toggle(
                    "tab_bar_hide_labels".localized,
                    isOn: settingsShadowBinding($shadow.tabBarHideLabels) { value in
                        // 与原「扩展」页逐字一致：只落盘（栏的下一次布局会读到它）。
                        // 不要在这里顺手加 `refreshCreateTabVisibility` —— 那是行为改动，
                        // 这次拆页只搬位置、不改行为。
                        UserDefaults.tabBarHideLabels = value
                    }
                )

                // 「有个按键在音乐库的右边，叫创建歌单。能不能不要这个功能了。
                // 即液态玻璃只显示主页，搜索，音乐库三个按键」——**默认关**：创建那颗留着，
                // 想藏的时候自己打开（打开后下面的做法才生效）。
                // 做法：**保住「创建」在 stack 里的槽位、只把内容藏起来**（`alpha = 0` + 点不到）
                // ⇒ 那一块收不到点击（入口真没了），而玻璃/迷你条的**宽度不变**
                // （用户第二条要求："关掉创建之后玻璃宽度不变"；`isHidden` 那种写法会让
                // 另外三颗平分整条栏，玻璃从 360 缩到 274）。
                // 关掉即恢复（原来的 `alpha` 与交互开关精确写回）。
                Toggle(
                    "tab_bar_hide_create".localized,
                    isOn: settingsShadowBinding($shadow.tabBarHideCreate) { value in
                        UserDefaults.tabBarHideCreate = value
                        // 栏的布局回合不常有 ⇒ 改完当场落地（下一次布局还会再走一遍）。
                        TabBarGlassPlate.refreshCreateTabVisibility()
                    }
                )

                // ⛔ 这里不该有「拖动胶囊切换标签」这颗开关：那个交互是**原生 iOS 26 标签栏
                // 自带的**（手指贴上玻璃就能横向滑，镜片立刻跟手、松手选中手指下那一颗 ——
                // 见 `TabBarSystemGlass.x.swift` 第五片的两处外部来源）。我们自己装 pan 是重复实现、
                // 还会把触摸从系统手里抢走。
                //
                // 改用**系统 `UITabBar`**：Spotify 的栏内容藏掉，上面叠一条系统栏 ⇒ iOS 26 自己画
                // 真·液态玻璃（选中气泡会滑、折射、明暗自适应）。
                // ⚠️ 它是**唯一**一条玻璃的路：自绘那盘（"标签用液态玻璃"）已删除，"互斥"这件事
                // 自然不存在了；按住那条栏横滑跟手是 iOS 26 系统栏自带的，不用我们装手势。
                Toggle(
                    "tab_bar_system_glass".localized,
                    isOn: settingsShadowBinding($shadow.tabBarSystemGlass) { value in
                        // 只写"下一份值"：本会话要不要装玻璃由启动快照决定（见 `GlassLayout`），
                        // 落地交给页底的「立即重启」。中途插/拆要动 Spotify 的视图树，不做。
                        UserDefaults.tabBarSystemGlass = value
                    }
                )
                .disabled(!GlassLayout.isEligible)

                // The minimized state needs the system bar (it is that bar's capsule that
                // shrinks), so it follows the glass switch and the iPhone-only gate.
                Toggle(
                    "tab_bar_minimize_on_scroll".localized,
                    isOn: settingsShadowBinding($shadow.tabBarMinimizeOnScroll) { value in
                        UserDefaults.tabBarMinimizeOnScroll = value
                        // 当场落地：不用等下一次页面滚动。
                        TabBarMinimize.settingsDidChange()
                    }
                )
                .disabled(!GlassLayout.isEligible || !shadow.tabBarSystemGlass)

                if !GlassLayout.isEligible {
                    Text("glass_iphone_only_footer".localized)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            // 迷你播放条：点名要的。
            // 与上面那条**同高同材质**，宽度贴它自己的内容 —— 两条胶囊之间的间隙保持不动。
            //
            // 本节两颗是"迷你播放条那一族"的五分之二（完整清单见文件头）：
            // · 两颗**互不影响** —— `mini_bar_round_artwork` 关掉玻璃也照样是圆的；
            // · **两颗默认都开**（默认值在 `UserDefaults+Extension.swift` 的
            // `miniBarGlass` / `miniBarRoundArtwork`，都是 `nil ⇒ true`）；
            // 想"回到 Spotify 原样"得各自关一次（或走下面那颗「重置本页」）。
            // 本节 footer 原为「关于迷你播放条的一些设置。」（同义反复），已随同一批删掉。
            Section(header: Text("mini_bar_glass_section".localized)) {
                Toggle(
                    "mini_bar_glass".localized,
                    isOn: settingsShadowBinding($shadow.miniBarGlass) { value in
                        // 与标签栏那条同一套语义：只写下一次启动要用的值，本会话按启动快照跑。
                        UserDefaults.miniBarGlass = value
                    }
                )

                // （底下迷你播放器的歌曲是圆形的，不是方形的。
                // 我记得上游有这个东西）：**上游确实有** —— `LiquidGlassOptions.roundArtwork`
                // （设置行 `npb_round_artwork`，图标 `circle.fill`），实现就一行：
                // `options.roundArtwork ? artwork.bounds.width / 2 : 12`（`GlassNowPlayingBar.x.swift:97`）。
                // 这里的做法、认图的结构判据与"原值写回"见 `Player/MiniBarArtwork.swift`。
                // 它**独立于上面那条玻璃开关**（关掉玻璃也照样是圆的）。
                Toggle(
                    "mini_bar_round_artwork".localized,
                    isOn: settingsShadowBinding($shadow.miniBarRoundArtwork) { value in
                        UserDefaults.miniBarRoundArtwork = value
                        // 当场落地：关掉要把圆角**原样写回**，不用等迷你条下一次布局。
                        MiniBarGlassPlate.reconcileNow()
                    }
                )
            }

            // ── 主题：整页换色（Spotify 的 #121212 → 纯黑、品牌绿 → 你选的强调色）。
            // 机制在 `Sources/EeveeSpotifyC/ColorSwap.m`（颜色出生点换），说明见 `Theme`。
            // footer 用既有的 `restart_is_required_description`：留下"要重启"这条真信息，
            // 不写"功能未测试"那种过程记录（真正验过之后它只会变成假话）。
            Section(
                header: Text("theme_section".localized),
                footer: Text("restart_is_required_description".localized)
            ) {
                Toggle(
                    "amoled".localized,
                    isOn: Binding<Bool>(
                        get: { amoledTheme },
                        set: { amoledTheme = $0 }
                    )
                )
                .onChange(of: amoledTheme) { value in
                    UserDefaults.amoledTheme = value
                }

                HStack {
                    ColorPicker(
                        "accent_color".localized,
                        selection: Binding<Color>(
                            get: { Color(Theme.color(Theme.accentOrGreen(accentRGB))) },
                            set: { accentRGB = Theme.rgb(of: UIColor($0)) }
                        ),
                        supportsOpacity: false
                    )

                    // 设过强调色才显示还原键（`-1` = 不换色）。
                    if accentRGB >= 0 {
                        Button {
                            accentRGB = -1
                        } label: {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .onChange(of: accentRGB) { value in
                    UserDefaults.accentColorRGB = value
                }
            }

            // 两颗主题只在启动时读；两条玻璃同理（本会话按启动快照跑）⇒ 值变了就提示重启。
            RestartSection(
                visible: amoledTheme != Theme.launchAmoled
                    || accentRGB != Theme.launchAccent
                    || GlassLayout.needsRestart
            )

            SettingsResetSection(
                keys: Self.ownedKeys,
                afterReset: {
                    shadow = Shadow()

                    // 先跑内容取舍（藏/放「创建」），再让迷你条按当前设置重铺一次。
                    // 两条玻璃本身**不在这里装/拆**：它们只由启动快照决定，
                    // 重置把值改回默认之后，页底的「立即重启」负责落地。
                    TabBarGlassPlate.refreshCreateTabVisibility()
                    MiniBarGlassPlate.reconcileNow()
                }
            )
        }
        .listStyle(InsetGroupedListStyle())
        .onAppear { shadow = Shadow() }
    }

    /// 本页「重置本页」的作用范围。
    ///
    /// ⚠️ 主题那两颗（`amoledTheme` / `accentColorRGB`）刻意**不在这里**：它们从已经拆掉的
    /// 「定制」页搬来，那一页从来没有「重置本页」，一直只有全局重置会清这两颗 ——
    /// 放进来会改变这一页重置的作用面（用户已经设好的值不该被多清一次）。
    private static let ownedKeys = [
        "tabBarSystemGlass",
        "tabBarHideLabels",
        "tabBarHideCreate",
        "miniBarGlass",
        "miniBarRoundArtwork",
    ]
}
