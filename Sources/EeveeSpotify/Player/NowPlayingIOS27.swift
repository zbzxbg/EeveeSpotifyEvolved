// 「iOS 27 听歌页」—— 把听歌页做成 Apple Music（iOS 27）那一版的样子。
//
// 独立开关 `UserDefaults.nowPlayingIOS27`，默认关；与旧那套（`NowPlayingLyricsPlate` 的
// "歌词进播放器"）**互斥** —— 新的开着时旧的自动让位（`NowPlayingLyricsPlate.isEnabled`
// 里的 `!nowPlayingIOS27` 那道门）。
//
// 背景用 pw 的 field：字段色底（整图平均色，过饱和后压到两条上限）+ 封面的模糊延续
// （整张缩到 48pt 再模糊）+ 窗口 64% 起渐到 42% 黑的纱。封面是 `(0, 0, W, 0.58H)` 的
// 竖长裁切、从屏幕最顶上画起，下沿再用 mask 淡进模糊里 ⇒ 没有接缝。
//
// 纪律：**不移动**任何会被 Spotify 重排的行（移出去就点不到），要换位置用"藏字形 + 自绘 +
// 替身"（`NowPlayingIOS27RemoteRelayView`）；只对封面壳写 `alpha`（记原值、每拍补、收尾写回）；
// 自己的视图挂在封面所在的整页 cell 里（contentlayer 在 UI 栈下面），z-order 天然正确；
// 量位置一律用 `convert`（带 transform）；每 0.3s 蹭 `DeclutterChrome` 的节拍，不新开定时器。
//
// Canvas：Spotify 的 Canvas 播放页会把当前 contentlayer 换成 `CanvasNowPlayingCell`，
// 视频上另铺一张「歌词卡」和页顶歌名。这一页开着时把那张卡藏掉，并把 Canvas 格里那张
// 被 Spotify 按成透明的封面壳交给正常的封面流程 —— 播放页仍是静态封面，Canvas 只留在锁屏。
// 日志 tag：`[iOS27]`。
import Foundation
import UIKit
import CoreImage
import ObjectiveC.runtime

@MainActor
enum NowPlayingIOS27 {

    static let logTag = "iOS27"

    // MARK: - 几何 / 配色
    //
    // 标题行左边距。**只改横向**。
    //
    // 取 28 是为了和进度条的左边距（`ProgressBarUnitNowPlaying` 的 x=28）对齐 ——
    // AM 里曲名与进度条共用同一条左边线。再往右就得连进度条一起挪，那是原生控件。
    static let titleLeadInset: CGFloat = 28
    /// 封面自己下沿从哪一档开始淡出（占封面高度）。
    ///
    /// 0.45 ⇒ 过渡带占整张封面的一半（约 230pt），到底边完全化成底色，
    /// 才有 AM 那种"没有明确边界"的感觉。
    static let artworkFadeStart: CGFloat = 0.45
    /// 取"字段色"时裁封面下沿多少（占封面边长）。
    static let stripFraction: CGFloat = 0.30
    /// 封面**高度**占页高的比例。
    ///
    /// AM 的封面是竖长裁切、铺到屏幕约 57% 高、标题压在它下沿。0.58 在 896 高的屏上
    /// 得到 ≈520pt；用方图会让封面与标题之间空出 186pt。
    static let artworkHeightRatio: CGFloat = 0.58
    /// 封面高宽比上限：方图裁成竖图最多裁到 1.30；再大会把封面两边裁掉太多。
    static let artworkMaxAspect: CGFloat = 1.30
    /// 底部那一坨（`npv.bottomStackView`：曲名 / 进度 / 时间 / 传输行 / 工具行）整体上移多少。
    ///
    /// 上移 55 后曲名从 600 落到 545，只比封面下沿（520）低 25pt，与 AM 一致；
    /// 再往上会压到封面上。
    /// ⚠️ 只有**这一层** transform；量位置的地方必须用 `convert`（带 transform），不能用
    /// `untransformed`，否则字形/音量行会留在原位。
    static let bottomStackYOffset: CGFloat = -55
    /// 压黑渐变的**起点**（占页面高的比例）。
    ///
    /// 起点必须落在封面下沿（0.58）**之前**：否则封面下沿与这行歌名（y≈545）之间那一条
    /// 完全没有压暗，浅色封面上就是一条亮灰/亮蓝的带（"渐变遮不住封面底部"）。
    static let blackFromRatio: CGFloat = AMField.blackFromPlayer
    /// 渐变中段（页面高的比例）与它的黑度：到这里是"暗"，再往下才到黑。
    static let blackMidRatio: CGFloat = 0.78
    static let blackMidAlpha: CGFloat = 0.45
    /// 渐变**底部**的黑度。
    ///
    /// AM 那块底下几乎是黑的。只压到 0.50 时，亮封面会在下半屏留下一片发灰的中间调 ——
    /// 白字要靠"再补一层可读性黑纱"硬顶，看起来就是"灰扑扑的渐变"。
    static let blackScrimAlpha: CGFloat = AMField.scrim
    /// 字段色：饱和度封顶（pw 的 0.55）与**线性亮度**上限（pw 的 0.07，这里放宽到 0.10）。
    ///
    /// 这两条是"白字读得清"的全部保证，也是"看起来像 AM"的关键：先按**主色**取色，
    /// 再把线性亮度压到上限以下 —— 直接在 sRGB 数值上乘会偏亮，那正是发灰的来源。
    static let fieldSaturationCap: CGFloat = AMField.saturationCap
    static let fieldLuminanceCeiling: CGFloat = 0.10
    /// 模糊底上盖多少"压暗过的主色"（0 = 只看模糊图，1 = 只用纯色）。
    ///
    /// 0.45 是"还看得出是这张封面，但亮度已经被收进那一档"的位置；调大更接近 AM 的纯色感，
    /// 调小更接近"糊图"。
    static let backdropTintAlpha: CGFloat = AMField.backdropTint
    /// 换歌时封面与背景（field）的交叉淡入时长。**两边必须一样** —— 一个硬切一个渐显时，
    /// 那一下会被读成"页面跳了"。
    static let fieldCrossFadeDuration: TimeInterval = AMMotion.crossfade
    /// Spotify 那版底色**至少要有这么多饱和度**才采用。
    ///
    /// 它经常是一块被压过的浅灰（那是给他们自己那条渐变稿定的）；照单全收会把我们刚换掉的
    /// "平均色发灰"问题请回来。低于这条线就落到我们自己算的主色。
    static let spotifyColourSaturationFloor: CGFloat = 0.12
    /// 模糊底"白到白字读不清"的那条线：封面的平均亮度超过它，就在模糊底上再压一层黑。
    ///
    /// 模糊底是**整张封面**铺满整页，字段色只在它下面 —— 白封面时中间那块（曲名、
    /// 歌词、时间、控件全是白字）就是一片白。压黑的量按"超出去多少"线性给，
    /// 暗封面完全不加（观感与不压时一模一样）。
    static let readableBackdropBrightness: CGFloat = 0.38
    /// 可读性压黑的上限（白封面的极端情况）。
    ///
    /// 模糊底已经用压暗过的主色统一过（`backdropTintAlpha`），这一层只做兜底 —— 上限
    /// 比"没有主色那一版"低，否则两处叠加会把整页压成灰。
    static let maxReadabilityScrimAlpha: CGFloat = 0.45
    /// 顶部导航那三件的 id。
    ///
    /// · `now-playing-minimize-button` —— 左上那颗向下箭头（48×48，`Tertiary`）；
    /// · `now-playing-navigation-unit-title-label` —— 中间那个歌单名（30×48 的 stack）；
    /// · `Context menu` —— 右上那个 ⋯（48×48，`Tertiary`）。
    ///
    /// AM 的播放页顶部**只有一根小横条**（下拉把手）⇒ 前两件藏起来。
    static let navTitleIdentifier = "now-playing-navigation-unit-title-label"
    static let contextMenuIdentifier = "Context menu"
    /// 我们自己画的那根小横条。
    static let grabberIdentifier = "eevee-ios27-grabber"

    /// 这颗开关自己就是全部条件（旧的"歌词进播放器"在它那边让位，见文件头）。
    static var isEnabled: Bool { UserDefaults.nowPlayingIOS27 }

    // MARK: - 状态

    static weak var lastPage: UIView?

    /// 当前这一页的 Canvas 格（`nowplaying-contentlayer-cell-5xxx` / `CanvasNowPlayingCell`）。
    ///
    /// Canvas 打开时 contentlayer 的当前页不再是封面格：视频铺满整页，上面另铺一张
    /// 「歌词卡」和页顶那行歌名。这一页开着时把卡藏掉，并把格子里那张被 Spotify 按成
    /// 透明的封面壳（`Encore.ImageView`）当作普通壳 —— 播放页继续画静态封面，
    /// Canvas 只留在锁屏。
    static weak var canvasCell: UIView?
    /// "Canvas 页的卡藏掉了"只报一行。
    static var didLogCanvas = false

    /// 播客让位状态：本层为播客整层退场时置位，回到音乐时清掉。只在翻转的那一拍打日志。
    static var podcastBypass = false

    /// Spotify 那张**真正画封面**的壳（`Encore.ImageView`，366×366）。
    static weak var artworkShell: UIView?
    /// 我们自己画的那张封面 + 它的宿主（整页 cell）。
    static weak var artworkHost: UIView?
    static weak var artworkView: UIImageView?
    static weak var artworkMask: CAGradientLayer?
    /// 上一次画上去的封面图（**跨换歌 / 跨 cell 复用都留着**）。
    ///
    /// 换歌时新图还没到，用它顶着，避免露出原生封面（与 `NowPlayingLyricsPlate+Cover` 同法）。
    /// 只有 `restore` / `clearState` 会清掉它 —— 不能放进 `teardownArtwork`，那是换 cell 时调的。
    static var lastArtworkImage: UIImage?

    /// 曲目元数据里的**专辑封面**（`image_url` → `i.scdn.co` 那张），按曲目 id 认。
    ///
    /// 播放页 contentlayer 里摆的不一定是专辑封面（Canvas 帧 / 艺人图），而
    /// `firstImage(in: shell)` 只认壳里第一张够大的图 ⇒ 会连 field 一起用错。
    /// 元数据的 `image_url` 永远是这首的专辑封面 ⇒ 异步取它、**优先于壳里的图**；
    /// 壳只负责元数据图还没到的那一两拍和加载失败时兜底。
    static var metadataArtworkTrackId = ""
    static var metadataArtworkImage: UIImage?
    static var metadataArtworkLoading = false
    static var metadataArtworkAttempts = 0
    static var metadataArtworkCache: [String: UIImage] = [:]
    static var metadataArtworkOrder: [String] = []
    static let metadataArtworkCacheLimit = 8
    /// 被我们按下 `alpha` 的原生壳（记原值，收尾按原值写回）。
    static let hiddenShells = NSHashTable<UIView>.weakObjects()
    static var shellAlphas: [ObjectIdentifier: CGFloat] = [:]

    /// 被我们藏掉的顶部 chrome（歌单名 / 向下箭头）。
    static let hiddenChrome = NSHashTable<UIView>.weakObjects()
    static var chromeAlphas: [ObjectIdentifier: CGFloat] = [:]
    static weak var grabber: UIView?


    /// 背景 field（挂在封面那个整页 cell 里、我们封面下面）。
    static weak var fieldHost: UIView?
    static weak var fieldSolid: UIView?
    /// 封面的**模糊延续**（下半屏那块）：AM 的背景不是纯黑，是同一张封面的模糊拷贝再压暗。
    static weak var fieldBackdrop: UIImageView?
    /// 上一次打日志时的可读性压黑量（只在明显变化时再打一行）。
    private static var lastReadabilityScrim: CGFloat = -1
    static weak var fieldBlack: UIView?
    /// 上一次做模糊底用的源图 + 结果（同一张只算一次）。
    static var lastBackdropSource: UIImage?
    static var lastBackdropImage: UIImage?

    /// 被我们改了左边距的标题行，以及它原来的 `transform`。
    ///
    /// ⚠️ 只记 `transform`，**不记原生位置**：那个位置是页面坐标，转一次屏就作废
    /// （见 `placeTitleRow` 里现量 `natural` 那段）。
    static weak var titleRow: UIView?
    static var titleRowBase: (ObjectIdentifier, CGAffineTransform)?

    /// 页内歌词模式下，盖在**原生歌名/艺人**上的透明点击区。
    ///
    /// Spotify 原生那两行只是 `UILabel`，不吃触摸。这里各盖一颗透明 `UIButton`：
    /// 点歌名开专辑、点艺人开艺人页，URI 取自当前曲目的 `album_uri` / `artist_uri`。
    static weak var titleTapButton: UIButton?
    static weak var artistTapButton: UIButton?
    /// 只报一次"点击区挂上了"。
    static var didLogTitleTapTargets = false
    /// 只报一次"找不到那两行"—— 与上一条一起区分"没挂上"和"点了没反应"。
    static var didLogMissingTapLabels = false

    /// 被我们**整体上移**的"底部那一坨"，以及它原来的 `transform`（收尾要写回）。
    static weak var bottomStack: UIView?
    static var bottomStackBase: (ObjectIdentifier, CGAffineTransform)?
    static var didLogBottomStack = false

    /// 上一次画上去的是哪一首。
    static var lastTrackId = ""
    /// 上一次给 field 上色的曲目（`lastTrackId` 在 `updateArtwork` 里先写了，这里要单独一笔）。
    static var lastFieldTrackId = ""
    /// 卡拉OK上一次清缓冲时是哪首歌（换歌要清掉环形缓冲）。
    static var karaokeTrackId = ""
    /// 收藏键（`Components.UI.AddToButton`）。`updateLyricsStage` 每拍顺手认一次 ——
    /// 它本来就要找这一颗来登记触摸放行区 —— 卡拉OK键的锚点复用同一份，不再多走一遍全页 BFS。
    private static weak var lyricsLikeButton: UIView?
    /// 上一次取色时 Apple 那档配色是哪一条（`""` = 没有）。它动了就要重算底色。
    static var lastFieldAppleKey = ""
    /// 上一次给 field 上色用的**那张图** —— 真正的判据（见 `updateField` 顶部那段：
    /// 按曲目 id 判会在换歌时把上一首的颜色锁死一整首）。
    static var lastFieldImage: UIImage?

    static var didLogArtwork = false
    static var didLogArtworkFrame = false
    /// 封面圆角跟边长走之后，实际落点（边长 / 半径 / 曲线）报一次。
    static var didLogCoverCorner = false
    static var didLogField = false
    static var didLogTitle = false
    /// 横屏里"标题行被放回原生位置"只报一行。
    static var didLogLandscapeTitle = false
    static var didLogFrames = false
    static var didLogMissingCover = false
    static var didLogRestore = false
    /// 换歌 / 收歌词那一两拍里封面壳与宿主会对不上。这时**不能把上一拍已经画上去的
    /// 那张图藏掉** —— 藏了就是一个洞（原生壳也被我们按着）。只报一次。
    static var didLogArtworkHold = false
    /// 宿主选错（某一层整页祖先里含 `npv.bottomStackView`）只报一次。
    ///
    /// `field` 是整页大的，一旦插到**控件上面那一层**，就会把整块 bottomStack 盖住。
    static var didLogCoverHostSkip = false
    /// 封面壳认不出来、靠"记下来的宿主"按模式摆好时只报一次 —— 它同时是
    /// `resolvedShell` 那几拍空转的证据（见 `syncArtworkFrameWithoutShell`）。
    static var didLogWithoutShell = false
    /// "一次藏了很多叶子"只报一次。
    static var didLogWideGlyphHide = false
    /// Connect（雷达）不能用 `sendActions` 转发 —— 那颗 `EncoreButton` 收到 sendActions
    /// 什么都不做。改成**把原生 Connect 按钮搬到中间那颗字形的位置**，让真触摸落在它身上。
    static weak var movedConnectHolder: UIView?
    static var movedConnectBase: (ObjectIdentifier, CGAffineTransform)?
    /// 原生 Connect 搬走后，在原 `UIStackView` 槽位留下的等宽占位（保证分享/队列不挪位）。
    static weak var connectPlaceholder: UIView?
    static var didLogConnectMoved = false
    /// 横屏里"从页外把 Connect 键捡回来"只报一行（见 `placeFooter`）。
    static var didLogConnectRecovered = false
    /// 连续多少拍"记下的那一页不在窗口里"（见 `reconcile` 里那段：换歌转场会短暂摘掉旧页，
    /// 立刻收尾就等于把原生封面放回来 = 屏幕上就是那一闪）。
    static var pageMissingTicks = 0

    /// iOS 27 自己的**页内歌词模式** —— 只缩封面、移标题、在中间铺歌词，
    /// **进度条 / 传输行 / 音量 / 底排三颗一颗都不动**（不借用旧布局的
    /// `NowPlayingLyricsPlate` 整套版式）。
    static var lyricsModeActive = false
    /// 开合歌词时那一层「整幅封面慢慢化开」的过渡视图（让封面溶进我们自己的底子；只活 0.36s）。
    static weak var lyricsDissolveView: UIImageView?
    /// 开合动画令牌：连点两次时后一次作废前一次的回调。
    static var lyricsModeGeneration = 0

    /// 页内歌词模式下、**歌词区左下角**那块两行署名（第一行来源、第二行提供者/翻译者）。
    static weak var lyricsCreditView: NowPlayingIOS27LyricsCreditView?

    /// 歌词阶段是否已经"该露面了"。
    ///
    /// 开歌词时先让封面缩成缩略图，**过一段再挂歌词/署名**：两者同一帧出现的话，
    /// 歌词会压在还是一大张的封面上，宿主视图第一帧的深色底也会跟着淡入被看见。
    /// 延迟之后歌词只在缩略图旁边出现，黑底那一帧在容器还透明时就画完了。
    static var lyricsModeRevealed = false
    /// 开歌词时"封面先动、歌词后到"的延迟。
    ///
    /// 必须 ≥ 封面缩小的 0.36s 动画，否则那半秒里是"一张大封面 + 一块歌词卡片"叠着。
    static let lyricsRevealDelay: TimeInterval = 0.36
    /// 打开时"该露面"被推迟了，等 `layout` 量到标题已经在缩略图旁边再亮（见 `setLyricsMode`）。
    static var lyricsRevealPending = false
    /// 歌词容器底部为那两行「来源 / 提供者」让出的高度。
    ///
    /// 署名原来摆在容器**里面**的下沿，歌词滚到底时译文会落到同一块。容器缩短这么多
    /// 之后，署名落在容器**下面**、进度条上面。
    static let lyricsCreditReserve: CGFloat = 50

    /// 缩略图边长 / 圆角 / 左边距 / 离安全区顶的距离。
    static let lyricsThumbSide: CGFloat = 64
    static let lyricsThumbCorner: CGFloat = AMRadius.cover
    static let lyricsThumbLeading: CGFloat = 28
    static let lyricsThumbTopInset: CGFloat = 46
    /// 歌词区左右内边距 / 顶部与缩略图之间的空隙 / 底部与进度条之间的空隙。
    static let lyricsStageSideInset: CGFloat = 26
    static let lyricsStageTopGap: CGFloat = 16
    static let lyricsStageBottomGap: CGFloat = 18

    // MARK: - 对外入口
    //
    // 进听歌页时叫一次（蹭既有的两个 appear 点）。
    static func apply(in page: UIView) {
        // ⚠️ 别用一个**已经离开窗口**的页面覆盖记下来的好页面。
        //
        // 换歌转场里旧页会被摘下来，这时若还用它覆盖 `lastPage`，`reconcile` 会把状态收掉、
        // 下一次 `apply` 又重装，那一两拍原生封面就露着。
        if page.window == nil, let live = lastPage, live.window != nil {
            return
        }
        lastPage = page
        pageMissingTicks = 0

        guard isEnabled else {
            restore(reason: "switch off")
            return
        }
        guard !NowPlayingPodcastFallback.isActive else {
            standDownForPodcast()
            return
        }
        resumeFromPodcastIfNeeded()
        guard page.bounds.width > 1, page.bounds.height > 1 else { return }

        _ = layout(in: page)
    }

    /// 设置页切开关时叫一次：还挂着就当场落地，否则等下次进听歌页。
    ///
    /// ⚠️ **关掉时不管页面在不在都要收尾**：壳与 cell 会被复用，留着 `alpha = 0` 的壳
    /// 就是下一次在别处显形的空封面。`restore` 不依赖页面对象。
    static func reapply() {
        guard isEnabled else {
            restore(reason: "switch off")
            return
        }
        guard !NowPlayingPodcastFallback.isActive else {
            standDownForPodcast()
            return
        }
        resumeFromPodcastIfNeeded()
        guard let page = lastPage, page.window != nil else { return }
        _ = layout(in: page)
    }

    /// 蹭 `DeclutterChrome` 既有的 0.3s 复查节拍（**不新开定时器**，本仓库纪律）。
    @discardableResult
    static func reconcile() -> Bool {
        // 页面真的不在窗口里了 ⇒ 把写过的每一处还回去（cell 会被复用）。
        // ⚠️ 这一步**不能**放在 `isEnabled` 后面：可能"先离开播放器、再在设置里关掉"。
        if let page = lastPage, page.window == nil {
            // **别立刻收尾**：换歌 / 转场里旧页会被短暂摘出窗口，`restore` 会把原生封面、
            // 原生行、我们的字形统统放回去，下一拍 `apply` 又重装 —— 那一两拍就是那一闪。
            // 先数拍：连续 3 拍（≈0.9s，`DeclutterChrome` 是 0.3s 一拍）都还是"页面不在"，
            // 才认为真的离开了播放器（回收的 cell 不能留着 alpha = 0）。
            pageMissingTicks += 1
            if pageMissingTicks >= 3 {
                restore(reason: "page disappeared")
            }
        } else {
            pageMissingTicks = 0
        }

        // 播客：整层让位（几何按音乐页算的，藏一两样东西救不了那行控件）。
        // 只在**这一页真的在窗口里**时判 —— 不在听歌页时这条路仍然是一次 bool 读。
        guard isEnabled else { return false }
        guard let page = lastPage, page.window != nil else { return false }

        if NowPlayingPodcastFallback.isActive {
            standDownForPodcast()
            return false
        }
        resumeFromPodcastIfNeeded()

        // 页内歌词模式**不接管整页** —— 这一层照常每拍重铺，只是 `updateArtwork` /
        // `placeTitleRow` / `updateLyricsStage` 按模式换几何，所以没有"让位/恢复"的分支。

        return layout(in: page)
    }

