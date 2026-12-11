import EeveeSpotifyC
import Foundation
import Orion

/// 当前曲目的来源。9.2.6 的 `NowPlayingPlatformSwiftServiceImplementation` 不提供
/// `provideStatefulPlayer` / `provideStatefulPlayerWithFeatureIdentifier:`，工厂那条路断了，
/// `statefulPlayer` 于是恒为 nil。歌词链路要「当前曲目的标题/歌手」，拿不到就抛
/// `noCurrentTrack`：自定义歌词不出，`⋯` 菜单里「歌词偏移」「歌词来源」两行也没有内容。
///
/// 三条来源，按可靠性排：
/// ① `StatefulPlayerInstanceHook` 从实现类自己的方法上抓到的活播放器
///    （`NowPlaying_PlatformImpl.StatefulPlayerImplementation`，9.2.6 上仍在，且有 `-currentTrack`）；
/// ② 播放页自己的 `loadedTrack`（旧版本的路子）；
/// ③ C 侧缓存的 `SPTPlayerState -track`（`-track` 只有一句 ivar getter，9.2.6 上仍在）。
func eeveeCurrentTrack() -> SPTPlayerTrack? {
    if let track = statefulPlayer?.currentTrack() {
        return track
    }

    if let track = nowPlayingScrollViewController?.loadedTrack {
        return track
    }

    guard let track = eeveeCachedPlayerStateTrack() else { return nil }

    // ⚠️ 这里**不能**写 `as? SPTPlayerTrack` —— 那是一个**永远失败**的转换。
    //
    // `SPTPlayerTrack` 在 Spotify 里是一个**类**（9.2.6 的 `__objc_classlist` 里逐字有
    // `SPTPlayerTrack`，而 `__objc_protolist` 里根本没有这个名字），我们手写的同名
    // `@objc protocol` 只是让编译期能调那几个方法。`as?` 走的是 `conformsToProtocol:`，
    // 类当然不遵守我们自己的协议 ⇒ 恒为 nil ⇒ 取词那条路判 `noCurrentTrack`，
    // 等满 3 秒后放行 Spotify 的官方歌词。
    //
    // 所以按 `statefulPlayer` 那条老路走：直接搬指针（`Dynamic.convert` 就是 `unsafeBitCast`），
    // 不做一致性检查。返回的对象确实实现了 `trackTitle` / `artistName` / `metadata` / `URI`
    // （已在 9.2.6 的方法表里逐个核对过）。
    return Dynamic.convert(track as AnyObject, to: SPTPlayerTrack.self)
}

/// C 侧缓存的那份 track。`EeveePlayerStateTrackCopy()` 交回来的是 +1，
/// 用 `takeRetainedValue()` 接过来交给 ARC —— 缓存随时会被别的线程换掉，只有拿住一份
/// 持有引用，后面读 `trackTitle` 时才不会踩到已释放的对象。
private func eeveeCachedPlayerStateTrack() -> AnyObject? {
    guard let raw = EeveePlayerStateTrackCopy() else { return nil }
    return Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(raw)).takeRetainedValue()
}

/// 三条来源各自有没有值 —— 排查「取词拿不到曲目」时只打这一行。
/// `playerState=` 后面带**类名**：nil 和「拿到了但类型不对」必须能分开。
func eeveeTrackSourcesSummary() -> String {
    let playerState = eeveeCachedPlayerStateTrack().map { String(describing: type(of: $0)) } ?? "nil"

    return "stateful=\(statefulPlayer != nil)"
        + " scroll=\(nowPlayingScrollViewController != nil)"
        + " playerState=\(playerState)"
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
