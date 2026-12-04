import Foundation
import Orion

/// 9.2.6 把 `NowPlayingPlatformSwiftServiceImplementation` 的两个 `provideStatefulPlayer*`
/// 方法改掉了（Orion 报 "Could not hook method"），而 `statefulPlayer` 与
/// `nowPlayingScrollViewController` 只由那几个钩子赋值 ⇒ 恒为 nil。歌词链路靠它们拿
/// 「当前曲目的标题/歌手」，拿不到就抛 `noCurrentTrack`，于是自定义歌词整条失效、
/// `⋯` 菜单里「歌词偏移」「歌词来源」两行也跟着消失。
///
/// `SPTPlayerState` 那组选择器（`track` / `position` / `playbackSpeed` …）在 9.2.6 上仍在，
/// 播放页会不停问它 —— 这里把最近一次问到的曲目记下来，作为第三条兜底。
/// 前两条在旧版本上照旧优先，行为不变。
private var lastPlayerStateTrack: SPTPlayerTrack?

struct PlayerStateTrackGroup: HookGroup {}

class SPTPlayerStateTrackHook: ClassHook<NSObject> {
    typealias Group = PlayerStateTrackGroup
    static let targetName = "SPTPlayerState"

    /// 返回类型写 `AnyObject?` 而不是协议类型：Orion 给 hook 生成的签名只需要 "@"，
    /// 具体是不是 `SPTPlayerTrack` 由这里自己判。
    func track() -> AnyObject? {
        let track = orig.track()
        if let track, let typed = track as? SPTPlayerTrack {
            lastPlayerStateTrack = typed
        }
        return track
    }
}

/// 当前曲目：三条来源依次兜底（后两条在 9.2.6 上只有最后一条有值）。
func eeveeCurrentTrack() -> SPTPlayerTrack? {
    statefulPlayer?.currentTrack()
        ?? nowPlayingScrollViewController?.loadedTrack
        ?? lastPlayerStateTrack
}

func activatePlayerStateTrack() {
    let target = SPTPlayerStateTrackHook.targetName
    guard let cls = findTweakClass(target),
          class_getInstanceMethod(cls, Selector(("track"))) != nil else {
        writeDebugLog("[Track] \(target) -track missing — the current track has no fallback")
        return
    }
    PlayerStateTrackGroup().activate()
    writeDebugLog("[Track] \(target) -track hooked — the current track falls back to the player state")
}
