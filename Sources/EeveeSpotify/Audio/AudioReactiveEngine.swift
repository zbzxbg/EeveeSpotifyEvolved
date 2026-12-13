import AVFoundation
import Foundation
import QuartzCore
import UIKit

/// 音频驱动功能的驱动层：把 `AudioFeatures` 的快照变成封面律动，并在需要时把触感那条泵启动。
///
/// 分工：
/// · render 线程只往 `AudioFeatures` 里写（不分配、不加锁等待）；
/// · 封面律动在**主线程**按 30Hz 读快照 —— 它跟着屏幕刷新走，晚一两帧看不出来；
/// · 音乐触感不走这条路：它有自己的 120Hz 定时器（`MusicHaptics.startPump`），
///   不挂在主线程上。触感晚 30ms 就是"拍不准"，而在主线程读快照时，歌词滚动、页面转场
///   都会把它推后，超过 50ms 的直接被丢掉 —— 那是"丢拍"。
///
/// 前台用 CADisplayLink 对齐显示刷新；失去活跃状态时同时停止时钟、触感泵与 PCM 分析，
/// 避免后台音频仍在播放时继续计算没有消费方的特征。
final class AudioReactiveEngine: NSObject {

    static let shared = AudioReactiveEngine()

    /// 两颗开关的并集：都关着时，`AudioFeatures` 与 ticker 全停（hook 仍在，但没人读）。
    static var isWanted: Bool {
        UserDefaults.coverPulseEnabled || UserDefaults.musicHapticsEnabled
    }

    /// 律动幅度：跟着低频包络走的缩放上限（`1 + amplitude * envelope`）。
    ///
    /// 2% 是"能看出来、又不至于廉价"的一档：再大就像整块封面在呼吸而不是音乐在动。
    private static let amplitude: Double = 0.02
    /// 释放时间：attack 是"当拍就到位"，release 走这条指数衰减（≈150ms）。
    private static let releaseSeconds: Double = 0.15
    /// 包络低于这个值就直接归零，省掉"永远差一点点"的 30Hz 属性写。
    private static let envelopeFloor: Double = 0.02

    private var displayLink: CADisplayLink?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var applicationIsActive = false
    private var lastCallbacks: UInt64 = 0
    private var lastTickAt: CFTimeInterval = 0
    private var startedAt: CFTimeInterval = 0
    private var envelope: Double = 0
    private var pulseRunning = false
    private var tickRateHz = 30
    private var didLogStart = false
    private var didLogAudio = false
    private var didLogSilence = false

    private override init() {
        super.init()
    }

    /// 开关 / 设置页改动之后调一次：需要就装 hook + 起 ticker，不需要就全部停掉并把画面还原。
    ///
    /// 幂等：反复调只做状态对齐，不会重复起 display link、也不会重复装 hook。
    func refresh() {
        // CADisplayLink 挂在主队列上：启动路径若不在主线程，挪过去再起。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        observeLifecycleIfNeeded()
        if Self.isWanted, applicationIsActive {
            AudioTapService.ensureInstalled()
            AudioFeatures.setActive(true)
            start()
        } else {
            AudioFeatures.setActive(false)
            stop()
        }
    }

