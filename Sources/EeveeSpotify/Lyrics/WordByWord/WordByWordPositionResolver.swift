// 安全多策略定位播放进度（运行时探测，responds / ivar 检查后再读，绝不裸调）+ 点行跳转。
import Orion
import UIKit
import ObjectiveC
import SwiftUI
import EeveeSpotifyC

// MARK: - 位置解析

@objc protocol WordByWordPositionDoubleGetter { func playbackPosition() -> Double }
@objc protocol WordByWordCurrentPlaybackTimeDoubleGetter { func currentPlaybackTime() -> Double }
@objc protocol WordByWordCurrentTrackTimeSecsGetter { func currentTrackTimeSecs() -> Int64 }
@objc protocol WordByWordPlayerPositionGetter { func position() -> Double }
@objc protocol WordByWordSeekProtocol { func seekTo(_ seconds: Double) }

final class WordByWordPositionResolver {
    static let shared = WordByWordPositionResolver()

    private var getter: (() -> Double)?
    /// `statefulPlayer` 转出来的 `-position` 取用器。抓到一次就存着 —— 这条每帧都在走。
    private var playerPositionGetter: WordByWordPlayerPositionGetter?
    private(set) var sourceLabel: String = "unresolved"
    private var sampleCount = 0
    private var didLogUnresolved = false

    /// 逐策略探测：先试方法（responds 检查后 Dynamic.convert 调用），再试 ivar（class_getInstanceVariable 检查后读取）。
    /// 任一环节检查不通过就跳过，保证永不因猜错签名崩溃。
    func resolve() {
        // 位置源在**每次取值时**再决定，因为 `statefulPlayer` 是被 hook 懒抓进来的
        // （`StatefulPlayerInstanceHook`）—— 第一次问的时候它可能还没露头。
        //
        // 顺序：
        // ① `statefulPlayer.position`（活播放器，9.2.6 上靠它自己的方法把实例抓进来）；
        // ② `SPTPlayerState -position`（C 侧兜底：9.2.6 仍响应 `-position`，但只有别人问它时才更新）。
        //
        // 两条都不成立时**不装 getter**：`currentPositionSeconds()` 会返回 nil，下一次再 resolve
        // —— 保留原来「还没准备好就别硬报 0」的语义。
        let playerReady = (statefulPlayer as? NSObject)?.responds(to: Selector("position")) ?? false
        if playerReady || EeveePlayerStatePositionAvailable() {
            getter = { [weak self] in
                if let p = statefulPlayer as? NSObject, p.responds(to: Selector("position")) {
                    if let cached = self?.playerPositionGetter { return cached.position() }

                    let converted = Dynamic.convert(p, to: WordByWordPlayerPositionGetter.self)
                    self?.playerPositionGetter = converted
                    return converted.position()
                }

                if EeveePlayerStatePositionAvailable() {
                    return EeveePlayerStatePositionCurrent()
                }

                return 0
            }
            sourceLabel = "statefulPlayer.position / SPTPlayerState.position (dynamic)"
            writeDebugLog("[WordByWord] position source: \(sourceLabel)")
            return
        }

        var candidates: [(String, NSObject)] = []
        if let p = statefulPlayer as? NSObject { candidates.append(("statefulPlayer", p)) }
        if let vc = nowPlayingScrollViewController as? NSObject {
            candidates.append(("scrollVC", vc))
            let vm = Ivars<NSObject>(vc).scrollViewModel
            candidates.append(("scrollViewModel", vm))
        }
        if let npv = npvScrollViewController as? NSObject { candidates.append(("npvVC", npv)) }

        for (label, obj) in candidates {
            if obj.responds(to: Selector("playbackPosition")) {
                let g = Dynamic.convert(obj, to: WordByWordPositionDoubleGetter.self)
                getter = { g.playbackPosition() }
                sourceLabel = "\(label).playbackPosition() -> Double"
                writeDebugLog("[WordByWord] position source: \(sourceLabel)")
                return
            }
        }
        for (label, obj) in candidates {
            if obj.responds(to: Selector("currentPlaybackTime")) {
                let g = Dynamic.convert(obj, to: WordByWordCurrentPlaybackTimeDoubleGetter.self)
                getter = { g.currentPlaybackTime() }
                sourceLabel = "\(label).currentPlaybackTime() -> Double"
                writeDebugLog("[WordByWord] position source: \(sourceLabel)")
                return
            }
        }
        for (label, obj) in candidates {
            if let value = ivarInt64(obj, "currentTrackTimeSecs") {
                getter = { Double(value) }
                sourceLabel = "\(label).currentTrackTimeSecs -> Int64(seconds)"
                writeDebugLog("[WordByWord] position source: \(sourceLabel)")
                return
            }
            if let value = ivarDouble(obj, "playbackPosition") {
                getter = { value }
                sourceLabel = "\(label).playbackPosition ivar -> Double"
                writeDebugLog("[WordByWord] position source: \(sourceLabel)")
                return
            }
        }
        if !didLogUnresolved {
            didLogUnresolved = true
            writeDebugLog("[WordByWord] no position source resolved — will retry on next tick")
        }
    }

