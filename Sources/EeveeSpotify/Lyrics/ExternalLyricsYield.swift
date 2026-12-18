import Foundation
import MachO

/// 让同一进程里其他注入插件的歌词模块让位给 EeveeSpotify。
///
/// 目前识别的 spotifyglass 系列（Taurus / Chroma）通过标准 defaults 里的
/// `spotifyglass.lyricsProviders` 决定是否接管歌词：空数组表示不接管。
/// 我们自己的歌词启用时备份并清空这个键，同时把 Taurus 的
/// `spotifyglass.lyrics.besideEevee` 强制设为关闭；我们关闭歌词时再还原。
/// 另外写入 `eeveeSpotifyLyricsActive` 布尔标记，供其他插件读取后主动让位。
enum ExternalLyricsYield {
    static let activeMarkerKey = "eeveeSpotifyLyricsActive"

    private static let providersKey = "spotifyglass.lyricsProviders"
    private static let besideEeveeKey = "spotifyglass.lyrics.besideEevee"
    private static let backupKey = "eeveeSpotify.yield.spotifyglassBackup"

    private static let lock = NSLock()
    private static var cachedSpotifyglassLoaded = false
    private static var noticeScheduled = false

    /// 我们自己的歌词模块是否在接管歌词（与 Tweak 的激活条件一致）。
    static var ownLyricsActive: Bool {
        (UserDefaults.lyricsSource.isReplacingLyrics
            || UserDefaults.experimentsOptions.appleMusicOfficialTtml)
            && !NgzhwmSettingsViewModel.isLyricsFeatureDisabled
            && !eeveeEnvFlag("EEVEE_DISABLE_ALL")
    }

    /// 按当前设置同步让位状态；主线程与后台都可调用。
    static func sync() {
        lock.lock()
        let didChange = syncLocked()
        lock.unlock()
        if didChange {
            scheduleYieldNoticeIfNeeded()
        }
    }

    /// 调用方已持有 `lock`。返回本次是否改动了 spotifyglass 的歌词设置。
    private static func syncLocked() -> Bool {
        let defaults = UserDefaults.standard
        let active = ownLyricsActive
        if defaults.object(forKey: activeMarkerKey) as? Bool != active {
            defaults.set(active, forKey: activeMarkerKey)
        }

        guard spotifyglassLoaded() else { return false }

        if active {
            if defaults.object(forKey: backupKey) == nil {
                var backup: [String: Any] = [:]
                if let providers = defaults.object(forKey: providersKey) {
                    backup["providers"] = providers
                }
                if let beside = defaults.object(forKey: besideEeveeKey) {
                    backup["besideEevee"] = beside
                }
                defaults.set(backup, forKey: backupKey)
            }

            var changed = false
            if (defaults.object(forKey: providersKey) as? [String])?.isEmpty != true {
                defaults.set([String](), forKey: providersKey)
                writeDebugLog("[Yield] cleared spotifyglass.lyricsProviders so its lyrics stand aside")
                changed = true
            }
            if defaults.bool(forKey: besideEeveeKey) {
                defaults.set(false, forKey: besideEeveeKey)
                writeDebugLog("[Yield] disabled spotifyglass.lyrics.besideEevee override")
                changed = true
            }
            return changed
        } else if let backup = defaults.dictionary(forKey: backupKey) {
            if let providers = backup["providers"] {
                defaults.set(providers, forKey: providersKey)
            } else {
                defaults.removeObject(forKey: providersKey)
            }
            if let beside = backup["besideEevee"] {
                defaults.set(beside, forKey: besideEeveeKey)
            } else {
                defaults.removeObject(forKey: besideEeveeKey)
            }
            defaults.removeObject(forKey: backupKey)
            writeDebugLog("[Yield] restored spotifyglass lyrics settings after EeveeSpotify lyrics stood down")
            return false
        }
        return false
    }

    private static func scheduleYieldNoticeIfNeeded() {
        lock.lock()
        let shouldShow = !noticeScheduled && !UserDefaults.hasShownExternalLyricsYieldNotice
        if shouldShow { noticeScheduled = true }
        lock.unlock()
        guard shouldShow else { return }

        onMainThreadSync {
            PopUpHelper.showPopUp(
                delayed: true,
                message: "external_lyrics_yield_notice".localized,
                buttonText: "OK".uiKitLocalized,
                onPresented: {
                    UserDefaults.hasShownExternalLyricsYieldNotice = true
                }
            )
        }
    }

    private static func spotifyglassLoaded() -> Bool {
        if cachedSpotifyglassLoaded { return true }
        for index in 0..<_dyld_image_count() {
            guard let raw = _dyld_get_image_name(index) else { continue }
            let name = String(cString: raw).lowercased()
            if name.hasSuffix("/spotifyglass.dylib")
                || name.hasSuffix("/spotifyglass")
                || name.hasSuffix("/spotifyglass.framework/spotifyglass") {
                cachedSpotifyglassLoaded = true
                writeDebugLog("[Yield] detected spotifyglass (Taurus/Chroma)")
                return true
            }
        }
        if NSClassFromString("SGModPage") != nil || NSClassFromString("SGPage") != nil {
            cachedSpotifyglassLoaded = true
            writeDebugLog("[Yield] detected spotifyglass classes")
            return true
        }
        return false
    }
}
