import CoreAudio
import Foundation
import os

/// 卡拉OK的实时分离链：把「原混音」变成「人声 + 伴奏」，再按用户选的电平混回去。
///
/// ── 为什么必须是环形缓冲
///
/// 分离模型只吃**固定的两秒窗**（`KaraokeFormat.windowFrames`），而 render 回调一次只给
/// 十几到几十毫秒。要分离当前这一块，模型得先看到它**之后**的样本 —— 这就是前瞻。
/// 所以形态只能是：输入写进环形缓冲 → 攒够一窗 → 后台跑模型 → 重叠相加写进另一条环 →
/// render 从**延迟过**的位置读出来。
///
/// ── 延迟为什么正好是一个窗
///
/// 窗 2 秒、hop 1.5 秒。窗 `[S, S+2s)` 算完后，`[S, S+1.5s)` 这一段不会再被后续窗口改动，
/// 是**定稿**的（两端的淡入淡出在 `[S, S+1.5s)` 之外，见 `runOneWindow` 的权重推导）。
/// 要输出时刻 t，需要覆盖 t 的那个窗已定稿：
/// · t 刚过 1.5s ⇒ 需要窗 S=1.5s 的输入攒到 3.5s，前瞻 2.0s；
/// · t 快到 3.0s ⇒ 同一个窗，前瞻 0.5s。
/// 最坏 2.0s ⇒ **延迟取窗长**。但这只影响"分离后的人声/伴奏什么时候跟上"，
/// **不影响听感**：第一个窗交出来之前增益停在 0、原声照旧播出，交出时才平滑切过去。
///
/// ── 线程模型
///
/// · **render 线程**（`process`）：只做环形缓冲的读写与混音。不分配、不锁、不碰 Core ML。
/// · **worker 线程**（`KaraokeEngineWorker.loop`）：攒窗、跑模型、重叠相加。
/// · **控制线程**（`setEnabled` / `setVocalLevel`）：改开关与参数，锁保护。
///
/// 参数用 `trylock` 拷进 render 本地副本（拿不到就用上一份），与 `AudioDSP` 同一条纪律。
/// 游标（`writeCursor` / `renderedCursor`）是普通 `Int64`：render 是写方、worker 是读方，
/// 8 字节对齐读写本身是原子的，读到旧值只会让 worker 多等一拍，不会读错数据。
enum KaraokeEngine {

    static let logTag = "[KaraokeEngine]"

    /// 前瞻 = 一个窗。推导见文件头。
    static let latencyFrames = KaraokeFormat.windowFrames

    /// 环形缓冲容量。
    ///
    /// 输入环与输出环**共用同一个游标空间**，所以容量要同时满足两件事：
    /// · 输入：worker 要能读到 `writeCursor − 窗长` 起的两秒 —— 前瞻 2 秒；
    /// · 输出：render 读的是 `writeCursor − 窗长`，worker 写的是 `nextWindowStart + hop`，
    ///   两者差一个窗；再加上 worker 落后时的余量。
    /// 取 4 个窗（8 秒）：最大占用约 3 个窗，留一窗给调度抖动。
    private static let ringCapacity = KaraokeFormat.windowFrames * 4

    /// 重叠相加的 hop，与自检那条一致（1.5 秒）。
    private static let hopFrames = 66150

    /// 淡入淡出的长度：窗长 − hop = 0.5 秒。
    private static let fadeFrames = KaraokeFormat.windowFrames - hopFrames

    // MARK: - 实时统计（调试页）

    /// 一个窗从读出输入到算出人声用了多久。判断「能不能实时」只需要这一个比值：
    /// 每 hop 来一个新窗，而一个窗必须明显快过 hop —— 否则缓冲只会越积越多，
    /// 表现为 `publishSkip` 的欠载次数上涨。
    private static let statsLock: UnsafeMutablePointer<os_unfair_lock> = {
        let pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
        return pointer
    }()
    private static var statWindows = 0
    private static var statTotalMs = 0.0
    private static var statMaxMs = 0.0
    private static var statSkips = 0
    /// 「太慢」的那句日志每开一次只写一次。
    private static var loggedTooSlow = false

