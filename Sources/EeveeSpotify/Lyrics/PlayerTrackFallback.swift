import EeveeSpotifyC
import Foundation

/// 当前曲目的来源。9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
/// `provideStatefulPlayer` / `provideStatefulPlayerWithFeatureIdentifier:`，那两个钩子挂不上，
/// `statefulPlayer` 与 `nowPlayingScrollViewController` 于是恒为 nil。歌词链路要「当前曲目的
/// 标题/歌手」，拿不到就抛 `noCurrentTrack`：自定义歌词不出，`⋯` 菜单里「歌词偏移」「歌词来源」
/// 两行也没有内容。
///
/// 第三条来源在 C 侧（`Sources/EeveeSpotifyC/PlayerStateTrack.x`）：`SPTPlayerState` 仍响应
/// `-track`，只是没人问它，那一层借每帧的 `-position` 替它问一次。前两条在旧版本上照旧优先。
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
            "[Track] SPTPlayerState -position → -track "
                + (installed ? "hooked" : "unavailable; the current track has no fallback")
        )
    }
}
