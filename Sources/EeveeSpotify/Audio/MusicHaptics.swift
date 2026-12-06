import AVFoundation
import CoreHaptics
import Foundation
import QuartzCore
import UIKit

/// 「音乐触感」：把 `AudioFeatures` 的 onset 与低频包络变成 Taptic 反馈。
///
/// 两条输出，都是 Core Haptics：
/// · 每一记 onset 一个 **transient** —— 底鼓钝、军鼓脆（sharpness 不同）；
/// · 低频包络驱动一条 **continuous** 的轰鸣，强度跟着 `low` 走，低于阈值就收掉。
///
/// 排程按"声音到达耳朵的时刻"：onset 自带 `hostTime` 与块内偏移，加上
/// `AVAudioSession.outputLatency`（蓝牙很大）再补 `lead`（Core Haptics 从排定时刻到
/// 峰值的那一段）。**迟到超过 `latestTap` 的整记丢弃** —— 宁可少一下，也不打成 off-beat。
///
/// 与界面触感（`HapticFeedback`）是两套开关：那边管"点界面回不回震"（`hapticsEnabled`），
/// 这边管"跟不跟歌震"（`musicHapticsEnabled`）。
///
/// 没有 Core Haptics 的机器（iPad、模拟器）退回 UIKit 的 `impactOccurred`：只有一下，
/// 没有轰鸣 —— 但也不会因此什么都不震。
enum MusicHaptics {

    private static let logTag = AudioFeatures.logTag

    // MARK: - 常数
    //
    // Core Haptics 从"排定的时刻"到 Taptic Engine 达到峰值还有一段延迟，排程时补进去。
    private static let lead: TimeInterval = 0.012
    /// 迟于这个时长的整记丢掉：打出去只会是 off-beat。
    private static let latestTap: TimeInterval = 0.05

    /// 底鼓钝、军鼓脆。`hapticSharpness` 是 Core Haptics 的脆度参数。
    private static let kickSharpness: Float = 0.18
    private static let snareSharpness: Float = 0.65
    private static let rumbleSharpness: Float = 0.08

    /// 低频包络高于 / 低于这两档时轰鸣起 / 停；低于 stop 持续 `rumbleStopAfter` 才真的停。
    private static let rumbleStart: Float = 0.05
    private static let rumbleStop: Float = 0.02
    private static let rumbleStopAfter: CFTimeInterval = 0.3
    /// 轰鸣强度的下发节流：太密只是白写；变化小于 `rumbleStep` 也不写。
    private static let rumbleInterval: CFTimeInterval = 0.025
    private static let rumbleStep: Float = 0.08
    /// 单条 continuous 事件的长度；`loopEnabled` 让它在歌曲里接得上。
    private static let rumbleLength: TimeInterval = 30

    /// 引擎起不来时的重试间隔（每拍重试等于自找卡顿）。
    private static let startRetryAfter: CFTimeInterval = 2

    /// 逐次诊断的预算：一首长歌最多这么多行，别把日志刷爆。
    private static let tapLogBudget = 400

    // MARK: - 状态

    private static var engine: CHHapticEngine?
    private static var engineRunning = false
    private static var lastStartAttempt: CFTimeInterval = 0
    private static var didLogEngineFailure = false
    private static var didLogEngineRunning = false

    private static var rumblePlayer: CHHapticAdvancedPatternPlayer?
    private static var rumbleLevel: Float = 0
    private static var lastRumbleCommandAt: CFTimeInterval = 0
    /// 低频包络第一次掉到 `rumbleStop` 之下的时刻（0 = 现在不在下面）。
    private static var rumbleQuietSince: CFTimeInterval = 0

    private static var lastSeenSerial: UInt64 = 0
    private static var primed = false

    private static var loggedTaps = 0
    private static var didLogBudget = false

    // MARK: - 对外

    /// 用户选的强度档 1…3（默认中档 2）。
    static var strength: Int {
        min(max(UserDefaults.musicHapticsStrength, 1), 3)
    }