    fileprivate static func recordWindow(milliseconds: Double) {
        os_unfair_lock_lock(statsLock)
        statWindows += 1
        statTotalMs += milliseconds
        if milliseconds > statMaxMs { statMaxMs = milliseconds }
        let windows = statWindows
        let average = statTotalMs / Double(windows)
        let shouldWarn = !loggedTooSlow && windows >= 3
        if shouldWarn { loggedTooSlow = true }
        os_unfair_lock_unlock(statsLock)

        // 一窗明显慢过 hop 就永远追不上：说清楚是"模型太慢"，而不是让界面停在准备中。
        guard shouldWarn else { return }
        let hopMs = Double(hopFrames) / Double(KaraokeFormat.sampleRate) * 1000
        guard average > hopMs * 2 else { return }
        writeDebugLog(
            "[\(logTag)] \(Int(average.rounded())) ms per window against a \(Int(hopMs.rounded())) ms hop —"
                + " the worker cannot keep up, the original audio stays in place"
        )
    }

    fileprivate static func recordSkip() {
        os_unfair_lock_lock(statsLock)
        statSkips += 1
        os_unfair_lock_unlock(statsLock)
    }

    static func resetStats() {
        os_unfair_lock_lock(statsLock)
        statWindows = 0
        statTotalMs = 0
        statMaxMs = 0
        statSkips = 0
        loggedTooSlow = false
        os_unfair_lock_unlock(statsLock)
    }

    /// 调试页读的一段文字。窗长、hop、延迟都按实际采样率换算，不写死秒数。
    ///
    /// 「没算过窗」有五种完全不同的原因，这里逐个分开说 —— 合成一句话只会把排查方向
    /// 引到模型上去，而最常见的那个是音频钩子没装。
    static var realtimeReport: String {
        if !isAvailable {
            return "no model installed — download a separator model below"
        }
        if !isOptedIn {
            return "the karaoke switch on the Experiments page is off —"
                + " the now-playing button appears only after it is on"
        }
        guard isEnabled else {
            return "vocal removal is off (the star button above the like button — tap it to start)"
        }

        os_unfair_lock_lock(statsLock)
        let windows = statWindows
        let total = statTotalMs
        let maxMs = statMaxMs
        let skips = statSkips
        os_unfair_lock_unlock(statsLock)

        guard windows > 0 else {
            return AudioTapService.isArmed
                ? "on, but no audio has arrived yet — pause and play again"
                    + " (the hook is installed when the audio unit starts)"
                : "on, but the audio render hook is not installed — this chain gets no PCM"
        }
        let rate = Double(KaraokeFormat.sampleRate)
        let average = total / Double(windows)
        let hopMs = Double(hopFrames) / rate * 1000
        let latencyMs = Double(latencyFrames) / rate * 1000
        return "windows \(windows) · avg \(Int(average.rounded())) ms · max \(Int(maxMs.rounded())) ms"
            + " · hop \(Int(hopMs.rounded())) ms · underruns \(skips) · latency \(Int(latencyMs.rounded())) ms"
    }

    // MARK: - 参数（锁保护）

