import AudioToolbox
import AVFoundation
import CoreML
import Foundation
import UIKit

/// 离线自检：在不需要播放任何音乐的前提下，验证「模型能不能加载、一窗要多久、分离出来是什么样」。
///
/// 这是接入实时链路之前的唯一关口：**一窗必须明显快过 1.5 秒**，否则提前拉缓冲的实时方案不成立，
/// 后面的时钟补偿与环形缓冲都白做。所以这一层只做四件事，全部结果按行返回给调试页，
/// 同时（仅在「更详细的日志记录」开着时）写进调试日志：
///
/// 1. 环境：iOS 版本、模型目录、两个模型各自缺哪些文件；
/// 2. STFT 往返自检：不需要模型，验证分析/合成的实现没算错；
/// 3. 模型计时：加载、预热、若干窗的耗时，PRINT 出人声能量确认模型真的输出了东西；
/// 4. 试听：把 `Documents/EeveeKaraoke/mix.wav` 的前 30 秒分离成人声与伴奏两个 wav，写回同目录。
enum KaraokeProbe {

    static let logTag = "[Karaoke]"

    /// 试听文件放这里。文件名以 `mix.` 开头就算，wav / m4a / mp3 都认。
    static var workingDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        return documents.appendingPathComponent("EeveeKaraoke", isDirectory: true)
    }

    /// 目录里拿来分离的那个文件。
    ///
    /// 规则刻意宽松：**任何**音频文件都算，只有 `vocals.*` / `backing.*` 这两类本工具自己的
    /// 产物被排除在外 —— 否则第二次运行会把上一轮的结果当输入，越跑越像噪声。
    /// 显式叫 `mix.*` 的优先，其余按名字排序取第一个；选中了哪个会写进自检结果里，
    /// 不用猜。
    ///
    /// 格式不在这里挑：转格式在读入那一步做（见 `readStereo44k`），否则「手上只有一首 m4a」
    /// 就卡住了 —— 而这首歌是不是 44.1 kHz 立体声，本来也不该由用户操心。
    static var mixURL: URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workingDirectory.path)) ?? []
        let candidates = names.filter { name in
            guard !name.hasPrefix(".") else { return false }
            let path = name as NSString
            guard audioExtensions.contains(path.pathExtension.lowercased()) else { return false }
            return !outputStems.contains(path.deletingPathExtension)
        }
        let ordered = candidates.sorted { left, right in
            let leftIsMix = left.hasPrefix("mix.")
            let rightIsMix = right.hasPrefix("mix.")
            if leftIsMix != rightIsMix { return leftIsMix }
            return left < right
        }
        guard let name = ordered.first else { return nil }
        return workingDirectory.appendingPathComponent(name)
    }

    /// 能被 `AVAudioFile` 直接打开的容器。列表只用来挑文件，真伪由打开成功与否决定。
    private static let audioExtensions: Set<String> = [
        "wav", "m4a", "mp3", "aac", "caf", "aiff", "aif", "mp4",
    ]

    /// 本工具写出来的两个文件，不能当输入。
    private static let outputStems: Set<String> = ["vocals", "backing"]

    static var vocalsURL: URL { workingDirectory.appendingPathComponent("vocals.wav") }
    static var backingURL: URL { workingDirectory.appendingPathComponent("backing.wav") }

    /// 试听文件的前后窗重叠量：一窗 2 秒、每次前进 1.5 秒，交叠处的权重线性过渡，
    /// 相邻两窗加起来正好是 1，不会在接缝处听到音量起伏。
    private static let fileHop = 66150

    /// 试听文件只处理前面这么多秒。整曲不是不能做，只是中间要摊开十来个 O(整曲长度) 的
    /// Float 数组：几分钟的歌就是几百 MB，探针不该为此把 App 拖进内存告警。
    private static let fileSeconds = 30

    // MARK: - 入口

    /// 完整自检。重活在 detach 出去的任务里跑，不占主线程。
    static func run() async -> [String] {
        await Task.detached(priority: .userInitiated) { perform().lines }.value
    }

    /// 下载某个模型并返回进度与结果。下载本身就是异步的，不另开线程。
    ///
    /// 进度行装在一个引用盒子里：进度回调是 escaping 的，捕获取值变量会让编译器
    /// 按「跨执行器改同一份状态」来判。
    static func download(_ kind: KaraokeModelStore.Kind) async -> [String] {
        final class Lines {
            var value: [String] = []
        }
        let lines = Lines()
        lines.value = ["downloading \(kind.rawValue) (\(KaraokeModelStore.installedBytes(kind) / 1_000_000) MB)"]
        do {
            try await KaraokeModelStore.download(kind) { fraction, file in
                let percent = Int((fraction * 100).rounded())
                lines.value.append("  \(percent)%  \(file)")
            }
            lines.value.append("installed at \(KaraokeModelStore.modelURL(for: kind).path)")
            log("model \(kind.rawValue) downloaded")
        } catch {
            lines.value.append("failed: \(error.localizedDescription)")
            log("model \(kind.rawValue) download failed: \(error.localizedDescription)")
        }
        return lines.value
    }

    static func modelTitle(_ kind: KaraokeModelStore.Kind) -> String {
        let missing = KaraokeModelStore.missingFiles(of: kind)
        if missing.isEmpty {
            return "\(kind.displayName): ready"
        }
        return "\(kind.displayName): missing \(missing.count) file(s)"
    }

    /// 删掉模型目录，验证「重下」这条路时用。
    static func remove(_ kind: KaraokeModelStore.Kind) -> String {
        do {
            try KaraokeModelStore.remove(kind)
            return "removed \(kind.rawValue)"
        } catch {
            return "remove failed: \(error.localizedDescription)"
        }
    }

    /// 把一个外部音频文件复制成 `mix.<ext>`。
    ///
    /// 为什么需要这一步：宿主是 Spotify.app，它的 Info.plist 没开文件共享，所以「文件」App
    /// 里根本看不到这个沙盒的 `Documents` —— 走界面时，App 自己弹的系统文件选择器是唯一入口。
    ///
    /// 只清掉同名前缀的 `mix.*`，目录里别的音频文件一律不动：那些是直接从外面拷进来的，
    /// 删了就是删用户的东西。
    static func importMix(from url: URL) -> String {
        let extensionName = url.pathExtension
        guard !extensionName.isEmpty else {
            return "import failed: the file has no extension, so its format cannot be told"
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
            let existing = (try? fileManager.contentsOfDirectory(atPath: workingDirectory.path)) ?? []
            for name in existing where name.hasPrefix("mix.") {
                try? fileManager.removeItem(at: workingDirectory.appendingPathComponent(name))
            }
            let destination = workingDirectory.appendingPathComponent("mix." + extensionName)
            try fileManager.copyItem(at: url, to: destination)
            let attributes = try? fileManager.attributesOfItem(atPath: destination.path)
            let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            log("imported \(destination.lastPathComponent)")
            return "imported \(destination.lastPathComponent) (\(bytes / 1024) KB)"
        } catch {
            return "import failed: \(error.localizedDescription)"
        }
    }

    // MARK: - 自检主体

    private struct Report {
        var lines: [String] = []
        mutating func add(_ line: String) { lines.append(line) }
    }

    private static func perform() -> Report {
        var result = Report()
        result.add("iOS \(UIDevice.current.systemVersion)  karaoke self-test")
        result.add("container: \(KaraokeModelStore.containerURL.path)")

        // 试听目录顺手建出来：这条路径要写进结果里给人照着拷文件，
        // 那就不能让人先自己回来看它存不存在。
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        result.add("mix folder: \(workingDirectory.path)")

        for kind in KaraokeModelStore.Kind.allCases {
            result.add(modelTitle(kind))
        }
        result.add("")

        // 1. STFT 往返：不需要模型，先把 DSP 那层钉死。
        appendSTFTReport(to: &result)
        result.add("")

        // 2. 试听文件的准备情况。
        let mix = mixURL
        if let mix = mix {
            result.add("mix: \(mix.lastPathComponent)")
        } else {
            result.add("mix: none — copy any wav / m4a / mp3 into the folder above, or import one here")
        }
        result.add("")

        // 3. 模型：加载、预热、计时、试听文件分离。
        if #available(iOS 18.0, *) {
            appendModelReport(to: &result, mix: mix)
        } else {
            result.add("model: needs iOS 18 (this is \(UIDevice.current.systemVersion))")
        }

        log(result.lines.joined(separator: " | "))
        return result
    }

    /// 分析 → 合成 → 与原信号比。误差应该落在 1e-4 以下（float32 的累积误差），
    /// 一旦窗、hop、填充、共轭对称哪一处写错，这个数字会立刻变成 1 量级。
    private static func appendSTFTReport(to result: inout Report) {
        guard let stft = KaraokeSTFT() else {
            result.add("stft: setup failed")
            return
        }
        let count = KaraokeFormat.windowFrames
        let left = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let outLeft = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let outRight = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let spectrum = UnsafeMutablePointer<Float>.allocate(capacity: KaraokeFormat.spectrumFloats)
        defer {
            left.deallocate()
            right.deallocate()
            outLeft.deallocate()
            outRight.deallocate()
            spectrum.deallocate()
        }

        // 两个不同频率的正弦 + 一点噪声，避免用纯音掩盖对称性问题。
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for i in 0..<count {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = Float(Int64(bitPattern: seed >> 40) % 1000) / 1000 * 0.02
            let t = Float(i) / Float(KaraokeFormat.sampleRate)
            left[i] = 0.5 * sin(2 * Float.pi * 440 * t) + noise
            right[i] = 0.5 * sin(2 * Float.pi * 660 * t) - noise
        }

        let started = CFAbsoluteTimeGetCurrent()
        stft.analyze(left: left, right: right, into: spectrum)
        stft.synthesize(spectrum, left: outLeft, right: outRight)
        let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000

        var worst: Float = 0
        for i in 0..<count {
            worst = max(worst, abs(outLeft[i] - left[i]))
            worst = max(worst, abs(outRight[i] - right[i]))
        }
        result.add(String(format: "stft round-trip: max error %.3e over %ld frames, %.1f ms", worst, count, elapsed))
    }

    /// 一窗 2 秒的预算：实时方案要提前拉缓冲，每 1.5 秒就必须交出一个 2 秒窗，
    /// 所以稳态耗时得明显低于这个 hop，留出余量给交叉淡化与调度抖动。
    private static let hopMS = 1500.0

    /// 单个组合的止损线：第一窗计时一旦超过它就不再测第二窗。
    /// 没有这道闸，一个跑在 CPU 上的慢组合会把整个自检拖到十几分钟。
    private static let abortMS = 6000.0

    /// 扫「模型 × 计算单元」两种组合的稳态耗时，取最快的那个去跑试听文件。
    ///
    /// 为什么必须扫，而不是信 `computeUnits`：它只是倾向，不是承诺。模型里有神经引擎
    /// 不吃的算子时，Core ML 会悄悄把整张图留在 CPU 上 —— 加载照样成功、形状照样全对，
    /// 只有耗时能暴露这件事。所以同一个模型换几种计算单元各测一遍，是唯一可靠的判据。
    ///
    /// 计时口径：**第一次预测含着 Core ML 的一次性编译**，在神经引擎上是几十秒量级，
    /// 拿它跟别的组合比会把真正跑得快的那个排到最后。所以固定「编译一窗 + 两窗计时」，
    /// 只用后面的稳态值做比较。
    @available(iOS 18.0, *)
    private static func appendModelReport(to result: inout Report, mix: URL?) {
        // 神经引擎专用的那个排前面：它才是为这颗芯片编的，先测最快能拿到答案。
        let order: [KaraokeModelStore.Kind] = [.ane, .light]
        let installed = order.filter { KaraokeModelStore.isInstalled($0) }
        guard !installed.isEmpty else {
            result.add("model: nothing installed — download one first")
            return
        }

        let count = KaraokeFormat.windowFrames
        let left = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let outLeft = UnsafeMutablePointer<Float>.allocate(capacity: count)
        let outRight = UnsafeMutablePointer<Float>.allocate(capacity: count)
        defer {
            left.deallocate()
            right.deallocate()
            outLeft.deallocate()
            outRight.deallocate()
        }

        // 一窗「像歌」的信号：三个和弦音 + 一个 440 Hz 的类人声。
        for i in 0..<count {
            let t = Float(i) / Float(KaraokeFormat.sampleRate)
            let voice = 0.25 * sin(2 * Float.pi * 440 * t) * (0.6 + 0.4 * sin(2 * Float.pi * 0.7 * t))
            let chord = 0.15 * (sin(2 * Float.pi * 110 * t)
                + sin(2 * Float.pi * 165 * t)
                + sin(2 * Float.pi * 220 * t))
            left[i] = voice + chord
            right[i] = voice * 0.9 + chord
        }

        let windowSeconds = Double(count) / Double(KaraokeFormat.sampleRate)
        let ram = Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000_000
        result.add(String(format: "model: %.1f GB RAM, %ld installed, hop budget %.0f ms",
                          ram, installed.count, hopMS))

        var bestKind: KaraokeModelStore.Kind?
        var bestUnits = MLComputeUnits.cpuAndNeuralEngine
        var bestMS = Double.infinity

        for kind in installed {
            for units in [MLComputeUnits.cpuAndNeuralEngine, .all] {
                let label = "\(kind.rawValue) \(title(of: units))"
                let model: KaraokeVocalModel
                let loadStarted = CFAbsoluteTimeGetCurrent()
                do {
                    model = try KaraokeVocalModel(url: KaraokeModelStore.modelURL(for: kind),
                                                  computeUnits: units)
                } catch {
                    result.add("\(label): load failed — \(error.localizedDescription)")
                    continue
                }
                result.add("\(label): loaded in \(Int((CFAbsoluteTimeGetCurrent() - loadStarted) * 1000)) ms")
                result.add("  tensors \(model.declaredShapes)")

                let compileStarted = CFAbsoluteTimeGetCurrent()
                do {
                    try model.separate(left: left, right: right,
                                       vocalsLeft: outLeft, vocalsRight: outRight)
                } catch {
                    result.add("  first window failed — \(error.localizedDescription)")
                    continue
                }
                let compileMS = (CFAbsoluteTimeGetCurrent() - compileStarted) * 1000
                result.add(String(format: "  first window %.0f ms (one-time compile included)", compileMS))

                var total = 0.0
                var windows = 0
                var peak: Float = 0
                while windows < 2 {
                    let started = CFAbsoluteTimeGetCurrent()
                    do {
                        try model.separate(left: left, right: right,
                                           vocalsLeft: outLeft, vocalsRight: outRight)
                    } catch {
                        result.add("  separate failed — \(error.localizedDescription)")
                        break
                    }
                    let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
                    total += ms
                    windows += 1
                    for i in 0..<count {
                        peak = max(peak, abs(outLeft[i]))
                    }
                    if ms > abortMS { break }
                }
                guard windows > 0 else { continue }

                let average = total / Double(windows)
                result.add(String(format: "  steady %.0f ms per window over %ld window(s), vocals peak %.3f",
                                  average, windows, Double(peak)))
                result.add(String(format: "  %.2fx realtime", windowSeconds / (average / 1000)))
                if average < bestMS {
                    bestMS = average
                    bestKind = kind
                    bestUnits = units
                }
            }
        }

        guard let kind = bestKind else {
            result.add("model: every combination failed")
            return
        }
        result.add(String(format: "best: %@ %@ at %.0f ms per window",
                          kind.rawValue, title(of: bestUnits), bestMS))

        guard bestMS <= hopMS else {
            result.add("verdict: over the \(Int(hopMS)) ms hop — the look-ahead design cannot keep up on this device")
            return
        }
        result.add("verdict: inside the hop — the look-ahead design is viable with this combination")

        guard let mix = mix else { return }
        do {
            // 重新加载胜出的那个组合：扫一遍时前后换过好几个模型，留着不如重来。
            let model = try KaraokeVocalModel(url: KaraokeModelStore.modelURL(for: kind),
                                              computeUnits: bestUnits)
            result.add("file: separating with \(kind.rawValue) \(title(of: bestUnits))")
            try model.warmUp()
            result.lines.append(contentsOf: try separateMixFile(url: mix, model: model))
        } catch {
            result.add("file: failed — \(error.localizedDescription)")
        }
    }

    @available(iOS 18.0, *)
    private static func title(of units: MLComputeUnits) -> String {
        switch units {
        case .cpuAndNeuralEngine: return "cpu+neuralEngine"
        case .all: return "all"
        case .cpuAndGPU: return "cpu+gpu"
        case .cpuOnly: return "cpuOnly"
        @unknown default: return "unknown"
        }
    }

    // MARK: - 整曲分离

    /// 读成 44.1 kHz 立体声 float32，只取前 `fileSeconds` 秒。
    ///
    /// 源格式不对时在这里转，而不是让调用方去要求用户「先转成 wav」：手机上传来的多是
    /// m4a，桌面音源常见 48 kHz，单声道的现场录音也不少 —— 这些模型都吃不了，
    /// 但全都是 AVAudioConverter 一行能解决的事，没有理由变成用户的负担。
    @available(iOS 18.0, *)
    private static func readStereo44k(_ url: URL) throws -> (left: [Float], right: [Float], note: String) {
        let input = try AVAudioFile(forReading: url)
        let source = input.processingFormat
        let targetRate = Double(KaraokeFormat.sampleRate)
        let capSeconds = Double(fileSeconds)
        let note = "\(url.lastPathComponent) \(Int(source.sampleRate)) Hz \(source.channelCount) ch"

        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                        sampleRate: targetRate,
                                        channels: 2,
                                        interleaved: false) else {
            throw KaraokeVocalModel.ModelError.stftUnavailable
        }

        // 源已经是目标格式：直接读，不引入任何重采样。
        if source.sampleRate == targetRate && source.channelCount == 2 {
            let cap = AVAudioFramePosition(targetRate * capSeconds)
            let frames = AVAudioFrameCount(min(input.length, cap))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
                  let channels = buffer.floatChannelData else {
                throw KaraokeVocalModel.ModelError.stftUnavailable
            }
            try input.read(into: buffer, frameCount: frames)
            let count = Int(buffer.frameLength)
            var left = [Float](repeating: 0, count: count)
            var right = [Float](repeating: 0, count: count)
            for i in 0..<count {
                left[i] = channels[0][i]
                right[i] = channels[1][i]
            }
            return (left, right, note)
        }

        guard let converter = AVAudioConverter(from: source, to: target) else {
            throw KaraokeVocalModel.ModelError.badAudioFormat("cannot convert \(note)")
        }
        let sourceCap = AVAudioFramePosition(source.sampleRate * capSeconds)
        let sourceFrames = AVAudioFrameCount(min(input.length, sourceCap))
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: sourceFrames) else {
            throw KaraokeVocalModel.ModelError.stftUnavailable
        }
        try input.read(into: sourceBuffer, frameCount: sourceFrames)

        let capacity = AVAudioFrameCount(Double(sourceBuffer.frameLength) * targetRate / source.sampleRate) + 4096
        guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw KaraokeVocalModel.ModelError.stftUnavailable
        }
        // 一次性把整段喂进去：回调第二次被叫就报 endOfStream，转换器自己收尾。
        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return sourceBuffer
        }
        guard status != .error, let channels = converted.floatChannelData else {
            throw KaraokeVocalModel.ModelError.badAudioFormat(
                conversionError?.localizedDescription ?? "conversion of \(note) failed")
        }

        let cap = Int(targetRate * capSeconds)
        let count = min(Int(converted.frameLength), cap)
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        for i in 0..<count {
            left[i] = channels[0][i]
            right[i] = channels[1][i]
        }
        return (left, right, note + " → 44100 Hz stereo")
    }

    /// 把试听文件的头一段分离，写 `vocals.wav` 与 `backing.wav`。
    ///
    /// 只取前 `fileSeconds` 秒：判断音质与分离度足够，而整曲会按 O(整曲长度) 摊开十来个
    /// Float 数组，几千万帧就上到几百 MB，探针不该把 App 拖进内存告警。
    ///
    /// 伴奏不是模型算出来的，而是「原混音减人声」：这样两者相加恒等于原信号，
    /// 不会有模型之间的相位残差，听起来也不会出现只消失了一半的乐器。
    @available(iOS 18.0, *)
    private static func separateMixFile(url: URL, model: KaraokeVocalModel) throws -> [String] {
        var lines: [String] = []
        let (mixLeft, mixRight, note) = try readStereo44k(url)
        let count = mixLeft.count
        guard count >= KaraokeFormat.windowFrames else {
            throw KaraokeVocalModel.ModelError.badAudioFormat(
                "\(note) — needs at least \(KaraokeFormat.windowFrames / KaraokeFormat.sampleRate) s of audio")
        }
        lines.append("file: \(note)")
        lines.append(String(format: "file: %ld frames, %.2f s",
                            count, Double(count) / Double(KaraokeFormat.sampleRate)))

        var accLeft = [Float](repeating: 0, count: count)
        var accRight = [Float](repeating: 0, count: count)
        var accWeight = [Float](repeating: 0, count: count)

        let window = KaraokeFormat.windowFrames
        let fade = window - fileHop
        let windowLeft = UnsafeMutablePointer<Float>.allocate(capacity: window)
        let windowRight = UnsafeMutablePointer<Float>.allocate(capacity: window)
        let outLeft = UnsafeMutablePointer<Float>.allocate(capacity: window)
        let outRight = UnsafeMutablePointer<Float>.allocate(capacity: window)
        defer {
            windowLeft.deallocate()
            windowRight.deallocate()
            outLeft.deallocate()
            outRight.deallocate()
        }

        let started = CFAbsoluteTimeGetCurrent()
        var processed = 0
        var start = 0
        while start < count {
            let available = min(window, count - start)
            for i in 0..<available {
                windowLeft[i] = mixLeft[start + i]
                windowRight[i] = mixRight[start + i]
            }
            for i in available..<window {
                windowLeft[i] = 0
                windowRight[i] = 0
            }
            try model.separate(left: windowLeft, right: windowRight,
                               vocalsLeft: outLeft, vocalsRight: outRight)
            for i in 0..<available {
                var gain: Float = 1
                if start > 0 && i < fade {
                    gain = Float(i) / Float(fade)
                } else if start + window < count && i >= window - fade {
                    gain = Float(window - i) / Float(fade)
                }
                accLeft[start + i] += outLeft[i] * gain
                accRight[start + i] += outRight[i] * gain
                accWeight[start + i] += gain
            }
            processed += 1
            start += fileHop
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - started

        var vocalsLeft = [Float](repeating: 0, count: count)
        var vocalsRight = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let divisor = accWeight[i] > 1e-6 ? accWeight[i] : 1
            vocalsLeft[i] = accLeft[i] / divisor
            vocalsRight[i] = accRight[i] / divisor
        }

        try writeStereo(vocalsLeft, vocalsRight, to: vocalsURL)
        var backingLeft = [Float](repeating: 0, count: count)
        var backingRight = [Float](repeating: 0, count: count)
        for i in 0..<count {
            backingLeft[i] = mixLeft[i] - vocalsLeft[i]
            backingRight[i] = mixRight[i] - vocalsRight[i]
        }
        try writeStereo(backingLeft, backingRight, to: backingURL)

        let audioSeconds = Double(count) / Double(KaraokeFormat.sampleRate)
        lines.append(String(format: "file: %ld windows in %.1f s, %.0f ms per window, %.2fx realtime",
                            processed, elapsed, elapsed / Double(processed) * 1000,
                            audioSeconds / max(elapsed, 0.001)))
        lines.append("wrote \(vocalsURL.lastPathComponent) and \(backingURL.lastPathComponent)")
        return lines
    }

    /// 写 16 位整数 WAV 试听文件，处理格式仍是 float32 非交织。
    ///
    /// 文件格式必须显式写成交织的整数 PCM：直接把 `format.settings`（float32、非交织）
    /// 交给 `AVAudioFile` 是拿非交织参数去描述一个 WAV，能不能落盘取决于文件类型支持，
    /// 而 16 位整数 WAV 哪儿都能播 —— 探针的产物要是打不开，整个试听就没意义了。
    @available(iOS 18.0, *)
    private static func writeStereo(_ left: [Float], _ right: [Float], to url: URL) throws {
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        let sampleRate = Double(KaraokeFormat.sampleRate)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                        sampleRate: sampleRate,
                                        channels: 2,
                                        interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(left.count)),
              let channels = buffer.floatChannelData else {
            throw KaraokeVocalModel.ModelError.stftUnavailable
        }
        buffer.frameLength = AVAudioFrameCount(left.count)
        for i in 0..<left.count {
            channels[0][i] = left[i]
            channels[1][i] = right[i]
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: url,
                                   settings: settings,
                                   commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        try file.write(from: buffer)
    }

    // MARK: - 日志

    /// 探针的输出只在「更详细的日志记录」打开时进调试日志；界面上永远能看到完整结果。
    private static func log(_ message: String) {
        guard UserDefaults.detailedLogging else { return }
        writeDebugLog("\(logTag) \(message)")
    }
}