    /// 档位 → 强度。中档就能摸到，高档不刺耳，低档在公交上基本感觉不到。
    private static var intensity: Float {
        switch strength {
        case 1: return 0.35
        case 3: return 0.90
        default: return 0.60
        }
    }

    /// 设置页那颗「试一下」：走同一个引擎、同一档强度，能当场分辨"引擎没反应"和"设置没生效"。
    static func testTap() {
        guard isForeground else { return }
        guard let engine = ensureEngine() else {
            HapticFeedback.musicKick(intensity: CGFloat(intensity))
            return
        }
        playTransient(
            intensity: intensity,
            sharpness: kickSharpness,
            at: engine.currentTime,
            engine: engine
        )
    }

    /// 关开关 / 音频停：轰鸣必须先收掉（不然静音之后还在嗡），引擎也停。
    static func reset() {
        if let player = rumblePlayer, let engine = engine {
            _ = try? player.stop(atTime: engine.currentTime)
        }
        rumblePlayer = nil
        rumbleLevel = 0
        rumbleQuietSince = 0
        lastRumbleCommandAt = 0

        lastSeenSerial = 0
        primed = false
        loggedTaps = 0
        didLogBudget = false

        if let engine = engine, engineRunning {
            engine.stop(completionHandler: nil)
        }
        engineRunning = false
        lastStartAttempt = 0
    }

    /// 一拍：消费这一拍新到的 onset、再用低频包络驱动轰鸣。
    ///
    /// - Parameter isFresh: 这一拍有没有读到新的音频回调（false = 音频停了 / 暂停 / 切歌）。
    static func consume(_ snapshot: AudioFeatures.Snapshot, isFresh: Bool, now: CFTimeInterval) {
        guard UserDefaults.musicHapticsEnabled, isForeground else { return }

        guard let engine = ensureEngine() else {
            // 没有 Core Haptics：退回"每拍最多一下"的 UIKit 触感。
            if isFresh { consumeWithoutCoreHaptics(snapshot) }
            return
        }

        guard isFresh else {
            // 音频停了：先让序号重新对齐（下一段不要补打上一段的旧事件），再把轰鸣收掉。
            primed = false
            settleRumble(now: now, engine: engine)
            return
        }

        for onset in freshOnsets(snapshot) {
            play(onset, now: now, engine: engine)
        }
        driveRumble(snapshot.low, now: now, engine: engine)
    }

    // MARK: - onset

    /// 这一拍新到的 onset（按序号从旧到新）。`primed` 之前只对齐、不补打。
    private static func freshOnsets(_ snapshot: AudioFeatures.Snapshot) -> [AudioFeatures.Onset] {
        if !primed || snapshot.onsetSerial < lastSeenSerial {
            lastSeenSerial = snapshot.onsetSerial
            primed = true
            return []
        }
        guard snapshot.onsetSerial > lastSeenSerial else { return [] }

        let seen = lastSeenSerial
        lastSeenSerial = snapshot.onsetSerial
        return [
            snapshot.onsets.0,
            snapshot.onsets.1,
            snapshot.onsets.2,
            snapshot.onsets.3,
        ]
        .filter { $0.serial > seen }
        .sorted { $0.serial < $1.serial }
    }

    /// 打一下：频带决定脆度，强度由 onset 的绝对响度折算，时刻由 `hostTime` 决定。
    private static func play(_ onset: AudioFeatures.Onset, now: CFTimeInterval, engine: CHHapticEngine) {
        let hit = min(max(onset.strength, 0), 1)
        let level = intensity * (0.45 + 0.55 * hit)
        let sharpness = onset.band == 0 ? kickSharpness : snareSharpness

        guard let at = scheduledTime(onset, now: now, engine: engine) else {
            logTap(onset, level: level, delay: nil)
            return
        }
        playTransient(intensity: level, sharpness: sharpness, at: at, engine: engine)
        logTap(onset, level: level, delay: at - engine.currentTime)
    }

