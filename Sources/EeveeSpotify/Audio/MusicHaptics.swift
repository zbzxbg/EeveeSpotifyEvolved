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
/// 为什么有一条自己的 120Hz 泵，而不是跟着主线程的显示链接走：
/// · 判定已经带了时间戳，但"读到它"越晚，能排的时刻越接近现在，甚至已经迟到；
///   挂在主线程上时，歌词滚动、页面转场都会把这一拍推后几十毫秒，超过 `latestTap`
///   就被丢掉 —— 用户听起来就是"丢拍"。8.3ms 的专用定时器把这段抖动压到可以忽略；
/// · Core Haptics 的对象因此全部归 `queue` 所有，主线程只负责开关与"试一下"。
///
/// 每一记都是一个**预建的 player**（频带 × 三档强度），不是临时 `makePlayer`：
/// 建 pattern/player 是毫秒级的分配，密鼓段落里它会同时拖后排程并偶发失败（`try?`
/// 会把失败吞掉，表现为"这一下没了"）。强度档变了才重建这一套。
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

    /// 泵的节拍：120Hz（8.3ms）。
    private static let pumpInterval: TimeInterval = 1.0 / 120
    /// 引擎起不来时的重试间隔；健康启动会把它清零。
    private static let startRetryAfter: CFTimeInterval = 1

    /// 每一记的强度分三档预建 player：档数再多只是多建几个对象，分辨率用户分不出来。
    private static let bucketCount = 3
    private static let bucketIntensity: [Float] = [0.40, 0.70, 1.0]

    private static let tapLogBudget = 400

    // MARK: - 队列与泵

    /// 触感的全部 Core Haptics 状态都在这个队列上；主线程只投递开 / 关 / 试一下。
    private static let queue = DispatchQueue(label: "eevee.musicHaptics", qos: .userInteractive)

    private static var pump: DispatchSourceTimer?
    private static var didLogPump = false

    // MARK: - 状态（只属于 queue）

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

    /// 预建的 player：下标 = 频带 × `bucketCount` + 强度档。
    private static var players: [CHHapticPatternPlayer] = []
    /// 这一套 player 是按哪个强度建的（强度档改了要重建）。
    private static var playersStrength: Float = -1

    private static var lastCallbacks: UInt64 = 0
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

    /// 前台且触感开着时由 `AudioReactiveEngine` 起；幂等。
    static func startPump() {
        guard pump == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: pumpInterval, leeway: .milliseconds(1))
        timer.setEventHandler { tick() }
        pump = timer
        timer.resume()
        if !didLogPump {
            didLogPump = true
            writeDebugLog(
                "[\(logTag)] haptics pump on — \(Int(1 / pumpInterval))Hz on its own queue,"
                    + " taps at hostTime + output latency + \(Int(lead * 1000))ms,"
                    + " late ones (> \(Int(latestTap * 1000))ms) dropped"
            )
        }
    }

    /// 关开关 / 退到后台：先收轰鸣、再停引擎，最后取消定时器。
    static func stopPump() {
        guard let timer = pump else { return }
        pump = nil
        queue.async {
            timer.setEventHandler {}
            timer.cancel()
            finishOnQueue()
        }
    }

    /// 设置页那颗「试一下」：走同一个引擎、同一档强度，能当场分辨"引擎没反应"和"设置没生效"。
    static func testTap() {
        queue.async {
            if let engine = ensureEngine() {
                playTransient(intensity: intensity, sharpness: kickSharpness, at: engine.currentTime, engine: engine)
            } else {
                DispatchQueue.main.async {
                    HapticFeedback.musicKick(intensity: CGFloat(intensity))
                }
            }
        }
    }

    // MARK: - 泵

    private static func tick() {
        guard pump != nil, UserDefaults.musicHapticsEnabled else {
            settleIfNeeded()
            return
        }

        let snapshot = AudioFeatures.snapshot()
        let now = CACurrentMediaTime()
        let fresh = snapshot.callbacks != lastCallbacks
        lastCallbacks = snapshot.callbacks

        guard let engine = ensureEngine() else {
            if fresh, let onset = freshOnsets(snapshot).last {
                // 没有 Core Haptics：退回"每拍最多一下"的 UIKit 触感（要回主线程）。
                let level = CGFloat(intensity * (0.45 + 0.55 * min(max(onset.strength, 0), 1)))
                DispatchQueue.main.async {
                    if onset.band == 0 {
                        HapticFeedback.musicKick(intensity: level)
                    } else {
                        HapticFeedback.musicSnare(intensity: level * 0.85)
                    }
                }
            }
            return
        }

        guard fresh else {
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

    /// 开关关掉之后：把轰鸣收掉，引擎留着（下次打开立刻能用）。
    private static func settleIfNeeded() {
        guard let player = rumblePlayer, let engine = engine, engineRunning else { return }
        _ = try? player.stop(atTime: engine.currentTime)
        rumblePlayer = nil
        rumbleLevel = 0
        rumbleQuietSince = 0
        lastRumbleCommandAt = 0
        primed = false
    }

    /// 彻底停：收轰鸣、停引擎、清预建 player（下次打开按当时的强度重建）。
    private static func finishOnQueue() {
        if let player = rumblePlayer, let engine = engine {
            _ = try? player.stop(atTime: engine.currentTime)
        }
        rumblePlayer = nil
        rumbleLevel = 0
        rumbleQuietSince = 0
        lastRumbleCommandAt = 0

        players = []
        playersStrength = -1

        if let engine, engineRunning {
            engine.stop(completionHandler: nil)
        }
        engineRunning = false
        lastStartAttempt = 0

        lastCallbacks = 0
        lastSeenSerial = 0
        primed = false
        loggedTaps = 0
        didLogBudget = false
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

    /// 打一下：频带决定脆度，强度决定档位，时刻由 `hostTime` 决定。
    private static func play(_ onset: AudioFeatures.Onset, now: CFTimeInterval, engine: CHHapticEngine) {
        let hit = min(max(onset.strength, 0), 1)
        guard let at = scheduledTime(onset, now: now, engine: engine) else {
            logTap(onset, level: hit, delay: nil)
            return
        }
        playTransient(onset: onset, at: at, engine: engine)
        logTap(onset, level: hit, delay: at - engine.currentTime)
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

    // MARK: - 输出

    /// 预建的 player 打一下；player 失效时按同一套参数重建一个再试。
    ///
    /// 重启用的是 `start(atTime:)`：transient 的 player 可以反复启动，省掉每一下一次
    /// pattern 构造与 player 分配。
    private static func playTransient(
        onset: AudioFeatures.Onset,
        at time: TimeInterval,
        engine: CHHapticEngine
    ) {
        let strength = intensity
        if abs(strength - playersStrength) > 0.01 || players.isEmpty {
            rebuildPlayers(strength: strength, engine: engine)
        }
        let hit = min(max(onset.strength, 0), 1)
        let bucket = min(bucketCount - 1, Int(Float(bucketCount) * hit))
        let index = Int(onset.band) * bucketCount + bucket
        guard index < players.count else { return }

        if (try? players[index].start(atTime: time)) != nil { return }

        if let player = makePlayer(band: onset.band, bucket: bucket, strength: strength, engine: engine) {
            players[index] = player
            _ = try? player.start(atTime: time)
        }
    }

    private static func rebuildPlayers(strength: Float, engine: CHHapticEngine) {
        var built: [CHHapticPatternPlayer] = []
        for band in 0..<2 {
            for bucket in 0..<bucketCount {
                guard let player = makePlayer(band: UInt8(band), bucket: bucket, strength: strength, engine: engine) else {
                    continue
                }
                built.append(player)
            }
        }
        // 建不全就整套留空：半套 player 的下标会和频带 × 档位错位。
        players = built.count == 2 * bucketCount ? built : []
        playersStrength = built.count == 2 * bucketCount ? strength : -1
    }

    private static func makePlayer(
        band: UInt8,
        bucket: Int,
        strength: Float,
        engine: CHHapticEngine
    ) -> CHHapticPatternPlayer? {
        let parameters = [
            CHHapticEventParameter(
                parameterID: .hapticIntensity,
                value: min(max(bucketIntensity[min(bucket, bucketCount - 1)] * strength, 0), 1)
            ),
            CHHapticEventParameter(
                parameterID: .hapticSharpness,
                value: band == 0 ? kickSharpness : snareSharpness
            ),
        ]
        let event = CHHapticEvent(eventType: .hapticTransient, parameters: parameters, relativeTime: 0)
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []) else { return nil }
        return try? engine.makePlayer(with: pattern)
    }

    /// 一次性播放（预览用）：没有预建档位，直接建一个。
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
            // 被系统停掉 / 被要求重启：清掉"运行中"标记，下一拍立刻重起（不留 2 秒空窗）。
            fresh.stoppedHandler = { _ in
                engineRunning = false
                rumblePlayer = nil
                players = []
                playersStrength = -1
                lastStartAttempt = 0
            }
            fresh.resetHandler = {
                engineRunning = false
                rumblePlayer = nil
                players = []
                playersStrength = -1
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
            writeDebugLog("[\(logTag)] Core Haptics engine running")
        }
        return created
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
}
