import Foundation

/// 逐 hop 的 onset 判定：把"这一 hop 的能量"变成"这一下打在哪一刻、多强"。
///
/// 为什么把判定从 `AudioFeatures` 里拆出来：这段只有算术，没有任何音频/UI 依赖，所以能进
/// CI 真编真跑（`Tests/AudioOnsetDetector`）；而它恰恰是"拍准不准、丢不丢拍"的全部来源，
/// 留在 render 线程的文件里就只能靠真机试。
///
/// 两条判据，缺一条就会出用户听得出来的毛病：
/// · **基线用 1 秒滑动平均**，不用几十毫秒的慢包络。短包络会被前一小节的响段抬起来，
///   之后同样力度的鼓就过不了门槛 —— 表现就是"副歌里丢拍"；
/// · **上升沿提交，时间戳取上升的起点**。只在能量开始回落（或涨满 `attackHops`）时才提交，
///   提交的是这一路涨得最猛的那个 hop 的强度，但**时刻是第一个起涨 hop 的起点** ——
///   峰值那一刻已经晚了十几毫秒，按它打就是"永远慢半拍"。
///
/// 渲染线程纪律：所有缓冲由调用方一次分配，这里只做算术；没有 log、没有分配、没有锁。

/// 一路的调参。默认值是"底鼓"的口味；军鼓用 `AudioOnsetTuning.snare`。
struct AudioOnsetTuning {
    /// 触发：`instant` 要超过 1 秒平均的这么多倍。
    var ratio: Float
    /// 撤销：已经起涨的一下，回落时至少要保住这个倍数才算一下真的敲击。
    var rearm: Float
    /// 能量地板（均方，线性）。比它安静的内容不参与判定。
    var floorEnergy: Float
    /// 两下之间至少隔多久（秒）。
    var restSeconds: Double
    /// 一次起涨最多观察几个 hop 就强制提交（鼓点被下一个鼓盖住时不会拖太久）。
    var attackHops: Int
    /// 旁证门槛：`context`（另一路的能量）低于它时不触发。0 = 不看旁证。
    var contextFloor: Float
    /// 占优门槛：`energy` 要超过 `context × dominance` 才触发。0 = 不看占优。
    var dominance: Float

    static let kick = AudioOnsetTuning(
        ratio: 1.7,
        rearm: 1.05,
        floorEnergy: 0.0004,
        restSeconds: 0.10,
        attackHops: 3,
        contextFloor: 0,
        dominance: 1.2
    )

    static let snare = AudioOnsetTuning(
        ratio: 2.3,
        rearm: 1.05,
        floorEnergy: 0.0012,
        restSeconds: 0.17,
        attackHops: 3,
        contextFloor: 0.0002,
        dominance: 0
    )
}

/// 一次已经判定成立的敲击。
struct AudioOnsetHit {
    /// 起涨那个 hop 所在块的 host time（与 `AudioFeatures.Onset.hostTime` 同一个口径）。
    var hostTime: UInt64
    /// 相对该块开头的秒数。
    var offsetSeconds: Float
    /// 0…1。
    var strength: Float
}

/// 一路频带的判定状态。缓冲由调用方给，容量固定，不扩容。
struct AudioOnsetBand {

    private let history: UnsafeMutablePointer<Float>
    private let capacity: Int

    private var next = 0
    private var count = 0
    private var sum: Float = 0

    /// 最近三个 hop 的能量，用于抹平低频的半个周期。
    private var recent0: Float = 0
    private var recent1: Float = 0
    private var recent2: Float = 0

    /// 距离下一次允许触发还有多久（秒）。
    private var rest: Double = 0

    /// 上一个 hop 的原始能量。底鼓是一个陡峭的起涨，所以"这一 hop 比上一 hop 明显更高"
    /// 是比"这一 hop 比 1 秒平均高"更硬的一条：后者在长音开始后的头一两秒也成立，会把一个
    /// 持续的低音按不应期反复打成一片。
    private var lastEnergy: Float = 0

    private var pending = false
    private var pendingHops = 0
    private var pendingBest: Float = 0
    /// 起涨那一刻的 1 秒平均：提交时拿它比 `rearm`，不能用提交时的平均 —— 那时平均已经被
    /// 这一下自己抬上去了，越长的鼓越容易把自己判掉。
    private var pendingAverage: Float = 0
    private var pendingHostTime: UInt64 = 0
    private var pendingOffset: Float = 0
    private var lastInstant: Float = 0

    /// 刚接上（切歌 / 打开开关）时先不动：这时的 1 秒平均是空的，任何内容都算"远超平均"。
    private static let warmupHops = 20

    init(history: UnsafeMutablePointer<Float>, capacity: Int) {
        self.history = history
        self.capacity = max(capacity, 8)
    }

    mutating func reset() {
        next = 0
        count = 0
        sum = 0
        recent0 = 0
        recent1 = 0
        recent2 = 0
        rest = 0
        lastEnergy = 0
        pending = false
        pendingHops = 0
        pendingBest = 0
        pendingAverage = 0
        pendingHostTime = 0
        pendingOffset = 0
        lastInstant = 0
    }

