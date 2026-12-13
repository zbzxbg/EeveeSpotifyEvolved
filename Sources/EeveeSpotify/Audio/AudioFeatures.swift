import AudioToolbox
import CoreAudio
import Foundation
import os

/// 只读音频特征层：在 RemoteIO 的 PostRender 回调里量包络，并给出 **onset 事件**。
///
/// 这一层跑在 render 线程上，纪律与 `AudioTapBridge` 相同，且更严：
/// · 不分配、不建 Swift 集合、不拼字符串、不写日志、不取时间 —— 只做浮点运算；
/// · 锁只 `trylock`，拿不到就丢掉这一拍（宁可少一拍，不能卡音频线程）；
/// · 事件只写进一块**固定大小**的元组，不扩容。
///
/// 这一层只负责**把声音变成两路能量**（每 hop 一次），判不判定由 `AudioOnsetDetector` 决定
/// —— 那段是纯算术，所以能进 CI 真编真跑，而"拍准不准 / 丢不丢拍"的判据全在那里。
///
/// 分频：`low` = 100Hz 二阶低通（底鼓）；`high` = 1200Hz 以上（军鼓 / 拍手）；
/// `mid` = 100–1200Hz，**不触发**，只给军鼓当旁证 —— 人声的基频与辅音都在那一段，
/// 用它触发会把每个音节都变成一下震动。
///
/// 一个 hop = 128 帧（≈2.9ms @44.1k）。三路能量都是这一 hop 的均方值，直接交给判定器：
/// 它按"比 1 秒平均高多少、比上一 hop 涨了多少"看起涨，并在回落时提交，时间戳取起涨的
/// 第一个 hop —— 峰值那一刻已经晚了十几毫秒。
///
/// 安装与生命周期都在 `AudioTapService` / `AudioReactiveEngine` 里；这里只被它们调用。
enum AudioFeatures {

    static let logTag = "AudioPulse"

    /// 一次 onset：哪个频带、多强、落在这一块的哪个位置。
    struct Onset {
        /// 单调递增；消费方按它判"哪些是新的"。
        var serial: UInt64 = 0
        /// 0 = low（底鼓）、1 = high（军鼓 / 拍手）。
        var band: UInt8 = 0
        /// 0…1，按该带 `floor` 的绝对响度折算。
        var strength: Float = 0
        /// 这一块 PCM 的 host time（mach 绝对时钟，0 = 回调没给）。
        var hostTime: UInt64 = 0
        /// 相对该块开头的秒数。
        var offsetSeconds: Float = 0
    }

    /// 喂给主线程的一拍数据。值类型，跨线程只走这里的副本。
    struct Snapshot {
        /// 低频（100Hz 以下）能量，已压成 0…1，给律动当包络用。
        var low: Float = 0
        /// 高频（1.2kHz 以上）能量，同样 0…1，诊断用。
        var high: Float = 0
        /// 全带宽 RMS / 峰值（原始值，0…1）。
        var rms: Float = 0
        var peak: Float = 0
        /// 累计回调数：没变说明音频停了（暂停 / 切歌 / 后台），
        /// 消费方据此把包络放回 0，而不是停在最后一拍的能量上。
        var callbacks: UInt64 = 0
        /// 最近一拍的块大小（帧）。诊断用。
        var blockFrames: UInt32 = 0
        /// 最近一拍那块 PCM 的 host time。
        var blockHostTime: UInt64 = 0
        /// 最新事件的序号。没变 = 这一拍没有新的 onset。
        var onsetSerial: UInt64 = 0
        /// 最近四个 onset，**新的在前**。一次 tick 里再密也不会超过四个。
        var onsets: (Onset, Onset, Onset, Onset) = (
            Onset(), Onset(), Onset(), Onset()
        )
        /// 当前音频格式能不能读（只支持 float32）。false 时上面那些值恒为 0。
        var isSupported = false
    }

    // MARK: - 参数

    /// 检测窗：128 帧 ≈ 2.9ms（44.1k）。判定器按这个 hop 收能量。
    private static let windowFrames = 128

    /// 分频：100Hz 二阶低通（底鼓）、1200Hz 一阶低通（高频分界）。
    private static let lowCutoffHz = 100.0
    private static let highCutoffHz = 1200.0

    /// 平方包络的时间常数（≈幅度包络）。15ms 对 55Hz 的鼓点只剩 ~9% 纹波。
    private static let envelopeSeconds = 0.015

