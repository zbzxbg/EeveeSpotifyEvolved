import Orion
import EeveeSpotifyC
import UIKit
import Foundation
import ObjectiveC.runtime
import os

/// Debug 级统一日志（ng / Reborn-ng 实现）。
/// 受设置里的「启用日志记录」开关控制：关闭时既不写统一日志，也不写导出文件。
private let eeveeLogger = Logger(
    subsystem: "com.eeveespotify",
    category: "debug"
)

/// 日志文件的**串行写队列**。
///
/// 为什么必须有：`appendLogFile` 是"open → seekToEndOfFile → write → close"，本身不是原子操作，
/// 而歌词响应是**并发**处理的（同一首歌的两个 color-lyrics 响应各跑在一个后台队列上，
/// 见 `HttpClientURLSessionHooks`）。两个线程同时 seek 到同一个末尾再各自写 → 有一行被覆盖。
///
/// 现象：第一次响应的 `synthetic line timing applied` **整行消失**，
/// 而它的孪生响应（1 秒后）和其余每一首都在，
/// 且上下文行完整 —— 就是这种丢行。丢行会让"某行不在 = 代码没跑"这类推断直接失效。
///
/// 用 `sync` 而不是 `async`：崩溃取证时最后几行必须已经落盘（异步会把它们留在队列里）。
private let logWriteQueue = DispatchQueue(label: "com.eeveespotify.debuglog.write")

/// 常驻的日志文件句柄，只在 `logWriteQueue` 上访问。
///
/// 为什么不再"每行 open + seek + write + close"：那条链在 iOS 上是毫秒级的（沙箱检查 +
/// 文件元数据），而日志是**突发**来的 —— 启动、配置改写、视图转储都能在一秒里打出上百行，
/// 每行几毫秒就把调用线程（含主线程）按住不放，界面就是"卡"。
/// 句柄常驻之后每行只剩一次 write。
private var logFileHandle: FileHandle?
/// 句柄打不开（容器不可写之类）就不要每行重试。
private var logFileHandleUnavailable = false

/// 时间戳的格式化器，**只在 `logWriteQueue` 上碰**（那条队列是串行的，不需要另加锁）。
///
/// 时区取**设备当前时区**：日志是给人对着手机上的时间读的，偏移就写在行尾
/// （`… 07:03:28 +0800`），换设备/换时区再读也不用脑筋换算。
/// `Date.description` 那样写死 UTC 的话，东八区的早上七点会写成前一晚的二十三点，
/// "几点出的问题"每次都要两边对一遍。
/// 每次取时都重设一次时区：用户改了系统时区不必重启 App 才跟上。
private var logTimestampFormatter: DateFormatter?

/// 只在 `logWriteQueue` 上调用。
private func logTimestamp(_ date: Date) -> String {
    if let formatter = logTimestampFormatter {
        formatter.timeZone = TimeZone.current
        return formatter.string(from: date)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
    formatter.timeZone = TimeZone.current
    logTimestampFormatter = formatter
    return formatter.string(from: date)
}

private func appendLogFile(_ message: String) {
    logWriteQueue.sync {
        let timestamp = logTimestamp(Date())
        let logMessage = "[\(timestamp)] \(message)\n"
        guard let data = logMessage.data(using: .utf8) else { return }
        debugLogFileHandle()?.write(data)
    }
}

/// 只在 `logWriteQueue` 上调用。
private func debugLogFileHandle() -> FileHandle? {
    if let logFileHandle { return logFileHandle }
    guard !logFileHandleUnavailable else { return nil }

    let logPath = NSTemporaryDirectory() + "eeveespotify_debug.log"
    if !FileManager.default.fileExists(atPath: logPath) {
        FileManager.default.createFile(atPath: logPath, contents: nil)
    }
    guard let handle = FileHandle(forWritingAtPath: logPath) else {
        logFileHandleUnavailable = true
        return nil
    }
    handle.seekToEndOfFile()
    logFileHandle = handle
    return handle
}

/// 「清除调试日志」是 `write(toFile:atomically:)` —— 它会**换一个新文件**（写临时文件再改名），
/// 旧句柄指向的那份 inode 已经没人看得见了。所以清完之后必须把句柄关掉重新打开，
/// 否则接下来的日志会写进一个"被删掉的文件"。
func resetDebugLogFile() {
    logWriteQueue.sync {
        logFileHandle?.closeFile()
        logFileHandle = nil
        logFileHandleUnavailable = false
    }
}

/// ⚠️这里**必须**过 `DebugLogSanitizer.sanitize`。
///
/// 理由：这一行同时写文件**和** `os_log(privacy: .public)`，而系统统一日志是清不掉的
/// （设置里的「清除调试日志」只清 App 容器里那份）。只在导出时脱敏的话，
/// 而不是导出按钮里。
func writeDebugLog(_ message: String) {
    guard UserDefaults.enableLogRecording else { return }

    let safe = DebugLogSanitizer.sanitize(message)
    eeveeLogger.debug("\(safe, privacy: .public)")
    appendLogFile(safe)
}

/// 探针专用：只在「更详细日志记录」打开时写（见 `UserDefaults.detailedLogProbes`）。
///
/// 一次性的结构 dump、逐拍几何量测、调参证据都属于这一档；日常那一档只保留
/// "做了什么、结果是什么"的功能行。
func writeDetailedLog(_ message: String) {
    guard UserDefaults.detailedLogProbes else { return }
    writeDebugLog(message)
}

/// 错误级日志：统一日志走 .error 级（Console 可按 error 过滤），导出文件加 [ERROR] 前缀。
func writeErrorLog(_ message: String) {
    guard UserDefaults.enableLogRecording else { return }

    let safe = DebugLogSanitizer.sanitize(message)
    eeveeLogger.error("\(safe, privacy: .public)")
    appendLogFile("[ERROR] \(safe)")
}

/// 令牌捕获的日志节流：**同一种形状只报一次**。
///
/// 「每个带 Bearer 的响应都打一行」在真实使用里约一秒一条 —— 一次 78 秒的会话能刷近百行，
/// 而它要回答的问题只有一个："令牌抓到了没有、形状对不对"。形状（长度 / 段数 / 轮换序号）
/// 变了才是新信息：第一次见到这个形状时，连同来源 URL 一起记下来。
private let tokenCaptureLogLock = NSLock()
private var tokenCaptureLoggedShapes = Set<String>()

func logTokenCaptureOnce(shape: String, from safeURL: @autoclosure () -> String) {
    guard UserDefaults.enableLogRecording else { return }
    tokenCaptureLogLock.lock()
    let isNew = tokenCaptureLoggedShapes.insert(shape).inserted
    tokenCaptureLogLock.unlock()
    guard isNew else { return }
    writeDebugLog("[TokenCapture] \(shape) from \(safeURL())")
}

/// `NSLog` 版日志：同样过一遍脱敏。
///
/// 为什么单独给一个函数：这批调用点**不受**「启用日志记录」开关控制（NSLog 直接进
/// 系统统一日志），也**不进**导出文件。既然开关管不到它们，脱敏就更不能漏 ——
/// 否则用户在设置里关掉日志记录、把文件删干净，
func eeveeSanitizedNSLog(_ message: String) {
    NSLog("%@", DebugLogSanitizer.sanitize(message))
}
// Timestamp of tweak initialization — persists across Orion reinits within the same process
// using an environment variable. This prevents the 30s auth window from resetting
// when the C++ timer triggers a session reinit cycle.
let tweakInitTime: Date = {
    if let existing = getenv("EEVEE_BOOT_TIME"),
       let interval = Double(String(cString: existing)) {
        return Date(timeIntervalSince1970: interval)
    }
    let now = Date()
    setenv("EEVEE_BOOT_TIME", "\(now.timeIntervalSince1970)", 1)
    return now
}()

func exitApplication() {
    UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
    Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in
        exit(EXIT_SUCCESS)
    }
}