    /// 一个 hop 的能量。返回非 nil 表示这一下判定成立，调用方按它打一记。
    ///
    /// - Parameters:
    ///   - energy: 这一 hop 该频带的均方能量。
    ///   - context: 旁证 / 占优判定用的另一路能量（底鼓看高频，军鼓看中频）。
    ///   - hostTime: 这一 hop **开头**所在块的 host time。
    ///   - offset: 这一 hop 开头相对块开头的秒数。
    ///   - hopSeconds: 一个 hop 多长。
    mutating func hop(
        energy: Float,
        context: Float,
        hostTime: UInt64,
        offset: Float,
        hopSeconds: Double,
        tuning: AudioOnsetTuning
    ) -> AudioOnsetHit? {
        // 三 hop 平均：底鼓 110Hz 周期约 9ms，单 hop（≈2.9ms）只覆盖三分之一周期，
        // 逐 hop 看会把一记鼓读成两三次起伏。
        recent2 = recent1
        recent1 = recent0
        recent0 = energy
        let instant = (recent0 + recent1 + recent2) / 3

        // 1 秒滑动平均（含这一 hop）。
        let average: Float
        if count < capacity {
            sum += instant
            history[next] = instant
            next += 1
            if next >= capacity { next = 0 }
            count += 1
            average = sum / Float(count)
        } else {
            sum -= history[next]
            sum += instant
            history[next] = instant
            next += 1
            if next >= capacity { next = 0 }
            average = sum / Float(capacity)
        }

        if rest > 0 { rest = max(0, rest - hopSeconds) }

        var hit: AudioOnsetHit?

        if pending {
            if instant > pendingBest { pendingBest = instant }
            pendingHops += 1
            // 开始回落，或涨满了观察窗：提交这一下（按起涨那一刻）。
            if instant < lastInstant || pendingHops >= tuning.attackHops {
                if pendingBest >= pendingAverage * tuning.rearm, pendingBest > tuning.floorEnergy {
                    hit = AudioOnsetHit(
                        hostTime: pendingHostTime,
                        offsetSeconds: pendingOffset,
                        strength: strength(energy: pendingBest, tuning: tuning)
                    )
                    rest = tuning.restSeconds
                }
                pending = false
                pendingHops = 0
            }
        } else if count > AudioOnsetBand.warmupHops, rest <= 0,
                  energy > tuning.floorEnergy,
                  energy > average * tuning.ratio,
                  energy > lastEnergy * 1.05 {
            // 起涨用**这一 hop 的原始能量**判，不用三 hop 平均：一个陡峭的鼓点在第一个 hop
            // 就满幅，平均后只剩三分之一，按平均判会把起涨整体推迟一到两个 hop —— 那几毫秒
            // 正是"打在拍子后面"的来源。平均放在上面只当基线用。
            let contextOK = tuning.contextFloor <= 0 || context >= tuning.contextFloor
            // 占优比的也是原始能量：平滑会把"低频确实占优"判掉。
            let dominanceOK = tuning.dominance <= 0 || energy >= context * tuning.dominance
            if contextOK, dominanceOK {
                pending = true
                pendingHops = 0
                pendingBest = instant
                pendingAverage = average
                pendingHostTime = hostTime
                pendingOffset = offset
            }
        }

        lastInstant = instant
        lastEnergy = energy
        return hit
    }

    /// 强度：按"比地板响多少"折算成幅度，18 dB 到顶。
    ///
    /// 用幅度（`sqrt`）而不是能量：能量是平方量，按能量线性的映射会把中等的鼓一路推到 1，
    /// 结果每一记都是最重的一档，动态全丢。
    private func strength(energy: Float, tuning: AudioOnsetTuning) -> Float {
        let ceiling = max(tuning.floorEnergy, 1e-9).squareRoot() * 8
        return min(1, max(0, max(energy, 0).squareRoot() / ceiling))
    }
}

/// 两路（底鼓 / 军鼓）判定器。缓冲在初始化时由调用方给一次。
struct AudioOnsetDetector {

    private var kick: AudioOnsetBand
    private var snare: AudioOnsetBand

    init(storage: UnsafeMutablePointer<Float>, historyCapacityPerBand: Int) {
        let capacity = max(historyCapacityPerBand, 8)
        kick = AudioOnsetBand(history: storage, capacity: capacity)
        snare = AudioOnsetBand(history: storage.advanced(by: capacity), capacity: capacity)
    }

    mutating func reset() {
        kick.reset()
        snare.reset()
    }

    /// 一个 hop：返回这一 hop 判定成立的那几下（最多一下底鼓 + 一下军鼓）。
    mutating func hop(
        low: Float,
        high: Float,
        mid: Float,
        hostTime: UInt64,
        offset: Float,
        hopSeconds: Double
    ) -> (kick: AudioOnsetHit?, snare: AudioOnsetHit?) {
        let kickHit = kick.hop(
            energy: low,
            context: high,
            hostTime: hostTime,
            offset: offset,
            hopSeconds: hopSeconds,
            tuning: .kick
        )
        // 军鼓的旁证是中频：只按高频触发会把每一个踩镲都变成一下震动。
        let snareHit = snare.hop(
            energy: high,
            context: mid,
            hostTime: hostTime,
            offset: offset,
            hopSeconds: hopSeconds,
            tuning: .snare
        )
        return (kickHit, snareHit)
    }
}