    /// 这一记应该排在哪一刻（引擎时基）。返回 nil = 太迟了，丢弃。
    private static func scheduledTime(
        _ onset: AudioFeatures.Onset,
        now: CFTimeInterval,
        engine: CHHapticEngine
    ) -> TimeInterval? {
        // 回调没给 host time（少见）：立刻打，总比不打强。
        guard onset.hostTime != 0 else { return engine.currentTime }

        let session = AVAudioSession.sharedInstance()
        let sound = AVAudioTime.seconds(forHostTime: onset.hostTime)
            + Double(onset.offsetSeconds)
        let target = sound + session.outputLatency + lead
        let delay = target - now
        guard delay > -latestTap else { return nil }
        return engine.currentTime + max(0, delay)
    }

    // MARK: - 轰鸣

    /// 低频包络 → 一条连续震。高于 `rumbleStart` 起、低于 `rumbleStop` 持续一段才停。
    private static func driveRumble(_ low: Float, now: CFTimeInterval, engine: CHHapticEngine) {
        let level = min(1, max(0, low * intensity))

        guard let player = rumblePlayer else {
            guard level >= rumbleStart else { return }
            startRumble(level, engine: engine)
            return
        }

        if level < rumbleStop {
            if rumbleQuietSince == 0 { rumbleQuietSince = now }
            if now - rumbleQuietSince >= rumbleStopAfter { stopRumble(player, engine: engine) }
            return
        }
        rumbleQuietSince = 0

        guard now - lastRumbleCommandAt >= rumbleInterval else { return }
        guard abs(level - rumbleLevel) >= rumbleStep else { return }
        sendRumbleLevel(level, engine: engine)
    }

    /// 音频停了以后也走一遍同一套收尾（不重新起震）。
    private static func settleRumble(now: CFTimeInterval, engine: CHHapticEngine) {
        guard let player = rumblePlayer else { return }
        if rumbleQuietSince == 0 { rumbleQuietSince = now }
        if now - rumbleQuietSince >= rumbleStopAfter { stopRumble(player, engine: engine) }
    }