    private static let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
        return pointer
    }()

    private static var enabled = false
    /// 人声电平 0…1：0 = 只听伴奏，1 = 原样。
    private static var vocalLevel: Float = 0.0
    /// 目标增益。1 = 出声，0 = 静音。render 侧往它平滑逼近。
    ///
    /// 为什么不能直接切：打开时前面有 2 秒静音，静音结束那一下如果从 0 直接跳到原电平，
    /// 就是一次阶跃 —— 扬声器上听起来是一声 pop。关掉时同理。
    private static var targetGain: Float = 0

    // MARK: - 环形缓冲（非交错立体声）

    private static let inputLeft = allocateRing()
    private static let inputRight = allocateRing()
    private static let outputVocalsLeft = allocateRing()
    private static let outputVocalsRight = allocateRing()
    private static let outputBackingLeft = allocateRing()
    private static let outputBackingRight = allocateRing()
    private static let accVocalsLeft = allocateRing()
    private static let accVocalsRight = allocateRing()
    private static let accWeight = allocateRing()

    /// render 侧写入到哪一帧（单调递增，取模落在环上）。
    private static var writeCursor: Int64 = 0
    /// worker 侧已定稿到哪一帧。render 只读。
    private static var renderedCursor: Int64 = 0
    /// worker 至少交过一个完整的窗。render 只读。
    ///
    /// 增益要等它为真才往上推：分离环在第一窗交出来之前全是零，提前推上去就是
    /// **整段静音** —— 模型慢一点（比如首窗要编译）听起来就是「开了以后什么声音都没了」。
    /// 这里宁可多等，也不要把原声切掉。
    private static var hasProducedWindow = false
    /// 打开人声消除的时刻，用来量「第一窗多久才出来」。
    private static var enabledAtNanoseconds: UInt64 = 0
    /// worker 下一个窗的起点。
    private static var nextWindowStart: Int64 = 0

    /// worker 一拍要看的三样：已经写进环多少、下一个窗该从哪起、以及**这一代**是谁。
    ///
    /// `generation` 解决换歌的竞态：`reset()` 会把游标清零，而 worker 手里可能还攥着
    /// 上一首算了一半的窗。它回来时若发现代已经变了，就必须**丢弃**这次结果 ——
    /// 否则会把上一首的人声写进下一首的缓冲，听起来就是开头两秒冒出一段别人的声音。
    fileprivate static var workerSnapshot: (written: Int64, nextStart: Int64, generation: UInt32) {
        (writeCursor, nextWindowStart, generation)
    }

    /// 每 `reset()` 一次加一。worker 用它判断自己手里的窗还算不算数。
    private static var generation: UInt32 = 0

    // MARK: - render 侧本地副本

    private static var renderEnabled = false
    private static var renderVocalLevel: Float = 0.0
    /// render 侧当前增益。逐样本往 `renderTargetGain` 靠。
    private static var renderGain: Float = 0
    private static var renderTargetGain: Float = 0

    /// 增益每帧的靠拢系数。
    ///
    /// 按"约 60 ms 走完 95%"折算：44100 Hz 下 60 ms ≈ 2646 帧，要让 `(1-k)^2646 ≈ 0.05`，
    /// k ≈ 0.00113。取 0.0012。比逐块（23 ms）更细 —— 这块可能是几百帧，
    /// 用逐样本能保证在任何块大小下都是同一条曲线。
    private static let gainSmoothing: Float = 0.0012

    // MARK: - 可用性

    /// 这台机器的能力够不够：iOS 18 起、且至少装了一个模型。
    ///
    /// 只回答"跑不跑得动"，不含用户的意愿 —— 调试页的自检与耗时统计读的也是它。
    static var isAvailable: Bool {
        if #available(iOS 18.0, *) {
            return KaraokeModelStore.Kind.allCases.contains { KaraokeModelStore.isInstalled($0) }
        }
        return false
    }

    /// 用户把「实验」页的卡拉OK开关打开了没有。
    ///
    /// 这条链路默认对所有人都关着：模型吃固定两秒窗、hop 1.5 秒，一个窗必须在
    /// hop 之内算完，只有较新的芯片做得到；老机型上打开只会是"原声照旧、一直准备中"，
    /// 首窗特化的峰值内存还可能让进程被系统回收。所以它不是一个"装好模型就出现"的
    /// 功能，而是先在设置里明确表态（见 `ExperimentsOptions.karaokeVocalRemoval`）。
    static var isOptedIn: Bool {
        UserDefaults.experimentsOptions.karaokeVocalRemoval
    }

    /// 界面上能不能出现、引擎能不能真的开：能力够 **且** 用户开着这个实验开关。
    ///
    /// 听歌页那颗键与 `setEnabled(true)` 都走这一条。
    static var canActivate: Bool {
        isAvailable && isOptedIn
    }

    static var isEnabled: Bool {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return enabled
    }

    /// 已经攒够一个窗、render 侧有真声音可读。
    ///
    /// 打开之后到第一个窗算完之间**原声还在播**（增益停在 0），界面据此显示"准备中"。
    /// 这里刻意不去碰 `renderedCursor` 的锁：它由 worker 单调推进，读到旧值只会让
    /// 界面多显示一拍"准备中"，没有副作用。
    static var hasSettledAudio: Bool {
        renderedCursor > 0
    }

    static var currentVocalLevel: Float {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return vocalLevel
    }

    // MARK: - 分配

    private static func allocateRing() -> UnsafeMutablePointer<Float> {
        let pointer = UnsafeMutablePointer<Float>.allocate(capacity: ringCapacity)
        pointer.initialize(repeating: 0, count: ringCapacity)
        return pointer
    }

    private static func clearRing(_ ring: UnsafeMutablePointer<Float>) {
        memset(ring, 0, ringCapacity * MemoryLayout<Float>.size)
    }

    // MARK: - 控制

    /// 打开 / 关闭。
    ///
    /// 关闭**不立刻清环**：render 侧还要靠环里那一段做淡出（约 60 ms）。
    /// 清早了它只能淡到静音，听起来是"声音被掐断"。所以先停 worker、等增益归零，再清。
    static func setEnabled(_ value: Bool) {
        guard #available(iOS 18.0, *) else { return }
        if value, !canActivate {
            // 两条原因分开写：模型没装 vs 实验开关没开。混成一句会把排查方向带偏。
            if isAvailable {
                writeDebugLog("[\(logTag)] the experimental karaoke switch is off — cannot start")
            } else {
                writeDebugLog("[\(logTag)] no model installed — cannot start")
            }
            return
        }

        if value {
            reset()
            // 这条链靠 `AudioDSP.process` 拿 PCM，自己不装音频钩子：钩子只在探针 / 律动 /
            // 均衡器开着时才装，所以这里必须主动要一次 —— 否则开关打开、回调不来，
            // 表现为「开着但一个窗都没算过」。
            AudioTapService.ensureInstalled()
            os_unfair_lock_lock(lock)
            enabled = true
            os_unfair_lock_unlock(lock)
            enabledAtNanoseconds = DispatchTime.now().uptimeNanoseconds
            KaraokeEngineWorker.shared.start()
            writeDebugLog("[\(logTag)] on — output stays on the original audio until the first window is ready")
            // 20 秒还没有第一个窗：模型太慢或 worker 卡住。这时原声照旧，
            // 但界面上那颗键一直是"准备中"，日志里要留下这句话，否则只能靠猜。
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                guard isEnabled, !hasProducedWindow else { return }
                writeDebugLog("[\(logTag)] no window after 20 s —"
                    + " the original audio is playing unchanged (model too slow or worker stuck)")
            }
        } else {
            os_unfair_lock_lock(lock)
            enabled = false
            os_unfair_lock_unlock(lock)
            KaraokeEngineWorker.shared.stop()
            scheduleClearAfterFadeOut()
            writeDebugLog("[\(logTag)] off (fading out)")
        }
    }

    /// 等淡出走完再清环。
    ///
    /// 淡出到 0.005 要 100 ms（44100 Hz、k = 0.0012，按 `(1−k)^n` 反解），
    /// 这里等 200 ms 留一倍余量。期间 render 侧还在读环，所以**不能**当场清。
    private static func scheduleClearAfterFadeOut() {
        let expected = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            // 这 200 ms 里用户可能又开关过：代变了就说明有人重新打开（或换了歌），
            // 那次已经自己清过环，这里再清一次会把刚攒的缓冲清掉。
            guard !isEnabled, expected == generation else { return }
            clearRings()
            renderGain = 0
        }
    }

    static func setVocalLevel(_ level: Float) {
        os_unfair_lock_lock(lock)
        vocalLevel = min(max(level, 0), 1)
        os_unfair_lock_unlock(lock)
    }

    /// 清空缓冲与游标，**保留开关状态**。换歌时走这条。
    ///
    /// 只在控制线程上、且没有人在跑的时候调：`enabled` 先落下来让 render 侧直接返回，
    /// 清完再恢复 —— 否则 render 会在清到一半时读到半旧半新的环。
    ///
    /// 换歌时不需要淡出：那一刻 Spotify 自己正在交叉淡入下一首，我们这 2 秒的尾巴
    /// 本来就该消失。真正需要淡的只有"用户手动开关"。
    ///
    /// ⚠️ 这一条**不用于关闭**：关闭要走 `scheduleClearAfterFadeOut()`，
    /// 否则淡出还没播完环就被清了，声音是被掐断而不是淡掉的。
    static func reset() {
        os_unfair_lock_lock(lock)
        let wasEnabled = enabled
        enabled = false
        os_unfair_lock_unlock(lock)

        // 换歌了：上一首的耗时统计留着只会把平均拉偏。
        resetStats()

        // 先让 render 侧看到"关"（它下一块就返回），再清。
        clearRings()

        os_unfair_lock_lock(lock)
        enabled = wasEnabled
        os_unfair_lock_unlock(lock)
    }

    /// 只动环与游标，不碰开关。调用方负责保证此刻没人在读。
    private static func clearRings() {
        // 换一代：worker 手里上一首算了一半的窗回来时必须整块丢弃。
        generation &+= 1
        writeCursor = 0
        renderedCursor = 0
        hasProducedWindow = false
        nextWindowStart = 0
        clearRing(inputLeft)
        clearRing(inputRight)
        clearRing(outputVocalsLeft)
        clearRing(outputVocalsRight)
        clearRing(outputBackingLeft)
        clearRing(outputBackingRight)
        clearRing(accVocalsLeft)
        clearRing(accVocalsRight)
        clearRing(accWeight)
    }

    // MARK: - render 线程

    /// 原回调填完 `ioData` 之后进来。
    ///
    /// 三档：
    /// · **关着且增益已经归零** —— 一个样本都不碰，逐位回到原声；
    /// · **正在淡入** —— 增益从 0 往上爬，`original × (1−g) + 分离结果 × g`；
    /// · **全开** —— g = 1，纯分离结果。
    ///
    /// 淡出那一档同样是这个式子（g 往下爬），所以开关两个方向都不会有阶跃。
    static func process(ioData: UnsafeMutableRawPointer?, numberFrames: UInt32) {
        guard let ioData, numberFrames > 0 else { return }

        if os_unfair_lock_trylock(lock) {
            renderEnabled = enabled
            renderVocalLevel = vocalLevel
            // 第一窗还没交出来就别把增益推上去：这时候分离环是零，推上去等于静音。
            renderTargetGain = (enabled && hasProducedWindow) ? 1 : 0
            os_unfair_lock_unlock(lock)
        }
        // 关着、而且上一次已经淡到底：什么都不做。这是"逐位原声"的保证。
        guard renderEnabled || renderGain > 0.0001 else {
            renderGain = 0
            return
        }

        let buffers = UnsafeMutableAudioBufferListPointer(
            ioData.assumingMemoryBound(to: AudioBufferList.self)
        )
        guard !buffers.isEmpty else { return }

        let frames = Int(numberFrames)
        // 这个块在时间轴上的起点：输出要落后一个窗。
        let outputStart = writeCursor - Int64(latencyFrames)

        // 淡出期间照样写输入：读的是 2 秒前的位置，多写这几块不会影响正在淡出的那一段。
        writeInput(buffers: buffers, frames: frames, start: writeCursor)
        writeCursor += Int64(frames)

        readOutput(buffers: buffers, frames: frames, start: outputStart)
    }

    /// 把这一块原样写进输入环。
    private static func writeInput(
        buffers: UnsafeMutableAudioBufferListPointer,
        frames: Int,
        start: Int64
    ) {
        let interleaved = buffers.count == 1
        for frame in 0..<frames {
            let slot = Int((start + Int64(frame)) % Int64(ringCapacity))
            var left: Float = 0
            var right: Float = 0
            if interleaved {
                guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                let channels = max(Int(buffers[0].mNumberChannels), 1)
                left = data[frame * channels]
                right = channels > 1 ? data[frame * channels + 1] : left
            } else {
                guard let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                left = l[frame]
                if buffers.count > 1,
                   let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                    right = r[frame]
                } else {
                    right = left
                }
            }
            inputLeft[slot] = left
            inputRight[slot] = right
        }
    }

    /// 从输出环读「一个窗之前」的那一段，按增益与电平混进 `ioData`。
    ///
    /// 混音式：`original × (1−g) + separated × g`。
    /// · g = 0 ⇒ 逐位原声（淡出到底那一档）；
    /// · g = 1 ⇒ 纯分离结果；
    /// · 中间 ⇒ 淡入淡出。
    ///
    /// `g` 逐样本往 `renderTargetGain` 靠，所以任何块大小下都是同一条曲线。
    private static func readOutput(
        buffers: UnsafeMutableAudioBufferListPointer,
        frames: Int,
        start: Int64
    ) {
        let interleaved = buffers.count == 1
        let settled = renderedCursor

        for frame in 0..<frames {
            // 先把增益往目标挪一格。放在逐样本循环里（不是逐块），
            // 这样块大小变化时曲线不变。
            renderGain += (renderTargetGain - renderGain) * gainSmoothing

            let position = start + Int64(frame)
            let slot = Int(position % Int64(ringCapacity))
            // 还没定稿（含 position < 0，即刚打开的那 2 秒）：分离那一路当静音。
            let ready = position >= 0 && position < settled
            let vocalsL = ready ? outputVocalsLeft[slot] : 0
            let vocalsR = ready ? outputVocalsRight[slot] : 0
            let backingL = ready ? outputBackingLeft[slot] : 0
            let backingR = ready ? outputBackingRight[slot] : 0

            let separatedL = vocalsL * renderVocalLevel + backingL
            let separatedR = vocalsR * renderVocalLevel + backingR

            // 原声直接从 ioData 里读（还没被覆盖）。
            var originalL: Float = 0
            var originalR: Float = 0
            var channels = 1
            var data: UnsafeMutablePointer<Float>?
            if interleaved {
                if let buffer = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                    data = buffer
                    channels = max(Int(buffers[0].mNumberChannels), 1)
                    originalL = buffer[frame * channels]
                    originalR = channels > 1 ? buffer[frame * channels + 1] : originalL
                }
            } else {
                if let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                    originalL = l[frame]
                }
                if buffers.count > 1,
                   let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                    originalR = r[frame]
                } else {
                    originalR = originalL
                }
            }

            // 没定稿的位置不能乘分离结果：那一格还是零，乘上增益就是**静音**。
            // 逐样本把增益压到 0、回落到原声 —— 模型跟不上时听到的是原曲，
            // 而不是从第二个窗开始的一段空白。
            let sampleGain = ready ? renderGain : 0
            let left = originalL * (1 - sampleGain) + separatedL * sampleGain
            let right = originalR * (1 - sampleGain) + separatedR * sampleGain

            if interleaved {
                guard let data else { continue }
                data[frame * channels] = left
                if channels > 1 { data[frame * channels + 1] = right }
            } else {
                if let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                    l[frame] = left
                }
                if buffers.count > 1,
                   let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                    r[frame] = right
                }
            }
        }
    }

    // MARK: - worker 侧入口（给 `KaraokeEngineWorker` 用）

    fileprivate static func publishWindow(
        start: Int64,
        generation windowGeneration: UInt32,
        vocalsLeft: UnsafePointer<Float>,
        vocalsRight: UnsafePointer<Float>
    ) {
        // 这一窗是在上一代里算的（中途换歌 / 关开过一次）：整块丢弃。
        guard windowGeneration == generation else { return }
        if !hasProducedWindow {
            hasProducedWindow = true
            let elapsed = enabledAtNanoseconds == 0 ? 0
                : Double(DispatchTime.now().uptimeNanoseconds &- enabledAtNanoseconds) / 1_000_000
            writeDebugLog("[\(logTag)] first window ready after \(Int(elapsed)) ms —"
                + " output switches to the separated mix")
        }
        let window = KaraokeFormat.windowFrames
        for i in 0..<window {
            let slot = Int((start + Int64(i)) % Int64(ringCapacity))
            var gain: Float = 1
            if start > 0 && i < fadeFrames {
                gain = Float(i) / Float(fadeFrames)
            } else if i >= window - fadeFrames {
                gain = Float(window - i) / Float(fadeFrames)
            }
            accVocalsLeft[slot] += vocalsLeft[i] * gain
            accVocalsRight[slot] += vocalsRight[i] * gain
            accWeight[slot] += gain
        }

        // 定稿 `[start, start + hop)`：这一段不会再被后续窗改动（淡出发生在 hop 之后）。
        //
        // ⚠️ 定稿之后**必须把累加器清零**。位置 p 只被窗 `start-hop` 与 `start` 覆盖
        // （hop < 窗长 < 2×hop），此后不会再有窗写它；不清零的话，环回绕一圈
        // （4 个窗 = 8 秒）之后这些旧值会叠进新位置，表现为周期性爆音。
        for offset in 0..<hopFrames {
            let slot = Int((start + Int64(offset)) % Int64(ringCapacity))
            let divisor = accWeight[slot] > 1e-6 ? accWeight[slot] : 1
            let vocalL = accVocalsLeft[slot] / divisor
            let vocalR = accVocalsRight[slot] / divisor
            outputVocalsLeft[slot] = vocalL
            outputVocalsRight[slot] = vocalR
            // 伴奏 = 原混音 − 人声：两者相加恒等于原信号，不会有相位残差。
            outputBackingLeft[slot] = inputLeft[slot] - vocalL
            outputBackingRight[slot] = inputRight[slot] - vocalR
            accVocalsLeft[slot] = 0
            accVocalsRight[slot] = 0
            accWeight[slot] = 0
        }

        let settled = start + Int64(hopFrames)
        if settled > renderedCursor {
            renderedCursor = settled
        }
        nextWindowStart = start + Int64(hopFrames)
    }

    fileprivate static func readInput(
        start: Int64,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        for i in 0..<KaraokeFormat.windowFrames {
            let slot = Int((start + Int64(i)) % Int64(ringCapacity))
            left[i] = inputLeft[slot]
            right[i] = inputRight[slot]
        }
    }

    /// worker 落后太多时跳过去：把「定稿位置」推到**刚好还能播的那一点**。
    ///
    /// 不跳的话 render 会一直读一个永远追不上的位置，表现是声音卡住不动。
    /// 但也不能跳到写指针处 —— render 读的是 `writeCursor − 窗长`，
    /// 定稿位置跑到它前面去就等于读还没算过的数据（那是上一圈的旧值，会爆音）。
    /// 所以上限是 `writeCursor − 窗长 + hop`：正好让下一个窗能接上。
    fileprivate static func publishSkip(to position: Int64, generation windowGeneration: UInt32) {
        guard windowGeneration == generation else { return }
        let ceiling = writeCursor - Int64(KaraokeFormat.windowFrames) + Int64(hopFrames)
        let target = min(position, ceiling)
        if target > renderedCursor {
            renderedCursor = target
        }
        nextWindowStart = target
    }
}

