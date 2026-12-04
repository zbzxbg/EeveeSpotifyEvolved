import EeveeSpotifyC
import Foundation

/// 当前曲目的来源。9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
/// `provideStatefulPlayer` / `provideStatefulPlayerWithFeatureIdentifier:`，那两个钩子挂不上，
/// `statefulPlayer` 与 `nowPlayingScrollViewController` 于是恒为 nil。歌词链路要「当前曲目的
/// 标题/歌手」，拿不到就抛 `noCurrentTrack`：自定义歌词不出，`⋯` 菜单里「歌词偏移」「歌词来源」
/// 两行也没有内容。
///
/// 第三条来源在 C 侧（`Sources/EeveeSpotifyC/PlayerStateTrack.x`）：`SPTPlayerState` 仍响应
/// `-position`，借每帧那一拍同时缓存位置与曲目。9.2.6 上 `-track` 已不存在，钩子改为在内部
/// `respondsToSelector:` 后按需调用，不再以 `-track` 存在为安装前提。前两条在旧版本上照旧优先。
func eeveeCurrentTrack() -> SPTPlayerTrack? {
    statefulPlayer?.currentTrack()
        ?? nowPlayingScrollViewController?.loadedTrack
        ?? (EeveePlayerStateTrackCurrent() as? SPTPlayerTrack)
}

/// 三条来源各自有没有值 —— 排查「取词拿不到曲目」时只打这一行。
func eeveeTrackSourcesSummary() -> String {
    "stateful=\(statefulPlayer != nil)"
        + " scroll=\(nowPlayingScrollViewController != nil)"
        + " playerState=\(EeveePlayerStateTrackCurrent() != nil)"
}

func activatePlayerStateTrack() {
    let installed = EeveePlayerStateTrackInstall()
    if UserDefaults.detailedLogging {
        writeDebugLog(
            "[Track] SPTPlayerState -position hook "
                + (installed
                    ? "installed — position + track (or currentTrack) captured each frame"
                    : "unavailable (SPTPlayerState or -position missing); no position/track fallback")
        )
    }
}
