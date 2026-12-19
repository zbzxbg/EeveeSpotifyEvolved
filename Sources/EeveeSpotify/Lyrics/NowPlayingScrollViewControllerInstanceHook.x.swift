import Orion
import UIKit

private let nowPlayingRefLock = NSLock()
private weak var _statefulPlayer: AnyObject?
private weak var _backgroundViewModel: AnyObject?
private weak var _scrollDataSource: AnyObject?
private weak var _nowPlayingScrollViewController: AnyObject?
private weak var _npvScrollViewController: AnyObject?

var statefulPlayer: StatefulPlayerImplementation? {
    get {
        nowPlayingRefLock.lock()
        defer { nowPlayingRefLock.unlock() }
        // 这里不能写 `as? StatefulPlayerImplementation`。`StatefulPlayerImplementation` 是本仓库
        // 手写的 @objc protocol，Spotify 的类并没有在运行时声明遵守它 ⇒ 动态转换恒为 nil。
        // 9.2.10 的日志里因此每秒钟都有几十上百行 "captured StatefulPlayerImplementation
        // from its own method"（`adoptStatefulPlayer` 的 `guard statefulPlayer == nil` 永远为真）,
        // 所有直接读 `statefulPlayer` 的旧路径（锁屏的 currentTrack / refreshPlayerClock 等）
        // 也全都拿不到播放器。Project 里 `SPTPlayerTrack` 已经踩过同一个坑，统一走
        // `Dynamic.convert`（unsafeBitCast），不做协议一致性检查。
        guard let player = _statefulPlayer else { return nil }
        return Dynamic.convert(player, to: StatefulPlayerImplementation.self)
    }
    set { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; _statefulPlayer = newValue as AnyObject? }
}

var backgroundViewModel: SPTNowPlayingBackgroundViewModel? {
    get { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; return _backgroundViewModel as? SPTNowPlayingBackgroundViewModel }
    set { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; _backgroundViewModel = newValue as AnyObject? }
}

var scrollDataSource: NowPlayingScrollDataSourceImplementation? {
    get { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; return _scrollDataSource as? NowPlayingScrollDataSourceImplementation }
    set { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; _scrollDataSource = newValue as AnyObject? }
}

var nowPlayingScrollViewController: NowPlayingScrollViewController? {
    get { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; return _nowPlayingScrollViewController as? NowPlayingScrollViewController }
    set { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; _nowPlayingScrollViewController = newValue as AnyObject? }
}

var npvScrollViewController: NPVScrollViewController? {
    get { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; return _npvScrollViewController as? NPVScrollViewController }
    set { nowPlayingRefLock.lock(); defer { nowPlayingRefLock.unlock() }; _npvScrollViewController = newValue as AnyObject? }
}

// `provideStatefulPlayerWithFeatureIdentifier:` 是 Spotify DI 的工厂方法：
// **每个消费者各自解析一次**，一次打开全屏歌词页会构造几十个组件（ElementFactory /
// ViewBinder / EffectHandler…），于是同一 feature 会在一瞬间刷出二三十条相同日志。
// 这里按 feature 记数：每个 id 只记前 3 条，第 4 条提示一次后静音。
// 加锁是因为该 hook 可能在任意线程被调用。
private var statefulPlayerLogCounts: [String: Int] = [:]
private let statefulPlayerLogLock = NSLock()

private func logStatefulPlayerResolution(_ identifier: NSString) {
    guard UserDefaults.detailedLogProbes else { return }
    let key = identifier as String
    statefulPlayerLogLock.lock()
    let count = (statefulPlayerLogCounts[key] ?? 0) + 1
    statefulPlayerLogCounts[key] = count
    statefulPlayerLogLock.unlock()

    if count <= 3 {
        writeDebugLog("[Lyrics] statefulPlayer resolved (feature: \(key)) [#\(count)]")
    } else if count == 4 {
        writeDebugLog("[Lyrics] statefulPlayer resolved (feature: \(key)) — further logs suppressed for this feature")
    }
}

class LegacyNowPlayingPlatformSwiftServiceImplementationHook: ClassHook<NSObject> {
    // 原来挂在 IOS14PremiumPatchingGroup 上，而 9.1.x 分支只激活 PremiumBootstrapGroup，
    // 结果 `statefulPlayer` 在 9.1.x 上永远抓不到。逐词歌词的播放进度、以及歌词需要的曲目元数据
    // 都依赖它，所以改挂到歌词启用时必定激活的 BaseLyricsGroup。
    // 目标类/方法在 9.1.x 上均存在（已核对二进制）。
    typealias Group = BaseLyricsGroup
    static let targetName = "NowPlaying_PlatformImpl.NowPlayingPlatformSwiftServiceImplementation"
    