    /// 播客：整层让位。**只让一次** —— `restore` 收干净之后每一拍再调都是空转。
    private static func standDownForPodcast() {
        guard !podcastBypass else { return }
        podcastBypass = true
        writeDebugLog("[\(logTag)] podcast playing (\(NowPlayingPodcastFallback.debugDescription)) — handing the page back to Spotify's own layout")
        restore(reason: "podcast")
    }

    /// 音乐回来了：清掉让位状态，下一拍由正常路径重铺（`reconcile` / `apply`）。
    private static func resumeFromPodcastIfNeeded() {
        guard podcastBypass else { return }
        podcastBypass = false
        writeDebugLog("[\(logTag)] music again — taking the page back")
    }

    /// 点底排那颗歌词气泡 = **开/关页内歌词**。
    ///
    /// 只做三件事：封面缩成 64pt 缩略图、标题行挪到缩略图右边、歌词铺在中间；
    /// 底部按钮（进度/传输/音量/三颗字形）全部保持 iOS 27 的样子。
    static func toggleLyricsMode(in page: UIView) {
        let next = !lyricsModeActive
        // 横屏下用户自己关掉的歌词模式要**认**：不然下一拍 `syncLandscapeMode` 又把它打开，
        // 开关看起来像坏了。转过竖屏这个记性就清掉。
        if isLandscapePage(page) {
            landscapeLyricsOffByUser = !next
        }
        setLyricsMode(next, in: page)
    }

    static func setLyricsMode(_ on: Bool, in page: UIView) {
        guard on != lyricsModeActive else { return }
        // 转场里页面会被短暂摘出窗口。这里静默 return 的话，
        guard page.window != nil else {
            writeDebugLog(
                "[\(logTag)] lyrics mode \(on ? "on" : "off") ignored —"
                    + " the page is not in a window yet"
            )
            return
        }
        lyricsModeActive = on
        lyricsModeGeneration += 1
        let generation = lyricsModeGeneration
        if !on {
            // 上一向（开）的化开层如果还在，先撤掉：关的时候封面自己长回去，不再叠一张。
            lyricsDissolveView?.removeFromSuperview()
            lyricsDissolveView = nil
            lyricsModeRevealed = false
            lyricsRevealPending = false
            // 歌名/艺人的透明点击区也一起收（它们只在歌词模式里存在）。
            removeTitleTapTargets()
            // **不要在第一帧就把歌词抽走** —— 它和封面长回去同一段 0.30s 淡出，
            // 淡完再拆容器。快速重开时 `generation` 对不上，这次拆作废（歌词接着淡入）。
            NowPlayingLyricsPlate.fadeOutLyricsOnly(duration: 0.30) {
                guard generation == lyricsModeGeneration, !lyricsModeActive else { return }
                NowPlayingLyricsPlate.unmountLyricsOnly()
            }
        } else {
            // 每次打开都让歌词容器从透明淡进来 —— 宿主视图第一帧的深色底就不会被看成"闪一下黑底"。
            NowPlayingLyricsPlate.lyricsOnlyNeedsFadeIn = true
            // 宿主视图从挂上到真正画完内容还有一两帧；这段时间容器保持透明（见
            // `NowPlayingLyricsPlate.lyricsOnlyFadeInDelay`），别让那一帧深色跟着淡入。
            NowPlayingLyricsPlate.lyricsOnlyFadeInDelay = 0.10
            // 封面先缩、歌词后到：延迟这一段（≥ 封面的 0.36s 动画）再挂容器与署名。
            lyricsModeRevealed = false
            lyricsRevealPending = false
            DispatchQueue.main.asyncAfter(deadline: .now() + lyricsRevealDelay) {
                guard generation == lyricsModeGeneration, lyricsModeActive else { return }
                // 先跑一拍 `layout`：它负责把封面缩完、把标题挪到缩略图旁边。
                _ = layout(in: page)
                // 标题还没量到 / 还留在原生 y（换歌转场、页还没建完）时**先不亮歌词**，
                // 否则容器会把原位标题盖住。下一拍再试。
                guard lyricsSceneReady(in: page) else {
                    lyricsRevealPending = true
                    writeDebugLog(
                        "[\(logTag)] lyrics reveal deferred — the cover/title is not ready yet"
                    )
                    return
                }
                lyricsModeRevealed = true
                UIView.animate(
                    withDuration: 0.26,
                    delay: 0,
                    options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
                ) {
                    _ = layout(in: page)
                }
            }
        }
        writeDebugLog(
            "[\(logTag)] lyrics mode \(on ? "on" : "off") — "
                + "cover/title move, the bottom controls stay as they are"
        )
        // 开歌词时先铺一层**整幅封面**（同一张图），让它在这一段动画里慢慢化开
        // → 下面露出来的就是我们自己的 field（封面色 + 模糊封面 + 暗纱）。
        // ⚠️ **只在"开"这一向做**：关的那一向封面本来就会从 64pt 长回满屏，
        // 再叠一张整幅封面淡入就成了两层同图叠加。
        if on {
            beginLyricsDissolve(entering: true, in: page)
        }
        // 只在这一拍放动画；之后每拍的重铺都是幂等的。
        // 这一拍里 `layout` 会同时改：封面 frame、标题行 alpha、歌词署名 alpha，
        // 三个变化共用同一个 0.36s 缓动，看起来才是一段。
        UIView.animate(
            withDuration: 0.36,
            delay: 0,
            options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            _ = layout(in: page)
            // `layout` 里封面几何排在最后、而且要先认出封面壳；这一拍壳没认出来封面就不会缩，
            // 但歌词照样会在 0.36s 后挂上来，于是"封面又回溶底"。这里用记下来的宿主
            // 把模式几何**同一段动画**里落地，与壳无关（幂等，成功时只是一次比较）。
            _ = syncArtworkFrameWithoutShell(in: page)
        }
    }