    /// 返回秒（双精度）。源不可用返回 nil。
    /// 启动时候选对象（statefulPlayer/scrollViewModel 等）可能还没就绪，
    /// 未解析成功时每次调用都重试一次，直到命中某个策略。
    func currentPositionSeconds() -> Double? {
        if getter == nil { resolve() }
        guard let getter else { return nil }
        let raw = getter()
        if sampleCount < 5 {
            sampleCount += 1
            writeDebugLog("[WordByWord] pos sample \(sampleCount): \(raw)")
        }
        return raw
    }

    private func ivarInt64(_ obj: NSObject, _ name: String) -> Int64? {
        for ivarName in [name, "_\(name)"] {
            guard let ivar = class_getInstanceVariable(type(of: obj), ivarName) else { continue }
            guard let rawPointer = object_getIvar(obj, ivar) as AnyObject? else { return nil }
            return unsafeBitCast(rawPointer, to: Int64.self)
        }
        return nil
    }

    private func ivarDouble(_ obj: NSObject, _ name: String) -> Double? {
        for ivarName in [name, "_\(name)"] {
            guard let ivar = class_getInstanceVariable(type(of: obj), ivarName) else { continue }
            guard let rawPointer = object_getIvar(obj, ivar) as AnyObject? else { return nil }
            return unsafeBitCast(rawPointer, to: Double.self)
        }
        return nil
    }
}

// MARK: - 点行跳转 / 双击手势跳转

/// 把播放位置移到 `ms`（毫秒，绝对值）。
///
/// 9.2.10 上 `statefulPlayer` 已经不再响应 `seekTo:`（日志：`[WordByWord] seekTo: unavailable on statefulPlayer`），
/// 所以按"可信度"分三档，前一档缺东西 / 发不出去才走下一档：
///
/// ① `statefulPlayer` 自己的 `seekTo:` / `seekToPosition:` / `seekToMs:` —— 9.1.x 系还有，有就直接用；
/// ② SpeedPitch 钩子记下的活 `SPTEsperantoPlayer`（`SpeedPitchClock.x` 的 C 桥，
///    `seekTo:relative:options:creatorTimestampPositionMs:`，见 `Tweak.h`）；
/// ③ 原生进度条 `SPTNowPlayingSliderV2`（`UISlider`）：把 value 写到目标位置，只给
///    **真的注册了 target** 的事件发 `sendActions`（`.valueChanged` → `.touchUpInside` → `.touchUpOutside`）。
///
/// ②③ 是"发出去不能立刻知道成没成"的路：0.65s 后回读 `SPTPlayerState.position` 复核，位置没到目标
/// 就自动再试下一档（每一档的成败都进日志）。每一次调用都是"先 responds / 类型检查，再调用"，
/// 任何一档缺东西只是跳过，不硬调。
final class WordByWordSeeker {

    /// ②③ 两档。声明顺序 = 尝试顺序（可信度从高到低）。
    private enum Tier: String, CaseIterable, Hashable {
        case esperanto = "SPTEsperantoPlayer"
        case slider = "SPTNowPlayingSliderV2"
    }