    func provideStatefulPlayer() -> StatefulPlayerImplementation {
        let player = orig.provideStatefulPlayer()
        statefulPlayer = player
        logStatefulPlayerResolution("legacy" as NSString)
        return player
    }
}

class NowPlayingPlatformSwiftServiceImplementationHook: ClassHook<NSObject> {
    // 同上：改挂 BaseLyricsGroup，保证 9.1.x 上也能拿到 statefulPlayer。
    typealias Group = BaseLyricsGroup
    static let targetName = "NowPlaying_PlatformImpl.NowPlayingPlatformSwiftServiceImplementation"
    
    func provideStatefulPlayerWithFeatureIdentifier(_ identifier: NSString) -> StatefulPlayerImplementation {
        let player = orig.provideStatefulPlayerWithFeatureIdentifier(identifier)
        statefulPlayer = player
        logStatefulPlayerResolution(identifier)
        return player
    }
}

/// 9.2.6：`provideStatefulPlayer` / `provideStatefulPlayerWithFeatureIdentifier:` 两个工厂方法
/// 都不在了，上面那两个 hook 于是永不装，`statefulPlayer` 恒为 nil —— 取词拿不到曲目
/// （`noCurrentTrack`）、逐词进度没有位置源、播放图标按 `isPlaying=false` 画反，全是这一个根因。
///
/// **实现类本身还在**：`NowPlaying_PlatformImpl.StatefulPlayerImplementation`，而且它自己就有
/// `-currentTrack`（`@16@0:8`）、`-position`（`d16@0:8`）、`-setPlayerState:`（`v24@0:8@16`）——
/// 已经在 9.2.6 的 `__objc_classlist` 里逐字核对过（类名 `_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation`，
/// 实例变量 `_track` 的类型就是 `@"SPTPlayerTrack"`）。
///
/// 所以不再等工厂把实例交出来：**它自己开口的时候抓一次**。三个入口都挂，谁先来谁算数
/// （`-currentTrack` 是取词链路一定会问的，`-setPlayerState:` 是每次播放状态变化都会走的）。
/// 抓到之后整条链路照旧读 `statefulPlayer`，不需要改下游任何代码。
private func adoptStatefulPlayer(_ object: NSObject) {
    guard statefulPlayer == nil else { return }

    statefulPlayer = Dynamic.convert(object, to: StatefulPlayerImplementation.self)
    writeDebugLog("[Lyrics] captured StatefulPlayerImplementation from its own method")
}

class StatefulPlayerInstanceHook: ClassHook<NSObject> {
    typealias Group = BaseLyricsGroup
    static let targetName = "_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation"

    func currentTrack() -> SPTPlayerTrack? {
        adoptStatefulPlayer(target)
        return orig.currentTrack()
    }

    func position() -> Double {
        adoptStatefulPlayer(target)
        return orig.position()
    }

    func setPlayerState(_ state: NSObject?) {
        adoptStatefulPlayer(target)
        orig.setPlayerState(state)
    }
}

class NowPlayingScrollPrivateServiceImplementationHook: ClassHook<NSObject> {
    // 类还在，但 `provideScrollViewControllerWithDependencies:` 已被 9.1.x 移除
    // → 隔离组，永不激活。
    // 9.1.x 上 `nowPlayingScrollViewController` / `scrollDataSource` 因此恒为 nil，
    // 依赖它们的路径都已有 nil 兜底。
    typealias Group = V91UnavailableLyricsGroup
    static let targetName = "NowPlaying_ScrollImpl.NowPlayingScrollPrivateServiceImplementation"
    
    func provideScrollViewControllerWithDependencies(_ dependencies: NSObject) -> UIViewController {
        let scrollViewController = orig.provideScrollViewControllerWithDependencies(dependencies)
        
        if NSStringFromClass(type(of: scrollViewController)) ~= "NowPlayingScrollViewController" {
            nowPlayingScrollViewController = Dynamic.convert(
                scrollViewController,
                to: NowPlayingScrollViewController.self
            )
            writeDebugLog("[Lyrics] Captured NowPlayingScrollViewController")
        }
        else {
            scrollDataSource = Ivars<NowPlayingScrollDataSourceImplementation>(target)
                .$__lazy_storage_$_scrollDataSource
            npvScrollViewController = Dynamic.convert(
                scrollViewController,
                to: NPVScrollViewController.self
            )
            writeDebugLog("[Lyrics] Captured NPVScrollViewController + scrollDataSource")
        }
        
        backgroundViewModel = Ivars<SPTNowPlayingBackgroundViewModel>(dependencies)
            .backgroundViewModel
        
        return scrollViewController
    }
}