    private func observeLifecycleIfNeeded() {
        guard lifecycleObservers.isEmpty else { return }
        applicationIsActive = UIApplication.shared.applicationState == .active
        let center = NotificationCenter.default
        for notification in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            lifecycleObservers.append(center.addObserver(
                forName: notification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.applicationIsActive = false
                self.refresh()
            })
        }
        lifecycleObservers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.applicationIsActive = true
            self.refresh()
        })
    }

    private var isRunning: Bool { displayLink != nil }

    private func start() {
        guard !isRunning else { return }
        // 基线取**当前**回调数：`AudioFeatures` 的计数是跨开关累计的，从 0 起会让第一拍
        // 误判成"刚有新数据"。
        lastCallbacks = AudioFeatures.snapshot().callbacks
        lastTickAt = CACurrentMediaTime()
        startedAt = lastTickAt
        envelope = 0
        didLogAudio = false
        didLogSilence = false
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
        tickRateHz = 30
        updateTickRate()
        MusicHaptics.startPump()
        if !didLogStart {
            didLogStart = true
            writeDebugLog(
                "[\(AudioFeatures.logTag)] ticker on — cover pulse=\(UserDefaults.coverPulseEnabled)"
                    + " haptics=\(UserDefaults.musicHapticsEnabled)"
            )
            Self.logAudioRoute()
        }
    }

    /// 一条一次：当前输出路由与系统报的延迟。有线 / 蓝牙的听感延迟差一个数量级，
    /// 诊断"触感偏早还是偏晚"时不能只靠猜。
    private static func logAudioRoute() {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let route = outputs.isEmpty
            ? "none"
            : outputs.map { $0.portType.rawValue }.joined(separator: ",")
        writeDebugLog(
            "[\(AudioFeatures.logTag)] route — \(route)"
                + " outputLatency=\(String(format: "%.4f", session.outputLatency))"
                + " ioBuffer=\(String(format: "%.4f", session.ioBufferDuration))"
                + " sampleRate=\(Int(session.sampleRate))"
        )
    }

    /// 显示链接固定 30Hz：它只驱动封面律动，触感已经移到自己的 120Hz 泵上，
    /// 这里再提到 60Hz 只是多耗电。
    private func updateTickRate() {
        guard tickRateHz != 30, let link = displayLink else { return }
        tickRateHz = 30
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 20,
            maximum: 60,
            preferred: 30
        )
    }

    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        envelope = 0
        pulseRunning = false
        // 关开关要**当场**把封面缩放 / field 透明度放回去：留着 1.02 的变换没人收，
        // 下次再开会对不上"当前幅度"。
        CoverPulse.reset()
        MusicHaptics.stopPump()
    }

    /// 主线程一拍。**不碰音频线程**：`AudioFeatures.snapshot()` 只是把锁短暂拿一下。
    @objc private func tick(_ link: CADisplayLink) {
        guard Self.isWanted else {
            refresh()
            return
        }

        let now = CACurrentMediaTime()
        let delta = max(0.001, min(0.1, now - lastTickAt))
        lastTickAt = now
        updateTickRate()

        let snapshot = AudioFeatures.snapshot()
        // 暂停 / 切歌的那一瞬间音频回调会停：没有新数据就把包络放到 0，而不是停在最后一拍。
        let fresh = snapshot.callbacks != lastCallbacks
        lastCallbacks = snapshot.callbacks

        // 两条一次性的现场判据（每个 ticker 生命周期各一行）：
        // 拿到数据 = 这条路通了；6 秒还没有 = 渲染通知没挂上，要去暂停再播一次。
        if fresh, !didLogAudio {
            didLogAudio = true
            writeDebugLog(
                "[\(AudioFeatures.logTag)] audio flowing — supported=\(snapshot.isSupported)"
                    + " low=\(String(format: "%.3f", snapshot.low))"
                    + " rms=\(String(format: "%.3f", snapshot.rms))"
                    + " peak=\(String(format: "%.3f", snapshot.peak))"
                    + " blk=\(snapshot.blockFrames)"
            )
        } else if !fresh, !didLogAudio, !didLogSilence, now - startedAt > 6 {
            didLogSilence = true
            writeDebugLog(
                "[\(AudioFeatures.logTag)] no PCM after 6s — the tap attaches on the next"
                    + " playback start, so pause and resume once"
            )
        }

        let level = fresh ? Double(snapshot.low) : 0
        let decay = exp(-delta / Self.releaseSeconds)
        envelope = level > envelope ? level : envelope * decay
        if envelope < Self.envelopeFloor { envelope = 0 }

        if UserDefaults.coverPulseEnabled {
            pulseRunning = true
            CoverPulse.apply(
                scale: CGFloat(1 + Self.amplitude * envelope),
                breath: CGFloat(envelope)
            )
        } else if pulseRunning {
            // 只关掉律动、留触感时 ticker 不会停 ⇒ 这里必须当场把封面/field 写回静止值。
            pulseRunning = false
            CoverPulse.reset()
        }
    }
}