/// 跑模型的那一半。单独一个类型是为了把 `@available(iOS 18.0, *)` 收在一处 ——
/// `KaraokeVocalModel` 只在 18 起存在，而 render 那一半必须能在更低版本上编译。
@available(iOS 18.0, *)
final class KaraokeEngineWorker {

    static let shared = KaraokeEngineWorker()

    private let queue = DispatchQueue(label: "com.eeveespotify.karaoke.engine", qos: .userInitiated)
    private var running = false
    /// 每次 `start()` / `stop()` 都换一代。`running` 单独不够用：`stop()` 之后紧接着
    /// `start()`（改计算单元就是这么做的）会把 `running` 立刻翻回真，正在跑的循环
    /// 因此永远看不到"该停了"，新循环又排在同一个串行队列后面 —— 结果是旧模型
    /// 一直在跑、新设置永远不生效。代际让旧循环在下一次检查时一定退出。
    private var epoch: UInt64 = 0
    private let stateLock = NSLock()

    private var model: KaraokeVocalModel?
    private let windowLeft: UnsafeMutablePointer<Float>
    private let windowRight: UnsafeMutablePointer<Float>
    private let outLeft: UnsafeMutablePointer<Float>
    private let outRight: UnsafeMutablePointer<Float>

    private init() {
        let count = KaraokeFormat.windowFrames
        windowLeft = .allocate(capacity: count)
        windowRight = .allocate(capacity: count)
        outLeft = .allocate(capacity: count)
        outRight = .allocate(capacity: count)
        windowLeft.initialize(repeating: 0, count: count)
        windowRight.initialize(repeating: 0, count: count)
        outLeft.initialize(repeating: 0, count: count)
        outRight.initialize(repeating: 0, count: count)
    }

