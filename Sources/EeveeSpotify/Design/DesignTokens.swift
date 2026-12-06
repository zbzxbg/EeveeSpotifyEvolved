import UIKit

/// 重设计层的共用数值：颜色、圆角、控件尺寸、动效时长、取色底参数。
///
/// ## 为什么单独一层
///
/// 这些数原来散在各页的 metrics enum 里：同一个概念（圆角 8、圆形控件 44、交叉淡入 0.35）
/// 每页各写一份，改一个全局决定要翻十几个文件，而且读代码时判断不了两个不同的值是
/// "有意分档"还是"抄串了"。这一层给出唯一出处：
///
/// · 页面只引用 token，不再写裸数字；
/// · 确实要分两档的（专辑页与听歌页的取色底起点）在这里是两个**具名**常量，不是两个
///   同名的裸值；
/// · 只属于某一页的光学微调（封面化开比例、标题缩进、行间避让）留在那一页的 metrics，
///   不进这里。
///
/// 值与迁移前逐字相同：这一层先只建立出处，不改观感。哪些值应当合并、哪些应当保留两档，
/// 记在 `docs/appearance-tokens.md` 的待定表里；动它们要真机比对。
///
/// 纪律：只放**跨页共用**的值。单页参数、Spotify 版面的观测值（行高 49、cell 标识符）
/// 不进来 —— 前者留在页面的 metrics，后者标成观测常量。
enum AMRadius {

    /// Home 小方框的封面圆角。
    static let tile: CGFloat = 4

    /// 列表行缩略图的圆角。
    static let thumb: CGFloat = 6

    /// 专辑 / 歌单 / 队列封面的圆角。
    static let cover: CGFloat = 8

    /// 全尺寸播放页封面的圆角（pw 的 `SGRRadiusArtwork`）。
    static let artwork: CGFloat = 12
}

enum AMControl {

    /// 圆形控件的直径：页头的 `⋯`、歌词页的开关、队列的按钮。
    static let side: CGFloat = 44

    /// 最小点击区。与 `side` 同值（Apple HIG 的 44pt），但语义是"手指要够得着"，
    /// 不是"画出来多大" —— 两者将来可以各自变化。
    static let hitTarget: CGFloat = 44

    /// 列表 / 菜单的行高：速度面板、歌词偏移行、队列的按钮行。
    static let rowHeight: CGFloat = 56
}

enum AMGlass {

    /// 迷你条玻璃胶囊的高度。
    static let capsuleHeight: CGFloat = 60

    /// 标签栏收起时那颗圆钮的边长。
    ///
    /// 收起态是**一颗圆**而不是一条压矮的胶囊：用户唯一能按的就是它，所以取页面圆形控件
    /// 同一个尺寸（`AMControl.side`）—— 再小就点不准了。
    static let collapsedPillSide: CGFloat = AMControl.side

    /// 认"栏自己那块玻璃"时的宽度下限（相对栏宽）：展开态那条至少占栏宽的四成。
    static let platterWidthFloor: CGFloat = 0.4

    /// 收起态那条玻璃的宽度下限（相对圆钮边长）：它本来就只有一颗圆钮那么宽。
    static let collapsedPlatterWidthFloor: CGFloat = 0.5

    /// 收起态那颗圆钮被点开之后，多久内的"选中"算同一次触摸。
    ///
    /// 一次点击会同时落到我们装的手势与系统栏的 delegate 上，两条路前后差不到一帧；
    /// 后到的那条必须丢掉，否则"当前标签"会被再点一次（Spotify 那边就是原地重进）。
    static let pillTapSettle: TimeInterval = 0.5

    /// 收起态判"点在圆钮上"时四周放宽多少（手指没那么准）。
    static let pillTapSlop: CGFloat = 8

    /// 量内边距时，"UIKit 画出来的那块玻璃"要多接近目标宽才算**长成了目标形状**。
    ///
    /// 切换收起/展开的那几拍里 UIKit 还在画旧形状：一整条 360 的内边距套到一颗 44 的
    /// 圆钮上，宿主就会被撑成旧尺寸。宁可这一拍不量，下一拍再来。
    static let platterMatchTolerance: CGFloat = 0.85

    /// 上面那条判据的下限（相对目标宽）：比"目标 ÷ 容差"再窄一点就算没长成。
    static let platterMinMatch: CGFloat = 0.5

    /// 玻璃描边的宽度与不透明度（浅色玻璃的"边缘高光"）。
    static let edgeWidth: CGFloat = 0.75
    static let edgeAlpha: CGFloat = 0.22

    /// 玻璃胶囊里内容两侧的留白（标签栏与迷你条共用）。
    static let sideInset: CGFloat = 8
}

enum AMMotion {

    /// 换歌时封面与取色底的交叉淡入。
    static let crossfade: TimeInterval = 0.35

    /// 歌词页收起 / 展开的位移。
    static let move: TimeInterval = 0.45

    /// 听歌页控件行的四档显隐。
    static let layout: TimeInterval = 0.38
    static let dismiss: TimeInterval = 0.28
    static let fadeIn: TimeInterval = 0.24
    static let fadeOut: TimeInterval = 0.18

    /// 取色底换色的淡入。
    static let backdrop: TimeInterval = 0.8

    /// 歌词跟随自动滚动的 spring 阻尼。
    static let damping: CGFloat = 0.85
}

enum AMField {

    /// 取色底开始转黑的起点，占窗口高度的比例。
    ///
    /// 两档是两种页面：实体页（专辑 / 歌单 / 艺人）从 55% 起，听歌页从 50% 起。
    /// 是否应当合并成一档见 `docs/appearance-tokens.md`。
    static let blackFromPage: CGFloat = 0.55
    static let blackFromPlayer: CGFloat = 0.50

    /// 取色底到底时是纯黑。
    static let blackTo: CGFloat = 1

    /// 字段色的饱和度上限：压住封面颜色的艳度，保证白字读得清。
    static let saturationCap: CGFloat = 0.55

    /// 模糊底上盖多少压暗过的主色（0 = 只看模糊图，1 = 只用纯色）。
    static let backdropTint: CGFloat = 0.45

    /// 听歌页底部那层可读性黑纱的不透明度。
    static let scrim: CGFloat = 0.92
}

enum AMInk {

    /// 图标与次要文字的白色档。
    static let bright: UIColor = UIColor(white: 1, alpha: 0.92)

    /// 进度条：已播段 / 未播段。
    static let played: UIColor = UIColor(white: 1, alpha: 0.95)
    static let rest: UIColor = UIColor(white: 1, alpha: 0.30)

    /// 列表发丝线的不透明度。
    static let hairlineAlpha: CGFloat = 0.12

    /// 禁用态的不透明度。
    static let disabledAlpha: CGFloat = 0.35
}
