import Foundation

/// `AudioOnsetDetector` 的断言程序（纯逻辑，CI 跑；见 `.github/workflows/tests.yml`）。
///
/// 为什么单钉这一份：这个判定就是"拍准不准、丢不丢拍"的全部来源，而它跑在 render 线程上、
/// 本机又没有 Swift 工具链 —— 留在音频文件里就只能靠真机反复试。这里用可以手算的能量序列
/// 把三条契约钉住：
/// · **时刻是起涨的第一个 hop**，不是判定成立的那一刻（判定天然晚 2~3 个 hop）；
/// · **不丢拍**：长响段之后、以及每一次稳定的重音都要成立，且不应期只挡得住真的重复；
/// · **不误报**：持续音、只露高频的踩镲、低频不占优的军鼓都不许成立。

var failures = 0

func require(_ condition: Bool, _ message: String) {
    if condition {
        print("  ok   \(message)")
    } else {
        failures += 1
        print("  FAIL \(message)")
    }
}

let hopSeconds = 128.0 / 44100.0
let historyCapacity = 400          // ≈1.16 s，够 1 秒平均。
let storage = UnsafeMutablePointer<Float>.allocate(capacity: historyCapacity * 2)
storage.initialize(repeating: 0, count: historyCapacity * 2)

/// 一记命中记下来的东西，方便断言时刻。
struct Hit {
    var hostTime: UInt64
    var offset: Float
    var strength: Float
}

var hostTimeBase: UInt64 = 1_000_000_000
let hopNanos = UInt64(hopSeconds * 1_000_000_000)

/// 喂一段：`low` / `high` / `mid` 是这一 hop 的三路能量，返回这期间成立的所有命中。
@discardableResult
func feed(
    _ detector: inout AudioOnsetDetector,
    hops: Int,
    low: Float = 0,
    high: Float = 0,
    mid: Float = 0,
    tag: String = "kick"
) -> [Hit] {
    var hits: [Hit] = []
    for _ in 0..<hops {
        let result = detector.hop(
            low: low,
            high: high,
            mid: mid,
            hostTime: hostTimeBase,
            offset: 0,
            hopSeconds: hopSeconds
        )
        let hit = tag == "kick" ? result.kick : result.snare
        if let hit {
            hits.append(Hit(
                hostTime: hit.hostTime,
                offset: hit.offsetSeconds,
                strength: hit.strength
            ))
        }
        hostTimeBase += hopNanos
    }
    return hits
}

// MARK: - 静音 / 持续音不出发

var detector = AudioOnsetDetector(storage: storage, historyCapacityPerBand: historyCapacity)
hostTimeBase = 1_000_000_000
require(feed(&detector, hops: 200).isEmpty, "silence never fires")

detector.reset()
hostTimeBase = 2_000_000_000
require(feed(&detector, hops: 120).isEmpty, "a silent warmup fires nothing")
require(feed(&detector, hops: 400, low: 0.02).count == 1,
        "a sustained tone fires exactly once, at its attack")
require(feed(&detector, hops: 200, low: 0.02).isEmpty,
        "a tone that never stops does not fire again")

// MARK: - 时刻取起涨的第一个 hop

detector.reset()
hostTimeBase = 3_000_000_000
_ = feed(&detector, hops: 120)
let silenceStart = hostTimeBase
_ = feed(&detector, hops: 1, low: 0.01)          // 起涨 hop
let riseHostTime = silenceStart
let stepHits = feed(&detector, hops: 4, low: 0.01)
require(stepHits.count == 1, "a step in the bass fires exactly once")
require(stepHits.first?.hostTime == riseHostTime,
        "the hit carries the first rising hop's time, not the commit time")

// MARK: - 不应期只挡真的重复

detector.reset()
hostTimeBase = 4_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 1, low: 0.02)
let firstHit = feed(&detector, hops: 3, low: 0.02)
require(firstHit.count == 1, "the first hit of a burst fires")
// 50 ms 后（17 hop）再来一下：底鼓不应期 100 ms，这一下必须被挡掉。
let early = feed(&detector, hops: 1, low: 0.02)
_ = feed(&detector, hops: 16, low: 0)
let suppressed = feed(&detector, hops: 3, low: 0.02)
require(early.isEmpty && suppressed.isEmpty, "a hit inside the refractory window is suppressed")
// 150 ms 后（≈52 hop，减去上面已经走的 20 hop）：应当重新成立。
_ = feed(&detector, hops: 32)
_ = feed(&detector, hops: 1, low: 0.02)
let later = feed(&detector, hops: 3, low: 0.02)
require(later.count == 1, "a hit after the refractory window fires again")