    func start() {
        stateLock.lock()
        guard !running else {
            stateLock.unlock()
            return
        }
        running = true
        epoch &+= 1
        let myEpoch = epoch
        stateLock.unlock()

        queue.async { [weak self] in
            self?.loop(epoch: myEpoch)
        }
    }

    func stop() {
        stateLock.lock()
        // 换一代让正在跑的循环下一次检查时退出；`running` 归 false 只是顺带的。
        epoch &+= 1
        running = false
        stateLock.unlock()
    }

    /// 这个循环还属于当前这一代吗。`stop()` 之后哪怕马上又 `start()`，旧循环也会退出。
    private func isCurrent(_ value: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running && epoch == value
    }

    /// 主循环：攒够一个窗就跑一次，把结果按重叠相加交给 `KaraokeEngine`。
    ///
    /// 用轮询而不是信号量：这条链本来就有 2 秒延迟，多睡 5ms 无所谓，
    /// 换来的是没有漏唤醒、没有 render 线程上的额外开销。
    private func loop(epoch loopEpoch: UInt64) {
        guard let kind = KaraokeModelStore.Kind.allCases
            .first(where: { KaraokeModelStore.isInstalled($0) }) else {
            writeDebugLog("[\(KaraokeEngine.logTag)] worker found no installed model, stopping")
            stop()
            return
        }

        // 模型在循环外声明：`separate` 在每一轮里都要用它，写进 `do` 块里就出不了作用域。
        let loaded: KaraokeVocalModel
        do {
            loaded = try KaraokeVocalModel(
                url: KaraokeModelStore.modelURL(for: kind),
                computeUnits: KaraokeComputeUnits.current.units
            )
            try loaded.warmUp()
            model = loaded
            writeDebugLog(
                "[\(KaraokeEngine.logTag)] worker ready with \(kind.rawValue)"
                    + " on \(KaraokeComputeUnits.current.rawValue)"
            )
        } catch {
            writeDebugLog(
                "[\(KaraokeEngine.logTag)] worker could not load the model — \(error.localizedDescription)"
            )
            stop()
            return
        }

        let window = Int64(KaraokeFormat.windowFrames)

        while isCurrent(loopEpoch) {
            guard KaraokeEngine.isEnabled else {
                usleep(50_000)
                continue
            }
            let snapshot = KaraokeEngine.workerSnapshot
            let written = snapshot.written
            let start = snapshot.nextStart
            let generation = snapshot.generation

            // 这个窗必须整段都还在环里，否则说明 worker 落后太多，直接跳过去。
            if written - start > Int64(KaraokeFormat.windowFrames * 4) {
                KaraokeEngine.recordSkip()
                KaraokeEngine.publishSkip(to: written - window, generation: generation)
                continue
            }
            guard written >= start + window else {
                usleep(5_000)
                continue
            }

            KaraokeEngine.readInput(start: start, left: windowLeft, right: windowRight)
            let beganNanoseconds = DispatchTime.now().uptimeNanoseconds
            do {
                try loaded.separate(
                    left: windowLeft,
                    right: windowRight,
                    vocalsLeft: outLeft,
                    vocalsRight: outRight
                )
            } catch {
                writeDebugLog("[\(KaraokeEngine.logTag)] separate failed — \(error.localizedDescription)")
                stop()
                return
            }
            KaraokeEngine.recordWindow(
                milliseconds: Double(DispatchTime.now().uptimeNanoseconds &- beganNanoseconds) / 1_000_000
            )
            KaraokeEngine.publishWindow(
                start: start,
                generation: generation,
                vocalsLeft: outLeft,
                vocalsRight: outRight
            )
        }

        model = nil
        writeDebugLog("[\(KaraokeEngine.logTag)] worker stopped")
    }
}
