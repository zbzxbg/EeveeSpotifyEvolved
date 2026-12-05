import CoreML
import Foundation

/// 人声模型本体：窗进窗出，一次两秒。
///
/// 模型的部署底线是 iOS 18（它的 Core ML 规格是 9），所以整个类型带版本门禁 ——
/// 低于 18 的机器上不该走到这个类型里来。
@available(iOS 18.0, *)
final class KaraokeVocalModel {

    enum ModelError: LocalizedError {
        case unexpectedShape(Int)
        case unexpectedInput(MLMultiArrayDataType)
        case noOutput(String)
        case unexpectedOutput(MLMultiArrayDataType)
        case stftUnavailable
        case badAudioFormat(String)
        /// 一次推理超过了调用方愿意等的时间。Core ML 没有取消入口，
        /// 这个错误只表示"我们不等了"，推理本身还在后台跑。
        case inferenceTimedOut

        var errorDescription: String? {
            switch self {
            case .unexpectedShape(let count):
                return "model input has \(count) floats, expected \(KaraokeFormat.spectrumFloats)"
            case .unexpectedInput(let type):
                return "model input is \(type.rawValue), expected float32"
            case .noOutput(let name):
                return "prediction has no \(name)"
            case .unexpectedOutput(let type):
                return "model output is \(type.rawValue), unexpected"
            case .stftUnavailable:
                return "STFT setup failed"
            case .badAudioFormat(let detail):
                return "audio must be 44.1 kHz stereo float — \(detail)"
            case .inferenceTimedOut:
                return "the prediction did not return in time (this combination is too slow here)"
            }
        }
    }

    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let input: MLMultiArray
    private let stft: KaraokeSTFT
    private let spectrum: UnsafeMutablePointer<Float>

    /// 加载一个已编译的 `.mlmodelc` 目录。目录里缺文件时 Core ML 会在编译后端断言、
    /// 直接带走进程，所以调用方必须先跑 `KaraokeModelStore.isInstalled`。
    init(url: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        model = try MLModel(contentsOf: url, configuration: configuration)

        let description = model.modelDescription
        guard let inputName = description.inputDescriptionsByName.keys.first,
              let outputName = description.outputDescriptionsByName.keys.first else {
            throw ModelError.unexpectedShape(0)
        }
        self.inputName = inputName
        self.outputName = outputName

        let array = try MLMultiArray(
            shape: [
                NSNumber(value: 1),
                NSNumber(value: 2 * KaraokeFormat.bins),
                NSNumber(value: KaraokeFormat.stftFrames),
                NSNumber(value: 2),
            ],
            dataType: .float32
        )
        guard array.count == KaraokeFormat.spectrumFloats else {
            throw ModelError.unexpectedShape(array.count)
        }
        guard array.dataType == .float32 else {
            throw ModelError.unexpectedInput(array.dataType)
        }
        input = array

        guard let stft = KaraokeSTFT() else { throw ModelError.stftUnavailable }
        self.stft = stft
        spectrum = .allocate(capacity: KaraokeFormat.spectrumFloats)
    }

    deinit {
        spectrum.deallocate()
    }

    /// 模型自己声明的张量形状，加载后立刻打出来。
    ///
    /// 我们喂的 `[1, 2050, 201, 2]` 是从编译模型里反推的固定契约（轴 1 是 bin 优先、
    /// 双声道交织，轴 3 是实部/虚部），一旦模型换代，这里的数字是唯一能直接对上的线索 ——
    /// 形状不对时 Core ML 只会抛一句很笼统的输入不匹配。
    var declaredShapes: String {
        let description = model.modelDescription
        let inputShape = description.inputDescriptionsByName[inputName]?.multiArrayConstraint?.shape
        let outputShape = description.outputDescriptionsByName[outputName]?.multiArrayConstraint?.shape
        func render(_ shape: [NSNumber]?) -> String {
            guard let shape = shape else { return "?" }
            return shape.map { $0.stringValue }.joined(separator: "x")
        }
        return "\(inputName) [\(render(inputShape))] -> \(outputName) [\(render(outputShape))]"
    }

    /// 两秒立体声进，两秒人声出。`left`/`right` 必须是 88200 帧。
    func separate(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        vocalsLeft outLeft: UnsafeMutablePointer<Float>,
        vocalsRight outRight: UnsafeMutablePointer<Float>
    ) throws {
        stft.analyze(left: left, right: right,
                     into: input.dataPointer.assumingMemoryBound(to: Float.self))

        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: input])
        let prediction = try model.prediction(from: provider)
        guard let output = prediction.featureValue(for: outputName)?.multiArrayValue else {
            throw ModelError.noOutput(outputName)
        }

        let count = min(output.count, KaraokeFormat.spectrumFloats)
        switch output.dataType {
        case .float32:
            let source = output.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<count { spectrum[i] = source[i] }
        case .float16:
            let source = output.dataPointer.assumingMemoryBound(to: Float16.self)
            for i in 0..<count { spectrum[i] = Float(source[i]) }
        case .double:
            let source = output.dataPointer.assumingMemoryBound(to: Double.self)
            for i in 0..<count { spectrum[i] = Float(source[i]) }
        default:
            throw ModelError.unexpectedOutput(output.dataType)
        }

        stft.synthesize(spectrum, left: outLeft, right: outRight)
    }

    /// 预热：Core ML 第一次预测要分配与特化，否则第一窗的耗时会把统计带偏。
    /// 喂一窗静音，模型照常吐频谱，结果丢掉。
    func warmUp() throws {
        let silence = UnsafeMutablePointer<Float>.allocate(capacity: KaraokeFormat.windowFrames)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: KaraokeFormat.windowFrames)
        silence.initialize(repeating: 0, count: KaraokeFormat.windowFrames)
        out.initialize(repeating: 0, count: KaraokeFormat.windowFrames)
        defer {
            silence.deallocate()
            out.deallocate()
        }
        try separate(left: silence, right: silence, vocalsLeft: out, vocalsRight: out)
    }
}