// MARK: - 长响段之后不丢拍（副歌之后的主歌）

detector.reset()
hostTimeBase = 5_000_000_000
_ = feed(&detector, hops: 120)
// 一段持续的响（0.02 的低频铺底）：1 秒平均被抬到 0.02，之后压在它上面的鼓还要都成立。
_ = feed(&detector, hops: 400, low: 0.02)
var chorusHits = 0
for _ in 0..<8 {
    _ = feed(&detector, hops: 1, low: 0.05)
    chorusHits += feed(&detector, hops: 3, low: 0.05).count
    _ = feed(&detector, hops: 60)        // ≈174 ms 的间隔
}
require(chorusHits == 8, "steady hits inside a loud passage all fire (got \(chorusHits))")

// MARK: - 安静段的弱鼓也要成立

detector.reset()
hostTimeBase = 6_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 300, low: 0.05)         // 先来一段很响的
_ = feed(&detector, hops: 400)                    // 再静下来（平均落回地板）
var quietHits = 0
for _ in 0..<4 {
    _ = feed(&detector, hops: 1, low: 0.002)
    quietHits += feed(&detector, hops: 3, low: 0.002).count
    _ = feed(&detector, hops: 60)
}
require(quietHits == 4, "quiet hits after a loud section still fire (got \(quietHits))")

// MARK: - 一直涨不回落也提交

detector.reset()
hostTimeBase = 7_000_000_000
_ = feed(&detector, hops: 120)
var rampStart: UInt64 = 0
var rampHits: [Hit] = []
for step in 1...12 {
    let energy = Float(step) * 0.003
    if step == 1 { rampStart = hostTimeBase }
    rampHits += feed(&detector, hops: 1, low: energy)
}
require(rampHits.count == 1, "a hit that keeps rising is committed once (got \(rampHits.count))")
require(rampHits.first?.hostTime == rampStart, "the forced commit keeps the rise's start time")

// MARK: - 军鼓要中频旁证

detector.reset()
hostTimeBase = 8_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 1, high: 0.02, tag: "snare")
require(feed(&detector, hops: 3, high: 0.02, tag: "snare").isEmpty,
        "a hat with nothing in the mids is not a snare")

detector.reset()
hostTimeBase = 9_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 1, high: 0.02, mid: 0.002, tag: "snare")
require(feed(&detector, hops: 3, high: 0.02, mid: 0.002, tag: "snare").count == 1,
        "a snare with mid content fires")

// MARK: - 低频不占优就不算底鼓

detector.reset()
hostTimeBase = 10_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 1, low: 0.004, high: 0.02)
require(feed(&detector, hops: 3, low: 0.004, high: 0.02).isEmpty,
        "a snare leaking into the bass is not a kick")

detector.reset()
hostTimeBase = 11_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 1, low: 0.03, high: 0.004)
require(feed(&detector, hops: 3, low: 0.03, high: 0.004).count == 1,
        "a kick that dominates the bass fires")

// MARK: - 强度随能量走

detector.reset()
hostTimeBase = 12_000_000_000
_ = feed(&detector, hops: 120)
_ = feed(&detector, hops: 1, low: 0.002)
let weak = feed(&detector, hops: 3, low: 0.002).first
_ = feed(&detector, hops: 60)
_ = feed(&detector, hops: 1, low: 0.03)
let strong = feed(&detector, hops: 3, low: 0.03).first
require((weak?.strength ?? 1) < (strong?.strength ?? 0),
        "a quiet hit is weaker than a loud one")
require((weak?.strength ?? 0) > 0 && (strong?.strength ?? 0) <= 1,
        "strength stays inside 0...1")

storage.deinitialize(count: historyCapacity * 2)
storage.deallocate()

// MARK: - 结果

if failures > 0 {
    print("AudioOnsetDetector tests: \(failures) failure(s)")
    exit(1)
}
print("AudioOnsetDetector tests: all passed")