// Premium hooks are split so core network/bootstrap patching can stay enabled
// even if certain UI hooks break on a specific Spotify build.
struct PremiumBootstrapGroup: HookGroup { }      // Intercept bootstrap + mutate UCS
struct PremiumUIHooksGroup: HookGroup { }       // UI JSON injections, Siri tweaks, etc.

struct BasePremiumPatchingGroup: HookGroup { }

struct IOS14PremiumPatchingGroup: HookGroup { }
struct NonIOS14PremiumPatchingGroup: HookGroup { }
struct IOS14And15PremiumPatchingGroup: HookGroup { }
struct V91PremiumPatchingGroup: HookGroup { } // For the 9.1.x / 9.2.x family
struct LatestPremiumPatchingGroup: HookGroup { }

// Spotify 9.1.x originally removed the offline helper, so this version family
// skipped the reminder hook entirely. Newer 9.1 builds expose the modern helper
// again. Activate only that hook when its exact Objective-C entry point exists.
func activateV91ServerSidedReminderIfAvailable() {
    let className = ContentOffliningUIHelperImplementationModernHook.targetName
    let selector = Selector((
        "downloadToggledWithCurrentAvailability:addAction:removeAction:pageIdentifier:pageURI:interactionID:"
    ))

    guard let cls = NSClassFromString(className),
          class_getInstanceMethod(cls, selector) != nil else {
        writeDebugLog("[INIT] Server-sided download reminder unavailable on this 9.1.x build")
        return
    }

    LatestPremiumPatchingGroup().activate()
    writeDebugLog("[INIT] Activated server-sided download reminder for 9.1.x")
}

func activatePremiumPatchingGroup() {
    BasePremiumPatchingGroup().activate()
    
    if EeveeSpotify.hookTarget == .lastAvailableiOS14 {
        IOS14PremiumPatchingGroup().activate()
    }
    else if EeveeSpotify.hookTarget == .v91 {
        // 9.1.x versions: Use NonIOS14 hooks but skip offline content hooks
        NonIOS14PremiumPatchingGroup().activate()
        // Only activate if Spotify's UIView category method exists in this build —
        // the method was removed/renamed in 9.1.28 and hooking a missing method is a fatal crash.
        let trackRowsSel = Selector(("initWithViewURI:onDemandSet:onDemandTrialService:trackRowsEnabled:productState:"))
        if UIView.instancesRespond(to: trackRowsSel) {
            V91PremiumPatchingGroup().activate()
        }
    }
    else {
        NonIOS14PremiumPatchingGroup().activate()
        
        if EeveeSpotify.hookTarget == .lastAvailableiOS15 {
            IOS14And15PremiumPatchingGroup().activate()
        }
        else {
            LatestPremiumPatchingGroup().activate()
        }
    }
}