    /// 复核窗口（秒）：0.65s 够 Spotify 把一次 seek 落到 `SPTPlayerState.position` 上（播放中再多走 ~0.65s）。
    private static let verifyDelay: TimeInterval = 0.65
    /// 落点容差（秒）：目标前后 2s 内都算到位（关键帧 seek / 播放推进都会差一点）。
    private static let verifyTolerance: Double = 2.0
    /// 进度条那颗 `UISlider` 的 id（真机树：`Slider@-2,0,362,17,id=SPTNowPlayingSliderV2`）。
    /// 与 `NowPlayingIOS27.progressSliderIdentifier` 同一个字面量；那边是 `@MainActor` 类型，
    /// 这里（非隔离的跳转入口）不直接引用它。
    private static let sliderIdentifier = "SPTNowPlayingSliderV2"
    /// 只有最新一次 seek 的复核能触发"再试下一档"：后一次 seek 来了，前一次作废。
    private static var serial = 0
    private static var didDumpSeekProbe = false

    /// 返回"是否至少发出了一档跳转"（②③ 的最终成败在 0.65s 后的复核结果里；`skipToPrevious` 用这个
    /// 返回值决定要不要退到原生上一首按钮）。
    ///
    /// `onFailure` 只在**确实发出了某一档、复核后发现播放位置没动、且下一档也发不出去**时
    /// 才在主线程回调；`skipToPrevious` 用它来退到 Spotify 自己的上一首按钮。
    @discardableResult
    static func seek(toMs ms: Int, onFailure: (() -> Void)? = nil) -> Bool {
        let targetMs = max(0, ms)

        // ① 老版本：statefulPlayer 自己还带着 seek 方法。同步发出，不需要复核。
        if seekViaStatefulPlayer(toMs: targetMs) { return true }

        let baseline = WordByWordPositionResolver.shared.currentPositionSeconds()
        let attempt = beginAttempt()
        guard let fired = fireNextTier(targetMs: targetMs, skipping: []) else {
            writeDebugLog(
                "[WordByWord] seek to \(targetMs)ms FAILED — statefulPlayer has no seek selector, "
                    + "no captured SPTEsperantoPlayer and no usable SPTNowPlayingSliderV2"
            )
            dumpSeekProbeOnce()
            return false
        }
        writeDebugLog("[WordByWord] seek → \(fired.tier.rawValue): \(fired.detail) — target \(targetMs)ms")
        verify(
            attempt: attempt,
            fired: fired,
            targetMs: targetMs,
            baseline: baseline,
            skipping: [],
            onFailure: onFailure
        )
        return true
    }

    // MARK: ① statefulPlayer

    private static func seekViaStatefulPlayer(toMs ms: Int) -> Bool {
        guard let player = statefulPlayer as? NSObject else { return false }
        for name in ["seekTo:", "seekToPosition:", "seekToMs:"] {
            let selector = Selector(name)
            guard player.responds(to: selector) else { continue }
            // 单位：`seekTo:` / `seekToPosition:` 传秒，`seekToMs:` 传毫秒。
            let argument = name == "seekToMs:" ? Double(ms) : Double(ms) / 1000.0
            writeDebugLog("[WordByWord] seek → statefulPlayer.\(name)(\(argument)) — target \(ms)ms")
            EeveeSBInvokeSeekDouble(player, selector, argument)
            return true
        }
        return false
    }

    // MARK: ②③ 备用两档（发出后复核；没动就换下一档）

    private static func beginAttempt() -> Int {
        serial += 1
        return serial
    }

    private static func fireNextTier(
        targetMs: Int,
        skipping: Set<Tier>
    ) -> (tier: Tier, detail: String)? {
        for tier in Tier.allCases where !skipping.contains(tier) {
            switch tier {
            case .esperanto:
                guard EeveeEsperantoPlayerSeekAvailable() else { continue }
                guard EeveeEsperantoPlayerSeekToMilliseconds(targetMs) else { continue }
                let seconds = String(format: "%.2f", Double(targetMs) / 1000.0)
                return (
                    tier,
                    "seekTo:relative:options:creatorTimestampPositionMs:(\(seconds)s, relative 0, options nil)"
                )
            case .slider:
                if let detail = seekViaProgressSlider(targetMs: targetMs) {
                    return (tier, detail)
                }
            }
        }
        return nil
    }

