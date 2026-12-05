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
/// 最坏 2.0s ⇒ **延迟取窗长**，这就是打开时"先安静 2 秒"的来源。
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

    // MARK: - 参数（锁保护）

    private static let lock: UnsafeMutablePointer<os_unfair_lock> = {
        let pointer = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        pointer.initialize(to: os_unfair_lock())
        return pointer
    }()

    private static var enabled = false
    /// 人声电平 0…1：0 = 只听伴奏，1 = 原样。
    private static var vocalLevel: Float = 0.0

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

    // MARK: - 可用性

    /// 这个功能能不能开：iOS 18 起、且至少装了一个模型。
    static var isAvailable: Bool {
        if #available(iOS 18.0, *) {
            return KaraokeModelStore.Kind.allCases.contains { KaraokeModelStore.isInstalled($0) }
        }
        return false
    }

    static var isEnabled: Bool {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return enabled
    }

    /// 已经攒够一个窗、render 侧有真声音可读。
    ///
    /// 打开之后到第一个窗算完之间是**静音**的（前瞻 2 秒），界面据此显示"准备中"。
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

    /// 打开 / 关闭。打开前先清缓冲：上一首的尾巴不能播出来。
    static func setEnabled(_ value: Bool) {
        guard #available(iOS 18.0, *) else { return }
        if value, !isAvailable {
            writeDebugLog("[\(logTag)] no model installed — cannot start")
            return
        }

        if value {
            reset()
            os_unfair_lock_lock(lock)
            enabled = true
            os_unfair_lock_unlock(lock)
            KaraokeEngineWorker.shared.start()
        } else {
            os_unfair_lock_lock(lock)
            enabled = false
            os_unfair_lock_unlock(lock)
            KaraokeEngineWorker.shared.stop()
            // 关掉之后环里那 2 秒是"上一刻的声音"，下次打开必须从干净状态起。
            clearRings()
        }
        writeDebugLog("[\(logTag)] \(value ? "on" : "off")")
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
    static func reset() {
        os_unfair_lock_lock(lock)
        let wasEnabled = enabled
        enabled = false
        os_unfair_lock_unlock(lock)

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
    /// 关着时**一个样本都不碰** —— 这是逐位回到原声的保证。
    /// 开着但定稿位置还没追上时输出静音，就是那 2 秒的安静。
    static func process(ioData: UnsafeMutableRawPointer?, numberFrames: UInt32) {
        guard let ioData, numberFrames > 0 else { return }

        if os_unfair_lock_trylock(lock) {
            renderEnabled = enabled
            renderVocalLevel = vocalLevel
            os_unfair_lock_unlock(lock)
        }
        guard renderEnabled else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(
            ioData.assumingMemoryBound(to: AudioBufferList.self)
        )
        guard !buffers.isEmpty else { return }

        let frames = Int(numberFrames)
        // 这个块在时间轴上的起点：输出要落后一个窗。
        let outputStart = writeCursor - Int64(latencyFrames)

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

    /// 从输出环读「一个窗之前」的那一段，按电平混进 `ioData`。
    private static func readOutput(
        buffers: UnsafeMutableAudioBufferListPointer,
        frames: Int,
        start: Int64
    ) {
        let interleaved = buffers.count == 1
        let settled = renderedCursor

        for frame in 0..<frames {
            let position = start + Int64(frame)
            var left: Float = 0
            var right: Float = 0
            // 还没定稿（含 position < 0，即刚打开的那 2 秒）：静音。
            if position >= 0, position < settled {
                let slot = Int(position % Int64(ringCapacity))
                let vocalsL = outputVocalsLeft[slot]
                let vocalsR = outputVocalsRight[slot]
                left = vocalsL * renderVocalLevel + outputBackingLeft[slot]
                right = vocalsR * renderVocalLevel + outputBackingRight[slot]
            }

            if interleaved {
                guard let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
                let channels = max(Int(buffers[0].mNumberChannels), 1)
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

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    func start() {
        stateLock.lock()
        guard !running else {
            stateLock.unlock()
            return
        }
        running = true
        stateLock.unlock()

        queue.async { [weak self] in
            self?.loop()
        }
    }

    func stop() {
        stateLock.lock()
        running = false
        stateLock.unlock()
    }

    /// 主循环：攒够一个窗就跑一次，把结果按重叠相加交给 `KaraokeEngine`。
    ///
    /// 用轮询而不是信号量：这条链本来就有 2 秒延迟，多睡 5ms 无所谓，
    /// 换来的是没有漏唤醒、没有 render 线程上的额外开销。
    private func loop() {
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
                computeUnits: .cpuAndNeuralEngine
            )
            try loaded.warmUp()
            model = loaded
            writeDebugLog("[\(KaraokeEngine.logTag)] worker ready with \(kind.rawValue)")
        } catch {
            writeDebugLog(
                "[\(KaraokeEngine.logTag)] worker could not load the model — \(error.localizedDescription)"
            )
            stop()
            return
        }

        let window = Int64(KaraokeFormat.windowFrames)

        while isRunning {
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
                KaraokeEngine.publishSkip(to: written - window, generation: generation)
                continue
            }
            guard written >= start + window else {
                usleep(5_000)
                continue
            }

            KaraokeEngine.readInput(start: start, left: windowLeft, right: windowRight)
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