    /// 判定器每路的历史容量。512 个 hop 在 44.1k 下 ≈1.5s、48k 下 ≈1.37s：判定器要的是
    /// "一秒多一点的现况"，固定容量比按采样率算一次更简单。
    private static let historyCapacity = 512

    /// 低频 / 高频压成 0…1 的显示增益（只给包络与日志用）。
    private static let lowDisplayGain = 5.0
    private static let highDisplayGain = 8.0

    /// 每块最多分析的帧数。RemoteIO 的块通常 ≤ 1024，这里是上限而不是截断目标。
    private static let scratchCapacity = 8192

    // MARK: - 共享状态（render 线程写 / 主线程读）

    /// 锁在堆上：它的地址必须稳定（会被 audio 线程拿着）。静态变量的 `&` 在 Swift 里是
    /// inout 语义，不是 C 的取地址。
    private static let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
        return pointer
    }()

    /// 把非交错 / 交错两种布局统一成 mono 的临时缓冲。在 `setActive(true)` 时分配一次。
    private static var scratch: UnsafeMutablePointer<Float>?

    /// render 线程要不要算。由 `AudioReactiveEngine` 在开关变化时拨。
    private static var active = false

    /// 格式（由 `AudioTapService` 在 StreamFormat 那一拍喂进来）。
    private static var sampleRate = 0.0
    private static var isInterleaved = false
    private static var isSupported = false
    private static var alphaLow = 0.0
    private static var alphaHighCut = 0.0
    private static var alphaEnvelope = 0.0
    /// 上一次报过的"能不能读"。只在支持状态**变化**时写一行日志（同一格式会被设好几次）。
    private static var didLogFormat = false
    private static var didLogSupportedValue = false

    /// 滤波与包络状态（跨块保持）。
    private static var lpLow1 = 0.0
    private static var lpLow2 = 0.0
    private static var lpHighCut = 0.0
    private static var envLow = 0.0
    private static var envMid = 0.0
    private static var envHigh = 0.0

    /// 两路判定器与它的历史缓冲（在 `setActive(true)` 里分配一次）。
    private static var detector: AudioOnsetDetector?
    private static var detectorStorage: UnsafeMutablePointer<Float>?

    private static var callbacks: UInt64 = 0
    private static var blockFrames: UInt32 = 0
    private static var blockHostTime: UInt64 = 0

    /// 最近四个 onset，新的在前（`onsets.0`）。固定大小，不扩容。
    private static var onsets: (Onset, Onset, Onset, Onset) = (
        Onset(), Onset(), Onset(), Onset()
    )
    private static var onsetSerial: UInt64 = 0

    private static var low: Float = 0
    private static var high: Float = 0
    private static var rms: Float = 0
    private static var peak: Float = 0

    // MARK: - 对外

    /// 开关刚打开 / 关掉时调（`AudioReactiveEngine.refresh`）。关掉时把这一整层清零，
    /// 免得下一次打开先读到上一轮的残留能量。
    static func setActive(_ value: Bool) {
        os_unfair_lock_lock(lock)
        active = value
        if value, scratch == nil {
            // 主线程：分配一次，render 线程只写不扩容。
            scratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchCapacity)
        }
        if value, detectorStorage == nil {
            // 两路各一段历史。主线程分配，render 线程只写不扩容。
            let storage = UnsafeMutablePointer<Float>.allocate(capacity: historyCapacity * 2)
            storage.initialize(repeating: 0, count: historyCapacity * 2)
            detectorStorage = storage
            detector = AudioOnsetDetector(storage: storage, historyCapacityPerBand: historyCapacity)
        }
        if !value {
            low = 0
            high = 0
            rms = 0
            peak = 0
            lpLow1 = 0
            lpLow2 = 0
            lpHighCut = 0
            envLow = 0
            envMid = 0
            envHigh = 0
            detector?.reset()
            blockFrames = 0
            blockHostTime = 0
            onsets = (Onset(), Onset(), Onset(), Onset())
        }
        os_unfair_lock_unlock(lock)
    }

    /// 主线程读一拍（30 / 60Hz）。锁只在这一瞬间持有；render 线程那边是 `trylock`，不会互相等。
    static func snapshot() -> Snapshot {
        os_unfair_lock_lock(lock)
        let value = Snapshot(
            low: low,
            high: high,
            rms: rms,
            peak: peak,
            callbacks: callbacks,
            blockFrames: blockFrames,
            blockHostTime: blockHostTime,
            onsetSerial: onsetSerial,
            onsets: onsets,
            isSupported: isSupported
        )
        os_unfair_lock_unlock(lock)
        return value
    }

    /// StreamFormat 那一拍：记下采样率 / 是否交错 / 是否 float32，并把滤波与包络的
    /// 系数算好 —— `exp` 不能出现在 render 线程上。
    ///
    /// 喂进来的必须是**真正会被挂渲染通知的那个 output unit**（RemoteIO）；别的输出单元
    /// 的格式不能拿来解释 RemoteIO 的 buffer 布局。
    static func noteFormat(_ format: AudioStreamBasicDescription) {
        let float = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let supported = float
            && format.mBitsPerChannel == 32
            && format.mSampleRate > 0
            && format.mChannelsPerFrame > 0
        let rate = Double(format.mSampleRate)
        let alphaLow = supported ? 1 - exp(-2 * Double.pi * lowCutoffHz / rate) : 0
        let alphaHighCut = supported ? 1 - exp(-2 * Double.pi * highCutoffHz / rate) : 0
        let alphaEnvelope = supported ? 1 - exp(-1 / (rate * envelopeSeconds)) : 0
        let rateChanged = abs(sampleRate - rate) > 0.5

        os_unfair_lock_lock(lock)
        // 同一个 unit 上可能先来 Spotify 内部的中间格式、后来硬件格式：float32 的那份优先，
        // 与 `AudioTapBridge` 收格式的判据一致。
        if supported || !isSupported {
            sampleRate = rate
            isInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
            isSupported = supported
            self.alphaLow = alphaLow
            self.alphaHighCut = alphaHighCut
            self.alphaEnvelope = alphaEnvelope
            // 采样率一换，hop 的长度就变了：历史里那些能量按旧 hop 算的，清掉重来。
            if rateChanged { detector?.reset() }
        }
        let shouldLog = !didLogFormat || didLogSupportedValue != supported
        if shouldLog {
            didLogFormat = true
            didLogSupportedValue = supported
        }
        os_unfair_lock_unlock(lock)

        guard shouldLog else { return }
        writeDebugLog(
            "[\(logTag)] format \(Int(format.mSampleRate))Hz \(format.mChannelsPerFrame)ch"
                + " \(format.mBitsPerChannel)bit flags=\(format.mFormatFlags)"
                + " supported=\(supported) interleaved=\(format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0)"
        )
    }

    // MARK: - render 线程

    /// PostRender 的 PCM：算这一块的包络与 onset。**绝不阻塞**：拿到锁就算，拿不到就丢这一拍。
    static func handleRender(
        actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        busNumber: UInt32,
        numberFrames: UInt32,
        ioData: UnsafeMutablePointer<AudioBufferList>?,
        timeStamp: UnsafePointer<AudioTimeStamp>? = nil
    ) -> OSStatus {
        guard actionFlags.pointee.contains(AudioUnitRenderActionFlags.unitRenderAction_PostRender) else {
            return noErr
        }
        guard let ioData else { return noErr }
        guard os_unfair_lock_trylock(lock) else { return noErr }
        guard active, isSupported, sampleRate > 0, let scratch = scratch else {
            os_unfair_lock_unlock(lock)
            return noErr
        }

        let buffers = UnsafeMutableAudioBufferListPointer(ioData)

        // 把这一块统一成 mono：非交错是"一个 buffer 一个声道"，交错是"一个 buffer N 个声道"。
        // 两种都取前两声道平均；尾部多出来的声道不参与。
        var frames = 0
        if !isInterleaved, buffers.count >= 2,
           let leftData = buffers[0].mData, let rightData = buffers[1].mData {
            let left = leftData.assumingMemoryBound(to: Float.self)
            let right = rightData.assumingMemoryBound(to: Float.self)
            let leftFrames = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
            let rightFrames = Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.size
            frames = min(min(Int(numberFrames), scratchCapacity), min(leftFrames, rightFrames))
            var index = 0
            while index < frames {
                scratch[index] = (left[index] + right[index]) * 0.5
                index += 1
            }
        } else if buffers.count >= 1, let data = buffers[0].mData {
            let step = max(1, Int(buffers[0].mNumberChannels))
            let samples = data.assumingMemoryBound(to: Float.self)
            let available = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size / step
            frames = min(min(Int(numberFrames), scratchCapacity), available)
            var index = 0
            while index < frames {
                let base = index * step
                scratch[index] = step >= 2
                    ? (samples[base] + samples[base + 1]) * 0.5
                    : samples[base]
                index += 1
            }
        }
        guard frames > 0 else {
            os_unfair_lock_unlock(lock)
            return noErr
        }

        // 只有真的读到帧才记一拍：`callbacks` 是消费方判"有没有新数据"的唯一依据，
        // 空块也加会让引擎把上一块的电平当成新的一拍。
        callbacks &+= 1
        blockFrames = numberFrames
        blockHostTime = timeStamp?.pointee.mHostTime ?? 0

        var totalAll2 = 0.0
        var blockPeak = 0.0
        var blockLowPeak = 0.0
        var blockHighPeak = 0.0
        var windowStart = 0

        while windowStart < frames {
            let windowEnd = min(windowStart + windowFrames, frames)
            let windowLength = windowEnd - windowStart
            var windowPeak = 0.0
            var windowLow2 = 0.0
            var windowMid2 = 0.0
            var windowHigh2 = 0.0
            var index = windowStart
            while index < windowEnd {
                let mono = Double(scratch[index])
                // 100Hz 二阶低通：底鼓；1200Hz 一阶低通：高频分界。
                lpLow1 += alphaLow * (mono - lpLow1)
                lpLow2 += alphaLow * (lpLow1 - lpLow2)
                lpHighCut += alphaHighCut * (mono - lpHighCut)
                let lowSignal = lpLow2
                let midSignal = lpHighCut - lpLow1
                let highSignal = mono - lpHighCut
                let lowEnergy = lowSignal * lowSignal
                let midEnergy = midSignal * midSignal
                let highEnergy = highSignal * highSignal
                // 15ms 平方包络：只给显示（封面律动 / 轰鸣）用，判定看的是 hop 均方。
                envLow += alphaEnvelope * (lowEnergy - envLow)
                envMid += alphaEnvelope * (midEnergy - envMid)
                envHigh += alphaEnvelope * (highEnergy - envHigh)
                windowLow2 += lowEnergy
                windowMid2 += midEnergy
                windowHigh2 += highEnergy
                totalAll2 += mono * mono
                let magnitude = abs(mono)
                if magnitude > windowPeak { windowPeak = magnitude }
                index += 1
            }
            if windowPeak > blockPeak { blockPeak = windowPeak }

            let rmsLow = envLow.squareRoot()
            let rmsHigh = envHigh.squareRoot()
            if rmsLow > blockLowPeak { blockLowPeak = rmsLow }
            if rmsHigh > blockHighPeak { blockHighPeak = rmsHigh }

            if windowLength > 0, let hit = detector?.hop(
                low: Float(windowLow2 / Double(windowLength)),
                high: Float(windowHigh2 / Double(windowLength)),
                mid: Float(windowMid2 / Double(windowLength)),
                hostTime: blockHostTime,
                offset: Float(Double(windowStart) / sampleRate),
                hopSeconds: Double(windowLength) / sampleRate
            ) {
                if let kick = hit.kick {
                    emit(
                        band: 0,
                        strength: kick.strength,
                        hostTime: kick.hostTime,
                        offsetSeconds: kick.offsetSeconds
                    )
                }
                if let snare = hit.snare {
                    emit(
                        band: 1,
                        strength: snare.strength,
                        hostTime: snare.hostTime,
                        offsetSeconds: snare.offsetSeconds
                    )
                }
            }

            windowStart = windowEnd
        }
        let frameCount = Double(frames)
        // 显示值取这一块里包络的**峰值**：取块尾那一瞬的话，鼓点早衰减没了，封面律动会变弱。
        low = Float(min(1, blockLowPeak * lowDisplayGain))
        high = Float(min(1, blockHighPeak * highDisplayGain))
        rms = Float(min(1, (totalAll2 / frameCount).squareRoot()))
        peak = Float(min(1, blockPeak))

        os_unfair_lock_unlock(lock)
        return noErr
    }

    /// 写入最近四个 onset（新的在前）。固定元组，不分配。
    private static func emit(
        band: UInt8,
        strength: Float,
        hostTime: UInt64,
        offsetSeconds: Float
    ) {
        onsetSerial &+= 1
        let onset = Onset(
            serial: onsetSerial,
            band: band,
            strength: strength,
            hostTime: hostTime,
            offsetSeconds: offsetSeconds
        )
        onsets.3 = onsets.2
        onsets.2 = onsets.1
        onsets.1 = onsets.0
        onsets.0 = onset
    }
}