    private static func verify(
        attempt: Int,
        fired: (tier: Tier, detail: String),
        targetMs: Int,
        baseline: Double?,
        skipping: Set<Tier>,
        onFailure: (() -> Void)?
    ) {
        let target = Double(targetMs) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + verifyDelay) {
            guard attempt == serial else { return }
            let after = WordByWordPositionResolver.shared.currentPositionSeconds()
            let reached = after.map { abs($0 - target) <= verifyTolerance } ?? false
            // 没有位置读数就复核不了：相信已经发出去的那一档，不再叠第二次 seek。
            if reached || baseline == nil || after == nil {
                let verdict = reached ? "ok" : "unverified"
                writeDebugLog(
                    "[WordByWord] seek \(verdict) via \(fired.tier.rawValue): "
                        + "\(describe(baseline))s → \(describe(after))s — target \(targetMs)ms"
                )
                return
            }
            writeDebugLog(
                "[WordByWord] seek via \(fired.tier.rawValue) did not move the playhead: "
                    + "\(describe(baseline))s → \(describe(after))s — target \(targetMs)ms, trying the next path"
            )
            let tried = skipping.union([fired.tier])
            guard let next = fireNextTier(targetMs: targetMs, skipping: tried) else {
                writeDebugLog("[WordByWord] seek to \(targetMs)ms FAILED — no seek path moved the playhead")
                dumpSeekProbeOnce()
                onFailure?()
                return
            }
            let nextAttempt = beginAttempt()
            writeDebugLog("[WordByWord] seek → \(next.tier.rawValue): \(next.detail) — target \(targetMs)ms")
            verify(
                attempt: nextAttempt,
                fired: next,
                targetMs: targetMs,
                baseline: baseline,
                skipping: tried,
                onFailure: onFailure
            )
        }
    }

    private static func describe(_ seconds: Double?) -> String {
        guard let seconds else { return "?" }
        return String(format: "%.1f", seconds)
    }

    // MARK: ③ 原生进度条（UISlider）

    /// 找当前屏幕上那颗 `SPTNowPlayingSliderV2`。只认 `UISlider`、只要可见的；多颗时取面积最大的
    /// （听歌页那颗 362×17；同 id 的迷你条进度线更矮，面积选不中它）。没有就返回 nil。
    private static func visibleProgressSlider() -> UISlider? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        let ordered = windows.filter(\.isKeyWindow) + windows.filter { !$0.isKeyWindow }
        var best: UISlider?
        var bestArea: CGFloat = .zero
        for window in ordered {
            var queue: [UIView] = [window]
            var visited = Set<ObjectIdentifier>()
            while !queue.isEmpty {
                let view = queue.removeFirst()
                guard visited.insert(ObjectIdentifier(view)).inserted else { continue }
                queue.append(contentsOf: view.subviews)
                guard view.accessibilityIdentifier == sliderIdentifier,
                      let slider = view as? UISlider,
                      slider.window != nil,
                      !slider.isHidden,
                      slider.alpha > 0.01,
                      slider.bounds.width > 0,
                      slider.bounds.height > 0 else { continue }
                let frame = slider.convert(slider.bounds, to: window)
                guard frame.intersects(window.bounds) else { continue }
                let area = slider.bounds.width * slider.bounds.height
                if area > bestArea {
                    bestArea = area
                    best = slider
                }
            }
        }
        return best
    }

    private static func seekViaProgressSlider(targetMs: Int) -> String? {
        let detail: String? = onMainThreadValue(nil) { () -> String? in
            guard let slider = visibleProgressSlider() else {
                writeDebugLog("[WordByWord] seek via SPTNowPlayingSliderV2: no visible slider in the window")
                return nil
            }
            let minValue = Double(slider.minimumValue)
            let maxValue = Double(slider.maximumValue)
            let span = maxValue - minValue
            guard span.isFinite, span > 0 else {
                writeDebugLog("[WordByWord] seek via SPTNowPlayingSliderV2: unusable range \(minValue)…\(maxValue)")
                return nil
            }
            let targetSeconds = Double(targetMs) / 1000.0
            let duration = currentDurationSeconds()
            let value: Double
            if maxValue <= 1.0001, minValue >= -0.0001 {
                // 0…1：滑杆值是"整首的百分比"。拿不到时长就没法换算 ⇒ 这一档跳过。
                guard let duration, duration > 0 else {
                    writeDebugLog(
                        "[WordByWord] seek via SPTNowPlayingSliderV2: 0…1 slider but track duration is unknown"
                    )
                    return nil
                }
                let fraction = min(max(targetSeconds / duration, 0), 1)
                value = minValue + span * fraction
            } else if let duration, duration > 0, maxValue > duration * 200 {
                // 量级像毫秒（最大值 ≈ 时长 × 1000）。
                value = min(max(targetSeconds * 1000, minValue), maxValue)
            } else {
                // 其余按"秒"（最大值 ≈ 时长），或拿不到时长时直接夹进滑杆范围。
                value = min(max(targetSeconds, minValue), maxValue)
            }
            let oldValue = slider.value
            let events = sliderEventsWithTargets(slider)
            guard !events.isEmpty else {
                writeDebugLog(
                    "[WordByWord] seek via SPTNowPlayingSliderV2: no targets for "
                        + "valueChanged/touchUpInside/touchUpOutside on \(NSStringFromClass(type(of: slider)))"
                )
                return nil
            }
            let newValue = Float(value)
            var sent: [String] = []
            for (event, name) in events {
                // 每发一个事件前都重写一次 value：前一个 handler 可能把滑杆刷回旧位置。
                slider.setValue(newValue, animated: false)
                slider.sendActions(for: event)
                sent.append(name)
            }
            let durationText = duration.map { String(format: "%.1f", $0) } ?? "?"
            return "setValue(\(String(format: "%.3f", Double(oldValue))) → "
                + "\(String(format: "%.3f", Double(newValue)))), range \(minValue)…\(maxValue), "
                + "duration \(durationText)s, events [\(sent.joined(separator: ", "))]"
        }
        return detail
    }

    /// 这颗 slider 上**真的注册了 target** 的事件，按"最可能触发跳转"的顺序。
    private static func sliderEventsWithTargets(_ slider: UISlider) -> [(UIControl.Event, String)] {
        let candidates: [(UIControl.Event, String)] = [
            (.valueChanged, "valueChanged"),
            (.touchUpInside, "touchUpInside"),
            (.touchUpOutside, "touchUpOutside"),
        ]
        var result: [(UIControl.Event, String)] = []
        for (event, name) in candidates {
            let hasTarget = slider.allTargets.contains { target in
                !(slider.actions(forTarget: target, forControlEvent: event)?.isEmpty ?? true)
            }
            if hasTarget { result.append((event, name)) }
        }
        return result
    }

    private static func currentDurationSeconds() -> Double? {
        guard let ms = statefulPlayer?.currentTrack()?.trackDurationMilliseconds, ms > 0 else { return nil }
        return Double(ms) / 1000.0
    }

    // MARK: 全部失败时的现场

    /// 全部路都不通时只转储一次：`statefulPlayer` 与 `SPTEsperantoPlayer` 的方法 / ivar 表进日志，
    /// 下一份日志能直接回答"该换哪个选择器 / 实例到底在哪"（`ClassDumper` 只读枚举，不调任何 selector）。
    private static func dumpSeekProbeOnce() {
        guard !didDumpSeekProbe else { return }
        didDumpSeekProbe = true
        if let player = statefulPlayer as? NSObject {
            ClassDumper.dump("statefulPlayer", player)
        }
        ClassDumper.dump("SPTEsperantoPlayer", class: NSClassFromString("SPTEsperantoPlayer"))
    }
}
