import CoreML
import Foundation

/// 推理跑在哪几颗芯片上。
///
/// 同一份模型换计算单元，单窗耗时能差一到两个数量级：一个 6-bit 量化的模型只要有算子
/// 不被神经引擎支持，Core ML 会把**整张图**退回 CPU —— 表现就是"换小模型也一样慢"。
/// 一个窗必须在 hop 之内算完，所以这是这条链路唯一的硬开关，放在调试页里直接切。
enum KaraokeComputeUnits: String, CaseIterable {

    case cpuOnly
    case cpuAndNeuralEngine
    case all

    static let defaultsKey = "karaokeComputeUnits"

    /// 没设过时用 `cpuAndNeuralEngine`：这台设备上 ANE 是唯一的性能来源，
    /// 而 GPU 那档在 4 GB 机器上要额外占一大块显存，留给用户主动试。
    static var current: KaraokeComputeUnits {
        guard let raw = UserDefaults.container.string(forKey: defaultsKey),
              let value = KaraokeComputeUnits(rawValue: raw) else {
            return .cpuAndNeuralEngine
        }
        return value
    }

    var units: MLComputeUnits {
        switch self {
        case .cpuOnly: return .cpuOnly
        case .cpuAndNeuralEngine: return .cpuAndNeuralEngine
        case .all: return .all
        }
    }

    /// 调试页那一行显示的名字：只写芯片，不写解释。
    var title: String {
        switch self {
        case .cpuOnly: return "CPU"
        case .cpuAndNeuralEngine: return "CPU + ANE"
        case .all: return "All (GPU + ANE)"
        }
    }
}