    private static func startRumble(_ level: Float, engine: CHHapticEngine) {
        let parameters = [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: level),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: rumbleSharpness),
        ]
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: parameters,
            relativeTime: 0,
            duration: rumbleLength
        )
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []) else { return }
        guard let player = try? engine.makeAdvancedPlayer(with: pattern) else { return }
        player.loopEnabled = true
        guard (try? player.start(atTime: engine.currentTime)) != nil else { return }

        rumblePlayer = player
        rumbleLevel = level
        rumbleQuietSince = 0
        lastRumbleCommandAt = CACurrentMediaTime()
        logOnce("[\(logTag)] rumble started at level \(String(format: "%.2f", level))")
    }

    private static func sendRumbleLevel(_ level: Float, engine: CHHapticEngine) {
        guard let player = rumblePlayer else { return }
        let parameter = CHHapticDynamicParameter(
            parameterID: .hapticIntensityControl,
            value: level,
            relativeTime: 0
        )
        _ = try? player.sendParameters([parameter], atTime: engine.currentTime)
        rumbleLevel = level
        lastRumbleCommandAt = CACurrentMediaTime()
    }

    private static func stopRumble(
        _ player: CHHapticAdvancedPatternPlayer,
        engine: CHHapticEngine
    ) {
        _ = try? player.stop(atTime: engine.currentTime)
        rumblePlayer = nil
        rumbleLevel = 0
        rumbleQuietSince = 0
        lastRumbleCommandAt = 0
        logOnce("[\(logTag)] rumble stopped")
    }

    // MARK: - 引擎

    /// 拿到一个已经 start 过的引擎；起不来就返回 nil（退回 UIKit 那条路）。
    private static func ensureEngine() -> CHHapticEngine? {
        if engineRunning, let engine = engine { return engine }

        let now = CACurrentMediaTime()
        guard now - lastStartAttempt >= startRetryAfter else { return nil }
        lastStartAttempt = now

        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            logEngineFailure("this device reports no haptics")
            return nil
        }

        let created: CHHapticEngine
        if let engine = engine {
            created = engine
        } else {
            guard let fresh = try? CHHapticEngine(audioSession: AVAudioSession.sharedInstance()) else {
                logEngineFailure("engine creation failed")
                return nil
            }
            fresh.isAutoShutdownEnabled = true
            // 被系统停掉 / 被要求重启时只把标记放下：下一拍由这里重新 start。
            fresh.stoppedHandler = { _ in
                engineRunning = false
                rumblePlayer = nil
                lastStartAttempt = 0
            }
            fresh.resetHandler = {
                engineRunning = false
                rumblePlayer = nil
                lastStartAttempt = 0
            }
            engine = fresh
            created = fresh
        }

        do {
            try created.start()
        } catch {
            logEngineFailure("engine start failed: \(error.localizedDescription)")
            engineRunning = false
            return nil
        }
        engineRunning = true
        if !didLogEngineRunning {
            didLogEngineRunning = true
            writeDebugLog(
                "[\(logTag)] Core Haptics engine running — taps are scheduled at"
                    + " hostTime + output latency + \(Int(lead * 1000))ms,"
                    + " late ones (> \(Int(latestTap * 1000))ms) dropped"
            )
        }
        return created
    }

    private static func playTransient(
        intensity: Float,
        sharpness: Float,
        at time: TimeInterval,
        engine: CHHapticEngine
    ) {
        let parameters = [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(max(intensity, 0), 1)),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: min(max(sharpness, 0), 1)),
        ]
        let event = CHHapticEvent(eventType: .hapticTransient, parameters: parameters, relativeTime: 0)
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []) else { return }
        guard let player = try? engine.makePlayer(with: pattern) else { return }
        _ = try? player.start(atTime: time)
    }

    // MARK: - 没有 Core Haptics 的那条路

    /// 每拍最多一下：没有排程能力，至少不要糊成一片。
    private static func consumeWithoutCoreHaptics(_ snapshot: AudioFeatures.Snapshot) {
        let onsets = freshOnsets(snapshot)
        guard let onset = onsets.last else { return }
        let hit = min(max(onset.strength, 0), 1)
        let level = CGFloat(intensity * (0.45 + 0.55 * hit))
        if onset.band == 0 {
            HapticFeedback.musicKick(intensity: level)
        } else {
            HapticFeedback.musicSnare(intensity: level * 0.85)
        }
    }

    // MARK: - 日志

    private static func logTap(_ onset: AudioFeatures.Onset, level: Float, delay: TimeInterval?) {
        guard UserDefaults.detailedLogging else { return }
        guard loggedTaps < tapLogBudget else {
            guard !didLogBudget else { return }
            didLogBudget = true
            writeDebugLog("[\(logTag)] tap diag — \(tapLogBudget) line(s) written; further taps are not logged")
            return
        }
        loggedTaps += 1

        let scheduled = delay.map { String(format: "%+.3f", $0) } ?? "dropped (late)"
        writeDebugLog(
            "[\(logTag)] tap \(onset.band == 0 ? "kick" : "snare")"
                + " str=\(String(format: "%.2f", onset.strength))"
                + " int=\(String(format: "%.2f", level))"
                + " at=\(scheduled)"
        )
    }

    private static func logEngineFailure(_ reason: String) {
        guard !didLogEngineFailure else { return }
        didLogEngineFailure = true
        writeDebugLog("[\(logTag)] Core Haptics unavailable — \(reason); using UIKit impacts instead")
    }

    private static func logOnce(_ message: String) {
        guard UserDefaults.detailedLogging else { return }
        writeDebugLog(message)
    }

    private static var isForeground: Bool {
        // 本文件只编进 App 主体（不进 appex），`UIApplication.shared` 安全。
        UIApplication.shared.applicationState == .active
    }
}