    /// 「封面溶进底子」的那一层。
    ///
    /// 开：整幅封面从 alpha 1 淡到 0（下面的 field 逐渐显出来），同时 `artworkView` 缩成缩略图；
    /// 关：反向 —— 整幅封面从 0 淡到 1，`artworkView` 从缩略图长回满屏。
    ///
    /// 它插在 `artworkView` **下面**、field **上面**：缩略图永远在最前，化开的只是"原来那张大图"。
    private static func beginLyricsDissolve(entering: Bool, in page: UIView) {
        // 横屏两栏没有"整幅封面化开"这一段：封面本来就在左栏方框里，再铺一张整幅
        // 会横跨两栏闪一下。
        guard landscapeLayout(in: page) == nil else { return }
        guard let host = artworkHost, let art = artworkView, let image = art.image else { return }
        lyricsDissolveView?.removeFromSuperview()
        lyricsDissolveView = nil

        // 「整幅那张」按**满幅几何**画（不是缩略图）：这一层只在开歌词的那一向出现，
        // 那时 `lyricsModeActive` 已经是 true，用 `artworkFrame` 会得到 64pt。
        let frame = fullBleedArtworkFrame(in: page, host: host)
        let dissolve = UIImageView(frame: frame)
        dissolve.image = image
        dissolve.contentMode = .scaleAspectFill
        dissolve.clipsToBounds = true
        dissolve.isUserInteractionEnabled = false
        dissolve.accessibilityIdentifier = "eevee-ios27-lyrics-dissolve"
        dissolve.alpha = entering ? 1 : 0
        host.insertSubview(dissolve, belowSubview: art)
        lyricsDissolveView = dissolve

        UIView.animate(
            withDuration: 0.36,
            delay: 0,
            options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]
        ) {
            dissolve.alpha = entering ? 0 : 1
        } completion: { _ in
            // 连点两次时旧的那层不要误删新的：只清自己。
            if lyricsDissolveView === dissolve {
                dissolve.removeFromSuperview()
                lyricsDissolveView = nil
            }
        }
    }

    /// 封面自己被布局的那一刻（`CoverArtTiltLayoutHook` 转发进来）。
    static func coverDidLayOut(from tilt: UIView) {
        guard isEnabled,
              let page = lastPage, page.window != nil, tilt.window != nil else { return }
        // 照 `NowPlayingLyricsPlate.coverDidLayOut` 的做法，避免切歌时闪出原生大封面：
        // · **不要求** `tilt` 已经在这棵 `page` 底下 —— 换歌/翻页转场里新封面先挂在**新的**
        // contentlayer cell 上，等 `lastPage` 更新过来时它已经露了一两帧；
        // · **不要求** `alpha > 0.01` —— 新封面对象常常先以 `alpha = 0` 出现，等 Spotify
        // 把它淡入时不再有新的布局回调；
        // · 连 `tilt` 自己一起按下去（不只是它里面那张同尺寸的图），Spotify 之后在同一份
        // tilt 里换图 / 加层都不会再露出来。
        // 门禁改成"真的是听歌页封面 cell 里的 tilt"（`isInsideCoverCell`），不会误伤列表封面。
        // 横屏两栏里 Spotify 自己那张封面**小得多**（整页才 414 高），200pt 那道闸门会把
        // 新 cell 的封面整个筛掉 ⇒ 换歌那一拍它既不被按下去、也当不了我们的宿主。
        // 这里按页面方向取门槛；`isNowPlayingCoverCell` 仍然是硬判据，不会误伤小图标。
        let minimumSide = isLandscapeTwoColumn(page) ? Self.landscapeCoverMinimumSide : 200
        guard tilt.bounds.width >= minimumSide else { return }
        guard NowPlayingLyricsPlate.isInsideCoverCell(tilt) else { return }
        // **先按下去，再判页面归属**。换歌那一拍新封面 cell 还在转场里（中线可能不在
        // 20%…80% / 还没进 `lastPage` 子树）⇒ 若先判归属就会直接 return、原生封面整张露出来，
        // 下一拍才按掉 = 那一闪。隐藏本身对离屏 cell 无害（它进页面时我们照样画自己的图）；
        // 只有"记壳 + 画图"才需要页面归属。
        guard isNowPlayingCoverCell(tilt) else { return }
        if let cover = NowPlayingLyricsPlate.sameSizeChild(of: tilt) {
            hideShell(cover)
        }
        hideShell(tilt)
        // 壳**这一拍就记下来**（哪怕新 cell 还在转场里、还没进 lastPage 子树）——
        // 下一拍 `resolvedShell` 会用它继续画；`updateArtwork` 自己有可见页闸门。
        let shell = shell(in: tilt) ?? tilt
        artworkShell = shell
        guard isControlOnPage(tilt, in: page, requireAlpha: false) else { return }

        // 换歌时新 cell 还没挂到 `lastPage` 底下。若用 `tilt.isDescendant(of: page)` 判，
        // 这一拍会直接返回 —— 而原生 tilt 刚被按成 alpha 0，`resolvedShell` 的 `visibleCover`
        // 又因 alpha 0 认不出它 ⇒ 接下来十几秒都"no on-screen artwork"。
        // 所以把壳**记下来**（`artworkShell`）并立即尝试画；`updateArtwork` 拿不到宿主也没关系，
        // 下一拍 `resolvedShell` 会直接用这个记录继续试。
        _ = updateArtwork(shell, in: page)
        _ = updateField(in: page)
    }

    /// 横屏两栏里"像封面"的最小边长。竖屏那张封面是 366pt，而横屏整页只有 414 高，
    /// Spotify 自己那一版把封面缩到几十 pt —— 沿用 200 就一个都认不出来。
    static let landscapeCoverMinimumSide: CGFloat = 40

    /// 页内歌词模式里封面缩略图的框（页面坐标）。
    private static func lyricsThumbFrame(in page: UIView) -> CGRect {
        CGRect(
            x: Self.lyricsThumbLeading,
            y: page.safeAreaInsets.top + Self.lyricsThumbTopInset,
            width: Self.lyricsThumbSide,
            height: Self.lyricsThumbSide
        )
    }

    /// 这个 tilt 是不是**听歌页 contentlayer** 里的那一格（`nowplaying-contentlayer-cell-*`）。
    ///
    /// 换歌时新 cell 可能还没挂到 `lastPage` 底下，所以不能要求它在页面子树里；但也不能
    /// 只认 `CoverArtCellImpl`（专辑页页头也用 `ArtworkImage` 那一族）。这条按 id 走祖先链，
    /// 只命中听歌页。
    private static func isNowPlayingCoverCell(_ view: UIView) -> Bool {
        var node: UIView? = view
        var hops = 0
        while let current = node, hops < 10 {
            if let id = current.accessibilityIdentifier, id.contains("nowplaying-contentlayer-cell") {
                return true
            }
            node = current.superview
            hops += 1
        }
        return false
    }

    // MARK: - 横屏
    //
    // 「横屏听歌页」（设置 → 听歌页 → 横屏歌词）落地的那一半：方向遮罩由
    // `NowPlayingLandscape.x.swift` 放宽，这里只负责**转过来之后怎么排**。
    //
    // 转过来之后：横着就进"页内歌词"（封面缩成方块、歌词铺满），转回竖屏时**只收自己开
    // 的那一次**；底排的 -55pt 抬升在横屏下收回去（414pt 高的屏上再抬 55 就把底排顶进歌词里）。
    // 再往后是横屏两栏（见下面「横屏两栏的落地」）。

    static func isLandscapePage(_ page: UIView) -> Bool {
        page.bounds.width > page.bounds.height + 1
    }

    /// 横屏自动进歌词模式这件事**只收自己开的**：用户在竖屏下自己开的歌词模式，
    /// 转回竖屏后不能替他关掉。
    private static var lyricsModeOpenedByLandscape = false

    /// 用户在横屏下**亲手关掉**过歌词模式 —— 这一轮横屏里不再自动打开（转回竖屏后清掉）。
    private static var landscapeLyricsOffByUser = false

    private static func syncLandscapeMode(in page: UIView) {
        guard NowPlayingLandscape.isEnabled else {
            if lyricsModeOpenedByLandscape {
                lyricsModeOpenedByLandscape = false
                setLyricsMode(false, in: page)
            }
            landscapeLyricsOffByUser = false
            return
        }

        // 方向那半先在 VC 上落地：只放宽 App delegate / `UIViewController` 那两层的话，
        // Spotify 的容器 VC 自己实现的 `supportedInterfaceOrientations` 会把它们整个挡住，
        // 设备横过来屏幕一动不动（见 `installGatesIfNeeded`）。
        NowPlayingLandscape.installGatesIfNeeded(for: page)

        let landscape = isLandscapePage(page)
        if !landscape {
            landscapeLyricsOffByUser = false
        }

        if landscape, !lyricsModeActive, !landscapeLyricsOffByUser {
            lyricsModeOpenedByLandscape = true
            writeDebugLog("[\(logTag)] landscape — lyrics mode on for the rotated page")
            setLyricsMode(true, in: page)
        } else if !landscape, lyricsModeOpenedByLandscape, lyricsModeActive {
            lyricsModeOpenedByLandscape = false
            writeDebugLog("[\(logTag)] portrait again — lyrics mode off")
            setLyricsMode(false, in: page)
        }
    }

    /// 底排上移多少：竖屏 -55（见 `bottomStackYOffset`），横屏 0。
    static func bottomStackOffset(in page: UIView) -> CGFloat {
        isLandscapePage(page) ? 0 : bottomStackYOffset
    }

    // MARK: - 横屏两栏的落地
    //
    // 横屏这一页按两栏排（pw 的横屏播放页那种）：
    //
    //   ┌──────── 左栏 ─────────┐ ┌──── 右栏 ────┐ ┌ 右边缘 ┐
    //   │ 封面（方块，吃高度预算）│ │ 歌词铺满      │ │   ⋯    │
    //   │ 歌名 / 艺人             │ │              │ │  歌词  │
    //   │ ── 进度条 ──            │ │              │ │  雷达  │
    //   │ 随机 上一首 播放 下一首  │ │              │ │  队列  │
    //   └────────────────────────┘ └──────────────┘ └────────┘
    //
    // **不新建控件**：Spotify 那几件（标题 / 进度 / 传输）全在
    // `npv.bottomStackView` 里 —— 把那一坨收窄到左栏宽、整块挪到封面下面；
    // 它是 `UIStackView`，宽度一变 arranged view 自己就重排，进度条与传输行跟着缩进左栏。
    // 封面与歌词再由我们的两层按两栏几何摆。
    //
    // 右边缘那一列是我们自己画的三颗（`NowPlayingIOS27+Footer`）：Spotify 那一格（工具行）
    // 在横屏被折起来，那段高度还给封面；三颗原生键还在，动作走 `sendActions`。
    //
    // ⚠️ 宽度写 `bounds.size.width` + `center`，**不加约束**：Spotify 的布局回合会重算约束
    // 体系，而这一层每 0.3s 一拍（`DeclutterChrome` 的节拍）会把值写回去。离开横屏 / 收尾
    // 时按记下的原值写回。
    //
    // 只认**手机横屏**（≤960pt 宽）：iPad 上 Spotify 自己就是横屏版式，不该套这一套。

    /// 两栏几何（页面坐标）+ 那一坨该落在哪。
    struct LandscapeLayout {
        var column: CGRect
        var cover: CGRect
        var lyrics: CGRect
        /// 那一坨**未变换**时的左边（页面坐标）—— 收窄时左边缘留在原处，内容线才和封面对齐。
        var stackLeft: CGFloat
        /// 那一坨内容到它自己左右边缘的距离（竖屏量到的是 24）。
        var stackInset: CGFloat
        /// 那一坨**看得见的部分**有多高（歌名上沿 → 传输行下沿）。
        /// 摆放时用它兜底，而不是 `bounds.height`：底排的盒子比内容高（见 `measureLandscapeContentHeight`）。
        var stackContentHeight: CGFloat
    }

    private static weak var landscapePage: UIView?
    private static weak var landscapeStack: UIView?
    private static var landscapeBounds: CGRect = .zero
    private static var landscapeLayoutCache: LandscapeLayout?
    /// 算这份几何时"底部那一行"占了多少（缓存判据之一）。
    private static var landscapeLayoutBottomRow: CGFloat = 0
    /// 算这份几何时那一坨**看得见的部分**有多高。换歌 / 打开歌词 / 折掉工具行都会让它变
    /// （高度一变，封面就得跟着缩或长），所以它也是缓存的判据之一。
    private static var landscapeContentHeight: CGFloat = 0
    /// 右栏（歌词）的宽度上限：横屏页面很宽，一行铺满会把右上角的 ⋯ 圈进歌词的命中范围。
    static let landscapeLyricsMaxWidth: CGFloat = 440
    private static var loggedLandscapeCover: CGFloat = 0

    private static weak var landscapeNarrowedStack: UIView?
    private static var landscapeStackOriginalWidth: CGFloat?
    private static var landscapeStackOriginalCenterX: CGFloat?

    /// 横向几何"约束接管"的账：压低过优先级的原生约束、我们自己挂的两条。
    private static weak var landscapePinnedStack: UIView?
    private static var landscapePinnedWidth: CGFloat = 0
    private static var landscapePinnedLeft: CGFloat = 0
    private static var landscapeLoweredConstraints: [(constraint: NSLayoutConstraint, priority: UILayoutPriority)] = []
    private static var landscapeOwnConstraints: [NSLayoutConstraint] = []

    /// 这一页现在是不是"横屏两栏"。
    static func isLandscapeTwoColumn(_ page: UIView) -> Bool {
        isLandscapePage(page) && page.bounds.width <= 960
    }

    /// 横屏两栏的几何；竖屏 / 认不出那一坨时 nil。
    ///
    /// 一拍之内会被封面 / 标题 / 歌词 / 工具行各问一次 ⇒ 按「页面 + 尺寸 + 那一坨」缓存，
    /// 只有换页 / 旋转 / 那一坨被 Spotify 换掉才重算（`npv.bottomStackView` 的 BFS 不便宜）。
    static func landscapeLayout(in page: UIView) -> LandscapeLayout? {
        // 横屏自建页这一档：几何只由页面与安全区推（见 `NowPlayingIOS27+LandscapePage.swift`）。
        // 它不读底排，所以换歌 / 换页那一两拍也不会「量不到」而退回上一版。
        if let own = landscapePageGeometry(in: page) { return own.shared }
        guard isLandscapeTwoColumn(page) else {
            clearLandscapeLayout()
            return nil
        }
        guard let stack = bottomStackView(in: page) else { return nil }
        // `untransformed` 只是一次 `convert`，比下面 `measureLandscapeInset` 的 BFS 便宜得多 ——
        // 每拍都量一次，好让"那一坨的高度变了"（打开 / 收起歌词、换歌、标题折行）
        // 立刻把缓存作废：高度一变，封面就得跟着缩。
        let stackRect = NowPlayingLyricsPlate.untransformed(stack, in: page)
        guard stackRect.width > 1, stackRect.height > 1 else { return nil }
        // 三行已经搬出来了（见 `placeLandscapeRows`）⇒ 它们的合计高度才是"封面下面那一坨"；
        // 还没搬的时候退回量底排本身。
        let contentHeight = landscapeRowsContentHeight > 1
            ? landscapeRowsContentHeight
            : measureLandscapeContentHeight(in: page, stack: stack, stackRect: stackRect)
        // 传输行搬到了页面底部 ⇒ 可用高还要让开它。
        let bottomRowHeight = landscapeTransportFrame.map { $0.height + 16 } ?? 0
        if landscapePage === page, landscapeStack === stack,
           landscapeBounds.equalTo(page.bounds),
           abs(landscapeContentHeight - contentHeight) <= 0.5,
           abs(landscapeLayoutBottomRow - bottomRowHeight) <= 0.5,
           let cached = landscapeLayoutCache {
            return cached
        }
        // 搬出来之后行内的内边距是我们自己给的（24）；还没搬时按原生量。
        let inset: CGFloat = landscapeRowsContentHeight > 1
            ? 24
            : measureLandscapeInset(in: page, stackRect: stackRect)
        // 内容左线：**贴着安全区**（横屏时刘海 / 圆角在左右两侧），不再跟 Spotify 自己那套
        // 横屏摆位走 —— 那一坨在 96、内容线 120，比安全区（48）多出 70pt，整个左栏被推到
        // 屏幕中间，右边那半截全是空的。
        // 左线一挪，那一坨也跟着挪同样的量 —— 封面与进度条才在同一条线上。
        let contentX = max(12, page.safeAreaInsets.left + 16)
        let columns = LayoutGeometry.landscapeColumns(
            size: page.bounds.size,
            leftInset: contentX,
            topInset: max(16, page.safeAreaInsets.top + 8),
            bottomInset: max(12, page.safeAreaInsets.bottom + 6) + bottomRowHeight,
            rightInset: max(24, page.safeAreaInsets.right + 12),
            // 封面下面那一坨的真实高度：封面只能占"剩下的"那块，否则标题会压在封面上。
            stackHeight: contentHeight,
            lyricsMaxWidth: landscapeLyricsMaxWidth
        )
        let layout = LandscapeLayout(
            column: columns.column,
            cover: columns.cover,
            lyrics: lyricsRect(columns.lyrics, in: page),
            stackLeft: contentX - inset,
            stackInset: inset,
            stackContentHeight: contentHeight
        )
        landscapePage = page
        landscapeStack = stack
        landscapeBounds = page.bounds
        landscapeContentHeight = contentHeight
        landscapeLayoutBottomRow = bottomRowHeight
        landscapeLayoutCache = layout
        return layout
    }

    /// 那一坨里**还看得见的那几行**合起来有多高：最上面那行的上沿 → 最下面那行的下沿。
    ///
    /// 不能用 `stack.bounds.height`：底排的盒子比它装的东西高（Spotify 自己定的高度），
    /// 折掉工具行之后盒子也不缩 ⇒ 用盒子高度算，封面永远停在"下面空了一大块"的尺寸上。
    ///
    /// 量的是**栈里没被折起来的那些行**，所以折掉一行之后这个数会小一点。
    /// 认不出任何一行（还没建出来）就退回盒子高度。
    private static func measureLandscapeContentHeight(
        in page: UIView,
        stack: UIView,
        stackRect: CGRect
    ) -> CGFloat {
        let top = stack.convert(stack.bounds, to: page).minY
        var bottom: CGFloat = 0
        for row in stack.subviews where !row.isHidden && row.alpha > 0.01 {
            let rect = row.convert(row.bounds, to: page)
            guard rect.width > 1, rect.height > 1 else { continue }
            bottom = max(bottom, rect.maxY)
        }
        guard bottom > top + 40 else { return stackRect.height }
        return (bottom - top).rounded()
    }

    /// 右栏的右沿再让出右上角那颗 ⋯（48×48，贴着安全区右边）。
    ///
    /// 歌词容器铺满右栏、又只在底部那一条放行触摸 ⇒ 只要 ⋯ 落在右栏里，点它就等于点歌词
    /// `updateLyricsStage` 另外把 ⋯ 的框登记成放行区兜底，
    /// 这里先把右栏收在它左边 —— 少一次"看着在、点不到"。
    private static func lyricsRect(_ rect: CGRect, in page: UIView) -> CGRect {
        // 兜底：按"导航条最右一颗的宽度 + 间隙"让（safeRight + 56）。
        var limit = page.bounds.width - (page.safeAreaInsets.right + 56)
        // 能认到那颗 ⋯ 就按它的真实左边线让 —— 各机型 / 各朝向的安全区不一样，
        // 猜出来的 56 只是兜底。
        if let menu = visibleView(
            identifier: contextMenuIdentifier,
            in: page,
            requireAlpha: false,
            horizontalMargin: 0
        ) {
            let frame = menu.convert(menu.bounds, to: page)
            if frame.width > 1 { limit = min(limit, frame.minX - 8) }
        }
        guard rect.maxX > limit else { return rect }
        var clamped = rect
        clamped.size.width = max(160, limit - rect.minX)
        return clamped
    }

    /// 那一坨的内容内边距：进度条左边线减那一坨的左边线（竖屏 28−4 = 24）。
    private static func measureLandscapeInset(in page: UIView, stackRect: CGRect) -> CGFloat {
        if let progress = progressUnit(in: page) {
            let rect = progress.convert(progress.bounds, to: page)
            let inset = rect.minX - stackRect.minX
            if inset > 0, inset < 60 { return inset }
        }
        return 24
    }

    private static func clearLandscapeLayout() {
        landscapePage = nil
        landscapeStack = nil
        landscapeBounds = .zero
        landscapeContentHeight = 0
        landscapeLayoutBottomRow = 0
        landscapeLayoutCache = nil
    }

    /// 收窄那一坨、挪到封面下面。返回这一拍有没有写东西。
    @discardableResult
    private static func placeLandscapeStack(
        _ stack: UIView,
        base: CGAffineTransform,
        layout: LandscapeLayout,
        in page: UIView
    ) -> Bool {
        var changed = false
        if landscapeNarrowedStack !== stack {
            // 换了一坨（换页 / 换歌）：先把上一坨写回原样，再记下这一坨的原值。
            restoreLandscapeStackIfNeeded()
            landscapeNarrowedStack = stack
            landscapeStackOriginalWidth = stack.bounds.width
            landscapeStackOriginalCenterX = stack.center.x
        }

        let width = max(120, layout.column.width + layout.stackInset * 2)
        // 先把宽度 / 左线交给约束（见 `pinLandscapeStackWidth`）：只写 `bounds` 的话
        // 活不过一次自动布局 —— 进度时间每秒都在改字，那一串布局回合会把宽度解回去。
        pinLandscapeStackWidth(stack, width: width, left: layout.stackLeft, in: page)
        if abs(stack.bounds.width - width) > 0.5 {
            stack.bounds.size.width = width
            changed = true
        }
        if let superview = stack.superview {
            let leftInSuperview = superview.convert(
                CGPoint(x: layout.stackLeft, y: 0),
                from: page
            ).x
            let currentLeft = stack.center.x - stack.bounds.width / 2
            if abs(currentLeft - leftInSuperview) > 0.5 {
                stack.center = CGPoint(
                    x: leftInSuperview + stack.bounds.width / 2,
                    y: stack.center.y
                )
                changed = true
            }
        }

        // 竖直：整块落到封面下面。`untransformed` 得到的是**没有我们这条 transform** 的位置，
        // 再补回 `base` 自带的那点位移 —— 否则每次写 transform 都会把自己叠一次。
        let rawTop = NowPlayingLyricsPlate.untransformed(stack, in: page).minY
        let baseTop = rawTop + base.ty
        let safeBottom = page.bounds.height - max(12, page.safeAreaInsets.bottom + 6)
        var dy = (layout.cover.maxY + LayoutGeometry.landscapeCoverStackGap) - baseTop
        // 兜底按**看得见的高度**算，不按盒子：盒子比内容高，按盒子会把那一坨顶回去，
        // 歌名就压在封面下沿上。（盒子多出来的那截是空的，溢出到屏外也看不见。）
        if baseTop + layout.stackContentHeight + dy > safeBottom {
            dy = max(0, safeBottom - layout.stackContentHeight - baseTop)
        }
        let wanted = base.concatenating(CGAffineTransform(translationX: 0, y: dy))
        if stack.transform != wanted {
            stack.transform = wanted
            changed = true
        }
        if changed {
            // 宽度刚变 ⇒ 让栈当场重排（进度条 / 传输行要跟着缩），后面几件量位置才量得对。
            stack.layoutIfNeeded()
            NowPlayingPageOverlay.reapply()
        }
        logLandscapeLayoutIfNeeded(layout, stack: stack, in: page)
        return changed
    }

    /// 只在封面尺寸**真的变了**时报：转一次屏、折一次工具行各一行，够用又不刷屏。
    private static func logLandscapeLayoutIfNeeded(
        _ layout: LandscapeLayout,
        stack: UIView,
        in page: UIView
    ) {
        guard abs(layout.cover.width - loggedLandscapeCover) > 0.5 else { return }
        loggedLandscapeCover = layout.cover.width
        let rect = NowPlayingLyricsPlate.untransformed(stack, in: page)
        let placed = stack.convert(stack.bounds, to: page)
        writeDebugLog(
            "[\(logTag)] landscape two columns — page \(Int(page.bounds.width))×\(Int(page.bounds.height))"
                + ", column \(Int(layout.column.minX)),\(Int(layout.column.minY))"
                + " \(Int(layout.column.width))×\(Int(layout.column.height))"
                + ", cover \(Int(layout.cover.width))pt square r="
                + String(format: "%.1f", LayoutGeometry.artworkCornerRadius(side: layout.cover.width))
                + " continuous at y \(Int(layout.cover.maxY))"
                + ", lyrics \(Int(layout.lyrics.minX))…\(Int(layout.lyrics.maxX))"
                + "; stack \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))"
                + " (content \(Int(layout.stackContentHeight)))"
                + " → \(Int(layout.column.width + layout.stackInset * 2)) wide"
                + ", placed \(Int(placed.minX)),\(Int(placed.minY))"
                + "…\(Int(placed.maxY))"
        )
        // 一次性诊断：那个盒子的宽度 / 高度是被哪几条约束钉住的。
        //
        // 它现在**改不动** —— 写 `bounds.size` 与 999 优先级的 pin 都留不住，盒子一直是 272×240；
        // 而封面能不能长大，取决于能不能把它的高度接到手上。把约束列出来，下次照它改。
        if !didLogLandscapeStackConstraints {
            didLogLandscapeStackConstraints = true
            var found: [String] = []
            let candidates = stack.constraints + (stack.superview?.constraints ?? [])
            for constraint in candidates {
                let first = constraint.firstItem as? UIView
                let second = constraint.secondItem as? UIView
                guard first === stack || second === stack else { continue }
                found.append(
                    "\(constraint.firstAttribute.rawValue)/\(constraint.secondAttribute.rawValue)"
                        + " p=\(Int(constraint.priority.rawValue)) c=\(Int(constraint.constant))"
                )
            }
            writeDebugLog(
                "[\(logTag)] landscape — bottom stack box"
                    + " \(Int(stack.bounds.width))×\(Int(stack.bounds.height))"
                    + ", \(found.count) constraint(s): \(found.joined(separator: ", "))"
            )
        }
    }

    private static var didLogLandscapeStackConstraints = false

    /// 把那一坨的宽度与左线**交给约束**。
    ///
    /// 为什么不能只写 `bounds`：Spotify 的进度时间每秒都在改字，一次布局回合就会按原来的
    /// 约束把 `npv.bottomStackView` 的宽度解回横屏原生值 ⇒ 左栏每秒"呼吸"一次。
    /// 这里把**只与它自己横向几何有关**的那几条原生约束压低到 998（不删、竖向一条不碰），
    /// 再挂上我们的 `leading` + `width`（999）；收尾时按原优先级写回、拆掉我们的两条。
    ///
    /// 找不到任何横向约束（帧布局）就不接管 —— 那时 `bounds` 写入本来就能留住。
    private static func pinLandscapeStackWidth(
        _ stack: UIView,
        width: CGFloat,
        left: CGFloat,
        in page: UIView
    ) {
        guard let superview = stack.superview, superview.bounds.minX == 0 else { return }

        let horizontal: [NSLayoutConstraint.Attribute] = [
            .leading, .trailing, .centerX, .centerXWithinMargins,
            .leadingMargin, .trailingMargin, .width,
        ]
        func lower(_ constraints: [NSLayoutConstraint]) {
            for constraint in constraints {
                let involves = (constraint.firstItem as? UIView) === stack
                    || (constraint.secondItem as? UIView) === stack
                guard involves else { continue }
                guard horizontal.contains(constraint.firstAttribute)
                    || horizontal.contains(constraint.secondAttribute) else { continue }
                guard constraint.priority > UILayoutPriority(998) else { continue }
                guard !landscapeLoweredConstraints.contains(where: { $0.constraint === constraint })
                else { continue }
                landscapeLoweredConstraints.append((constraint, constraint.priority))
                constraint.priority = UILayoutPriority(998)
            }
        }
        func lowerAroundStack() {
            lower(stack.constraints)
            var node: UIView? = superview
            var levels = 0
            while let current = node, levels < 4 {
                lower(current.constraints)
                node = current.superview
                levels += 1
            }
        }

        if landscapePinnedStack === stack,
           abs(landscapePinnedWidth - width) < 0.5,
           abs(landscapePinnedLeft - left) < 0.5 {
            // 已经接管：只补扫这一拍新出现的横向约束（换页 / 换歌时 Spotify 会重建一批）。
            lowerAroundStack()
            return
        }
        unpinLandscapeStackWidth()
        lowerAroundStack()
        guard !landscapeLoweredConstraints.isEmpty else { return }

        let leftInSuperview = superview.convert(CGPoint(x: left, y: 0), from: page).x
        let leading = stack.leadingAnchor.constraint(
            equalTo: superview.leadingAnchor,
            constant: leftInSuperview
        )
        leading.priority = UILayoutPriority(999)
        let widthPin = stack.widthAnchor.constraint(equalToConstant: width)
        widthPin.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([leading, widthPin])
        landscapeOwnConstraints = [leading, widthPin]
        landscapePinnedStack = stack
        landscapePinnedWidth = width
        landscapePinnedLeft = left
    }

    private static func unpinLandscapeStackWidth() {
        for constraint in landscapeOwnConstraints where constraint.isActive {
            constraint.isActive = false
        }
        landscapeOwnConstraints = []
        for entry in landscapeLoweredConstraints where entry.constraint.priority != entry.priority {
            entry.constraint.priority = entry.priority
        }
        landscapeLoweredConstraints = []
        landscapePinnedStack = nil
        landscapePinnedWidth = 0
        landscapePinnedLeft = 0
    }

    /// 把那一坨的宽度 / 横位写回原样（转回竖屏、离开页面、关开关时）。
    private static func restoreLandscapeStackIfNeeded() {
        unpinLandscapeStackWidth()
        guard let stack = landscapeNarrowedStack else { return }
        if let width = landscapeStackOriginalWidth, abs(stack.bounds.width - width) > 0.5 {
            stack.bounds.size.width = width
        }
        if let centerX = landscapeStackOriginalCenterX, abs(stack.center.x - centerX) > 0.5 {
            stack.center = CGPoint(x: centerX, y: stack.center.y)
        }
        landscapeNarrowedStack = nil
        landscapeStackOriginalWidth = nil
        landscapeStackOriginalCenterX = nil
    }

    /// 横屏两栏里那颗「收藏 ✓」没有位置：原生把它浮在**内容右上**，横过来正好落在歌词栏里。
    /// 只藏 `alpha` 并记原值（收藏本身还在 ⋯ 菜单里），转回竖屏 / 收尾写回。
    private static weak var landscapeLikeButton: UIView?
    private static var landscapeLikeButtonAlpha: CGFloat?

    private static func hideLandscapeFloatingChrome(in page: UIView) {
        // 认下来的那一颗还在 ⇒ 不再整页 BFS（这条每 0.3s 一拍）。
        if let existing = landscapeLikeButton, existing.window != nil,
           isControlOnPage(existing, in: page, requireAlpha: false, horizontalMargin: 0) {
            if existing.alpha != 0 { existing.alpha = 0 }
            return
        }
        guard let like = visibleView(identifier: "Components.UI.AddToButton", in: page) else {
            restoreLandscapeFloatingChrome()
            return
        }
        if landscapeLikeButton !== like {
            restoreLandscapeFloatingChrome()
            landscapeLikeButton = like
            landscapeLikeButtonAlpha = like.alpha > 0.01 ? like.alpha : 1
        }
        if like.alpha != 0 { like.alpha = 0 }
    }

    private static func restoreLandscapeFloatingChrome() {
        if let like = landscapeLikeButton, let alpha = landscapeLikeButtonAlpha,
           like.alpha != alpha {
            like.alpha = alpha
        }
        landscapeLikeButton = nil
        landscapeLikeButtonAlpha = nil
    }

    // MARK: - 布局

    @discardableResult
    private static func layout(in page: UIView) -> Bool {
        var changed = false
        // 只读探针：这一次进播放页把队列模型的入口/元素字段问一遍（日志记录关着时零动作）。
        QueueModelProbe.probePlayerIfNeeded()
        // 横屏：整页的宽高已经调过来了 ⇒ 先进"页内歌词"，后面的每一拍都按新模式摆。
        // 必须排在 `placeBottomStack` 之前：底排的偏移量在横屏下要收回去（见
        // `bottomStackOffset(in:)`），晚一步就会先按 -55pt 摆一次再改回来。
        syncLandscapeMode(in: page)
        // 横屏右栏又宽又矮 ⇒ 歌词换横屏档：字号按宽度给大、块距按高度收紧
        // （见 `LyricsTypographyScale.landscape`）。
        // 每拍写一次：宿主 `update` 在布局参数没变时会提前 return，靠这个全局值让
        // SwiftUI 的 body 下一次求值就换档（旋转后不用等换歌）。
        lyricsUsesLandscapeDensity = isLandscapeTwoColumn(page)
        // 封面壳还没认出来时也要让"元数据封面"开始加载（它不依赖壳）。
        if let trackId = NowPlayingLyricsPlate.currentTrackId() {
            refreshMetadataArtwork(trackId: trackId)
            // 换歌时清掉卡拉OK的环形缓冲：上一首的尾巴不能播进下一首。
            if trackId != karaokeTrackId {
                karaokeTrackId = trackId
                if KaraokeEngine.isEnabled {
                    KaraokeEngine.reset()
                }
            }
        }
        // **先摆不依赖封面壳的那几行**：换歌 / 关歌词的头一两拍，新的封面 cell 还没挂到
        // 页面上（`resolvedShell` 返回 nil），若"先 resolve 封面、拿不到就 return"，
        // 标题行根本不回来、底排也不重排。这几样只认控件自己的 id，与封面无关。
        //
        // ⚠️ 顺序不能动：`placeBottomStack` 的 -55pt 是 `placeTitleRow` 量自然位置的
        // 前提（标题行就长在这个 stack 里）。
        let ownLandscapePage = landscapePageGeometry(in: page) != nil
        // 先收：转回竖屏时底排被我们整块按着，`bottomStackView` 那道"看得见"的闸门会认不出它，
        // 晚一拍收就要在竖屏里等一拍才把 -55pt 抬回去。收完再 `placeBottomStack` 才接得上。
        if !ownLandscapePage {
            clearLandscapePage()
        }
        if placeBottomStack(in: page) { changed = true }
        // 横屏自建页：这一屏的几何与控件（歌名 / 艺人 / 进度 / 传输）都由我们自己摆。
        // ⚠️ 必须排在 `updateLyricsStage` 之前 —— 歌词容器的框取的就是它的 `lyrics`。
        if ownLandscapePage, placeLandscapePage(in: page) { changed = true }
        // 旧的两栏路径：把歌名 / 进度 / 传输三行从底排搬出来自己摆（自建页这一档不跑）。
        if !ownLandscapePage, let layout = landscapeLayout(in: page) {
            if placeLandscapeRows(in: page, layout: layout) { changed = true }
        } else if !ownLandscapePage {
            restoreLandscapeRows()
        }
        if placeTitleRow(in: page) { changed = true }
        // Canvas 页自带的歌词卡 / 页顶歌名压在我们的版式上，每拍按下去。
        if placeCanvasChrome(in: page) { changed = true }
        // `setLyricsMode` 那一拍标题可能还没量到（换歌转场/页面重建）⇒ 它把"亮歌词"挂起；
        // 这里每一拍重试，标题真到缩略图旁边了才铺歌词。自建页那一档不靠原生的标题行
        // （它整块被我们按着），改由 `landscapePageSceneReady` 放行。
        let lyricsCanReveal = ownLandscapePage ? landscapePageSceneReady(in: page) : lyricsSceneReady(in: page)
        if lyricsModeActive, !lyricsModeRevealed, lyricsRevealPending, lyricsCanReveal {
            lyricsRevealPending = false
            lyricsModeRevealed = true
            changed = true
        }
        if placeNavChrome(in: page) { changed = true }
        // 进度条（4pt 轨 + 藏圆钮 + 等宽时间），见 `NowPlayingIOS27+Progress.swift`。
        // 它只换 UISlider 的三张图与两颗标签的字体，不碰几何、不碰手势。
        if placeProgress(in: page) { changed = true }
        // 工具行排成 AM 的三颗（歌词 / 隔空播放 / 队列），见 `NowPlayingIOS27+Footer.swift`。
        // ⚠️ 必须排在传输行前面：循环那颗圆钮是**按我们画的那颗队列字形**定位的。
        if placeFooter(in: page) { changed = true }
        // 页内歌词容器：缩略图下沿 + 16 → 进度条上沿 − 18。它也不依赖封面壳，
        // 封面晚到也要能看词。
        // 开歌词时**等封面缩完再挂**（`lyricsModeRevealed`），否则歌词和宿主第一帧的
        // 深色底会压在那张还没缩小的封面上。
        if lyricsModeActive, lyricsModeRevealed, updateLyricsStage(in: page) { changed = true }
        // 卡拉OK键：只在页内歌词亮出来之后出现。锚点是收藏键（＋ / 绿 ✓）—— 它在
        // 歌词模式里不滚不挪，而标题行是横向滚动的那一条，贴在标题行上的键会被滚过去的
        // 歌名/艺人名扫过。收藏键被藏起来时退回标题行兜底（见 `NowPlayingKaraokeButton`）。
        // 收藏键那一份由 `updateLyricsStage` 认（它要用同一颗登记触摸放行区），存在
        // `lyricsLikeButton` 里，这里不再走第二遍全页 BFS。
        if lyricsModeActive, lyricsModeRevealed {
            NowPlayingKaraokeButton.place(in: page, above: lyricsLikeButton, titleRow: titleRow)
        } else {
            NowPlayingKaraokeButton.remove()
        }
        // 歌词区左下角那块「歌词来源 / 提供者/翻译者」。
        // 收起时保留视图、alpha 归 0（和歌词一起淡出），下一次打开直接淡入。
        if placeLyricsCredit(in: page) { changed = true }
        // 页内歌词时，歌名/艺人那两行只是原生 label，不吃触摸 ——
        // 在它们上面各盖一颗透明按钮（点歌名开专辑、点艺人开艺人页）。
        // ⚠️ 必须排在 `updateLyricsStage` / `placeLyricsCredit` **之后**：歌词宿主每拍都会
        // 把自己的容器 `bringSubviewToFront` 一次，排在它前面的话按钮下一拍就又被压在下面；
        // 排最后才能保证这一拍结束时按钮在最上层（两者不重叠，但层序必须是我们占先）。
        if placeTitleTapTargets(in: page) { changed = true }

        guard let shell = resolvedShell(in: page) else {
            // **别在没图的时候硬留一个洞**。兜底找一次原生封面：
            // · 我们自己已经有东西可画 ⇒ 把兜底那张按下去（避免两张同屏）；
            // · 我们自己什么都没画出来 ⇒ **让原生封面先露着**（宁可这一拍是原生封面，
            //   也不要一片空）。无条件 hideShell 会让原生和我们的都被藏掉。
            //
            // 横屏两栏是例外：Spotify 横过来之后那张原生封面**小得多**（几十 pt 的小方块），
            // 露出来就是屏幕中间一颗"缩水的封面"，比一片模糊底难看得多 ⇒ 照样按下去。
            if let fallback = fallbackCoverShell(in: page) {
                if artworkView != nil || lastArtworkImage != nil || isLandscapeTwoColumn(page) {
                    hideShell(fallback)
                } else {
                    revealShell(fallback)
                }
            }
            // 这一拍没有壳 ⇒ `updateArtwork` 整条不跑。只处理"缩略图长回满屏"那一向的话，
            // **开**歌词那一向（缩成 64pt）就永远没人做 ⇒ 歌词、标题、署名都出来了，
            // 封面还停在整幅帧（"又回溶底"）。两向都走同一条：按当前模式摆好。
            if syncArtworkFrameWithoutShell(in: page) { changed = true }
            if !didLogMissingCover {
                didLogMissingCover = true
                writeDebugLog("[\(logTag)] no on-screen artwork yet — nothing new to draw this tick")
            }
            return changed
        }
        didLogMissingCover = false
        // 认出来了就先按下去（不等 `updateArtwork` 的图）—— 首次进页面时图往往比壳晚一拍，
        // 这一拍不按，屏幕上就是"Spotify 原生大封面闪一下"。
        hideShell(shell)
        artworkShell = shell

        if updateArtwork(shell, in: page) { changed = true }
        // 壳认出来了，`updateArtwork` 仍可能因为量不到整页宿主 / 还没图而提前返回。
        // 模式几何再兜一次 —— 幂等：已经是对的就只做一次比较。
        // ⚠️ 代价是"壳正常"那条路每拍多跑两次 `convert` + 一次 scrim 比较。故意的：
        // `updateArtwork` 的返回值语义是 "changed"，稳态下本来就是 false，拿它当
        // "几何有没有走到"的判据会反过来每拍都去兜底。宁可多两次换算。
        if syncArtworkFrameWithoutShell(in: page) { changed = true }
        if mountField(in: page) { changed = true }
        if !didLogFrames {
            didLogFrames = true
            logFrames(in: page)
        }
        return changed
    }

    /// 页内歌词容器的框（页面坐标）：**缩略图下沿 + 16 → 进度条上沿 − 18**。
    ///
    /// 抽出来是因为「歌词区左下角那行来源」也要贴同一个底边（`placeLyricsCredit`），
    /// 两处各算一份的话改一个数就会错位。
    private static func lyricsStageFrame(in page: UIView) -> CGRect? {
        // 横屏两栏：歌词就是**右栏那一整块**，不再从缩略图与进度条之间挤。
        if let layout = landscapeLayout(in: page) {
            guard layout.lyrics.width > 80, layout.lyrics.height > 80 else { return nil }
            var frame = layout.lyrics
            // 传输行搬到页面底部之后，歌词不再铺到它下面（那一块留给按钮与来源）。
            if let row = landscapeTransportFrame, row.minY - 12 > frame.minY + 80 {
                frame.size.height = row.minY - 12 - frame.minY
            }
            return frame
        }
        // 进度条也必须找**当前可见页**那一份 —— pager 里相邻页的副本在 y≈-413，
        // 用它算出来的高度是负数 ⇒ `guard bottom - top > 80` 永远不过，歌词容器就永远不铺。
        // 见 `progressUnit(in:)`。
        guard let progress = progressUnit(in: page) else { return nil }
        let progressRect = progress.convert(progress.bounds, to: page)
        let thumb = lyricsThumbFrame(in: page)
        let top = thumb.maxY + Self.lyricsStageTopGap
        let bottom = progressRect.minY - Self.lyricsStageBottomGap
        guard bottom - top > 80 else { return nil }
        return CGRect(
            x: Self.lyricsStageSideInset,
            y: top,
            width: page.bounds.width - Self.lyricsStageSideInset * 2,
            height: bottom - top
        )
    }

    /// 页内歌词**内容容器**的框：完整 stage 再扣掉底部署名的 50pt。
    ///
    /// 署名在 stage 的下沿，而歌词滚到底时最后一行/译文也会落到那里。容器缩短后，
    /// 署名落在容器**下面**、进度条上面，两者不再共用一块区域
    /// （`placeLyricsCredit` 仍按完整 stage 定位）。
    private static func lyricsContainerFrame(in page: UIView) -> CGRect? {
        guard var frame = lyricsStageFrame(in: page) else { return nil }
        guard frame.height - Self.lyricsCreditReserve > 120 else { return frame }
        frame.size.height -= Self.lyricsCreditReserve
        return frame
    }

    /// 页内歌词的容器。只铺歌词（`mountLyricsOnly`），不碰控件条 / 底部按钮。
    @discardableResult
    private static func updateLyricsStage(in page: UIView) -> Bool {
        // 标题还没挪到缩略图旁边时**不要铺** —— 容器会盖住还留在原生 y=550 的歌名/艺人。
        // 把"已露面"退回去、下一拍标题到位后重新淡入；署名也跟着 alpha 0，不会单独飘着。
        //
        // 横屏自建页那一档例外：歌名是我们自己画的，原生那一坨整块被按着 ⇒ `titleRowPlaced`
        // 永远不过，这里改看"我们自己的封面在不在页上"。
        let ownLandscapePage = landscapePageGeometry(in: page) != nil
        let placed = ownLandscapePage ? landscapePageSceneReady(in: page) : titleRowPlaced(in: page)
        guard placed else {
            if lyricsModeRevealed {
                lyricsModeRevealed = false
                lyricsRevealPending = true
            }
            if NowPlayingLyricsPlate.lastContainer != nil {
                NowPlayingLyricsPlate.unmountLyricsOnly()
            }
            return false
        }
        guard let frame = lyricsContainerFrame(in: page) else {
            NowPlayingLyricsPlate.unmountLyricsOnly()
            return false
        }
        let mounted = NowPlayingLyricsPlate.mountLyricsOnly(in: page, frame: frame)
        // 歌词容器一直伸到进度条上沿（587），而收藏键（AddToButton）在 348,549,48×48
        // —— 它的上半截落在容器里，`NowPlayingLyricsContainerView` 又只在底部那一条放行
        // 触摸 ⇒ 点 ✓ 被容器吃掉。这里把收藏键的框登记成"放行区"。
        //
        // 横屏两栏里同一件事发生在**右上角那颗 ⋯** 身上：右栏从页面顶端（y=16）开始，
        // 而 ⋯ 就在导航条最右边 —— 它整颗落在歌词容器的命中范围里，触摸被容器吃掉。
        // 导航 chrome 的框也一起放行。
        if mounted,
           let container = NowPlayingLyricsPlate.lastContainer as? NowPlayingLyricsContainerView {
            var passThrough: [CGRect] = []
            // 收藏键贴着右边缘（348…396），默认 20% 闸门会把它筛掉；
            // pager 里还有相邻页的副本 ⇒ 用 visibleView（margin 0）只认当前页那一颗。
            if let like = visibleView(identifier: "Components.UI.AddToButton", in: page) {
                lyricsLikeButton = like
                let rect = like.convert(like.bounds, to: page).insetBy(dx: -6, dy: -6)
                passThrough.append(container.convert(rect, from: page))
            }
            // 竖屏的歌词区在导航条下面，不会碰到它们 ⇒ 只在横屏查（省两次全页 BFS）。
            let chromeIdentifiers: [String] = isLandscapePage(page)
                ? [contextMenuIdentifier, NowPlayingLyricsPlate.minimizeButtonIdentifier]
                : []
            for identifier in chromeIdentifiers {
                guard let chrome = visibleView(
                    identifier: identifier,
                    in: page,
                    requireAlpha: false,
                    horizontalMargin: 0
                ) else { continue }
                let rect = chrome.convert(chrome.bounds, to: page).insetBy(dx: -4, dy: -4)
                passThrough.append(container.convert(rect, from: page))
            }
            if container.passThroughRects != passThrough {
                container.passThroughRects = passThrough
            }
        }
        return mounted
    }

    /// 兜底找原生封面壳：**不要求"在屏中间"、也不看 alpha**。
    ///
    /// 换歌转场里，新封面恰好是这两个判据都会把它筛掉的时刻（`visibleCover` 认 `alpha > 0.01`，
    /// 而 Spotify 的新封面对象先以 `alpha = 0` 出现）。这里只认 id + 尺寸够大。
    private static func fallbackCoverShell(in page: UIView) -> UIView? {
        var roots: [UIView] = [page]
        if let list = NowPlayingLyricsPlate.findByIdentifier(
            NowPlayingLyricsPlate.listIdentifier, in: page
        ) {
            roots.append(list)
        }
        for root in roots {
            var queue: [UIView] = [root]
            var visited = 0
            while !queue.isEmpty, visited < 2000 {
                let view = queue.removeFirst()
                visited += 1
                queue.append(contentsOf: view.subviews)
                guard view.accessibilityIdentifier == NowPlayingLyricsPlate.coverImageIdentifier
                else { continue }
                let rect = view.convert(view.bounds, to: page)
                guard rect.width >= 200, rect.height >= 200 else { continue }
                return view
            }
        }
        return nil
    }

    /// 这一拍该用哪张封面。
    ///
    /// 1. **先认自己画过的那张**：我们把原生壳 `alpha = 0` 之后，`visibleCover` 的判据
    /// （`alpha > 0.01 || isHiddenByUs`）不再认它 —— 只靠它每拍都会早退。
    /// 2. **挡住"挑到离屏那张"**：横向翻页转场中途会出现 `at 399,161` / `at -138252,161`
    /// 这种格子，画进去等于屏幕上什么都没有。
    private static func resolvedShell(in page: UIView) -> UIView? {
        // Canvas 页先认这一格里的封面壳：记忆里的 `artworkShell` 可能还是上一页（旧封面格）
        // 的那一张，而 Canvas 格里的图被 Spotify 按成了 alpha 0、`visibleCover` 也认不出来。
        if canvasCell != nil, let shell = canvasArtworkShell(in: page) {
            return shell
        }
        if let shell = artworkShell, shell.window != nil,
           isControlOnPage(shell, in: page, requireAlpha: false),
           isNowPlayingCoverCell(shell) {
            return shell
        }
        guard let list = visibleList(in: page),
              let picked = NowPlayingLyricsPlate.visibleCover(in: list, page: page),
              isControlOnPage(picked, in: page, requireAlpha: false) else {
            // 竖屏那张 366pt 的封面在这里认不出来（横屏它是小的），退回按"封面 cell 里那张"
            // 找一次 —— 否则换歌换了个新 cell 之后，我们的封面既没有宿主、也没人去按掉它。
            return smallLandscapeShell(in: page)
        }
        return picked
    }

    /// 横屏两栏里 Spotify 的封面（门槛降到 `landscapeCoverMinimumSide`）。
    ///
    /// 只认**听歌页封面 cell 里**那几张 `Encore.ImageView`：这个 id 全 App 都有，
    /// 单靠尺寸会挑到 48pt 的图标（`visibleCover` 的 200pt 就是为这个设的）。
    private static func smallLandscapeShell(in page: UIView) -> UIView? {
        guard isLandscapeTwoColumn(page) else { return nil }
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == NowPlayingLyricsPlate.coverImageIdentifier,
               view.bounds.width >= landscapeCoverMinimumSide,
               !view.isHidden,
               view.window != nil,
               view.alpha > 0.01 || NowPlayingLyricsPlate.isHiddenByUs(view),
               isNowPlayingCoverCell(view),
               isControlOnPage(view, in: page, requireAlpha: false, horizontalMargin: 0) {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 当前页的 `listIdentifier` 那一份（pager 里相邻页还有一份，不能拿错）。
    private static func visibleList(in page: UIView) -> UIView? {
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == NowPlayingLyricsPlate.listIdentifier,
               isControlOnPage(view, in: page, requireAlpha: false) {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 这个控件是不是**当前可见的那一页**上的。
    ///
    /// 听歌页的 pager 里会同时留着相邻页的 cell，`findByIdentifier` 的 BFS 经常先撞上
    /// **离屏**那一页的 `npv.bottomStackView`（`-413…-413`，而屏幕上那一份在 4,543）。
    /// 结果是我们搬了离屏的标题/底排，屏幕上的歌名/封面不动；`lyricsSceneReady`
    /// 又永远等不到，歌词一直 `deferred`。所有"按 id 找控件"的地方都必须过这一道。
    static func isControlOnPage(
        _ view: UIView,
        in page: UIView,
        requireAlpha: Bool = true,
        horizontalMargin: CGFloat = 0.2
    ) -> Bool {
        guard view.window != nil, !view.isHidden else { return false }
        if requireAlpha, view.alpha <= 0.01 { return false }
        let rect = view.convert(view.bounds, to: page)
        guard rect.width > 1, rect.height > 1 else { return false }
        let minX = page.bounds.width * horizontalMargin
        let maxX = page.bounds.width * (1 - horizontalMargin)
        return rect.midX > minX
            && rect.midX < maxX
            && rect.midY > 0
            && rect.midY < page.bounds.height
    }

    /// 全页 BFS，只返回**当前可见页**上的那一个（pager 里相邻页的副本会被跳过）。
    ///
    /// `horizontalMargin` 默认 0：只要求中线落在页面横向范围内。贴边的小控件
    /// （底排三颗、收藏 ✓）用默认的 20% 闸门会被全部筛掉 —— 见 `footerControl`。
    static func visibleView(
        identifier: String,
        in page: UIView,
        requireAlpha: Bool = false,
        horizontalMargin: CGFloat = 0,
        limit: Int = 3000
    ) -> UIView? {
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < limit {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == identifier,
               isControlOnPage(
                   view,
                   in: page,
                   requireAlpha: requireAlpha,
                   horizontalMargin: horizontalMargin
               ) {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 把这一首**元数据里的专辑封面**取回来（异步、按曲目 id 缓存）。
    ///
    /// 为什么不能只信播放页 contentlayer 里的那张图：那里有时候是 Canvas / 艺人图，
    /// 不是专辑封面。
    /// `SPTPlayerTrack.metadata["image_url"]` 是这首曲目的专辑封面，
    /// `LyricsArtworkResolver` 已经把它翻译成 `i.scdn.co` 地址（歌词背景在用同一条链）。
    private static func refreshMetadataArtwork(trackId: String) {
        // 本地文件没有曲目 id，也没有 CDN 地址：封面只能从导入的那份文件里读。
        // 这一支必须走在 `trackId` 的空值判断之前 —— 本地曲目的 id 就是空串。
        if let track = eeveeCurrentTrack(),
           LocalTrackMetadata.isLocal(metadata: track.metadata()) {
            let info = LocalTrackMetadata.shared.info(for: track)
            let key = info?.identifier ?? trackId
            if key != metadataArtworkTrackId {
                metadataArtworkTrackId = key
                metadataArtworkImage = nil
                metadataArtworkLoading = false
                metadataArtworkAttempts = 0
            }
            if metadataArtworkImage == nil, let artwork = info?.artwork {
                metadataArtworkImage = artwork
                rememberMetadataArtwork(artwork, for: key)
                return
            }
            // 文件里没有内嵌封面：手填了 Spotify 曲目 id 的用户还有一档 CDN 封面。
            if metadataArtworkImage == nil, let id = info?.spotifyTrackID,
               let url = LocalTrackArtwork.coverURL(for: id) {
                metadataArtworkLoading = true
                URLSession.shared.dataTask(with: url) { data, _, _ in
                    let image = data.flatMap { UIImage(data: $0) }
                    DispatchQueue.main.async {
                        guard metadataArtworkTrackId == key else { return }
                        metadataArtworkLoading = false
                        guard let image else { return }
                        metadataArtworkImage = image
                        rememberMetadataArtwork(image, for: key)
                        if let page = lastPage, page.window != nil {
                            _ = layout(in: page)
                        }
                    }
                }.resume()
            }
            return
        }

        if trackId != metadataArtworkTrackId {
            metadataArtworkTrackId = trackId
            metadataArtworkImage = nil
            metadataArtworkLoading = false
            metadataArtworkAttempts = 0
        }
        guard !trackId.isEmpty,
              !metadataArtworkLoading,
              metadataArtworkImage == nil else { return }
        if let cached = metadataArtworkCache[trackId] {
            metadataArtworkImage = cached
            return
        }
        // 最多试 6 次（≈1.8s）：metadata 有时比播放器晚一两拍才就绪，失败也不无限刷。
        guard metadataArtworkAttempts < 6,
              let track = statefulPlayer?.currentTrack(),
              let url = LyricsArtworkResolver.artworkURL(for: track) else { return }
        metadataArtworkAttempts += 1
        metadataArtworkLoading = true
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let image = data.flatMap { UIImage(data: $0) }
            DispatchQueue.main.async {
                guard metadataArtworkTrackId == trackId else { return }
                metadataArtworkLoading = false
                guard let image else { return }
                metadataArtworkImage = image
                metadataArtworkCache[trackId] = image
                metadataArtworkOrder.append(trackId)
                while metadataArtworkOrder.count > metadataArtworkCacheLimit {
                    metadataArtworkCache.removeValue(forKey: metadataArtworkOrder.removeFirst())
                }
                // 图到了：下一拍就把它画上去（壳里的图只当兜底）。
                if let page = lastPage, page.window != nil {
                    _ = layout(in: page)
                }
            }
        }.resume()
    }

    /// 记住这一首的封面（按曲目键，超出上限先丢最早的）。
    private static func rememberMetadataArtwork(_ image: UIImage, for key: String) {
        metadataArtworkCache[key] = image
        metadataArtworkOrder.append(key)
        while metadataArtworkOrder.count > metadataArtworkCacheLimit {
            metadataArtworkCache.removeValue(forKey: metadataArtworkOrder.removeFirst())
        }
    }

    /// 把封面壳摆上去 —— 有图就画我们的、把原生的按下去；
    /// 没图就让原生那张先露着（**绝不空白**）。
    @discardableResult
    private static func updateArtwork(_ shell: UIView, in page: UIView) -> Bool {
        // 这颗壳可能正是我们为了藏原生封面而按成 alpha = 0 的那一颗；不能因为
        // “它透明”就拒绝它，否则封面永远画不上、歌词闸门永远不过。
        guard isControlOnPage(shell, in: page, requireAlpha: false) else { return false }
        artworkShell = shell
        let trackId = NowPlayingLyricsPlate.currentTrackId() ?? ""
        let trackChanged = trackId != lastTrackId
        // 先确保这一首的**元数据封面**在取（或已取到）。
        refreshMetadataArtwork(trackId: trackId)

        // **优先用元数据里的专辑封面**。播放页 contentlayer 里有时候摆的是 Canvas 帧 /
        // 艺人图（`firstImage(in: shell)` 会把它当成封面，field 也跟着错），而
        // `SPTPlayerTrack.metadata["image_url"]` 才是这首的专辑封面。
        // 壳里的图只负责"元数据图还没到的那一两拍"兜底。
        var image: UIImage? = metadataArtworkImage
        if image == nil {
            image = NowPlayingLyricsPlate.firstImage(in: shell)
        }
        if image == nil {
            image = lastArtworkImage
        }
        // 本地文件没有内嵌封面、也还没填曲目 id：给一张按「歌名 + 艺人」算出来的渐变，
        // 否则这一页的底（同一张图放大模糊）就是纯黑。手填 id 的 CDN 封面到了会覆盖它。
        if image == nil, let local = LocalTrackMetadata.shared.info(for: eeveeCurrentTrack()) {
            image = LocalTrackArtwork.placeholder(
                title: local.title ?? "",
                artist: local.artist ?? ""
            )
        }
        if image == nil {
            if trackChanged {
                // 不能 `revealShells` 把原生封面放出来等图 —— "等图"的那一两拍正是
                // 露出来的那张原生大封面。**保持按下去**，露我们自己的背景 field；
                // 图一到下一拍就画上来。
                return false
            }
            // 刚进页面的头几拍：允许缓存兜底（那时还没有"上一首"的问题）。
            image = NowPlayingLyricsPlate.rememberArtworkIfNeeded(in: page)
        }

        guard let image, let host = fullPageAncestor(of: shell, in: page),
              isControlOnPage(host, in: page) else {
            // **不要把上一拍画上去的那张藏起来**。
            //
            // 这里若 `artworkView?.isHidden = true`，换歌时新的 cell 还没量到宿主，
            // 我们的封面被藏掉、原生壳又早被 `coverDidLayOut` 按成 0 ⇒ 屏幕上没有专辑图。
            // 保留我们那张（旧图也是同一张专辑的图），只把原生壳按下去；等宿主出现再换新图。
            if artworkView == nil {
                // 我们自己**一张都没有**：让原生封面先露着，别留洞。
                revealShell(shell)
            } else {
                hideShell(shell)
                if !didLogArtworkHold {
                    didLogArtworkHold = true
                    writeDebugLog(
                        "[\(logTag)] cover host not ready — keeping the previous artwork"
                            + " instead of hiding it (no hole)"
                    )
                }
            }
            return false
        }

        let imageView: UIImageView
        if let existing = artworkView, let currentHost = artworkHost,
           existing.superview === host, currentHost === host {
            imageView = existing
        } else {
            teardownArtwork()
            let view = UIImageView(frame: .zero)
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            view.isUserInteractionEnabled = false
            view.accessibilityIdentifier = "eevee-ios27-artwork"
            host.addSubview(view)
            artworkHost = host
            artworkView = view
            imageView = view
        }

        var changed = false
        if imageView.isHidden {
            imageView.isHidden = false
            changed = true
        }
        if trackId != lastTrackId || imageView.image !== image {
            // 换歌那一拍：封面与背景（field）用**同一段时长**交叉淡入。
            //
            // 只换图不淡的话，用户看到的是"封面硬切、底色还在渐显" —— 那一下就跳一下，
            // 而且会被读成"页面抖了"，其实只是两件东西不同步。首帧（还没有旧图）不用淡。
            let crossFading = imageView.image != nil && trackId != lastTrackId
            let applyImage: () -> Void = { imageView.image = image }
            if crossFading {
                UIView.transition(
                    with: imageView,
                    duration: fieldCrossFadeDuration,
                    options: [.transitionCrossDissolve, .allowUserInteraction],
                    animations: applyImage
                )
            } else {
                applyImage()
            }
            // 缓存"上一次画上去的那张"：换歌时新图没到，就靠它顶着（见上面 `lastArtworkImage` 的说明）。
            lastArtworkImage = image
            lastTrackId = trackId
            changed = true
            if !didLogArtwork {
                didLogArtwork = true
                writeDebugLog(
                    "[\(logTag)] artwork up — \(Int(image.size.width))×\(Int(image.size.height))"
                        + " in \(NSStringFromClass(type(of: host)))"
                )
            }
        }

        // 封面画多大、什么形状：几何见 `artworkFrame(in:host:)`，形状见 `applyArtworkMode(to:)`。
        // ⚠️ 先改 frame 再换形状：下沿那条淡出 mask 的 frame 是照 `bounds` 算的，
        // 反过来会让 mask 慢一拍（收起/展开的那一段看得见）。
        if let wanted = artworkFrame(in: page, host: host), imageView.frame != wanted {
            imageView.frame = wanted
            changed = true
        }
        if applyArtworkMode(to: imageView, in: page) { changed = true }
        // 动效封面（见 `NowPlayingMotionArtwork`）：同一张封面上再铺一层短片。
        // ⚠️ 必须排在 frame / 形状之后 —— 它跟着 `imageView.bounds` 走，先铺就会慢一拍。
        syncMotionArtwork(on: imageView)
        // 一次性诊断：封面到底被放在哪、宿主多大 —— 用来区分是宿主坐标还是帧子算错。
        if !didLogArtworkFrame {
            didLogArtworkFrame = true
            let placed = imageView.frame
            writeDebugLog(
                "[\(logTag)] artwork frame — \(Int(placed.minX)),\(Int(placed.minY))"
                    + " \(Int(placed.width))×\(Int(placed.height))"
                    + " · host \(Int(host.bounds.width))×\(Int(host.bounds.height))"
                    + " · page \(Int(page.bounds.width))×\(Int(page.bounds.height))"
            )
        }
        // 我们的封面在原生那张**上面**（同一个 cell 里），原生那张必须按下去。
        hideShell(shell)
        return changed
    }

    /// 动效封面：把这一首的 Apple 短片铺在**同一张**封面上（见 `NowPlayingMotionArtwork`）。
    ///
    /// 每拍调、幂等：换歌才换素材，其余时候只是一次字符串比较 + 一次 `play()` 检查。
    /// 页内歌词的 64pt 缩略图**不播**（AM 那里也是静帧，而且 64pt 播一段 1080p 短片纯属浪费）。
    private static func syncMotionArtwork(on imageView: UIImageView) {
        NowPlayingMotionArtwork.attach(
            to: imageView,
            track: NowPlayingMotionArtwork.currentTrack(),
            expanded: !lyricsModeActive
        )
    }

    /// **满幅**那张封面的 frame（页面坐标 → 宿主坐标）：宽 = 页宽、高 = 页高的 58%
    /// （AM 的竖长裁切，见 `artworkHeightRatio` / `artworkMaxAspect`）。
    ///
    /// 单独抽出来是给「化开层」（`beginLyricsDissolve`）用的：它要的永远是满幅，
    /// 而那时 `lyricsModeActive` 已是 true —— 直接调 `artworkFrame` 会拿到 64pt。
    private static func fullBleedArtworkFrame(in page: UIView, host: UIView) -> CGRect {
        let coverWidth = page.bounds.width
        let coverHeight = max(
            coverWidth,
            min(page.bounds.height * Self.artworkHeightRatio, coverWidth * Self.artworkMaxAspect)
        )
        return host.convert(CGRect(x: 0, y: 0, width: coverWidth, height: coverHeight), from: page)
    }

    /// 封面在**当前模式**下的 frame（宿主坐标）。返回 nil = 这一拍**先别动**。
    ///
    /// · 普通：`fullBleedArtworkFrame`（**宽 = 页宽，高 = 页高的 58%**）；
    /// · 页内歌词模式：左上角 **64pt 缩略图**；
    /// · 横屏两栏：左栏顶部那个方块。而横屏的几何在换歌 / 换页那一拍会量不到
    ///   （`npv.bottomStackView` 换对象）—— 这一拍**绝不能退回 64pt 缩略图**：
    ///   那一帧套在横屏上就是"封面缩成左上角一个小方块"，要等下一次量到几何才弹回来。
    ///
    /// 抽出来的理由：`updateArtwork`（有壳）和 `syncArtworkFrameWithoutShell`（没壳）
    /// 必须**用同一份几何**，否则"有壳时缩、没壳时停在上一帧"这种半成品又会回来。
    private static func artworkFrame(in page: UIView, host: UIView) -> CGRect? {
        // 横屏两栏：封面是左栏顶部那个方块（见 `landscapeLayout`）。
        if let layout = landscapeLayout(in: page) {
            return host.convert(layout.cover, from: page)
        }
        if isLandscapeTwoColumn(page) { return nil }
        if lyricsModeActive {
            return host.convert(lyricsThumbFrame(in: page), from: page)
        }
        return fullBleedArtworkFrame(in: page, host: host)
    }

    /// 让一张**已经画出来的**封面服从当前模式：满幅 ⇄ 方块缩略图，
    /// 连同圆角 / 裁剪 / 下沿淡出 mask 一起换（三样必须同进同退）。
    @discardableResult
    private static func applyArtworkMode(to imageView: UIImageView, in page: UIView) -> Bool {
        // 横屏两栏的封面也是方块那一档（圆角 + 裁剪，不铺满）。
        let landscape = landscapeLayout(in: page)
        // 横屏两栏的几何这一拍量不到（换歌那一拍）：形状也先别动 ——
        // 否则会退回 8pt 的缩略图圆角，而封面还停在左栏那个方块上。
        if isLandscapeTwoColumn(page), landscape == nil { return false }
        let compact = lyricsModeActive || landscape != nil
        var changed = false
        if compact {
            // 圆角按**边长**取：横屏那个方块比竖屏的 64pt 缩略图大得多，写死 8pt 会让它
            // 看起来像没切角（8pt 在 127pt 上是 6%，在 64pt 上是 12.5%）。
            let radius = landscape != nil
                ? LayoutGeometry.artworkCornerRadius(side: imageView.bounds.width)
                : Self.lyricsThumbCorner
            if imageView.layer.cornerRadius != radius {
                imageView.layer.cornerRadius = radius
                changed = true
            }
            if imageView.layer.cornerCurve != .continuous {
                imageView.layer.cornerCurve = .continuous
                changed = true
            }
            noteCoverCornerOnce(
                side: imageView.bounds.width,
                radius: radius,
                landscape: landscape != nil
            )
            if !imageView.clipsToBounds {
                imageView.clipsToBounds = true
                changed = true
            }
            if imageView.layer.mask != nil {
                imageView.layer.mask = nil
                // 只摘 `layer.mask` 的话，`artworkMask` 还指着那块 gradient ⇒
                // 收起时 `applyArtworkFadeMask` 以为"已经有 mask"，只改 frame、**不重新挂**，
                // 封面下沿就永远硬切。把账一起清掉。
                artworkMask = nil
                changed = true
            }
        } else {
            if imageView.layer.cornerRadius != 0 {
                imageView.layer.cornerRadius = 0
                changed = true
            }
            if imageView.clipsToBounds {
                imageView.clipsToBounds = false
                changed = true
            }
            // mask 可能在歌词模式里被摘掉，必须按身份重新挂。
            if applyArtworkFadeMask(to: imageView) { changed = true }
        }
        return changed
    }

    /// 只报一次：封面实际的形状参数（半径跟着边长走，一行就能对上落点）。
    private static func noteCoverCornerOnce(side: CGFloat, radius: CGFloat, landscape: Bool) {
        guard !didLogCoverCorner, side > 1 else { return }
        didLogCoverCorner = true
        writeDebugLog(
            "[\(logTag)] cover corner — \(Int(side.rounded()))pt square,"
                + " r=\(String(format: "%.1f", radius)) continuous curve"
                + (landscape ? " (landscape column)" : " (lyrics thumbnail)")
        )
    }

    // MARK: - 音频律动（`AudioReactiveEngine` 每 30Hz 调一次）
    //
    // 只动**我们自己的**两样东西：封面的 `layer` 仿射变换、field 模糊底的 alpha。
    //
    // ⚠️ 刻意不用 `UIView.transform`：这一页的几何全是"`frame` 跟想要的值比"
    // （`updateArtwork` / `syncArtworkFrameWithoutShell`），而 `transform` 会让 `frame`
    // 读回缩放后的包围盒 ⇒ 每拍都判成"帧变了"、重设一次，封面会抖。
    // `layer` 上的变换不参与 `UIView.frame` 的计算，几何那一套完全不受影响。
    private static weak var audioPulseArtwork: UIView?
    private static var audioPulseScale: CGFloat = 1
    private static var audioPulseBreath: CGFloat = 0

    /// 把这一拍的律动幅度落到屏幕上（`scale` 1.0 / `breath` 0 = 静止）。
    ///
    /// 只在**目标值变了**（或换了一张新封面 / 新 field）时才写属性：静止的那些拍一个字节
    /// 都不写，否则 30Hz 会无休止地给图层打脏标记。
    ///
    /// - Returns: 这一拍有没有真的改东西（调用方可以忽略）。
    @discardableResult
    static func applyAudioPulse(scale: CGFloat, breath: CGFloat) -> Bool {
        // 先钳位：算错了宁可不动，也不要把封面放大成一张糊块。
        let targetScale = lyricsModeActive ? 1 : min(max(scale, 1), 1.10)
        let targetBreath = min(max(breath, 0), 1)
        var changed = false

        if let art = artworkView, art.window != nil {
            let newArtwork = audioPulseArtwork !== art
            let newScale = abs(targetScale - audioPulseScale) > 0.0005
            if newArtwork { audioPulseArtwork = art }
            if newScale { audioPulseScale = targetScale }
            if newArtwork || newScale {
                art.layer.setAffineTransform(CGAffineTransform(scaleX: targetScale, y: targetScale))
                changed = true
            }
        } else {
            audioPulseArtwork = nil
        }

        if let backdrop = fieldBackdrop {
            if abs(targetBreath - audioPulseBreath) > 0.005 {
                audioPulseBreath = targetBreath
                // 模糊底的 alpha 跟着低频轻微起伏：压到 1 以下时，下面那层字段色会透一点出来，
                // 整块底看起来在"呼吸"。幅度只到 12%，不会把封面糊成另一种颜色。
                backdrop.alpha = 1 - 0.12 * targetBreath
                changed = true
            }
        } else {
            audioPulseBreath = 0
        }
        return changed
    }

    /// 把自己画的那张封面按**当前模式**摆好 —— 不依赖封面壳。
    ///
    /// 只处理"收起歌词时长回满屏"那一向的话，（打开时缩成 64pt）只有 `updateArtwork` 会做，
    /// 而它必须先认出封面壳（`resolvedShell`）再量到整页宿主 —— 那两道里只要有一道没过，
    /// 封面就**停在上一次的整幅帧**上：歌词、缩进过的标题、署名全出来了，缩略图位置空着。
    /// 两向合一：只要封面还挂在一个活着的宿主里，就按模式摆好；不碰任何原生视图。
    @discardableResult
    private static func syncArtworkFrameWithoutShell(in page: UIView) -> Bool {
        // 宿主就认**封面真正挂在的那一层**（`superview`）。不要写 `?? artworkHost` 兜底：
        // 下一行要 `view.superview === host`，兜底永远过不去。封面本来也只会被挂进 `host`，
        // 宿主没挂上时这一拍本来就无从摆位置。
        guard let view = artworkView,
              let host = view.superview,
              host.window != nil,
              host.isDescendant(of: page),
              view.image != nil else { return false }
        var changed = false
        if view.isHidden {
            view.isHidden = false
            changed = true
        }
        // ⚠️ 与 `updateArtwork` 同一条：先 frame、再形状（mask 的 frame 照 bounds 算）。
        if let wanted = artworkFrame(in: page, host: host), view.frame != wanted {
            view.frame = wanted
            changed = true
            // 说明 `updateArtwork` 那一拍没有走到几何（壳认不出来 / 宿主量不到）。
            if !didLogWithoutShell {
                didLogWithoutShell = true
                writeDebugLog(
                    "[\(logTag)] artwork: \(lyricsModeActive ? "thumbnail" : "full bleed")"
                        + " fixed from the remembered host — updateArtwork did not reach"
                        + " the geometry this tick"
                )
            }
        }
        if applyArtworkMode(to: view, in: page) { changed = true }
        // 这一拍没认出封面壳、只有记下来的宿主 —— 动效封面照旧跟着摆（幂等）。
        syncMotionArtwork(on: view)
        return changed
    }

    /// 封面自己下沿的淡出：一条"白 → 白 → 透明"的渐变 mask（淡进下面的模糊拷贝，无硬边）。
    @discardableResult
    private static func applyArtworkFadeMask(to imageView: UIImageView) -> Bool {
        let mask: CAGradientLayer
        if let existing = artworkMask {
            mask = existing
        } else {
            let fresh = CAGradientLayer()
            fresh.colors = [
                UIColor.white.cgColor,
                UIColor.white.cgColor,
                UIColor.clear.cgColor,
            ]
            fresh.locations = [0, NSNumber(value: Double(artworkFadeStart)), 1]
            fresh.startPoint = CGPoint(x: 0.5, y: 0)
            fresh.endPoint = CGPoint(x: 0.5, y: 1)
            artworkMask = fresh
            mask = fresh
        }
        var changed = false
        // mask 可能**已经被摘掉**（歌词模式的缩略图那一向 `imageView.layer.mask = nil`），
        // 而 `artworkMask` 还是旧的。只在"新建"那一支挂 mask 的话，收起歌词后永远不重新挂、
        // 封面下沿硬切。每次都比一下身份。
        if imageView.layer.mask !== mask {
            imageView.layer.mask = mask
            changed = true
        }
        if mask.frame != imageView.bounds {
            mask.frame = imageView.bounds
            changed = true
        }
        return changed
    }

    // MARK: - 背景 field（pw 的配方）
    //
    // 字段色底 + 封面的模糊延续 + 压暗纱。
    //
    // 层次（从下往上）：
    // `solid`（字段色，整图均值）→ `backdrop`（整张封面缩到 48pt 再模糊，aspectFill）
    // → `black`（64% 起渐到 42% 黑）→ 我们那张锐利封面（`updateArtwork` 加的，下沿自己淡出）。
    //
    // ⚠️ 模糊层必须是**整张**封面缩到 48pt 再模糊。按"封面下沿裁一条 + 固定 28pt 半径"
    // 做的话半径相对小图过大，会糊成一块灰。
    @discardableResult
    private static func mountField(in page: UIView) -> Bool {
        guard let shell = artworkShell,
              let host = fullPageAncestor(of: shell, in: page) else { return false }
        // **最后一道闸** —— 只要宿主在绘制顺序上位于 `npv.bottomStackView` 之上
        // （或者把它包在里面），这块整页大的 field 就一定会盖住标题/进度/传输/收藏。
        // 宁可这一拍不铺底，也不能让控件消失；下一拍 Spotify 把层级调回来就会自动铺上。
        guard !hostWouldCoverControls(host), !hostIsAboveControls(host) else {
            if !didLogCoverHostSkip {
                didLogCoverHostSkip = true
                writeDebugLog(
                    "[\(logTag)] field: refused a host drawn above npv.bottomStackView"
                        + " — the field would cover the title/progress/transport"
                )
            }
            if fieldHost != nil { teardownField() }
            return false
        }

        // wrapper 的框必须用 `host.convert(page.bounds, from: page)`：`page.bounds` 是
        // **页面坐标**，而 wrapper 被加到 `host`（cell）里，host 的原点不一定在页面原点
        // （换歌转场 / 非页面高的 cell 时会偏）⇒ 彩色底与渐变线会跟着错位。
        let fieldFrame = host.convert(page.bounds, from: page)
        if let existing = fieldHost, existing.superview === host {
            var changed = false
            if existing.frame != fieldFrame {
                existing.frame = fieldFrame
                changed = true
            }
            if updateField(in: page) { changed = true }
            if layoutField(in: existing) { changed = true }
            return changed
        }

        teardownField()
        // ⚠️ 重建了 wrapper ⇒ 新的 `fieldSolid` / `fieldBackdrop` 都是空的，必须让
        // `updateField` **重算一遍**（否则它会因为"同一张图已经上过色"而提前返回，
        // 新建出来的那层就停在 `solid = .black`、糊底没有图）。
        lastFieldImage = nil

        let wrapper = UIView(frame: fieldFrame)
        wrapper.isUserInteractionEnabled = false
        wrapper.accessibilityIdentifier = "eevee-ios27-field"

        let solid = UIView(frame: wrapper.bounds)
        solid.isUserInteractionEnabled = false
        solid.backgroundColor = .black
        wrapper.addSubview(solid)

        // 封面下方那块不是纯黑，是**整页一张缩到 48pt 再模糊的封面**（`backdrop(from:)`）：
        // 它只是"颜色的延续"，没有可辨认的细节，所以不会糊成脏块。
        // 层级：solid（字段色，兜底）→ backdrop（模糊封面，aspectFill）→ black（渐变纱）
        // → 我们那张锐利封面（在 wrapper 之上）。
        let backdrop = UIImageView(frame: wrapper.bounds)
        backdrop.isUserInteractionEnabled = false
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        backdrop.accessibilityIdentifier = "eevee-ios27-field-backdrop"
        wrapper.addSubview(backdrop)

        let black = UIView(frame: wrapper.bounds)
        black.isUserInteractionEnabled = false
        black.accessibilityIdentifier = "eevee-ios27-black"
        let blackGradient = CAGradientLayer()
        blackGradient.name = "eevee-ios27-black-gradient"
        // 终点**接近全黑**（不是 50%）：AM 底下几乎是黑的，只压一半会留下发灰的中间调。
        // 三段：保色 → 暗 → 黑，中段给"快到底"留出过渡，色带也更不容易看出来。
        blackGradient.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(blackMidAlpha).cgColor,
            UIColor.black.withAlphaComponent(blackScrimAlpha).cgColor,
        ]
        black.layer.addSublayer(blackGradient)
        wrapper.addSubview(black)

        // 插在**我们那张封面下面**（cell 里其它原生视图仍在更下面）。
        if let art = artworkView, art.superview === host {
            host.insertSubview(wrapper, belowSubview: art)
        } else {
            host.insertSubview(wrapper, at: 0)
        }

        fieldHost = wrapper
        fieldSolid = solid
        fieldBackdrop = backdrop
        fieldBlack = black
        _ = layoutField(in: wrapper)
        _ = updateField(in: page)

        if !didLogField {
            didLogField = true
            writeDebugLog(
                "[\(logTag)] field mounted in \(NSStringFromClass(type(of: host)))"
                    + " — blurred-backdrop field: scrim \(Int(blackScrimAlpha * 100))% from"
                    + " \(Int(blackFromRatio * 100))% of the page"
            )
        }
        return true
    }

    /// 子层的框（wrapper 是整页坐标）。
    @discardableResult
    private static func layoutField(in wrapper: UIView) -> Bool {
        let bounds = wrapper.bounds
        var changed = false
        if let solid = fieldSolid, solid.frame != bounds {
            solid.frame = bounds
            changed = true
        }
        if let backdrop = fieldBackdrop, backdrop.frame != bounds {
            backdrop.frame = bounds
            changed = true
        }
        if let black = fieldBlack, black.frame != bounds {
            black.frame = bounds
            changed = true
        }
        if let black = fieldBlack,
           let gradient = black.layer.sublayers?.first as? CAGradientLayer {
            if gradient.frame != black.bounds {
                gradient.frame = black.bounds
                changed = true
            }
            let locations = [
                NSNumber(value: Double(blackFromRatio)),
                NSNumber(value: Double(blackMidRatio)),
                NSNumber(value: 1),
            ]
            if (gradient.locations as? [NSNumber]) != locations {
                gradient.locations = locations
                changed = true
            }
        }

        return changed
    }

    /// 字段色：**按图的身份**重算（同一张图只算一次）；换歌交叉淡入。
    ///
    /// 不能按**曲目 id** 提前返回：换歌第一拍 `firstImage(shell)` 里还是**上一首**那张图，
    /// 拿它算了色、又记下**新**的 `trackId` ⇒ 之后每拍都在第一行提前返回，这一整首都顶着
    /// 上一首的底色（上一首偏黑或取色失败时就是"换了歌、渐变还是黑的"）。
    /// 判据用 `image !== lastFieldImage`：图换了才重算。
    @discardableResult
    private static func updateField(in page: UIView) -> Bool {
        // 图也可能是我们缓存的那张（换歌那一两拍壳里还没图）—— 用**屏幕上那张**算色，
        // 封面和底色才是同一首。元数据里的专辑封面优先（见 `refreshMetadataArtwork`）。
        guard let shell = artworkShell,
              let image = metadataArtworkImage
                ?? NowPlayingLyricsPlate.firstImage(in: shell)
                ?? lastArtworkImage
        else { return false }

        // Apple 的配色是**后到**的（它要先解析目录、再下静帧）：一到就得重算一次，
        // 否则这一首会用着兜底色。
        let appleKey = NowPlayingMotionArtwork.appleFieldColourKey()
        if lastFieldImage === image, lastFieldAppleKey == appleKey, fieldSolid != nil { return false }

        let colour = fieldColour(from: image)
        lastFieldImage = image
        lastFieldAppleKey = appleKey
        lastFieldTrackId = NowPlayingLyricsPlate.currentTrackId() ?? ""
        // 一次换歌一行：我们的主色 vs Spotify 自己算的那一版（`backgroundViewModel.color`）。
        // 两边差得远时说明取色路径该换（Spotify 那版跟着它的渐变稿，通常更"高档"）。
        let appleNote: String
        if appleKey.isEmpty {
            appleNote = "no apple colour"
        } else {
            appleNote = "apple #\(appleKey)"
        }
        if let spotify = backgroundViewModel?.color() {
            writeDebugLog(
                "[\(logTag)] field colour #\(colourHex(colour))"
                    + " (linear luminance ≤ \(String(format: "%.2f", fieldLuminanceCeiling)))"
                    + " — \(appleNote), spotify's #\(colourHex(spotify))"
            )
        } else {
            writeDebugLog(
                "[\(logTag)] field colour #\(colourHex(colour)) — \(appleNote), no spotify colour"
            )
        }
        // 模糊底是整张封面铺满整页 ⇒ 白封面时白字（曲名 / 歌词 / 控件）读不清，补一层黑。
        let readability = readabilityScrimAlpha(for: image)
        if abs(readability - lastReadabilityScrim) > 0.04 {
            lastReadabilityScrim = readability
            writeDebugLog(
                "[\(logTag)] readability scrim \(Int(readability * 100))%"
                    + " — the blurred cover is \(readability > 0 ? "too light for the white text" : "dark enough")"
            )
        }
        // 模糊底：同一张源图只算一次（换歌才重做）。
        if lastBackdropSource !== image {
            lastBackdropSource = image
            lastBackdropImage = backdrop(from: image, tint: colour)
        }
        // ⚠️ 必须**显式**标成 ` -> Void`。
        //
        // `fieldSolid?.backgroundColor = colour` 是**可选链赋值**，值类型是 `Void?`
        // ⇒ 只有这一句的闭包会被推断成 ` -> ?`，而 `UIView.transition(animations:)`
        // 要 ` -> Void`，于是报：
        // cannot convert value of type ' -> ?' to expected argument type ' -> Void'
        // 闭包里加第二句 Void 语句也能躲过，但那样一改就复发 —— 把类型写死。
        let apply: () -> Void = {
            fieldSolid?.backgroundColor = colour
            fieldBackdrop?.image = lastBackdropImage
            fieldBlack?.backgroundColor = UIColor.black.withAlphaComponent(readability)
        }
        // 只对我们自己的 wrapper 做交叉淡入（对外层 cell 做 transition 会连 Spotify 的内容一起快照）。
        if let wrapper = fieldHost, wrapper.window != nil {
            UIView.transition(
                with: wrapper,
                duration: fieldCrossFadeDuration,
                options: .transitionCrossDissolve,
                animations: apply
            )
        } else {
            apply()
        }
        return true
    }

    /// 封面**下沿**那一块（与原图同一比例）—— 放在方图底边之下 1:1 接上，所以没有接缝。
    private static func bottomStrip(of image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let height = CGFloat(cgImage.height)
        let width = CGFloat(cgImage.width)
        let cropHeight = max(1, height * stripFraction)
        let rect = CGRect(x: 0, y: height - cropHeight, width: width, height: cropHeight)
        guard let cropped = cgImage.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    /// 把封面做成"颜色的延续"：缩到 48pt 宽 → 高斯模糊 → 用**压暗过的主色**统一一遍 —— 返回那张小图
    /// （屏幕上 `aspectFill` 铺满）。
    ///
    /// 为什么这么小：这块只负责"下半屏整片是同一种颜色"，任何可辨认的细节都会被读成"糊了"。
    /// 按"封面下沿裁一条 + 固定 28pt 半径"做的话，半径相对小图过大，会糊成灰块。
    ///
    /// 为什么要铺主色：模糊图本身保留了封面的亮度 —— 亮封面（白墙、雪景、浅粉人物照）糊完
    /// 还是一整片亮灰，白字压上去只能靠黑纱硬顶，看起来就是"发灰的渐变"。AM 的底其实是
    /// **这一首的主色**压暗之后的一块；这里用 `backdropTintAlpha` 把它盖到模糊图上，
    /// 既保住色相、又把亮度收进"白字读得清"的那一档。
    private static func backdrop(from image: UIImage, tint: UIColor) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let input = CIImage(cgImage: cgImage)
        let extent = input.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        let scale = min(1, 48 / extent.width)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(small.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(9, forKey: kCIInputRadiusKey)
        guard let blurred = filter.outputImage?.cropped(to: small.extent) else { return nil }

        // Apple Music 的渐变不是"平均色 + 黑纱"，而是把**专辑图本身**多层扭曲 + 模糊，
        // 并**刻意过饱和**（社区逆向：Mac/网页版会把封面 oversaturate 再叠 4 份）。
        // 我们没有 Metal shader，近似做法是：模糊之后过一遍 `CIColorControls`
        // （饱和度 ×1.25 / 对比 ×1.05）⇒ 同一张模糊底，颜色更透、不再灰。
        let graded: CIImage
        if let controls = CIFilter(name: "CIColorControls") {
            controls.setValue(blurred, forKey: kCIInputImageKey)
            controls.setValue(1.25, forKey: kCIInputSaturationKey)
            controls.setValue(1.05, forKey: kCIInputContrastKey)
            controls.setValue(0, forKey: kCIInputBrightnessKey)
            graded = controls.outputImage?.cropped(to: small.extent) ?? blurred
        } else {
            graded = blurred
        }

        // 把压暗过的主色盖上去：亮封面糊完是一整片亮灰，只有这一层能把亮度收进那一档，
        // 同时让"底色"和"封面"是同一个色相（不然接缝处一眼就看得出是两张图）。
        let tinted: CIImage
        if let solid = CIFilter(name: "CIConstantColorGenerator") {
            solid.setValue(
                CIColor(color: tint.withAlphaComponent(backdropTintAlpha)),
                forKey: kCIInputColorKey
            )
            if let layer = solid.outputImage?.cropped(to: small.extent),
               let over = CIFilter(name: "CISourceOverCompositing") {
                over.setValue(layer, forKey: kCIInputImageKey)
                over.setValue(graded, forKey: kCIInputBackgroundImageKey)
                tinted = over.outputImage?.cropped(to: small.extent) ?? graded
            } else {
                tinted = graded
            }
        } else {
            tinted = graded
        }

        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cg = context.createCGImage(tinted, from: small.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 从封面取"字段色"：**三档优先级 → 线性空间压暗**。
    ///
    /// 为什么不是整图平均色：平均色是算术均值，低饱和的封面（雪景、白墙、灰天空）算出来
    /// 接近中性灰，再怎么乘饱和度也补不回一个"平均里本来就没有"的色相 ⇒ 整页灰蒙蒙。
    /// pw 的 `SGRPalette` 用的是**主色**：RGB 每通道 3 位分箱（512 格），按"覆盖率 × 饱和度"
    /// 打分取最高那一格 —— 这里就是那一套，另加一个亮度因子避免从整片黑里挑出一颗彩点。
    ///
    /// 压暗在线性空间里做（先解 gamma）：直接在 sRGB 数值上乘会偏亮，看起来还是发灰。
    private static func fieldColour(from image: UIImage) -> UIColor {
        // ① Apple 的 `bgColor` —— **封面核对通过**才用（`ArtworkFingerprint`）。
        //    它是按 Apple 那张封面算的，而 Spotify 播的可能是另一个版本 / 地区 / 合辑；
        //    封面不同时用它的配色就是主动上错色。
        if let apple = NowPlayingMotionArtwork.appleFieldColour(spotifyImage: image) {
            return linearFieldColour(apple)
        }
        // ② Spotify 给播放页背景算的那版：只有它**本身还有色彩**时才用（见门槛常量）。
        if let spotify = backgroundViewModel?.color(),
           saturation(of: spotify) >= spotifyColourSaturationFloor {
            return linearFieldColour(spotify)
        }
        // ③ 兜底：我们自己从**这一张**封面算的主色 —— 永远和屏幕上的图同源。
        guard let dominant = dominantColour(of: image) else { return .black }
        return linearFieldColour(dominant)
    }

    /// 一个颜色自己的饱和度（0…1）。
    private static func saturation(of colour: UIColor) -> CGFloat {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 1
        guard colour.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        else { return 0 }
        return saturation
    }

    /// 主色：缩到 32×32 读像素，按 3 位分箱打分（覆盖率 × 饱和度，再乘一点亮度权重）。
    private static func dominantColour(of image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        let binCount = 512
        var counts = [Int](repeating: 0, count: binCount)
        var sums = [Int](repeating: 0, count: binCount * 3)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[index])
            let green = Int(pixels[index + 1])
            let blue = Int(pixels[index + 2])
            let bin = ((red >> 5) << 6) | ((green >> 5) << 3) | (blue >> 5)
            counts[bin] += 1
            sums[bin * 3] += red
            sums[bin * 3 + 1] += green
            sums[bin * 3 + 2] += blue
        }

        var bestScore: CGFloat = -1
        var bestColour: UIColor?
        for bin in 0..<binCount where counts[bin] > 0 {
            let count = counts[bin]
            let divisor = CGFloat(count) * 255
            let red = CGFloat(sums[bin * 3]) / divisor
            let green = CGFloat(sums[bin * 3 + 1]) / divisor
            let blue = CGFloat(sums[bin * 3 + 2]) / divisor
            let colour = UIColor(red: red, green: green, blue: blue, alpha: 1)
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            colour.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
            let coverage = CGFloat(count) / CGFloat(side * side)
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            let score = coverage * (0.15 + saturation) * (0.25 + luminance)
            if score > bestScore {
                bestScore = score
                bestColour = colour
            }
        }
        return bestColour
    }

    /// 主色 → 字段色：饱和度封顶，线性亮度压到 `fieldLuminanceCeiling` 以下。
    ///
    /// 与艺人页那份 `fieldColourFor` 同一套算式（pw 的 `SGRPalette`）；两处都只做"取色之后
    /// 怎么压暗"这一件事，所以算法一变要两边一起改。
    private static func linearFieldColour(_ colour: UIColor) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 1
        guard colour.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        else { return UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1) }
        let capped = UIColor(
            hue: hue,
            saturation: min(saturation, fieldSaturationCap),
            brightness: brightness,
            alpha: 1
        )
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard capped.getRed(&red, green: &green, blue: &blue, alpha: nil) else { return capped }

        var linearRed = linearised(red)
        var linearGreen = linearised(green)
        var linearBlue = linearised(blue)
        let luminance = 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue
        if luminance > fieldLuminanceCeiling {
            let scale = fieldLuminanceCeiling / luminance
            linearRed *= scale
            linearGreen *= scale
            linearBlue *= scale
        }
        return UIColor(
            red: encoded(linearRed),
            green: encoded(linearGreen),
            blue: encoded(linearBlue),
            alpha: 1
        )
    }

    /// sRGB 编码值 → 线性（pw 的 `toLinear`）。
    private static func linearised(_ component: CGFloat) -> CGFloat {
        component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }

    /// 线性 → sRGB 编码值（pw 的 `toEncoded`）。
    private static func encoded(_ component: CGFloat) -> CGFloat {
        component <= 0.0031308 ? component * 12.92 : 1.055 * pow(component, 1 / 2.4) - 0.055
    }

    /// 日志用：`#RRGGBB`。
    private static func colourHex(_ colour: UIColor) -> String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        guard colour.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return "??????" }
        return String(
            format: "%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded())
        )
    }

    /// 模糊底需要补多少黑，白字才读得清（0 = 不补）。
    ///
    /// 模糊底就是这张封面缩到 48pt 再铺满整页，平均值几乎一样 ⇒ 用封面的平均色当代理。
    /// 暗封面完全不加（观感与不压时一致），越白补得越多，封顶 `maxReadabilityScrimAlpha`。
    private static func readabilityScrimAlpha(for image: UIImage) -> CGFloat {
        guard let average = averageColour(of: image) else { return 0 }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        guard average.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return 0 }
        let brightness = 0.299 * red + 0.587 * green + 0.114 * blue
        let over = brightness - readableBackdropBrightness
        guard over > 0 else { return 0 }
        let room = 1 - readableBackdropBrightness
        return min(maxReadabilityScrimAlpha, over / room * maxReadabilityScrimAlpha)
    }

    /// 一张图的**平均色**（`CIAreaAverage` 渲染到 1×1 再读那一个像素）。
    ///
    /// ⚠️ 不要用 `UIImage.getRed(_:green:blue:alpha:)` —— 那是 `UIColor` 的方法；
    /// `UIImage` 只能经 `CGContext` 读像素（这里用 Core Image 一步到位）。
    private static func averageColour(of image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else { return nil }
        let input = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }

        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: nil)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        return UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
    }

    // MARK: - 标题行
    //
    // 把 `npv.bottomStackView` 整体上移 `bottomStackYOffset`（逐拍幂等，只写一层 transform）。
    //
    // 为什么选它：曲名 / 进度 / 时间 / 传输行 / 工具行**都在这一个 stack 里**
    // （`npv.bottomStackView` ≈ 406×241），一次 transform 就能把"整块底部"提上去；
    // 逐个行去搬要写五份、还要各自记账，出错面大得多。
    //
    // ⚠️ 必须排在各"量位置"的函数之前（`placeTitleRow` / `placeFooter` / `placeTransport` /
    // 音量行），并且那些地方必须用 **`convert`**（带 transform）而不是 `untransformed`。
    @discardableResult
    private static func placeBottomStack(in page: UIView) -> Bool {
        guard let stack = bottomStackView(in: page) else { return false }
        // 换页/换歌时底排会换对象。旧对象的 transform 必须先还回去，
        // 否则它下次被复用时 base 会记成"已经抬过 55pt"的错值。
        if let previous = bottomStack, previous !== stack,
           let recorded = bottomStackBase, recorded.0 == ObjectIdentifier(previous) {
            previous.transform = recorded.1
            bottomStackBase = nil
        }
        bottomStack = stack

        // 横屏自建页：这一坨整块按下去，**位置一个字节都不碰** —— 歌名 / 进度 / 传输都由
        // `NowPlayingIOS27+LandscapePage.swift` 那一屏自己画，这里只把它从画面上摘掉。
        if landscapePageGeometry(in: page) != nil {
            restoreLandscapeStackIfNeeded()
            restoreLandscapeFloatingChrome()
            hideLandscapeFloatingChrome(in: page)
            return hideLandscapeNativeStack(stack)
        }

        let key = ObjectIdentifier(stack)
        let base: CGAffineTransform
        if let recorded = bottomStackBase, recorded.0 == key {
            base = recorded.1
        } else {
            base = stack.transform
            bottomStackBase = (key, base)
        }

        // 横屏两栏：这一坨收窄到左栏、整块挪到封面下面（见 `placeLandscapeStack`）。
        if let layout = landscapeLayout(in: page) {
            hideLandscapeFloatingChrome(in: page)
            return placeLandscapeStack(stack, base: base, layout: layout, in: page)
        }
        // 转回竖屏 / 关掉横屏：把收窄过的宽度与横位写回原样，再按竖屏的偏移抬。
        restoreLandscapeStackIfNeeded()
        restoreLandscapeFloatingChrome()
        clearLandscapeLayout()

        // 横屏（未开两栏那一档）不收这 -55pt：414pt 高的屏上底排本来就贴着底，
        // 再抬就压进歌词区（见 `bottomStackOffset(in:)`）。竖屏的值不变。
        let offset = bottomStackOffset(in: page)
        let wanted = base.concatenating(
            CGAffineTransform(translationX: 0, y: offset)
        )
        guard stack.transform != wanted else { return false }
        stack.transform = wanted
        // 音量行是按「传输行下沿 + 工具行上沿」中点算的
        // （`NowPlayingPageOverlay.ios27VolumeY`）。这一坨上移 55pt 之后它必须跟着重算，
        // 否则会停在**上移前**的 785…813 —— 正压在工具行字形（790）上。
        // 只在 transform 变化那一拍调一次。
        NowPlayingPageOverlay.reapply()

        if !didLogBottomStack {
            didLogBottomStack = true
            let rect = stack.convert(stack.bounds, to: page)
            let title = titleRowView(in: page).map { $0.convert($0.bounds, to: page) }
            writeDebugLog(
                "[\(logTag)] bottom stack lifted \(Int(offset))pt —"
                    + " \(Int(rect.minY))…\(Int(rect.maxY))"
                    + (title.map { ", title row y \(Int($0.minY))" } ?? "")
            )
        }
        return true
    }

    /// 当前页**可见**的底排（跳过 pager 里相邻页的离屏副本）。
    static func bottomStackView(in page: UIView) -> UIView? {
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            // 横屏两栏会把这一坨收窄到左栏（中线落在页宽 ≈ 21%）—— 默认的 20% 闸门
            // 正好贴着那条线，这里按"中线还在页面横向范围内"认（离屏 pager 副本在 ±页宽 外）。
            if view.accessibilityIdentifier == NowPlayingLyricsPlate.bottomStackIdentifier,
               isControlOnPage(view, in: page, horizontalMargin: 0) {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 只把标题行的**左边距**收到 28pt（纵向留在原生位置）。
    ///
    /// 为什么不抬上去：抬到 `W+56` 会和进度条之间空出一大块。不搬底部的前提下，
    /// 唯一自洽的做法是"纵向不动"。
    ///
    /// 页内歌词模式下仍把**歌名/艺人挪到缩略图旁边** —— 那一块保留正常信息；
    /// 「歌词来源/提供者」另放歌词区左下角（`placeLyricsCredit`），不再占用标题行。
    @discardableResult
    private static func placeTitleRow(in page: UIView) -> Bool {
        // 认不出来时**退回上一拍记下的那一行**：标题行被竖屏歌词模式挪到缩略图旁边之后
        // 可能已经落在"在页上"那道闸门之外（横屏把它挤到左栏、或者它干脆还在页外），
        // 这时若直接 return，`row.transform` 就永远停在歌词模式那一份位移上。
        guard let row = titleRowView(in: page) ?? rememberedTitleRow(in: page) else { return false }
        // 同上：换页时旧标题行先还原，避免复用后 base 记错、越挪越偏。
        if let previous = titleRow, previous !== row,
           let recorded = titleRowBase, recorded.0 == ObjectIdentifier(previous) {
            previous.transform = recorded.1
            titleRowBase = nil
        }
        titleRow = row

        let key = ObjectIdentifier(row)
        let base: CGAffineTransform
        if let recorded = titleRowBase, recorded.0 == key {
            base = recorded.1
        } else {
            base = row.transform
            titleRowBase = (key, base)
        }
        // ⚠️ **每拍现量**，不能用记下来的那一份：`natural` 是**页面坐标**，而那一坨
        // （标题行的父栈）在竖屏 / 横屏里的位置差着 400pt ⇒ 转过一次屏之后记录就作废了。
        // 用旧值算出来的 `dy` 会让标题在竖屏里停在 y≈462（既不在缩略图旁边、也不在原生位置），
        // `titleRowPlaced` 因此永远不过 ⇒ 歌词不铺、歌名/歌手也看不见。
        let natural = NowPlayingLyricsPlate.untransformed(row, in: page)
        guard natural.width > 1, natural.height > 1 else { return false }

        // 横屏两栏：标题就留在**左栏那一坨里的原生位置**（封面下面第一行），
        // 只把竖屏 / 歌词模式留下的位移还回去 —— 再按缩略图挪就叠到封面上了。
        if landscapeLayout(in: page) != nil {
            if row.transform == base { return false }
            row.transform = base
            // 记录里的 `base` 有可能是"歌词模式挪过"的那一份（行对象正好在歌词模式下被
            // 重建过）⇒ 还回去之后标题仍然不在页上，就直接归零再来一次。
            if !isControlOnPage(row, in: page, requireAlpha: false, horizontalMargin: 0),
               row.transform != .identity {
                row.transform = .identity
                titleRowBase = (key, .identity)
            }
            if !didLogLandscapeTitle {
                didLogLandscapeTitle = true
                let rect = row.convert(row.bounds, to: page)
                writeDebugLog(
                    "[\(logTag)] landscape — title row back at its native place"
                        + " \(Int(rect.minX)),\(Int(rect.minY))"
                        + " \(Int(rect.width))×\(Int(rect.height))"
                )
            }
            return true
        }

        let dx: CGFloat
        let dy: CGFloat
        if lyricsModeActive {
            // 页内歌词：标题/艺人贴到缩略图右边、与缩略图**竖直居中**。
            // 不能按**顶边**对齐（`thumb.minY`）：缩略图 64pt、标题行 46pt，
            // 文字块会偏上，右边留白比下边多。按中线对齐。
            let thumb = lyricsThumbFrame(in: page)
            dx = (thumb.maxX + 12 - natural.minX).rounded()
            dy = (thumb.midY - natural.midY).rounded()
        } else {
            dx = (titleLeadInset - natural.minX).rounded()
            dy = 0
        }
        let wanted = base.concatenating(CGAffineTransform(translationX: dx, y: dy))
        guard row.transform != wanted else { return false }
        row.transform = wanted
        if !didLogTitle {
            didLogTitle = true
            writeDebugLog(
                "[\(logTag)] title row inset to \(Int(titleLeadInset))pt"
                    + " (kept at its native y \(Int(natural.minY)))"
            )
        }
        return true
    }

    // MARK: - 歌名 / 艺人点击（页内歌词）
    //
    // 在原生歌名 / 艺人两行上各盖一颗透明按钮。
    //
    // 只在**页内歌词已经亮出来**时挂：普通听歌页的标题行离封面很近，
    // 原生自己有一套长按/拖拽手势，没必要去抢。
    @discardableResult
    private static func placeTitleTapTargets(in page: UIView) -> Bool {
        guard lyricsModeActive, lyricsModeRevealed else {
            removeTitleTapTargets()
            return false
        }
        // 横屏自建页：歌名/艺人也是我们画的，这两颗透明按钮只会留在原生（被按着的）那两行上，
        // 变成两块看不见的命中区盖到封面与控件上 ⇒ 这一档不挂。
        guard landscapePageGeometry(in: page) == nil else {
            removeTitleTapTargets()
            return false
        }
        // 两行**各自认、各自挂**：其中一行认不出来时另一行照样能点，
        // 不再因为"两颗必须同时找到"而整对放弃。
        let titleLine = titleTapLine(in: page)
        let artistLine = artistTapLine(in: page)
        let titleFrame = titleLine.map { tapFrame(for: $0, in: page) } ?? .null
        let artistFrame = artistLine.map { tapFrame(for: $0, in: page) } ?? .null

        var changed = false
        if let button = makeTapTarget(
            existing: titleTapButton,
            in: page,
            frame: titleFrame,
            identifier: "eevee-ios27-title-tap",
            action: openCurrentAlbum
        ) {
            if titleTapButton !== button { titleTapButton = button; changed = true }
            if button.frame != titleFrame { button.frame = titleFrame; changed = true }
        } else {
            // 这一行量不到了（页面重建 / 歌词收起）：旧按钮不要留在回收的页面上。
            titleTapButton?.removeFromSuperview()
            titleTapButton = nil
        }
        if let button = makeTapTarget(
            existing: artistTapButton,
            in: page,
            frame: artistFrame,
            identifier: "eevee-ios27-artist-tap",
            action: openCurrentArtist
        ) {
            if artistTapButton !== button { artistTapButton = button; changed = true }
            if button.frame != artistFrame { button.frame = artistFrame; changed = true }
        } else {
            artistTapButton?.removeFromSuperview()
            artistTapButton = nil
        }

        // 「挂上了」这条日志放在**这一层**：命中区尺寸与落到哪个类上都是这里的局部量。
        if !didLogTitleTapTargets, titleTapButton != nil || artistTapButton != nil {
            didLogTitleTapTargets = true
            writeDebugLog(
                "[\(logTag)] title/artist tap targets mounted"
                    + " (title \(describeLine(titleLine, titleFrame)),"
                    + " artist \(describeLine(artistLine, artistFrame)))"
            )
        }
        // 只挂上一半时也要留一行现场：下一份日志才能分清"id 根本没给"与"给了但不在屏上"。
        if (titleLine == nil || artistLine == nil), !didLogMissingTapLabels {
            didLogMissingTapLabels = true
            writeDebugLog(
                "[\(logTag)] tap target line missing —"
                    + " title \(describeCandidate(NowPlayingLyricsPlate.titleLabelIdentifier, in: page)),"
                    + " artist \(describeCandidate(NowPlayingLyricsPlate.subtitleLabelIdentifier, in: page))"
            )
        }
        return changed
    }

    /// 点歌名的那一行。
    private static func titleTapLine(in page: UIView) -> UIView? {
        lineOnPage(identifier: NowPlayingLyricsPlate.titleLabelIdentifier, in: page)
    }

    /// 点歌手的那一行。
    ///
    /// `now-playing-subtitle-label` **不是每份播放页树都给它**（`NowPlayingLyricsPlate.artistLabel`
    /// 早就因此带了一条"按文本 / 位置认"的兜底）⇒ id 认不到时直接借那一条，
    /// 不在这里再抄一套判据。
    private static func artistTapLine(in page: UIView) -> UIView? {
        if let line = lineOnPage(identifier: NowPlayingLyricsPlate.subtitleLabelIdentifier, in: page) {
            return line
        }
        guard let artist = NowPlayingLyricsPlate.artistLabel(in: page) else { return nil }
        return artist
    }

    /// 页面上那一行（按 id 认），**不要求它自己就是 `UILabel`**。
    ///
    /// 这两个 id 在部分 Spotify 版本里挂在**包着 label 的 Encore 包装层**（`SPTEncoreLabel`
    /// 那一类 `UIView`）上，真正写字的是它的子 `UILabel` —— 只认 `as? UILabel` 会让整条
    /// 查找落空，表现为"这两行根本没有点击区"。这里先认 id，再把包装层里那颗 `UILabel`
    /// 换出来当命中区；换不出来（还没建好 / 结构变了）就用包装层自己的框。
    ///
    /// 也不套"中线要落在页面 20%…80%"那道闸门：这一行被挪到缩略图右边之后本来就贴近
    /// 左边缘，窄机型 / 长标题会贴着那条线。真正的判据是"它在当前这一页上"，与底排三颗同一档。
    private static func lineOnPage(identifier: String, in page: UIView) -> UIView? {
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == identifier,
               isControlOnPage(view, in: page, requireAlpha: false, horizontalMargin: 0) {
                if let label = textLabel(in: view) {
                    let rect = label.convert(label.bounds, to: page)
                    if rect.width > 1, rect.height > 1 { return label }
                }
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 包装层里真正写字的那颗 `UILabel`（自己就是 `UILabel` 时原样返回）。
    private static func textLabel(in view: UIView) -> UILabel? {
        if let label = view as? UILabel { return label }
        var queue: [UIView] = view.subviews
        var visited = 0
        while !queue.isEmpty, visited < 24 {
            let candidate = queue.removeFirst()
            visited += 1
            if let label = candidate as? UILabel { return label }
            queue.append(contentsOf: candidate.subviews)
        }
        return nil
    }

    /// 返回可复用的按钮；页面换了 / 旧的被摘了就新建一颗。
    private static func makeTapTarget(
        existing: UIButton?,
        in page: UIView,
        frame: CGRect,
        identifier: String,
        action: @escaping () -> Void
    ) -> UIButton? {
        guard frame.width > 1, frame.height > 1 else { return nil }
        let button: UIButton
        if let existing, existing.superview === page {
            button = existing
        } else {
            existing?.removeFromSuperview()
            button = UIButton(type: .custom)
            button.backgroundColor = .clear
            button.accessibilityIdentifier = identifier
            // 无障碍交给下面原生那两行 label；这颗只是透明命中区，别让读屏多读一条。
            button.isAccessibilityElement = false
            button.addAction(
                UIAction { _ in action() },
                for: .touchUpInside
            )
            page.addSubview(button)
        }
        if button.frame != frame { button.frame = frame }
        // 每拍都确认一次层序：歌词容器 / 歌词署名每拍都会自己 `bringSubviewToFront`，
        // 而"已经被谁压住"这件事本 tick 内看不出来（它们都是这一拍里后加的）。
        if page.subviews.last !== button {
            page.bringSubviewToFront(button)
        }
        return button
    }

    /// 命中区 = 那一行的 bounds 四周各放 6pt（手指比字大），再夹回页面。
    private static func tapFrame(for line: UIView, in page: UIView) -> CGRect {
        let rect = line.convert(line.bounds, to: page).insetBy(dx: -6, dy: -6)
        return rect.intersection(page.bounds)
    }

    /// 诊断用的短描述：这一行落在哪个类上、命中区多大。
    private static func describeLine(_ line: UIView?, _ frame: CGRect) -> String {
        guard let line else { return "missing" }
        return "\(Int(frame.width))×\(Int(frame.height)) on \(NSStringFromClass(type(of: line)))"
    }

    /// 诊断用：这个 id 在页面上到底有没有、是什么类、在不在屏上。
    private static func describeCandidate(_ identifier: String, in page: UIView) -> String {
        var queue: [UIView] = [page]
        var visited = 0
        var first: UIView?
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == identifier {
                first = first ?? view
                if isControlOnPage(view, in: page, requireAlpha: false, horizontalMargin: 0) {
                    return "\(NSStringFromClass(type(of: view))) on page"
                }
            }
            queue.append(contentsOf: view.subviews)
        }
        guard let first else { return "no view with this id" }
        let rect = first.convert(first.bounds, to: page)
        return "\(NSStringFromClass(type(of: first))) off page at \(Int(rect.minX)),\(Int(rect.minY))"
    }

    private static func removeTitleTapTargets() {
        titleTapButton?.removeFromSuperview()
        titleTapButton = nil
        artistTapButton?.removeFromSuperview()
        artistTapButton = nil
    }

    /// 点歌名：打开**当前曲目的专辑**。
    ///
    /// 只用 `album_uri` + `SpotifyURIOpener` 的话两条都可能空转 ——
    /// ① 取不到 metadata（`statefulPlayer` / `loadedTrack` 都拿不到）⇒ 直接 return；
    /// ② 链接分发器没抓到 ⇒ `open` 退回 `UIApplication.open(spotify:…)`，对 App 自己
    /// 就是空操作。两种都表现为"点上去什么都不发生"。
    /// ⇒ 拿不到 URI / 分发器没就绪时，把这一下**转发给原生标题行**（`eeveeFire`）。
    /// AM 样式那条路（`AppleMusicTitleTaps`）也走这里，不另写一套 URL 逻辑。
    static func openAlbumFromTitleTap() { openCurrentAlbum() }

    /// AM 样式那条路点歌手的入口，见 `openArtistFromTitleTap` 的调用方 `AppleMusicTitleTaps`。
    static func openArtistFromTitleTap() { openCurrentArtist() }

    static func openCurrentAlbum() {
        let uri = currentTrackMetadata()["album_uri"]
        if SpotifyURIOpener.isReady, let uri, !uri.isEmpty {
            writeDebugLog("[\(logTag)] title tap → \(uri)")
            SpotifyURIOpener.open(uri)
            return
        }
        forwardTitleTap(
            reason: (uri?.isEmpty == false)
                ? "the link dispatcher is not ready"
                : "the track has no album_uri"
        )
    }

    /// 点艺人名：**先转发 Spotify 自己那一行艺人名**，它发不出东西才自己开 `artist_uri`。
    ///
    /// 为什么不直接开 `artist_uri`：多艺人的曲目，原生那一行会先让你**选艺人**；
    /// 直接开 URI 就永远进第一个 —— 同一条曲目，点在原生行上（菜单）与点在我们的透明
    /// 命中区上（直接进第一个）结果不同，横屏那两行也走这里。先转发，三处就一致了。
    ///
    /// ⚠️ 转发**发得出东西就算数**：原生行接住之后可能只是弹了个菜单、并不会 push，
    /// 这时候再开一次 URI 会把菜单盖掉。
    static func openCurrentArtist() {
        if forwardArtistLine() { return }
        let uri = currentTrackMetadata()["artist_uri"]
        if SpotifyURIOpener.isReady, let uri, !uri.isEmpty {
            writeDebugLog("[\(logTag)] artist tap → \(uri)")
            SpotifyURIOpener.open(uri)
            return
        }
        writeDebugLog("[\(logTag)] artist tap — the native line fired nothing and there is no artist_uri")
    }

    /// 把这一下转发给**原生那一行艺人名**（不是标题行：那一行开的是专辑）。
    @discardableResult
    private static func forwardArtistLine() -> Bool {
        guard let page = lastPage, let line = artistTapLine(in: page) else {
            writeDebugLog("[\(logTag)] artist tap — the native artist line is not on screen")
            return false
        }
        if let fired = eeveeFireWide(line) {
            writeDebugLog("[\(logTag)] artist tap — forwarded to the native artist line (\(fired))")
            return true
        }
        writeDebugLog("[\(logTag)] artist tap — the native artist line fired nothing")
        return false
    }

    /// 兜底：把这一下转发给**原生标题行**（沉浸式里点它本来就有反应）。
    private static func forwardTitleTap(reason: String) {
        guard let page = lastPage, let row = titleRow ?? titleRowView(in: page) else {
            writeDebugLog("[\(logTag)] title tap — \(reason), and the native row is not on screen")
            return
        }
        // `eeveeFireWide`：先发控件/手势，再往上两层找"tap 挂在包装层上"的那种
        // （艺人页那颗 `i` 就是这么找到的，见 `eeveeFireWide` 的说明）。
        if let fired = eeveeFireWide(row) {
            writeDebugLog("[\(logTag)] title tap — \(reason), forwarded to the native row (\(fired))")
        } else {
            writeDebugLog("[\(logTag)] title tap — \(reason), and the native row fired nothing")
        }
    }

    private static func currentTrackMetadata() -> [String: String] {
        let track = eeveeCurrentTrack()
        return track?.metadata() ?? [:]
    }

    /// 歌词区**左下角**那块「歌词来源 / 上传者·制作者·翻译者」。
    ///
    /// 放在歌词块底沿、进度条上沿之上 —— 不占标题行（那里保持正常的歌名/艺人）。
    /// 只在歌词模式且已经"该露面"（`lyricsModeRevealed`）时可见；
    /// 收起时保留视图、alpha 归 0（下一次打开直接淡入，不用重建）。
    @discardableResult
    private static func placeLyricsCredit(in page: UIView) -> Bool {
        let view: NowPlayingIOS27LyricsCreditView
        if let existing = lyricsCreditView, existing.superview === page {
            view = existing
        } else {
            lyricsCreditView?.removeFromSuperview()
            let fresh = NowPlayingIOS27LyricsCreditView(frame: .zero)
            fresh.alpha = 0
            page.addSubview(fresh)
            lyricsCreditView = fresh
            view = fresh
        }

        // 竖屏：**歌词区左下角**、贴着歌词块的下沿（进度条上沿之上）；宽 300 是有意的，
        // 再往右就压到收藏键（348…396）。
        // 横屏：和底部那行播放键**平排**（同一条中线），靠歌词栏右端。
        let height: CGFloat = 38
        let frame: CGRect
        if let layout = landscapeLayout(in: page), let row = landscapeTransportFrame {
            let right = min(layout.lyrics.maxX, page.bounds.width - page.safeAreaInsets.right - 8)
            let beside = right - (row.maxX + 20)
            if beside >= 120 {
                let width = min(300, beside)
                frame = CGRect(
                    x: (right - width).rounded(),
                    y: (row.midY - height / 2).rounded(),
                    width: width,
                    height: height
                )
            } else {
                let width = min(300, max(160, right - layout.lyrics.minX))
                frame = CGRect(
                    x: (right - width).rounded(),
                    y: (row.minY - height - 6).rounded(),
                    width: width,
                    height: height
                )
            }
        } else {
            let stage = lyricsStageFrame(in: page) ?? lyricsStageFrameFallback(in: page)
            // `+ 2` 是**补齐到缩略图/进度条那一根线**：stage 的 x 是 `lyricsStageSideInset`
            // （26），而缩略图与进度条在 `lyricsThumbLeading`（28）。署名视图自己不带
            // 内部左内距（`NowPlayingIOS27LyricsCreditView.layoutSubviews` 从 x=0 开始画），
            // 所以这 2pt 必须由这里加。
            frame = CGRect(
                x: stage.minX + 2,
                y: stage.maxY - height - 4,
                width: min(max(0, stage.width - 4), 300),
                height: height
            )
        }
        var changed = false
        if view.frame != frame {
            view.frame = frame
            changed = true
        }
        view.update(
            title: NowPlayingLyricsCreditInfo.sourceName,
            subtitle: NowPlayingLyricsCreditInfo.rolesText
        )
        // 这一行带链接（条款 §6 要求 "credit **and link** it"）⇒ 横屏同样可点：歌名右边那两行
        // 是这一层画的，不是 `NowPlayingLyricsPlate` 那条可点署名，所以手势要自己挂。
        // 没有链接时（比如 QQ 音乐这一档只给名字）就退回纯文本：不吃触摸、按静态文本播报。
        if view.gestureRecognizers?.isEmpty ?? true {
            view.addGestureRecognizer(
                UITapGestureRecognizer(
                    target: NowPlayingLyricsCreditTarget.shared,
                    action: #selector(NowPlayingLyricsCreditTarget.tapped)
                )
            )
        }
        let creditHasLinks = !NowPlayingLyricsPlate.creditLinks().isEmpty
        if view.isUserInteractionEnabled != creditHasLinks {
            view.isUserInteractionEnabled = creditHasLinks
        }
        let creditTraits: UIAccessibilityTraits = creditHasLinks ? .link : .staticText
        if view.accessibilityTraits != creditTraits {
            view.accessibilityTraits = creditTraits
        }
        let wanted: CGFloat = (lyricsModeActive && lyricsModeRevealed) ? 1 : 0
        if view.alpha != wanted {
            view.alpha = wanted
            changed = true
        }
        if lyricsModeActive, lyricsModeRevealed, page.subviews.last !== view {
            page.bringSubviewToFront(view)
        }
        return changed
    }

    /// 进度条还量不到时（进页面头一两拍）给这块署名一个兜底位置：缩略图下沿往下 80pt。
    private static func lyricsStageFrameFallback(in page: UIView) -> CGRect {
        let thumb = lyricsThumbFrame(in: page)
        return CGRect(
            x: Self.lyricsStageSideInset,
            y: thumb.maxY + Self.lyricsStageTopGap,
            width: page.bounds.width - Self.lyricsStageSideInset * 2,
            height: 120
        )
    }

    // MARK: - 顶部 chrome
    //
    // 顶部：藏掉 Spotify 的歌单名与向下箭头，画一根 AM 那种小横条，⋯ 搬到工具行正中。
    //
    // 为什么不画一个"假关闭键"：AM 那根横条**本来就不是按钮**，是下拉把手的视觉提示；
    // 这一页的下拉关闭挂在列表自己的 pan recogniser 上，藏了箭头照样能划掉。
    @discardableResult
    private static func placeNavChrome(in page: UIView) -> Bool {
        var changed = false
        for identifier in [NowPlayingLyricsPlate.minimizeButtonIdentifier, navTitleIdentifier] {
            // 左上那颗更小（x≈28…76，中线 52），必须 margin 0；
            // pager 里相邻页也有一份，按 id 直接 BFS 会藏错对象。
            guard let view = visibleView(identifier: identifier, in: page) else {
                continue
            }
            if hideChrome(view) { changed = true }
        }
        // ⋯ **不搬**。它住在导航条里（SwiftUI 托管的那一层），**每一帧都会重置 transform** ——
        // 我们 0.3s 一拍地搬回去就是"一直在闪"。要搬得换一种做法（自绘一颗 + 自己拉菜单）。
        if placeGrabber(in: page) { changed = true }
        return changed
    }

    @discardableResult
    private static func placeGrabber(in page: UIView) -> Bool {
        let width: CGFloat = 44
        let height: CGFloat = 5
        let frame = CGRect(
            x: (page.bounds.width - width) / 2,
            y: max(8, page.safeAreaInsets.top + 4),
            width: width,
            height: height
        )
        // 横屏两栏没有"下拉把手"这个语境（页面不是从底部推上来的），那根白条会横在
        // 屏幕正上方、正落在歌词右栏的顶边上 —— 藏掉。
        let wantedAlpha: CGFloat = isLandscapePage(page) ? 0 : 1
        if let existing = grabber, existing.superview === page {
            var changed = false
            if existing.frame != frame {
                existing.frame = frame
                changed = true
            }
            if existing.alpha != wantedAlpha {
                existing.alpha = wantedAlpha
                changed = true
            }
            return changed
        }
        let view = UIView(frame: frame)
        view.backgroundColor = UIColor.white.withAlphaComponent(0.45)
        view.layer.cornerRadius = height / 2
        view.isUserInteractionEnabled = false
        view.alpha = wantedAlpha
        view.accessibilityIdentifier = grabberIdentifier
        page.addSubview(view)
        page.bringSubviewToFront(view)
        grabber = view
        return true
    }

    // MARK: - Canvas 播放页
    //
    // Canvas 打开时 Spotify 把 contentlayer 的当前页换成 `CanvasNowPlayingCell`：视频铺满整页，
    // 视频上另铺一张「歌词卡」和页顶歌名。AM 版式自己就有歌名行与页内歌词 ⇒ 那张卡每拍按成
    // 透明；格子里那张被按成透明的封面壳交给正常的封面流程，播放页继续画静态封面。

    /// 当前这一页的 Canvas 格；Canvas 没开时返回 nil。
    private static func visibleCanvasCell(in page: UIView) -> UIView? {
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            if let identifier = view.accessibilityIdentifier,
               identifier.contains("nowplaying-contentlayer-cell-5"),
               !view.isHidden,
               isControlOnPage(view, in: page, requireAlpha: false, horizontalMargin: 0) {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 藏掉 Canvas 页自带的歌词卡（歌词 + 小封面 + 歌名 + 分享/全屏）和页顶歌名。
    ///
    /// 每拍重做：换歌时 Canvas 格与卡片都会换对象；`hideChrome` 按对象记原值，
    /// `restore` 的 `revealChrome` 统一写回。
    @discardableResult
    private static func placeCanvasChrome(in page: UIView) -> Bool {
        canvasCell = visibleCanvasCell(in: page)
        guard let cell = canvasCell else { return false }
        var changed = false
        var hidden = 0

        var queue: [UIView] = [cell]
        var visited = 0
        while !queue.isEmpty, visited < 900 {
            let view = queue.removeFirst()
            visited += 1
            queue.append(contentsOf: view.subviews)
            let className = String(describing: type(of: view))

            if className.contains("CanvasNowPlayingLyricsElementView") {
                if hideChrome(view) { changed = true }
                hidden += 1
            }
            // Canvas 页顶部那行「歌名 / 歌手」：`ElementView<(), Any, Any>`，居中、约 98×48。
            // 只认「Canvas 格里 + 页顶带 + 像标题行那么宽」的那一个 —— 底部标题行在
            // `npv.bottomStackView` 里、不在这一格，不会被抓到。
            if className.hasPrefix("ElementView<") {
                let rect = view.convert(view.bounds, to: page)
                if rect.minY >= 80, rect.minY <= 170,
                   rect.width >= 70, rect.width <= 260,
                   rect.height >= 36, rect.height <= 60 {
                    if hideChrome(view) { changed = true }
                    hidden += 1
                }
            }
        }
        if !didLogCanvas, hidden > 0 {
            didLogCanvas = true
            writeDebugLog(
                "[\(logTag)] canvas page — hid Spotify's canvas lyrics card and header title"
                    + " (\(hidden) view(s)); the still cover stays on top"
            )
        }
        return changed
    }

    /// Canvas 格里那张“原生封面”的壳。
    ///
    /// Canvas 页的封面壳被 Spotify 自己按成了 `alpha = 0`（视频替代它），`visibleCover`
    /// 的 `alpha > 0.01` 判据认不出来。这里只认「Canvas 格里、id 是 `Encore.ImageView`、
    /// 尺寸够大」的那一张，交给正常的封面流程把静态封面画上去。
    private static func canvasArtworkShell(in page: UIView) -> UIView? {
        guard let cell = canvasCell else { return nil }
        var queue: [UIView] = [cell]
        var visited = 0
        while !queue.isEmpty, visited < 900 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == NowPlayingLyricsPlate.coverImageIdentifier,
               view.bounds.width >= 200, view.bounds.height >= 200,
               isControlOnPage(view, in: page, requireAlpha: false) {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 把一颗原生视图按 `alpha = 0` 藏掉（记原值；`revealChrome` 统一写回）。
    ///
    /// ⚠️ 它是 internal 而不是 private：传输行那两颗也走这一条，于是"记原值 / 收尾写回"
    /// 只有一套实现，`hiddenChrome` / `chromeAlphas` 也只有一份。
    static func hideChrome(_ view: UIView) -> Bool {
        let key = ObjectIdentifier(view)
        if chromeAlphas[key] == nil {
            chromeAlphas[key] = view.alpha > 0.01 ? view.alpha : 1
            hiddenChrome.add(view)
        }
        guard view.alpha != 0 else { return false }
        view.alpha = 0
        return true
    }

    // MARK: - 原生壳的显隐

    private static func hideShell(_ shell: UIView) {
        let key = ObjectIdentifier(shell)
        if shellAlphas[key] == nil {
            let original = shell.alpha
            shellAlphas[key] = original > 0.01 ? original : 1
            hiddenShells.add(shell)
        }
        if shell.alpha != 0 { shell.alpha = 0 }
    }

    private static func revealShells() {
        for shell in hiddenShells.allObjects {
            guard let original = shellAlphas[ObjectIdentifier(shell)] else { continue }
            if shell.alpha != original { shell.alpha = original }
        }
    }

    /// 只把**这一张**原生壳按原值放回来（`revealShells` 是整批）。
    private static func revealShell(_ shell: UIView) {
        guard let original = shellAlphas[ObjectIdentifier(shell)] else { return }
        if shell.alpha != original { shell.alpha = original }
    }

    // MARK: - 收尾
    //
    // 关开关 / 离开页面：把写过的每一处写回去，拆掉我们自己的视图。
    static func restore(reason: String) {
        // 离开听歌页就把方向遮罩收回去 —— 否则 App 会在别处也能横过来（那几个页面
        // 是按竖屏排的）。只在这一层"真的收尾"时问一次，代价是一次方法调用。
        if lyricsModeOpenedByLandscape {
            lyricsModeOpenedByLandscape = false
        }
        NowPlayingLandscape.refreshOrientation()
        // 页内歌词先收（它不参与 `hadState` 的账，但必须先拆掉容器与化开层）。
        lyricsDissolveView?.removeFromSuperview()
        lyricsDissolveView = nil
        // 歌名/艺人的透明点击区也要一起收，别留在回收的 cell 上。
        removeTitleTapTargets()
        // 歌词署名视图也要一起收，别留在回收的 cell 上。
        lyricsCreditView?.removeFromSuperview()
        lyricsCreditView = nil
        lyricsModeRevealed = false
        lyricsRevealPending = false
        if lyricsModeActive {
            lyricsModeActive = false
            NowPlayingLyricsPlate.unmountLyricsOnly()
        }
        let hadState = fieldHost != nil || artworkView != nil || titleRowBase != nil
            || bottomStackBase != nil
            || grabber != nil || !shellAlphas.isEmpty || !chromeAlphas.isEmpty
            || progressStyledSlider != nil || progressTimeLabelViews.count > 0
            || repeatPill != nil || footerRelay != nil || !hiddenGlyphs.allObjects.isEmpty
        if didLogRestore || !hadState {
            clearState()
            return
        }
        didLogRestore = true

        // 横屏收窄过的那一坨：宽度 / 横位写回原样（transform 由下面那段统一还原）。
        restoreLandscapeStackIfNeeded()
        restoreLandscapeFloatingChrome()
        clearLandscapeLayout()
        // 横屏自建页：拆掉我们那一屏，把被整块按下去的底排按原值放回来。
        clearLandscapePage()

        revealShells()
        revealChrome()
        // 藏掉的原生字形（循环 / 工具行三颗）—— 与 `revealChrome` 同一套写法，只是目标另一组。
        revealHiddenGlyphs()
        // 底部那一坨的上移也要写回（否则离开页面后下次进页面看到的是被抬高的行）。
        if let stack = bottomStack, let recorded = bottomStackBase,
           recorded.0 == ObjectIdentifier(stack), stack.transform != recorded.1 {
            stack.transform = recorded.1
        }
        grabber?.removeFromSuperview()
        grabber = nil
        if let row = titleRow, let recorded = titleRowBase,
           recorded.0 == ObjectIdentifier(row), row.transform != recorded.1 {
            row.transform = recorded.1
        }
        teardownField()
        teardownArtwork()
        teardownProgress()
        teardownTransport()
        restoreLandscapeRows()
        teardownFooter()

        writeDebugLog("[\(logTag)] restored (\(reason)) — native cover, title row and our views are back")
        clearState()
    }

    private static func clearState() {
        lyricsModeActive = false
        lyricsUsesLandscapeDensity = false
        restoreLandscapeStackIfNeeded()
        restoreLandscapeFloatingChrome()
        clearLandscapeLayout()
        clearLandscapePage()
        loggedLandscapeCover = 0
        didLogLandscapeTitle = false
        // 动效封面：连素材与解析结果一起收（这一页的账本本来就是"清干净"，见文件头）。
        NowPlayingMotionArtwork.detach()
        lyricsDissolveView?.removeFromSuperview()
        lyricsDissolveView = nil
        canvasCell = nil
        didLogCanvas = false
        lyricsCreditView?.removeFromSuperview()
        lyricsCreditView = nil
        lyricsModeRevealed = false
        lyricsRevealPending = false
        metadataArtworkTrackId = ""
        metadataArtworkImage = nil
        metadataArtworkLoading = false
        metadataArtworkAttempts = 0
        artworkShell = nil
        artworkHost = nil
        artworkView = nil
        artworkMask = nil
        lastArtworkImage = nil
        titleRow = nil
        titleRowBase = nil
        removeTitleTapTargets()
        didLogTitleTapTargets = false
        didLogMissingTapLabels = false
        bottomStack = nil
        bottomStackBase = nil
        didLogBottomStack = false
        grabber = nil
        fieldHost = nil
        fieldSolid = nil
        fieldBackdrop = nil
        fieldBlack = nil
        lastBackdropSource = nil
        lastBackdropImage = nil
        lastTrackId = ""
        lastFieldTrackId = ""
        lastFieldImage = nil
        hiddenShells.removeAllObjects()
        shellAlphas.removeAll()
        hiddenChrome.removeAllObjects()
        chromeAlphas.removeAll()
        didLogArtwork = false
        didLogArtworkFrame = false
        didLogField = false
        didLogTitle = false
        didLogFrames = false
        didLogMissingCover = false
        didLogRestore = false
        didLogArtworkHold = false
        didLogCoverHostSkip = false
        didLogWithoutShell = false
        didLogWideGlyphHide = false
        clearProgressState()
        clearTransportState()
        clearFooterState()
        clearHiddenGlyphs()
    }

    private static func revealChrome() {
        for view in hiddenChrome.allObjects {
            guard let original = chromeAlphas[ObjectIdentifier(view)] else { continue }
            if view.alpha != original { view.alpha = original }
        }
    }

    private static func teardownField() {
        fieldHost?.removeFromSuperview()
        fieldHost = nil
        fieldSolid = nil
        fieldBackdrop = nil
        fieldBlack = nil
        // 下一块 field 是全新的视图（alpha 默认 1）：把律动的基线一起归位。
        audioPulseBreath = 0
    }

    private static func teardownArtwork() {
        // 动效封面挂在封面这一张上 ⇒ 封面一走就停解码（否则那张短片会在看不见的地方一直播）。
        // **不 `detach`**：换壳 / 换宿主之后下一拍还要用同一份文件，清掉就要重新解析。
        NowPlayingMotionArtwork.pause()
        artworkView?.layer.mask = nil
        artworkView?.layer.setAffineTransform(.identity)
        artworkView?.removeFromSuperview()
        artworkView = nil
        artworkHost = nil
        artworkMask = nil
        // 下一张封面是新视图：同一条基线的理由（见 `teardownField`）。
        audioPulseArtwork = nil
        audioPulseScale = 1
    }

    // MARK: - 小工具
    //
    // 封面壳（tilt 里那张 `Encore.ImageView`）。
    private static func shell(in tilt: UIView) -> UIView? {
        var visited = 0
        var queue: [UIView] = [tilt]
        while !queue.isEmpty, visited < 128 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == NowPlayingLyricsPlate.coverImageIdentifier {
                return view
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 标题行：`now-playing-title-label` 的祖父（与 `NowPlayingLyricsPlate.measure` 同一口径）。
    ///
    /// 不能先找 `listIdentifier` 的第一份 list 再在它里面找 label —— pager 里相邻页的 list
    /// 会先被撞上（标题 y = -443）。直接全页 BFS 所有 label，挑**祖父在当前页可见范围**的那一个。
    static func titleRowView(in page: UIView) -> UIView? {
        var queue: [UIView] = [page]
        var visited = 0
        while !queue.isEmpty, visited < 3000 {
            let view = queue.removeFirst()
            visited += 1
            if view.accessibilityIdentifier == NowPlayingLyricsPlate.titleLabelIdentifier,
               let row = view.superview?.superview,
               // 横屏两栏把这一坨收到左栏（内容线贴着安全区）⇒ 标题行的中线会落到页宽的
               // 20% 以内，默认那道 20%…80% 的闸门会把它整个筛掉，`placeTitleRow` 于是
               // 一次都不跑：标题停在**竖屏歌词模式**留下的位移上（y −481，跑到屏幕外），
               // 屏幕上就只剩封面和歌词。
               isControlOnPage(row, in: page, horizontalMargin: 0) {
                return row
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// 上一拍记下的那一行 —— 只要它还在窗口里、还挂在**这一页**底下就认。
    ///
    /// `titleRowView` 是按"在页上"找的（中线必须落在页面范围里）；被我们挪出去的行
    /// 会落在那道闸门之外，但它的 `transform` 恰恰是最需要被还回去的那一份。
    private static func rememberedTitleRow(in page: UIView) -> UIView? {
        guard let row = titleRow, row.window != nil, row.isDescendant(of: page) else { return nil }
        return row
    }

    /// 标题行是不是**已经**被我们挪到缩略图旁边（而且还在窗口里）。
    ///
    /// 换歌 / 页面重建的头一两拍 `titleRowView` 可能还找不到；标题留在原生 y=550，
    /// 而歌词容器正好盖住 174…569 ⇒ 名字被整块吃掉。用它当"能不能亮歌词"的闸门：
    /// 标题真到了缩略图中线附近再挂容器，下一拍再试。
    private static func titleRowPlaced(in page: UIView) -> Bool {
        guard let row = titleRow, row.window != nil else { return false }
        let rect = row.convert(row.bounds, to: page)
        guard rect.width > 1, rect.height > 1 else { return false }
        // 横屏两栏：标题**不**贴缩略图，就留在左栏那一坨里 —— 只要它真的落在左栏内
        // 就算到位（歌词容器在右栏，不会盖住它）。
        if let layout = landscapeLayout(in: page) {
            return rect.minX >= layout.column.minX - 40
                && rect.midX < layout.column.maxX + 8
        }
        let thumb = lyricsThumbFrame(in: page)
        // 中线在缩略图上下各 16pt 以内，且**没有**还停在原生 y（两者差 300+pt 一眼能分开）。
        return abs(rect.midY - thumb.midY) < 16
    }

    /// 我们那张封面是不是**真的落在当前页面上**。
    ///
    /// 换歌时封面可能还挂在上一格 cell 上（`eevee-ios27-artwork@-386,94`，宿主偏了一整页），
    /// 屏幕上只剩模糊底。这时开歌词只会得到"一块歌词卡片 + 没有封面"的半成品。
    /// 等封面回到页面上再亮歌词（下一拍重试）。
    static func artworkOnPage(in page: UIView) -> Bool {
        guard let view = artworkView, view.window != nil, view.superview != nil else { return false }
        let rect = view.convert(view.bounds, to: page)
        guard rect.width > 8, rect.height > 8 else { return false }
        return rect.midX > 0 && rect.midX < page.bounds.width
            && rect.midY > 0 && rect.midY < page.bounds.height
    }

    /// 页内歌词"可以亮出来"的完整条件：标题已经在缩略图旁边 + 封面真的在当前页上。
    private static func lyricsSceneReady(in page: UIView) -> Bool {
        guard titleRowPlaced(in: page) else { return false }
        if artworkOnPage(in: page) { return true }
        // 没有封面的曲目（导入的本地文件常见，Spotify 也没有 image_url）：中间那块封面
        // 永远不会就位。不能因此把歌词永久挡在门外 —— 那看起来就是"点了歌词没反应"。
        return currentTrackHasNoArtwork()
    }

    /// 当前这一首是不是**压根没有封面可用**（本地文件且文件里没有内嵌图，metadata 里也没有地址）。
    private static func currentTrackHasNoArtwork() -> Bool {
        guard let track = eeveeCurrentTrack() else { return false }
        let metadata = track.metadata()
        guard LocalTrackMetadata.isLocal(metadata: metadata) else { return false }
        if let info = LocalTrackMetadata.shared.info(for: track), info.artwork != nil {
            return false
        }
        return (metadata["image_url"] ?? "").isEmpty
    }

    /// 工具行：分享键在 `npv.bottomStackView` 里的那一层祖先。
    private static func footerRowView(in page: UIView) -> UIView? {
        guard let stack = NowPlayingLyricsPlate.findByIdentifier(
            NowPlayingLyricsPlate.bottomStackIdentifier,
            in: page
        ), let share = NowPlayingLyricsPlate.findByIdentifier(
            NowPlayingLyricsPlate.shareButtonIdentifier,
            in: page
        ) else { return nil }
        var current: UIView? = share
        while let view = current, view !== stack {
            if view.superview === stack { return view }
            current = view.superview
        }
        return nil
    }

    /// 封面所在的**整页**祖先（contentlayer 的 cell，414×896）。
    ///
    /// 整页大的祖先**不止一个** —— 换歌 / cell 复用时，第一张 414×896 的祖先有可能
    /// 是**控件上面那一层**。我们的 field 是整页大的，插进那一层就会把
    /// `npv.bottomStackView` 整块盖住（缩略图还在，因为它在 field 上面）。
    /// 所以：整页祖先里**跳过任何包含 bottomStack 的**，只认封面自己那一格；
    /// 全都不合适时才退回老行为（至少封面还在）。
    private static func fullPageAncestor(of view: UIView, in page: UIView) -> UIView? {
        // Canvas 页：封面壳在 Canvas 格里，而格子本身就是为了铺满整页 —— 直接把我们的
        // 封面 / field 挂到这一格上，保证它们压在视频与那层文案上面；不依赖祖先里
        // 哪一层先达到整页尺寸、也不依赖那一层与视频的 sibling 顺序。
        if let cell = canvasCell, view.isDescendant(of: cell) {
            return cell
        }
        var current = view.superview
        var fallback: UIView?
        var visited = 0
        while let candidate = current, candidate !== page, visited < 12 {
            visited += 1
            if candidate.bounds.width >= page.bounds.width - 1,
               candidate.bounds.height >= page.bounds.height - 1,
               isControlOnPage(candidate, in: page, requireAlpha: false) {
                if !hostWouldCoverControls(candidate) {
                    return candidate
                }
                if fallback == nil {
                    fallback = candidate
                    if !didLogCoverHostSkip {
                        didLogCoverHostSkip = true
                        writeDebugLog(
                            "[\(logTag)] cover host: skipped a full-page ancestor that holds"
                                + " npv.bottomStackView (its field would cover the controls)"
                        )
                    }
                }
            }
            current = candidate.superview
        }
        return fallback
    }

    /// 这个祖先是不是**把原生控件也包在里面**（它就是控件上面那一层）。
    ///
    /// 用 `isDescendant(of:)` 而不是按 id 全树 BFS：每拍都要问，成本必须是一个深度读。
    private static func hostWouldCoverControls(_ host: UIView) -> Bool {
        guard let stack = controlsStackForComparison(), stack.window != nil else { return false }
        return stack.isDescendant(of: host)
    }

    /// 宿主的**绘制顺序**是不是在 `npv.bottomStackView` 之上。
    ///
    /// `hostWouldCoverControls` 只查"宿主是不是把控件包在里面"；还有一种更隐蔽的情况 ——
    /// 宿主与控件是**兄弟层级**，而宿主那一支被 Spotify 提到了前面（换歌 / 打开歌词时
    /// 重建 contentlayer 就会这样）。那时 `stack.isDescendant(of: host)` 是假，
    /// 但整页大的 field 照样盖住控件。这里按"从根到该视图的 subview 下标"比较绘制顺序。
    private static func hostIsAboveControls(_ host: UIView) -> Bool {
        guard let stack = controlsStackForComparison(), let window = stack.window,
              host.window === window else { return false }
        if stack.isDescendant(of: host) { return true }
        let hostPath = subviewPath(of: host)
        let stackPath = subviewPath(of: stack)
        guard !hostPath.isEmpty, !stackPath.isEmpty else { return false }
        let count = min(hostPath.count, stackPath.count)
        var i = 0
        while i < count, hostPath[i] == stackPath[i] { i += 1 }
        // 一条是另一条的前缀：`host` 是控件的祖先（控件在 host 里面）⇒ 盖住；
        // 反过来（host 在控件里面）不可能、也不该判成盖住。
        if i == count { return hostPath.count <= stackPath.count }
        return hostPath[i] > stackPath[i]
    }

    /// 从根到 `view` 每一层的 subview 下标。
    private static func subviewPath(of view: UIView) -> [Int] {
        var path: [Int] = []
        var node = view
        while let parent = node.superview {
            path.append(parent.subviews.firstIndex(of: node) ?? 0)
            node = parent
        }
        return Array(path.reversed())
    }

    /// `bottomStack`（可能还没被 `placeBottomStack` 记下来）。
    private static func controlsStackForComparison() -> UIView? {
        if let stack = bottomStack, let page = lastPage, isControlOnPage(stack, in: page) {
            return stack
        }
        guard let page = lastPage else { return nil }
        return bottomStackView(in: page)
    }

    /// 一次性把各行的真实坐标打出来（排查排版问题靠它）。
    private static func logFrames(in page: UIView) {
        func text(_ identifier: String) -> String {
            guard let view = NowPlayingLyricsPlate.findByIdentifier(identifier, in: page) else {
                return "\(identifier)=missing"
            }
            // ⚠️ 用 `convert`（带 transform）：底部那一坨被整体上移 55pt，
            // `untransformed` 打出来的是**上移之前**的坐标，排查时会误判成"没生效"。
            let rect = view.convert(view.bounds, to: page)
            return "\(identifier)=\(Int(rect.minX)),\(Int(rect.minY))"
                + " \(Int(rect.width))×\(Int(rect.height))"
        }
        var parts: [String] = [
            "page=\(Int(page.bounds.width))×\(Int(page.bounds.height))",
            text(NowPlayingLyricsPlate.progressUnitIdentifier),
            text(NowPlayingLyricsPlate.playButtonIdentifier),
            text(NowPlayingLyricsPlate.shareButtonIdentifier),
            text("Components.UI.AddToButton"),
            text(NowPlayingLyricsPlate.bottomStackIdentifier),
            text(NowPlayingLyricsPlate.minimizeButtonIdentifier),
            text(navTitleIdentifier),
            text(contextMenuIdentifier),
        ]
        if let row = titleRow {
            let rect = row.convert(row.bounds, to: page)
            parts.append(
                "titleRow=\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))"
            )
        }
        writeDebugLog("[\(logTag)] frames — " + parts.joined(separator: " · "))
    }
}