// MARK: - Session protection activation
// Guard each hook group behind runtime checks so minor Spotify updates
// (e.g., 9.1.34 -> 9.1.36) don't crash the app at launch due to
// missing private selectors.
func activateSessionLogoutProtection(minimal: Bool) {
    func log(_ msg: String) {
        NSLog("[EeveeSpotify][SessionProtect] %@", msg)
    }

    @inline(__always)
    func classHasInstanceMethod(_ cls: AnyClass, _ sel: Selector) -> Bool {
        return class_getInstanceMethod(cls, sel) != nil
    }

    if minimal {
        // Only the URLSessionTask hook (used for diagnostics + cancelling revoke endpoints)
        // tends to be stable across minor versions.
        if let cls = NSClassFromString("NSURLSessionTask"), classHasInstanceMethod(cls, #selector(URLSessionTask.resume)) {
            SessionLogoutNetworkHookGroup().activate()
            log("Activated URLSessionTask hooks (minimal)")
        } else {
            log("Skipped URLSessionTask hooks (missing selector)")
        }
        return
    }

    // Auth hooks
    if let cls = NSClassFromString("SPTAuthSessionImplementation") {
        let required: [Selector] = [
            Selector(("logout")),
            Selector(("logoutWithReason:")),
            Selector(("callSessionDidLogoutOnDelegateWithReason:")),
            Selector(("logWillLogoutEventWithLogoutReason:")),
            Selector(("destroy")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutAuthHookGroup().activate()
            log("Activated auth hooks")
        } else {
            log("Skipped auth hooks (missing selector)")
        }
    } else {
        log("Skipped auth hooks (missing class SPTAuthSessionImplementation)")
    }

    // Connectivity hooks
    if let cls = NSClassFromString("_TtC24Connectivity_SessionImpl18SessionServiceImpl") {
        let required: [Selector] = [
            Selector(("automatedLogoutThenLogin")),
            Selector(("userInitiatedLogout")),
            Selector(("sessionDidLogout:withReason:")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutConnectivityHookGroup().activate()
            log("Activated connectivity hooks")
        } else {
            log("Skipped connectivity hooks (missing selector)")
        }
    } else {
        log("Skipped connectivity hooks (missing class SessionServiceImpl)")
    }

    // Ably hooks
    if let cls = NSClassFromString("ARTWebSocketTransport") {
        let required: [Selector] = [
            Selector(("webSocket:didReceiveMessage:")),
            Selector(("webSocket:didFailWithError:")),
        ]
        let ok = required.allSatisfy { classHasInstanceMethod(cls, $0) }
        if ok {
            SessionLogoutAblyHookGroup().activate()
            log("Activated Ably hooks")
        } else {
            log("Skipped Ably hooks (missing selector)")
        }
    } else {
        log("Skipped Ably hooks (missing class ARTWebSocketTransport)")
    }

    // Network hooks
    if let cls = NSClassFromString("NSURLSessionTask"), classHasInstanceMethod(cls, #selector(URLSessionTask.resume)) {
        SessionLogoutNetworkHookGroup().activate()
        log("Activated URLSessionTask hooks")
    } else {
        log("Skipped URLSessionTask hooks (missing selector)")
    }
}

// MARK: - Bootstrap breadcrumbs
@inline(__always)
func eeveeBreadcrumb(_ label: String) {
    let path = NSTemporaryDirectory() + "eeveespotify_boot.txt"
    let ts = Date().description
    let line = "[\(ts)] \(label)\n"
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: path), let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

@inline(__always)
func eeveeEnvFlag(_ name: String) -> Bool {
    guard let v = getenv(name) else { return false }
    let s = String(cString: v).lowercased()
    return s == "1" || s == "true" || s == "yes" || s == "y"
}

// 需要"哪个类持有 has_lyrics"这类运行时答案时，走离线路线：
// Tools/eevee-hookfinder/extract_player_track_class.py —— 直接读解密 IPA 的
// `__objc_classname` / `__objc_methname`，不碰运行时。据此已确认 9.1.86 里
// `SPTPlayerTrack` 存在。运行时探针在本机不可观测也不可控，别再走那条路。

struct EeveeSpotify: Tweak {
    static let version = "2.5.1"
    static let repoSlug = GeneratedConfig.repoSlug

    /// 对外自称的那一串：`EeveeSpotify v2.5.0 https://github.com/<slug>`。
    ///
    /// 谁用它：第三方歌词源要求的标识性 `User-Agent`（AMLL / LRCLIB / lrc.red）。
    /// 那些服务要找人时按这一串找 —— 所以**必须跟着构建仓库走**，不能写死本仓库：
    /// fork 出去的人构建时 `Makefile` 从自己的 `git remote` 生成 `repoSlug`
    /// （CI 里是 `${{ github.repository }}`），UA 里就是他们自己的地址，
    /// 上游收到的问题也就落在真正构建这份 IPA 的仓库上。
    static var identifyingUserAgent: String {
        "EeveeSpotify v\(version) https://github.com/\(repoSlug)"
    }
    
    static var hookTarget: VersionHookTarget {
        let version = Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String
        
        NSLog("[EeveeSpotify] Detected Spotify version: \(version)")
        
        // 9.1 与 9.2 是同一套 hook 目标：9.2.0 上我们 hook 的类名、选择器与 9.1.88
        // 逐条对得上（`SPTDataLoaderService`、`Connectivity_HttpClientKit`、
        // `Settings_PlatformImpl.SettingsListViewController` 等都在），所以按 major.minor
        // 认族。写死 `contains("9.1")` 会把 9.2.0 判成 `.latest` —— 那条分支不挂
        // `PremiumBootstrapGroup`（服务端改写/customize 回放/广告拦截全在里面），
        // 而日志看起来仍然是正常的。
        let parts = version.split(separator: ".").compactMap { Int($0) }
        if parts.count >= 2, parts[0] == 9, parts[1] == 1 || parts[1] == 2 {
            return .v91
        }

        switch version {
        case "9.0.48":
            return .lastAvailableiOS15
        case "8.9.8":
            return .lastAvailableiOS14
        default:
            return .latest
        }
    }
    
    // MARK: - Non-fatal hook error handling
    //
    // Orion's default `handleError(_:)` forwards to `handleErrorDefault(_:)`, which logs
    // and then calls `fatalError`, instantly killing the app. This fires for ANY hook that
    // fails to activate - a missing target class, a renamed/removed selector, a method-add
    // conflict, etc. Critically, this can happen for hooks in `DefaultGroup`
    // (e.g. UIOpenURLContextHook, UIApplicationLiveContainerSharingHook), which Orion
    // activates automatically during its init sequence, BEFORE `EeveeSpotify.init` runs -
    // so none of the NSClassFromString/selector guards below can protect against it.
    //
    // Since this codebase already treats individual hook groups as independently optional
    // (kill switches, per-group existence checks, "minimal" fallbacks for 9.1.x), a single
    // hook failing to bind on an unexpected Spotify/iOS build should degrade gracefully
    // instead of taking down the whole app. Log it and move on.
    static func handleError(_ error: OrionHookError) {
        let description = error.description
        NSLog("[EeveeSpotify][OrionError] Hook activation failed (non-fatal): %@", description)
        // 进**错误级**而不是 debug：一条 hook 装不上 = 那个功能在这一版上就是静的，
        // 它必须是读日志时能一眼筛出来的东西（`[ERROR]` 前缀 + 统一日志的 `.error` 级）。
        writeErrorLog("[ORION ERROR] \(description)")
        eeveeBreadcrumb("Orion hook activation failed (continuing): \(description)")
        // Deliberately NOT calling handleErrorDefault(error) here - that is what fatalErrors.
    }

    init() {
        // **会话的第一行就写在这里。** 日志文件是跨进程 append 的，而真正那句
        // `=== EeveeSpotify … starting ===` 要等所有 hook 装完才打（后面还跟着一串
        // `[INIT]` 状态）—— 于是它前面那几百行属于哪一次启动，读日志的人只能猜。
        // 这一行给的是**边界 + PID**：同一个文件里 PID 变了 = App 重启过；
        // PID 相同但出现两次 = 同一进程里重入（Orion 重初始化）。
        writeDebugLog(
            "=== session pid \(ProcessInfo.processInfo.processIdentifier)"
                + " · EeveeSpotify \(EeveeSpotify.version)"
                + " · Spotify \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")"
                + " · iOS \(UIDevice.current.systemVersion) ==="
        )
        writeDebugLog(
            "[LOG] recording \(UserDefaults.enableLogRecording ? "ON" : "OFF"),"
                + " detailed probes \(UserDefaults.detailedLogProbes ? "ON" : "OFF")"
        )
        BrowsitaSectionStripper.verboseLog = UserDefaults.detailedLogProbes
        eeveeBreadcrumb("Tweak init() entered")

        // 同步歌词插件的让位状态；再排一次主队列调用，覆盖比我们更晚加载的 spotifyglass。
        ExternalLyricsYield.sync()
        DispatchQueue.main.async {
            ExternalLyricsYield.sync()
        }

        // Reset per-launch bootstrap state; this MUST NOT persist across restarts.
        // Otherwise Spotify can get stuck on splash because bootstrap is cancelled.
        UserDefaults.hasPatchedBootstrap = false

        // Recovery path for private-class changes: this must run before every
        // manual hook activation, including ad and Premium banner blockers.
        if eeveeEnvFlag("EEVEE_DISABLE_ALL") {
            eeveeBreadcrumb("EEVEE_DISABLE_ALL=1 -> returning without hooks")
            return
        }

        // Local-only premium force. Activated first after the recovery kill-switch,
        // before version gating. Independent of patchType / bootstrap
        // patching / network interception. Keeps premium UI/state even if every
        // other Eevee path is disabled.
        activateEeveePremiumForce()

        activateEeveeCrossfadeForce()

        // 默认 flag 覆盖（目前只有一条：听歌页关掉 Canvas 的视频，锁屏不受影响）。
        // 必须在配置改写之前种进去；只种一次，用户删掉后不会再补。
        FlagOverrideStore.seedDefaultsIfNeeded()

        // customize 种子：必须在任何网络改写之前跑。
        //
        // 冷启动第一个 customize 常是 304、没有 body，那条路径下
        // `cachedCustomizeData` 会永远填不满（唯一写入点在 `patch` 里，而它只有拿到
        // body 才会被调用）→ `modifyRemoteConfiguration` 一次都不跑 → `[Flags]` 全灭、
        // flag 替换（含「Flag 覆盖」）静默失效。这里用随包的 `.bnk` 先喂一份，
        // 304 兜底就有东西可回放；真 body 一到即被替换。详见
        // `SpotifyResponsePatcher.seedCustomizeDataIfNeeded`。
        SpotifyResponsePatcher.seedCustomizeDataIfNeeded()

        // 远端配置（flag）的**读时拦截**（移植自上游 `RemoteFlags`）。
        //
        // 与上面那条是两条**互补**的路： customize 改写管"服务端下发的那张表"，
        // 这一条钩的是 `RemoteConfigurationSDK` 的取值入口（bool/int/enum），
        // 所以连"没进 customize 响应、但客户端会去读"的 flag 也盖得住。
        // 两条路读的是同一张表（`FlagOverrideStore`），值不会打架。
        //
        // ⚠️ 它同时是**采集器**：升级 Spotify 后第一次启动会装上这组 hook、把每条读到的
        // flag 记下来（20 秒后写 `flags.json`），设置页那个浏览器页列的就是这张表。
        activateRemoteFlags()

        // 播放器控件触感：开关关着时连 hook 都不装（见 PlayerHaptics.x.swift），
        // 所以不开触感的用户是零开销。开关在设置页读一次，改动需重启。
        activatePlayerHaptics()

        // 上报拦截的**请求侧** hook（响应侧那半在 `SpotifyResponsePatcher.shouldBlock`
        // 里，只是兜底）。这条**总是装**，开关在运行期读 —— 打开就生效，不必重启。
        activateTelemetryRequestBlock()

        // 阻止 App Store 评分弹窗（`SKStoreReviewController` 那两个类方法）。
        // ⚠️ 与上面那条相反：这一条**按开关装不装**（开关只在启动时读一次），
        // 所以设置页那颗开关下面配了「立即重启」。
        activateRatingPromptBlock()

        // 主题换色（AMOLED 纯黑 + 强调色）—— 在**颜色出生点**装 swizzle
        // （`Sources/EeveeSpotifyC/ColorSwap.m`，C 侧 `dispatch_once`）。
        // ⚠️ 必须**早装**：它管的是"之后创建的颜色"，晚装就会有一批界面用旧色画完。
        // 与上面两条一样是"启动时按开关决定装不装" ⇒ 改完要重启。
        activateTheme()

        // ⛔ AMOLED（深色栏底色）已于删除。
        // 理由：新设计语言下它每次布局都主动让位（`if NewDesignLanguage.isActive { 记一行; return }`），
        // 是个纯空操作 + 21KB 死代码；只有兼容模式的构建（`liquid_glass=false`）里才活，
        // 而本仓库只服务新设计基线。它原来承担的那个"运行期观察新设计"的兜底信号
        // 已搬到 `NewDesignYield.observeNewDesignMarkersIfNeeded`。
        //
        // 新设计语言下让我们自己给旧设计打的补丁让位（目前是标签栏那层渐隐遮罩）。
        activateNewDesignYield()

        // ⛔ 听歌页那套外观代码（自绘壳 / 玻璃顶栏 / 吸顶头让位 / 顶部大标题 / 满屏取色背景）
        // 已于**整块删除** —— bug 太多，先放一边，等导航栏这条线收干净再重做。
        // 删掉的是整个文件 `Appearance/NowPlayingShell.x.swift`（含 `StickyHeaderYieldHook`）。
        //
        // 底部标签栏（主页/搜索/音乐库/创建）的真液态玻璃。
        // 真类名从解密 IPA 核出：`NavigationUI_TabBarImpl.TabBarItemElementView`
        // 与 `CreateMenu_TabBarItemImpl.CreateMenuTabBarItemView`。
        activateTabBarGlass()

        // 标签栏内部结构探针：**只读、只打一次日志**，用来量出那条栏的真实层级
        // （谁是底、谁是选中滑块、图标在哪、安全区多少）。
        // 玻璃的尺寸不能按"每颗 103×49"猜：会又难看又挡住选中胶囊 —— 用量出来的值。
        activateTabBarGlassProbe()

        // 音乐库：改**原生**视图的第一批（大标题左对齐 + 收掉顶部滚边渐隐）。
        // 与听歌页那条"加壳"路线不同 —— 它改的是 Spotify 自己的视图，关掉即还原。
        activateLibraryAppearance()

        // 主页头部 —— 与音乐库同一套"AM 化"（大标题贴左 + 头像靠右 + 收 pills/灰纱），
        // 但**挂点不同**：主页的头随滚动动，所以挂在页面的 `viewDidLayoutSubviews` 上（见那个文件头）。
        activateHomeHeaderAppearance()

        // 清爽开关（迷你播放条 / 标签栏渐隐 / free-tier 提示条）。同上：总是装、实时读。
        activateDeclutterChrome()

        // 听歌页**卡片类**清爽（歌词卡 / 了解艺人 / 相关视频 / SongDNA /
        // 现场演出 / 观看流 / 发行倒计时 / 制作名单 / 周边 / 推荐内容，外加一颗总开关）。
        // 与上面那条不同：这些是滚动列表的 cell，"藏"要拦布局去**折成 0 高**，
        // 所以单独一条 hook（`Player/PlayerDeclutter.x.swift`）。
        // 按钮类（shuffle/repeat/addTo/queue/share/connect）**故意不做** —— 藏了功能就没了。
        activatePlayerCardsDeclutter()

        // 播放器控制键的字形替换（藏原生图标 + 叠自己的字形，原生按钮留着）。
        // 做法照 spoti.pw v0.21.1 的 `PlayerControls.x`（GPL-3.0），见 `NowPlayingControlsPlate` 文件头。
        activateNowPlayingControls()

        // 横屏听歌页的方向闸门（放宽窗口遮罩 + 转过来之后进整页歌词）。
        // 目标类缺失只记一行 —— 这个功能整体不生效，App 照常竖屏跑。
        activateNowPlayingLandscape()

        // 换歌那一瞬间的"大封面闪一下"—— **事件驱动**地按住封面。
        // 那条每 0.3s 的复查节拍永远追不上"新封面刚建好"的那一帧（见 `CoverFlashGuard.x.swift`）。
        activateCoverFlashGuard()

        // 队列卡片（Spotify 自己的「队列」弹窗）的**只读**探针 ——
        // 把它的 view 登记给 `ViewTreeDumper`，于是「转储视图树」打开时、弹开队列卡片
        // 那一排要靠它。只登记指针，不改任何视图。
        activateQueueSheetProbe()

        // 艺人页「最新发布」卡片的数据改由 Spotify 自己的 Web API 提供时，
        // 卡片手里只有一个 `spotify:album:…`（页面里"那一格"还是懒加载骨架，没法转发点击）——
        // 打开它只能走 App **自己的**链接分发器。这条 hook 只把那个单例记成弱引用，
        // 真正的门禁在卡片那一侧（见 `SpotifyURIOpener.x.swift`）。目标类缺失只记一行日志。
        activateSpotifyURIOpener()

        // （我们的观感不好，我想让这些页面看起来像 Apple Music）：
        // 歌单页**页头**换成 AM 形态（标题/创建者/长度居中 + shuffle + 白色 Play 胶囊）。
        // 借鉴 spoti.pw **v0.21.1**（GPL-3.0）的 `SGRHeaderInfo` 与 `PlaylistHeader.x`，
        // 实现是本仓库自己的 Swift；目标类与 id 以 `dump-9.1.88` 为准。
        // v1 **只作用于歌单页**，认不出页头就什么都不做（见 `EntityPageHeader.x.swift`）。
        activateEntityPageHeader()

        // （`Spotify--094701.ips`）：艺人简介卡里点「翻译」会把 App 打崩 ——
        // 那张卡直接挂在 window 上、没有 VC 祖先，系统的 `-[UITextInputController _translate:]`
        // 找不到 VC 就 NSAssert。这条只拦"没有 VC 祖先"的文本框（见 `EntityPageHeaderHooks.x.swift`）。
        activateArtistBioTranslateGuard()

        // （歌词偏移放到听歌页，右上角那个按钮）：
        // 播放页 `⋯` 弹出的是一张 sheet（`ContextMenu_InternalImpl.ContextMenuViewController`）——
        // 在它的**表尾**挂一行「歌词偏移」，点开一张 ±25ms 的紧凑面板。
        // 不接管重画整张菜单（那是 taurus 的做法，871 行，换一版就整块失效）；
        // 认不出「这是播放器的菜单」就什么都不做，只留一行日志。
        activatePlayerMenuOffsetRow()

        // Home 那几个小方框的底色会跟着封面的样子跑 ——
        // 借鉴 spoti.pw **v0.21.1** 的 `Redesigned/Home/HomeTiles.m`（GPL-3.0），实现见
        // `Screens/HomeShortcutTiles.x.swift`。认不出卡片就什么都不做，
        // 第一次命中会把卡片结构打进 `[HomeTiles]` 日志（转储器到不了那一层）。
        activateHomeShortcutTiles()

        // （上面能看到一点点全糊封面，但是有条线，割裂感很强）：
        // 页头区（我们的模糊底）与列表区（Spotify 自己画的底色）之间那条硬边 —— 照 pw 的
        // `Kit/SGRRepaint.x`（GPL-3.0）劫住 `CALayer.setBackgroundColor:`，
        // 在我们接管的页面里把底面色**丢掉**。事件驱动，比"每 0.6s 走一遍页面"又准又省
        // （见 `Screens/EntityPageRepaint.x.swift` 文件头）。
        activateEntityPageRepaint()

        // "渐变 / 往下滚保持 / 随艺人变"这三条我们**早就有**（`[PageField] field colour is
        // now #F2F7FB … bottom #A1A5A8` 就是 Nanatsukaze 那页的淡灰底）。真正缺的是 **AM 解决
        // "照片铺到顶"的办法：翻状态栏**（118 黑字 / 119 白字）—— 我们原来一处都没碰过它
        // ⇒ 亮封面上白字直接消失。挂点与依据见
        // `Chrome/EntityPageStatusBar.x.swift` 文件头（Info.plist 没有关掉 VC 控制、
        // 二进制里 `statusBarStyle` 0 命中）。
        activateEntityPageStatusBar()

        // 歌单封面是歌单里前四首歌的专辑封面拼成的一张，但**不用动视图层**就能换成单张：
        // 那个四宫格**不是视图拼的**，地址里就串着四张图的 id
        // （`https://mosaic.scdn.co/<size>/<id1><id2><id3><id4>`，IPA 的 `__cstring` 里逐字有
        // 模板串 `https://mosaic.scdn.co/%lu/%@`）。把路径截到**第一个 40 位 id**，服务端回的
        // 就是一张正常的单张封面。
        // 钩子挂在 `SPTMosaicImageLoaderRequest` 拆路径之前（`load` / `loadMosaic` / `URL`），
        // 而**不是**去藏/替换视图 —— 视图那边拿到的本来就是一张成品图。
        // 细节与关掉开关的效果都在 `Screens/PlaylistSingleCover.x.swift` 文件头。**默认开**。
        activatePlaylistSingleCover()

        // 播放器双击手势：识别器挂在封面那个可访问列表上（控件是它的兄弟视图，收不到
        // 这些触摸）；单击让位与 tilt 单击的让位都在 `PlayerGestureZones` 里。
        activatePlayerGestureZones()

        // 页面转场落位：iOS 26 上不自带导航栏的页面会先低 54pt，转场开始时提前收掉那条栏。
        activatePageTransitionFix()

        // 调试用视图树转储：默认关，开关在「调试」页且打开即生效（那边会直接调
        // `applyEnabledState`）；这里只是让重启后能自动续上。
        ViewTreeDumper.applyEnabledState()

        // 夜：一次性「**探针包**」（`ProbePack`）—— 把"只有装一次机才知道"的
        // 只读事实一次问完（pw v0.21.1 那些目标类在 9.1.88 上还在不在…）。
        // **只读、只打日志**，查完整块删。它走 `writeDebugLog` ⇒「启用日志记录」关着时零动作。
        ProbePack.runOnce()

        // 屏蔽艺人：1 秒一次的只读轮询，发现换歌就判一次（名单空着时它什么都不做）。
        // 不用新增 hook 的原因写在 `BlockedArtistSkip` 顶部。
        BlockedArtistSkip.start()

        // 听歌统计：同一条 1 秒轮询，只读播放位置/速率并把「真的在播」的秒数记到本地。
        // 开关实时读；默认开，关掉只停止累积、不清已有数据。
        ListeningStatsRecorder.shared.start()

        // TESTING: extended ad blocker (NPV/lyrics ad, home brand-ads, in-stream).
        activateEeveeAdBlockerExtended()

        // Block premium upsell / "Like listening without limits?" popups.
        activateUpsellPopupBlocker()

        // Block the newer Swift service-backed Premium sheets/cards used by
        // Spotify 9.1.x. Each target is runtime-gated for minor-version safety.
        activateUpsellServiceBlocker()

        // CMP（ClientMessagingPlatform）营销面的**呈现侧**兜底 ——
        // 全屏「welcome back / 2 个月 Premium」接管、「Final call」首页横幅。
        // 请求侧已经在 `URL+Extension.isPendragonFetchMessageList` 拦了，但**已落盘**的
        // 消息还会弹 ⇒ 这一层管它们。7 个目标类都在 `dump-9.1.88` 里，
        // 每个都带"类/方法存在性"检查，缺了只记日志、不影响其余 hook。
        activateClientMessagingPlatformBlocker()

        // Block upsell components injected into Hub/home JSON (e.g. upgrade banners).
        if NSClassFromString("HUBViewModelBuilderImplementation") != nil {
            AdBlockerGroup().activate()
            NSLog("[EeveeSpotify] AdBlockerGroup activated")
        }

        // activateEeveeFlexGesture
        //
        // Clean Share Links: swizzle the concrete class of UIPasteboard.general in
        // addition to the ClassHook<UIPasteboard> hooks — the general pasteboard is a
        // private subclass whose overridden setters would otherwise bypass base-class
        // swizzles. Installed unconditionally; cleaning is gated per-call by the toggle.
        PasteboardConcreteSwizzler.install()

        // Activate session logout protection first.
        // NOTE: On some Spotify 9.1.x builds, Orion can still crash even if a selector exists
        // (e.g., method type encoding changes). Be conservative for 9.1.x.
        if EeveeSpotify.hookTarget == .v91 {
            // Minimal protection only (safest hook)
            activateSessionLogoutProtection(minimal: true)
        } else {
            activateSessionLogoutProtection(minimal: false)
        }

        let spotifyVersion = Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String
        // Builds handed out through the side-load source carry a build number that
        // moves with the release (the store needs it to see that an update exists),
        // and keep the Spotify build it was made from next to it.
        let spotifyBuild =
            (Bundle.main.infoDictionary?["EeveeSpotifySpotifyBuild"] as? String)
            ?? Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let iosVersion = UIDevice.current.systemVersion
        let deviceModel = UIDevice.current.model

        writeDebugLog("=== EeveeSpotify \(EeveeSpotify.version) starting ===")
        // **默认值变更的补偿**（"Genius 功能默认改成开启"）。
        // `lyricsOptions` 是**整块 JSON** 落盘的 ⇒ 只改 `defaultValue` 追不到已经写过的那份，
        // 所以这里一次性把盘上那份也打开（只做一次，之后尊重用户在设置里的开关）。
        LyricsOptions.applyGeniusFallbackDefaultIfNeeded()
        // （"**默认启用标签用液态玻璃**"）：同上，把
        // `tabBarSystemGlass` 的默认值由关改成**开**；这个键只要被设置页拨过一次，
        // 盘上就是一个具体的 `false` ⇒ 也要补一刀（只做一次，之后尊重用户在设置里的开关）。
        // ⚠️ 关掉它仍然是"完全不动"（内容与高度精确写回），见
        // `UserDefaults.applyTabBarSystemGlassDefaultIfNeeded` 的注释。
        UserDefaults.applyTabBarSystemGlassDefaultIfNeeded()
        // iPad 上的一次性回退：两条玻璃都是按 iPhone 标签栏量的，回退为原生外观并告诉用户。
        // 必须在默认值补偿之后、启动快照之前 —— 这次会话就按回退后的值走。
        IPadFallback.applyIfNeeded()
        // 两条玻璃的启动快照：设置页写的是"下一份值"，本会话一律按这一次的值跑。
        GlassLayout.captureLaunchSnapshot()
        // （整合以下功能…名字为：修改Spotify听歌页布局…默认开启）：
        // 把听歌页那五件结构改动（取色底 / 隐藏播放页模块 / 隐藏官方单行歌词 /
        // 隐藏两颗胶囊 / 歌词进播放器）收进一颗总开关。每次启动都把盘上那五颗键
        // **按总开关归一**一次 —— 旧版本被单独关过的那几项、以及导入旧备份带进来的
        // 单键值，都会在这一次收正；之后总开关就是唯一真相（详见该方法的注释）。
        UserDefaults.normalizeNowPlayingLayoutKeys()
        // （**日/韩罗马化与歌词翻译默认开启，中文罗马化默认关闭**）：把
        // 「日/韩两颗逐语言罗马化开关 = 开」+「不隐藏译文」一次性写进键里 —— **只对没写过的键**，
        // 已经手动选过的设备保持他自己的选择（与上面那条、以及 Genius 回退那条同一条纪律）。
        // ⚠️ 必须写键、不能只改 getter：那几颗键在别处是按**字面量**读的（见该方法上的注释）。
        NgzhwmSettingsViewModel.applyRomanizationAndTranslationDefaultsIfNeeded()
        // 中文那颗反过来：旧版本把它默认写成了开，这里一次性关掉（同样只做一次，之后看设置）。
        NgzhwmSettingsViewModel.applyChineseRomanizationOffDefaultIfNeeded()
        // 这一行是"那一轮跑的是哪一档"的标记：玻璃没出现时，先看它是 ON 还是 OFF。
        writeDebugLog("[INIT] tab bar glass: \(UserDefaults.tabBarSystemGlass ? "ON" : "OFF")")
        writeDebugLog("[INIT] Spotify: \(spotifyVersion) (build \(spotifyBuild))")
        writeDebugLog("[INIT] iOS: \(iosVersion), Device: \(deviceModel)")
        writeDebugLog("[INIT] Hook target: \(EeveeSpotify.hookTarget)")
        writeDebugLog("[INIT] Patch type: \(UserDefaults.patchType)")
        writeDebugLog("[INIT] Lyrics source: \(UserDefaults.lyricsSource)")
        // 一次打出这几个状态：补卡片元素 / 隐藏官方歌词 / 禁用歌词功能 / Genius 回退 /
        // AMLL 优先 / Apple Music 官方 TTML。
        // · 前两项已写死在 `NgzhwmSettingsViewModel`（永远是 ON），保留这两栏是为了让日志
        //   与旧版本对得上；
        // · 禁用歌词功能仍是用户开关，值是它自己；
        // · Genius 回退打的是**用户设置里的原值**（不是"本次是否真的会回退"）：来源选 Genius
        //   或走多级回退时那个开关在设置页不显示、也不参与决策，这里照打原值，
        //   读日志时与同一行的 `Lyrics source:` 合起来看；
        // · 实验开关必须自证 —— 它会**整体覆盖**上面这些设置（连"来源"都不看）。
        writeDebugLog(
            "[INIT] card element inject: "
                + "\(NgzhwmSettingsViewModel.isLyricsCardElementInjectionEnabled ? "ON" : "OFF")"
                + " | official lyrics hidden: "
                + "\(NgzhwmSettingsViewModel.isOfficialLyricsHidden ? "ON" : "OFF")"
                + " | lyrics feature disabled: "
                + "\(NgzhwmSettingsViewModel.isLyricsFeatureDisabled ? "ON" : "OFF")"
                + " | genius fallback: "
                + "\(UserDefaults.lyricsOptions.geniusFallback ? "ON" : "OFF")"
                + " | AMLL preferred: "
                + "\(NgzhwmSettingsViewModel.isAmllPreferred ? "ON" : "OFF")"
                // 实验开关的状态必须自证 —— 它会**整体覆盖**上面这些设置
                // （连"来源"都不看），所以读日志时第一眼就要知道它开没开。
                + " | Apple Music official TTML: "
                + "\(UserDefaults.experimentsOptions.appleMusicOfficialTtml ? "ON" : "OFF")"
        )
        writeDebugLog("[INIT] tweakInitTime: \(tweakInitTime)")

        // **只读**探针 —— 封面图到底由哪个类/哪个选择器加载。
        // 问"歌单封面能不能只显示第一首的专辑封面"，而 的
        // `[selectors]` 桶只给选择器名、不给所属类 ⇒ 只能上设备问一次（不 hook、不调用）。
        ImagePipelineProbe.probeOnce()

        // **只读**探针 —— 专辑页 / 歌单页**头部封面到底是哪一个视图**。
        // 专辑页那张是 `…Header` 的封面元素、**跟着滚动淡入淡出**；歌单页是
        // `Components.Header.UI.ArtworkImage`，
        // 但**封面那一格没有 id、`ViewTreeDumper` 又在深度 24 截断** ⇒ 树里看不到它。
        // 这个探针只在两个头部里往下走走、把"像封面的"打出来（不 hook、不改任何东西，
        // **每页每种头部最多 2 次、最多 6 页**就自己停；按**页**计数，见那个文件）。
        HeaderArtworkProbe.start()

        // （我就一个要求：看起来像 Apple Music）：
        // 专辑页 / 歌单页的 **AM 化** —— ① 取色底（最底层渐变）② 封面下缘溶解。
        // 做法照 pw 的 `AlbumField`：铺在页面最底层，而且**必须先清掉 list / 每个 cell 画的
        // `#121212` 底色**（不清就完全看不见那层 —— 那条坑的近亲是"整页变黑"）。
        // 更正（原文写"两颗开关各自独立、**默认都开**"，两处都与代码不符）：
        // · 用户侧**只有一颗**（`entityPageDissolve`）—— "封面取色底"那条路径已并进它，
        // 且 `EntityPageAppearance.x.swift:317` 读的也是同一个键（老键 `entityPageField` 已删）；
        // · `entityPageDissolve` 默认是 **false**（`UserDefaults+Extension.swift` 里的 `?? false`）。
        // 机制与证据见 `Screens/EntityPageAppearance.x.swift` 文件头。日志 tag：`[PageField]`。
        EntityPageAppearance.start()

        // 隐私 / 触感 / Flag 覆盖的默认值各不相同，所以启动时把**实际生效值**打出来：
        // 排查时"没生效"和"没开"是两件完全不同的事，没有这一行只能靠猜。
        writeDebugLog(
            "[INIT] privacy: blockTelemetry="
                + "\(UserDefaults.blockTelemetry ? "ON" : "OFF")"
                + " observeOnly=\(UserDefaults.telemetryObserveOnly ? "ON" : "OFF")"
                + " extraKeywords="
                + "\(UserDefaults.telemetryExtraKeywords.isEmpty ? "(none)" : UserDefaults.telemetryExtraKeywords)"
                + " | haptics=\(UserDefaults.hapticsEnabled ? "ON" : "OFF")"
                + " strength=\(UserDefaults.hapticsStrength)"
                + " | flag overrides=\(FlagOverrideStore.count)"
        )

        // 把「覆盖配置」（补丁页那个开关）的状态也打出来。
        //
        // 排查"整库变黑 / 听不了歌"时，**H2（我们的 premium 伪装漏了一次）与
        // H1/H3（服务端按会话地区 / 账号风控）的区分全看它开没开**：
        // · 开着还是黑 → 大概率不是产品状态那一层（H1/H3）；
        // · 关着 → 先怀疑 H2，把开关打开再试。
        // 于是"开了覆盖配置也没用"这句话没法验证。
        writeDebugLog(
            "[INIT] patching: overwriteConfig="
                + "\(UserDefaults.overwriteConfiguration ? "ON" : "OFF")"
                + " (ON = the bundled Premium config snapshot fully replaces the one the server sends)"
        )

        // **「不启用 Premium 补丁」那一档以前一行都没有** —— 于是用户那轮
        // 症状出现时 patchType 在哪一档。判读：
        // · `requests` = 我们在改写账号态与 flag（**用户是免费号，这一档才是"能放"的那一档**）；
        // · `disabled` = 服务端说什么就是什么 ⇒ 免费号在这一档**本来就该灰、该放不动**；
        // · `notSet` = 还没定过档（首次启动、或"清空设置"之后）。
        // `hasPatchedBootstrap` = 这次启动 bootstrap 那条路有没有真的改写成功。
        writeDebugLog(
            "[INIT] patching: patchType=\(UserDefaults.patchType)"
                + " (requests = we rewrite the account state and the flags | disabled = we leave it alone,"
                + " which for a free account means grey lists by design)"
                + " | hasPatchedBootstrap=\(UserDefaults.hasPatchedBootstrap ? "ON" : "OFF")"
        )

        // CarPlay crash fix (Issue #16) — safe-gated
        activateCarPlayCrashFix()

        // （已移除：Reincarnated 自带的开屏捐赠彩蛋 Donation.activate
        // —— "Hysan's Elsa Recovery Fund"，第 5/10 次启动弹 toast）
        //
        // Verify critical hook targets exist
        let hookTargets: [(String, String)] = [
            ("SPTAuthSessionImplementation", "SPTAuthSession"),
            ("_TtC24Connectivity_SessionImpl18SessionServiceImpl", "SessionServiceImpl"),
            ("SPTAuthLegacyLoginControllerImplementation", "LegacyLoginController"),
            ("ARTWebSocketTransport", "AblyWebSocket"),
            ("ARTSRWebSocket", "AblySRWebSocket"),
        ]
        var allFound = true
        for (className, label) in hookTargets {
            if NSClassFromString(className) != nil {
                writeDebugLog("[INIT] \(label) class found")
            } else {
                writeDebugLog("[INIT] MISSING class for \(label): \(className)")
                allFound = false
            }
        }
        // 这个私有类的 mangled 名带重编译判别串，9.2.0 又换了宿主模块 —— 两个名字都试，
        // 免得日志把"版本对不上"报成"类丢了"。
        let oauthBridges = [OauthAccessTokenBridgeTargets.spotify92, OauthAccessTokenBridgeTargets.legacy]
        if oauthBridges.contains(where: { NSClassFromString($0) != nil }) {
            writeDebugLog("[INIT] OauthAccessTokenBridge class found")
        } else {
            writeDebugLog("[INIT] MISSING class for OauthAccessTokenBridge")
            allFound = false
        }

        if allFound {
            writeDebugLog("[INIT] All \(hookTargets.count) hook targets verified")
        }

        // `SPTPlayerTrackHook`（见 `CustomLyrics+AllTracksLyrics.x.swift`）在 9.1.x 上挂的是
        // `SPTPlayerTrack`，并在它的 `metadata` 里写 `has_lyrics = "true"`。
        //
        // 这条覆写若没绑上，客户端就只能听 Spotify 服务端的判定 —— 结果是"Spotify 没词的歌"
        // 连**面 B**（与「关于艺人」并列的「歌词」预览卡片）都不建，而**面 A**（封面与歌名
        // 之间的单行歌词）却能正常显示我们注入的歌词（纯音乐 / 未找到歌词都会出现）。
        //
        // 上面那个 6 项的 hookTargets 列表里没有它，所以它一直没被 hook 过。这里补一条，
        // **纯日志、不改行为**：metadata=false 就说明覆写必然无效，不用再去猜。
        if let trackCls = NSClassFromString("SPTPlayerTrack") {
            let hasMetadata = class_getInstanceMethod(trackCls, Selector(("metadata"))) != nil
            let hasURI = class_getInstanceMethod(trackCls, Selector(("URI"))) != nil
            writeDebugLog("[INIT] SPTPlayerTrack: metadata=\(hasMetadata) URI=\(hasURI)")
        } else {
            writeDebugLog("[INIT] MISSING SPTPlayerTrack — the has_lyrics override cannot possibly work")
        }

        // For the 9.1/9.2 family, activate premium patching and lyrics
        if EeveeSpotify.hookTarget == .v91 {

            // Premium patching (9.1/9.2)
            // Always activate the *bootstrap interceptor*; it is required for premium patching.
            if UserDefaults.patchType.isPatching {
                PremiumBootstrapGroup().activate()
                writeDebugLog("[INIT] Activated PremiumBootstrapGroup")

                // Optional UI hooks (safe-gated)
                if let hub = NSClassFromString("HUBViewModelBuilderImplementation"),
                   class_getInstanceMethod(hub, Selector(("addJSONDictionary:"))) != nil {
                    PremiumUIHooksGroup().activate()
                } else {
                    writeDebugLog("[INIT] Skipped PremiumUIHooksGroup (missing HUBViewModelBuilderImplementation/addJSONDictionary:)")
                }

                activateV91ServerSidedReminderIfAvailable()
            }

            // 「实验 → 启用Apple Music官方TTML歌词」也是一个**替换歌词**的源。
            // 它必须在这里就成立，否则禁用歌词替换（`.notReplaced`）
            // 时，整个歌词模块根本不会激活 ⇒ 实验打开也什么都不发生。
            // 覆盖点见 `CustomLyrics.loadCustomLyricsForCurrentTrack` 顶部那一段。
            let lyricsEnabled = UserDefaults.lyricsSource.isReplacingLyrics
                || UserDefaults.experimentsOptions.appleMusicOfficialTtml

            // Lyrics hooks (guarded)
            if lyricsEnabled {
                let fullscreenOK: Bool = {
                    // For 9.1.x, targetName resolves to Lyrics_FullscreenElementPageImpl.FullscreenElementViewController
                    if let cls = NSClassFromString("Lyrics_FullscreenElementPageImpl.FullscreenElementViewController") {
                        return class_getInstanceMethod(cls, #selector(UIViewController.viewDidLoad)) != nil
                    }
                    return false
                }()

                let npvOK: Bool = {
                    if let cls = NSClassFromString("NowPlaying_ScrollImpl.NPVScrollViewController") {
                        return class_getInstanceMethod(cls, #selector(UIViewController.viewWillAppear(_:))) != nil
                            && class_getInstanceMethod(cls, #selector(UIViewController.viewWillDisappear(_:))) != nil
                    }
                    return false
                }()

                // ng 的歌词分组：Base（全屏宿主 / 表格修复）+ Modern（NPV 宿主 + 全屏逐词）。
                // 指向 9.1.74 已消失类的 hook 由 handleError 非致命跳过。
                if fullscreenOK || npvOK {
                    BaseLyricsGroup().activate()
                    ModernLyricsGroup().activate()
                    writeDebugLog("[INIT] Activated ng lyrics groups (Base+Modern)")
                } else {
                    writeDebugLog("[INIT] Skipped ng lyrics groups (no lyrics host on this build)")
                }
            }

            // Settings 入口：9.1.44+ 唯一那条路（见下面）。
            // ⚠️原来这里还有一段"老设置页"（`ProfileSettingsSection` +
            // `SettingsViewController` + `RootSettingsViewController` + 按标题猜设置的兜底）
            // —— 入口类只在 Spotify 9.1.0 上存在（扫过 9.1.0/9.1.74/9.1.76/9.1.86 四个包），
            // 在本仓库唯一的目标版本 9.1.86 上永远走 `else` 打一行 Skipped。**已按死代码删除。**
            //
            // 9.1.44 path — ProfileSettingsSection gone, new SettingsListViewController owns Settings root.
            if NSClassFromString("_TtC21Settings_PlatformImpl26SettingsListViewController") != nil {
                UniversalSettingsIntegrationListVCGroup().activate()
                writeDebugLog("[INIT] Activated SettingsListViewController hook (9.1.44 path)")
            } else {
                writeDebugLog("[INIT] Settings_PlatformImpl.SettingsListViewController missing")
            }
            NSLog("[EeveeSpotify] Initialization complete for the 9.1/9.2 family")
            TrueShuffleHook.install()
            activateSponsorBlock()
            // 「实验 → 显示 Instagram 分享位」：**两条腿一起上** ——
            // ① `ExperimentFlagReplacements` 强制那三条服务端 flag（在任何版本都跑）；
            // ② 这里按 9.1.88 的真实形态 hook 那个 init（类/方法对不上就只打一行日志）。
            InstagramShareDestination.activateIfNeeded()

            // 锁屏动态封面：在系统 Now Playing 的字典里补 `MPMediaItemAnimatedArtwork`。
            // 只挂 `MPNowPlayingInfoCenter`，不需要 appex、也不需要动 bundle id；
            // 开关实时读，Canvas 那条 flag 才需要重启。
            activateLockScreenArtwork()

            // 变速变调：引擎必须在 Spotify 建好自己的音频图**之前**装（已经建好的连接要等下一次
            // 建连才被接管）。
            //
            // ⚠️ **必须先于 AudioTapService**：AudioTap 的 fishhook 是在后台队列上装的，
            // 而它和 SpeedPitch 都要重绑 `AudioUnitSetProperty` / `AudioOutputUnitStart`。
            // 两条安装并发时会出现「fishhook 记下的是原始函数、随后却把重绑写回」的交错：
            // SpeedPitch 的 `setProperty` 从此不在链上，Spotify 的 `MakeConnection` 一次也
            // 收不到 ⇒ `output->source` 恒为 NULL、`tapped()` 恒为 false，速度滑杆永久停在
            // 「开始播放后即可调整」。SpeedPitch 同步装完后再起 AudioTap 的异步安装，
            // fishhook 读到的"重绑前指针"就是 SpeedPitch 的实现 → 链固定为
            // AudioTap → SpeedPitch → 系统，两边都收得到。
            SpeedPitch.activate()
            // 音频观察服务：fishhook **一个进程只装一次**，只读诊断探针与音频驱动功能
            // （封面律动 / 音乐触感）共用它；装的动作在后台队列上，不压启动窗口。
            // 两条都放在 `return` 之前：9.1/9.2 族都在这一支里，后面那段永远不会执行。
            AudioTapService.startAtLaunch()
            // 当前曲目的第三条兜底：9.2.6 上 `provideStatefulPlayer*` 那两个工厂方法不在了，
            // 歌词/封面这些"要当前曲目"的链路改从 `SPTPlayerState` 那次读取里拿。
            activatePlayerStateTrack()
            // 音频驱动功能：两颗开关任一开着才起 30Hz 那条通道（关着时这里是两次 bool 读）。
            AudioReactiveEngine.shared.refresh()
            // AirPods 点头/摇头切歌：开关开着、且耳机真的在给头部姿态数据才启动。
            HeadGestureControls.syncWithSettings()
            // 音频效果（十段 EQ / 前置增益）：开关开着才装 tap，并把系数算好。
            AudioDSP.syncWithSettings()

            // ⚠️⚠️ 这个 `return` 把 `init` 切成了两段 —— 它后面那句 "For other versions"
            // 底下整段在 **9.1/9.2 族（本仓的目标版本）上永远不会执行**。
            // 已经栽过两次：的 karaoke / SponsorBlock / 调试探针，以及
            // 的 beta 提示（`BetaVersionNotice` 写在函数最末尾 ⇒ 一次都没弹过，
            // 已删）。
            // ⇒ **凡是"所有版本都要跑"的东西，加在 return 之前（这里），不要只加在函数末尾。**
            return
        }

        // For other versions, activate all features normally
        // ⚠️删掉的 Instagram 分享位实验挂的是 `SPTSharingSDK` /
        // `SPTShare_FoundationImplProperties` —— **只在 Spotify 9.1.0 上存在**。
        // 按 9.1.88 的形态重做（`Share_FoundationSwiftImpl…Properties` 的 init），
        // 见 `Experiments/Instagram/ShowInstagramDestination.x.swift`。
        InstagramShareDestination.activateIfNeeded()
        
        if UserDefaults.darkPopUps {
            DarkPopUps().activate()
        }
        
        if UserDefaults.patchType.isPatching {
            activatePremiumPatchingGroup()
        }
        
        // 同上 —— 那个实验在"来源 = 禁用歌词替换"时也要让模块活着。
        if UserDefaults.lyricsSource.isReplacingLyrics
            || UserDefaults.experimentsOptions.appleMusicOfficialTtml {
            BaseLyricsGroup().activate()
            
            if EeveeSpotify.hookTarget == .latest {
                ModernLyricsGroup().activate()
            }
            else {
                LegacyLyricsGroup().activate()
            }
        }
        
        // Settings 入口：只留 9.1.44+ 那条（`SettingsListViewController`）。
        // 老的 ProfileSettingsSection / SettingsViewController / RootSettingsViewController /
        // "按标题猜设置"的那条兜底 hook 已于删除（只服务 9.1.86 之前的版本）。
        if NSClassFromString("_TtC21Settings_PlatformImpl26SettingsListViewController") != nil {
            UniversalSettingsIntegrationListVCGroup().activate()
        }

        // These were previously only activated in the 9.1.x branch above
        // (before its early `return`) — meaning karaoke, SponsorBlock, and
        // the debug probes never ran at all on the current/latest Spotify
        // version, only on 9.1.x installs. Each of these functions already
        // self-guards internally on its own enabled/feature flags (see
        // activateSponsorBlock's `opts.enabled` check, for example), so
        // it's safe to call them unconditionally here too.
        activateSponsorBlock()
        activateLockScreenArtwork()
    }
}
