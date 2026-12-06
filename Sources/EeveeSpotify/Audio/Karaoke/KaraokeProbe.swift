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
///
/// 每一段都通过 `progress` 把「现在在干什么 + 粗进度」报给界面：一轮完整自检要几分钟，
/// 没有中间输出的话界面就是死的，用户只能猜它是不是卡住了。
enum KaraokeProbe {

    static let logTag = "[Karaoke]"

    /// 系统版本。`UIDevice.current` 在新 SDK 里是 main-actor 隔离的，而自检跑在后台，
    /// 统一在主 actor 上读一次，非隔离上下文里就不必碰它。
    private static func systemVersion() async -> String {
        await MainActor.run { UIDevice.current.systemVersion }
    }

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
    ///
    /// 必须与 `importMix` 的放行范围一致：导入时收下 `flac`、挑文件时却不认，
    /// 结果是「导入成功」之后自检照样报 `mix: none`，看起来就像导入根本没生效。
    private static let audioExtensions: Set<String> = [
        "wav", "m4a", "mp3", "aac", "caf", "aiff", "aif", "mp4",
        "flac", "alac", "ogg", "opus", "wma", "amr", "m4b",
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

    // MARK: - 进度

    /// 整轮自检各段在 0…1 上的位置。权重按耗时的大头分配 —— 模型加载与第一窗
    /// （含着 Core ML 的一次性编译）独占一大半，整曲分离占最后一段。
    private enum ProgressSpan {
        static let stft = (start: 0.02, length: 0.05)
        /// 「模型 × 计算单元」扫描。每个组合平分这一段。
        static let combos = (start: 0.07, length: 0.50)
        static let file = (start: 0.57, length: 0.43)
    }

    // MARK: - 入口

    /// 完整自检。重活在 detach 出去的任务里跑，不占主线程。
    ///
    /// - Parameters:
    ///   - progress: 每推进一步回调一次。第一个参数是 0…1 的整体进度，`nil` 表示这一段
    ///     测不出比例；第二个参数是这一行要显示的说明。回调在后台队列上，界面自己切主线程。
    ///   - isCancelled: 每轮循环都会问一次。返回 true 时尽快收尾并返回已经跑出来的那些行。
    static func run(
        progress: @escaping (Double?, String) -> Void = { _, _ in },
        isCancelled: @escaping () -> Bool = { false }
    ) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            await perform(progress: progress, isCancelled: isCancelled).lines
        }.value
    }

    /// 下载某个模型并返回进度与结果。下载本身就是异步的，不另开线程。
    ///
    /// 进度行装在一个引用盒子里：进度回调是 escaping 的，捕获取值变量会让编译器
    /// 按「跨执行器改同一份状态」来判。
    static func download(
        _ kind: KaraokeModelStore.Kind,
        progress: @escaping (Double, String) -> Void = { _, _ in }
    ) async -> [String] {
        final class Lines {
            var value: [String] = []
        }
        let lines = Lines()
        lines.value = ["downloading \(kind.rawValue) (\(KaraokeModelStore.installedBytes(kind) / 1_000_000) MB)"]
        do {
            try await KaraokeModelStore.download(kind) { fraction, file in
                let percent = Int((fraction * 100).rounded())
                let line = "  \(percent)%  \(file)"
                // 只留最后一行进度：字节级回调每秒能来几十次，全留着会把列表撑爆。
                if lines.value.count > 1 {
                    lines.value[lines.value.count - 1] = line
                } else {
                    lines.value.append(line)
                }
                progress(fraction, file)
            }
            lines.value.append("installed at \(KaraokeModelStore.modelURL(for: kind).path)")
            log("model \(kind.rawValue) downloaded")
        } catch is CancellationError {
            lines.value.append("cancelled")
        } catch KaraokeDownloader.DownloadError.cancelled {
            lines.value.append("cancelled")
        } catch {
            lines.value.append("failed: \(error.localizedDescription)")
            log("model \(kind.rawValue) download failed: \(error.localizedDescription)")
        }
        return lines.value
    }

    /// 取消正在跑的下载。
    static func cancelDownload() {
        KaraokeDownloader.shared.cancel()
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
        KaraokeDownloader.shared.reset(kind)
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
    ///
    /// 走 `NSFileCoordinator` 而不是直接 `copyItem`：从「文件」App 选进来的可能是 iCloud 上
    /// 还没下载的文件，直接拷会抛错或拷到 0 字节的占位。协调器会先把云端那份拉下来。
    static func importMix(from url: URL) -> String {
        let extensionName = url.pathExtension.lowercased()
        guard !extensionName.isEmpty else {
            return "import failed: the file has no extension, so its format cannot be told"
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        // 云端文件先落地，否则拷贝只会拿到一个空占位。
        if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }

        let fileManager = FileManager.default
        let destination = workingDirectory.appendingPathComponent("mix." + extensionName)
        var coordinationError: NSError?
        var copyError: Error?
        var copiedBytes = 0

        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            do {
                try fileManager.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
                let existing = (try? fileManager.contentsOfDirectory(atPath: workingDirectory.path)) ?? []
                for name in existing where name.hasPrefix("mix.") {
                    try? fileManager.removeItem(at: workingDirectory.appendingPathComponent(name))
                }
                try fileManager.copyItem(at: readable, to: destination)
                let attributes = try? fileManager.attributesOfItem(atPath: destination.path)
                copiedBytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            } catch {
                copyError = error
            }
        }

        if let coordinationError = coordinationError {
            return "import failed: \(coordinationError.localizedDescription)"
        }
        if let copyError = copyError {
            return "import failed: \(copyError.localizedDescription)"
        }
        guard copiedBytes > 0 else {
            // 0 字节几乎都是「云端还没下完」或「源文件是占位」，报出来比静默成功强。
            try? fileManager.removeItem(at: destination)
            return "import failed: the file copied as 0 bytes (still in iCloud?)"
        }
        log("imported \(destination.lastPathComponent)")
        return "imported \(destination.lastPathComponent) (\(copiedBytes / 1024) KB)"
    }

    // MARK: - 自检主体

    private struct Report {
        var lines: [String] = []
        mutating func add(_ line: String) { lines.append(line) }
    }

    private static func perform(
        progress: @escaping (Double?, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) async -> Report {
        var result = Report()
        progress(0, "starting")

        let version = await systemVersion()
        result.add("iOS \(version)  karaoke self-test")
        result.add("container: \(KaraokeModelStore.containerURL.path)")

        // 试听目录顺手建出来：这条路径要写进结果里给人照着拷文件，
        // 那就不能让人先自己回来看它存不存在。
        try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        result.add("mix folder: \(workingDirectory.path)")

        for kind in KaraokeModelStore.Kind.allCases {
            result.add(modelTitle(kind))
        }
        result.add("")

        // 热状态写进结果：跑不快、机身发烫时，这一行就是判据。
        result.add(thermalLine())
        result.add("")

        // 1. STFT 往返：不需要模型，先把 DSP 那层钉死。
        progress(ProgressSpan.stft.start, "stft round-trip")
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
            await appendModelReport(
                to: &result,
                mix: mix,
                progress: progress,
                isCancelled: isCancelled
            )
        } else {
            let version = await systemVersion()
            result.add("model: needs iOS 18 (this is \(version))")
        }

        progress(1, "done")
        log(result.lines.joined(separator: " | "))
        return result
    }

    /// 热状态 / 低电量。`serious` 以上直接劝退：这时候再满载推理只会让机器更烫、
    /// 结果也没有参考价值（降频之后的耗时不能代表稳态）。
    private static func thermalLine() -> String {
        let info = ProcessInfo.processInfo
        let thermal: String
        switch info.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let lowPower = info.isLowPowerModeEnabled ? ", low power on" : ""
        return "device: thermal \(thermal)\(lowPower)"
    }

    private static var isTooHot: Bool {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: return true
        default: return false
        }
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

    /// 单个组合的止损线：**第一窗（含一次性编译）**一旦超过它就不再测后面的稳态窗。
    ///
    /// 闸门卡在第一窗而不是稳态窗，是因为慢的组合慢在编译与首次调度上：
    /// 神经引擎没吃下整张图时，第一窗要几十秒，只对稳态计时会让整个自检拖到十几分钟。
    ///
    /// 20 秒这个值对 30 MB 的模型已经够宽松（真机上首窗通常 2–10 秒）。调得太高会让
    /// "这一档明显不行"的组合白烧二十秒的 CPU，机身也跟着烫。
    private static let abortMS = 20000.0

    /// 单次 `separate` 的硬上限。
    ///
    /// `model.separate` 是**同步阻塞**的：它在跑的时候 `isCancelled()` 根本没机会被检查，
    /// 所以"点了取消没反应"和"卡在某个百分比"是同一个原因 —— 主循环被一次推理按住。
    ///
    /// 这里把每一次推理丢到后台并等一个上限；超时就放弃这一档。**没有真正打断推理**
    /// （Core ML 没有取消入口），但能让界面与自检继续往下走，而不是永远停在那一步。
    private static let inferenceTimeout: UInt64 = 45 * 1_000_000_000

    /// 第一窗的上限，比稳态宽松得多。
    ///
    /// 第一窗含着 Core ML 的一次性编译：它要为这一档计算单元把整张图特化并编译，
    /// 在 A13 这种机器上可以远超稳态推理一个数量级。用同一个 45 秒卡它，结果是
    /// 「这一档被判定超时」——而它其实只是还没编译完。
    ///
    /// 3 分钟的依据：编译是纯 CPU/GPU 工作，不看音频长度；给到 3 分钟之后仍然
    /// 没回来的组合，基本可以确定是这一档跑不动，而不是还在编译。
    private static let firstWindowTimeout: UInt64 = 180 * 1_000_000_000

    /// 扫「模型 × 计算单元」组合的稳态耗时，取最快的那个去跑试听文件。
    ///
    /// 为什么必须扫，而不是信 `computeUnits`：它只是倾向，不是承诺。模型里有神经引擎
    /// 不吃的算子时，Core ML 会悄悄把整张图留在 CPU 上 —— 加载照样成功、形状照样全对，
    /// 只有耗时能暴露这件事。所以同一个模型换几种计算单元各测一遍，是唯一可靠的判据。
    ///
    /// 计时口径：**第一次预测含着 Core ML 的一次性编译**，在神经引擎上是几十秒量级，
    /// 拿它跟别的组合比会把真正跑得快的那个排到最后。所以固定「编译一窗 + 两窗计时」，
    /// 只用后面的稳态值做比较。
    @available(iOS 18.0, *)
    private static func appendModelReport(
        to result: inout Report,
        mix: URL?,
        progress: @escaping (Double?, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) async {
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
        // ⚠️ **故意不释放**。推理被超时放弃时，后台那次调用还在用这几个指针；
        // 在这里 `deallocate` 就是 use-after-free（表现为随机的崩溃或垃圾数据）。
        // 自检是低频操作，这一份 4 × 88200 × 4 B ≈ 1.4 MB 只泄漏一次，换的是不会崩。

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
        result.add("  memory now: \(memoryFootprintLine())")

        // 计算单元的顺序按**物理内存**排，而不是固定把 `.all` 放前面。
        //
        // `.all` 同时开 GPU 与神经引擎，首次预测要编译并特化整个模型 —— 那一步的
        // 峰值内存远超模型本身的体积。4 GB 的机器上这一步会把进程顶到 jetsam
        // 线以上，被系统直接杀掉，而且**不留 .ips**（不是崩溃，是内存回收）。
        // 所以内存小的机器先测不含 GPU 的那档：它慢，但活着。
        let unitList: [MLComputeUnits] = orderedComputeUnits(ramGB: ram)
        if isTooHot {
            result.add("model: thermal \(thermalName()) — timings will be pessimistic, and this run heats the device further")
        }

        var bestKind: KaraokeModelStore.Kind?
        var bestUnits = MLComputeUnits.cpuAndNeuralEngine
        var bestMS = Double.infinity

        let combos = installed.count * unitList.count
        var comboIndex = 0
        let comboWidth = ProgressSpan.combos.length / Double(max(combos, 1))

        for kind in installed {
            for units in unitList {
                if isCancelled() {
                    result.add("model: cancelled after \(comboIndex) of \(combos) combination(s)")
                    return
                }
                let label = "\(kind.rawValue) \(title(of: units))"
                let comboStart = ProgressSpan.combos.start + comboWidth * Double(comboIndex)
                progress(comboStart, "\(label): loading")

                let model: KaraokeVocalModel
                let loadStarted = CFAbsoluteTimeGetCurrent()
                do {
                    model = try KaraokeVocalModel(url: KaraokeModelStore.modelURL(for: kind),
                                                  computeUnits: units)
                } catch {
                    result.add("\(label): load failed — \(error.localizedDescription)")
                    comboIndex += 1
                    continue
                }
                let loadMS = (CFAbsoluteTimeGetCurrent() - loadStarted) * 1000
                result.add("\(label): loaded in \(Int(loadMS)) ms")
                result.add("  tensors \(model.declaredShapes)")
                result.add("  memory after load: \(memoryFootprintLine())")

                progress(comboStart + comboWidth * 0.35, "\(label): first window")
                let compileStarted = CFAbsoluteTimeGetCurrent()
                let firstError = await separateWithTimeout(
                    model: model,
                    left: left,
                    right: right,
                    vocalsLeft: outLeft,
                    vocalsRight: outRight,
                    // 第一窗含着一次性编译，用宽松的上限。
                    timeout: firstWindowTimeout
                )
                result.add("  memory after first window: \(memoryFootprintLine())")
                if let firstError = firstError {
                    result.add("  first window failed — \(firstError.localizedDescription)")
                    // 超时意味着那次推理还在后台跑，而它写的是这一组共享的
                    // 输出缓冲区。继续用同一组缓冲区测下一个组合，两边会互相
                    // 覆盖 —— 结果没有意义，而且写入是并发的。
                    // 所以超时之后直接收尾，不再测剩下的组合。
                    if isInferenceTimeout(firstError) {
                        result.add("  stopping here — the abandoned prediction still owns these buffers")
                        return
                    }
                    comboIndex += 1
                    continue
                }
                let compileMS = (CFAbsoluteTimeGetCurrent() - compileStarted) * 1000
                result.add(String(format: "  first window %.0f ms (one-time compile included)", compileMS))

                // 这里**不**用首窗时间去判断"这档太慢"：首窗含着 Core ML 的
                // 一次性编译，那个时间与稳态推理不是一个量级。拿它当门槛会把
                // 唯一可能达标的组合提前淘汰掉。要不要继续，看下面的稳态窗口。

                progress(comboStart + comboWidth * 0.6, "\(label): steady windows")
                var total = 0.0
                var windows = 0
                var peak: Float = 0
                var abandoned = false
                while windows < 2 {
                    if isCancelled() { break }
                    let started = CFAbsoluteTimeGetCurrent()
                    let error = await separateWithTimeout(
                        model: model,
                        left: left,
                        right: right,
                        vocalsLeft: outLeft,
                        vocalsRight: outRight
                    )
                    if let error = error {
                        result.add("  separate failed — \(error.localizedDescription)")
                        // 同上：超时的那次还在写这些缓冲区，后面不能再测了。
                        if isInferenceTimeout(error) { abandoned = true }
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
                comboIndex += 1
                if abandoned {
                    result.add("  stopping here — the abandoned prediction still owns these buffers")
                    return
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
        if isCancelled() { return }
        do {
            // 重新加载胜出的那个组合：扫一遍时前后换过好几个模型，留着不如重来。
            progress(ProgressSpan.file.start, "file: reloading \(kind.rawValue)")
            let model = try KaraokeVocalModel(url: KaraokeModelStore.modelURL(for: kind),
                                              computeUnits: bestUnits)
            result.add("file: separating with \(kind.rawValue) \(title(of: bestUnits))")
            try model.warmUp()
            result.lines.append(contentsOf: try await separateMixFile(
                url: mix,
                model: model,
                progress: progress,
                isCancelled: isCancelled
            ))
        } catch {
            result.add("file: failed — \(error.localizedDescription)")
        }
    }

    /// 当前进程占用的物理内存，单位 MB。
    ///
    /// 自检崩在「第一次预测」上、且不留 `.ips`，最常见的解释是被 jetsam 回收：
    /// 那不是崩溃，系统不会生成崩溃报告。把每一步前后的占用打出来，才能把
    /// 「模型太慢」和「内存不够」分开 —— 这两者的下一步完全不同。
    static func memoryFootprintLine() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "unknown" }
        let used = Double(info.phys_footprint) / 1_000_000
        let available = Double(ProcessInfo.processInfo.physicalMemory) / 1_000_000
        return String(format: "%.0f MB of %.0f MB", used, available)
    }

    /// 计算单元的尝试顺序，按物理内存排。
    ///
    /// 4 GB 及以下的机器把不含 GPU 的那档排前面：`.all` 首次预测的编译峰值
    /// 会把进程顶过 jetsam 线，而被系统回收时**没有任何报告可看**。慢一档至少
    /// 能跑完，拿到数字。
    ///
    /// 6 GB 及以上先试 `.all` —— 那是唯一可能达标的档，先测它能把「能不能用」
    /// 这个问题尽早回答掉。
    @available(iOS 18.0, *)
    static func orderedComputeUnits(ramGB: Double) -> [MLComputeUnits] {
        // 小内存机器上**不测** `.all`：GPU + 神经引擎的首帧特化会把进程顶过 jetsam 线，
        // 系统直接杀掉且不留 .ips —— 自检跑到那一档就"闪退"，而日志里什么都没有。
        ramGB >= 5.5 ? [.all, .cpuAndNeuralEngine] : [.cpuAndNeuralEngine]
    }

    private static func thermalName() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// 跑一次推理，但最多等 `inferenceTimeout`。返回 `nil` 表示成功。
    ///
    /// 为什么要包一层：`model.separate` 是同步阻塞的，它在跑的时候调用方（也就是
    /// 自检主循环）完全动不了 —— 取消标志没人查、进度条不动、界面像死机。
    /// Core ML 没有取消入口，所以这里只能"放弃等待"，让主循环继续往下走。
    /// 输掉的那次推理会自己在后台跑完，结果丢弃。
    ///
    /// 为什么用 `Task.detached` + 信号量而不是 `withTaskGroup`：`KaraokeVocalModel`
    /// 和那几个 `UnsafePointer` 都不是 `Sendable`，而 `withTaskGroup` 的闭包是
    /// `@Sendable` —— 那样写要么编不过，要么得加一堆 `@unchecked` 把真实风险藏起来。
    /// 这里干脆用 GCD 起一条线程、主流程在信号量上等：等待是**有上限**的，
    /// 所以不会像裸 `separate` 那样把界面按住几十秒。
    /// 超时之后仍在跑推理的模型，在这里挂着不放。
    ///
    /// 为什么必须有这个集合：Core ML 没有取消入口，`separate` 一旦开始就只能等它
    /// 自己结束。而 `KaraokeVocalModel` 持有一个 `UnsafeMutablePointer<Float>`，
    /// 它的 `deinit` 会 `deallocate()` —— 如果超时后让模型被 ARC 释放，后台那次
    /// 推理就继续往一块已经还给分配器的内存里写。这条路径的崩溃不产生 `.ips`：
    /// 损坏发生在 Core ML 与 GPU 驱动内部，进程常常被直接带走。
    ///
    /// 代价是一次超时泄漏一个模型（几十到两百 MB）。自检是低频操作，而崩一次
    /// 就再也拿不到任何结果 —— 泄漏明显更划算。真正跑完之后可以把它们放掉，
    /// 但这里不做：判断"那次推理真的结束了"需要 Core ML 给出信号，而它不给。
    @available(iOS 18.0, *)
    private static let abandonedModels = AbandonedModels()

    @available(iOS 18.0, *)
    private final class AbandonedModels: @unchecked Sendable {
        private let lock = NSLock()
        private var models: [KaraokeVocalModel] = []

        func adopt(_ model: KaraokeVocalModel) {
            lock.lock()
            models.append(model)
            lock.unlock()
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return models.count
        }
    }

    /// 跑一次推理，超过 `inferenceTimeout` 就放弃等待。
    ///
    /// ⚠️ 超时**不等于**推理停止。Core ML 没有取消入口，那条线程会一直跑到算完。
    /// 所以超时时必须把模型交给 `abandonedModels` 挂住 —— 否则模型被释放、
    /// 它内部的缓冲区被回收，而推理还在往里写。
    @available(iOS 18.0, *)
    private static func separateWithTimeout(
        model: KaraokeVocalModel,
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        vocalsLeft: UnsafeMutablePointer<Float>,
        vocalsRight: UnsafeMutablePointer<Float>,
        timeout: UInt64 = inferenceTimeout
    ) async -> Error? {
        let semaphore = DispatchSemaphore(value: 0)
        // 结果盒子：写的一方在后台线程，读的一方在等待返回之后，信号量保证先后。
        final class Box: @unchecked Sendable {
            var error: Error?
            var finished = false
        }
        let box = Box()

        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                box.finished = true
                semaphore.signal()
            }
            do {
                try model.separate(
                    left: left,
                    right: right,
                    vocalsLeft: vocalsLeft,
                    vocalsRight: vocalsRight
                )
            } catch {
                box.error = error
            }
        }

        // 在后台队列上等，别占住协作线程池。
        let waited: DispatchTimeoutResult = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: semaphore.wait(timeout: .now() + .nanoseconds(Int(timeout))))
            }
        }

        if waited == .timedOut {
            // 推理还在后台跑，模型不能交给 ARC 释放：它的 deinit 会回收
            // 那块仍在被写入的缓冲区。挂进集合里等它自然结束。
            abandonedModels.adopt(model)
            return KaraokeVocalModel.ModelError.inferenceTimedOut
        }
        return box.error
    }

    /// 这次失败是不是「我们不等了」而不是「推理真的出错」。
    ///
    /// 两者要分开：真出错说明这个组合不可用，换下一个组合是对的；超时则意味着
    /// 后台还有一次推理在跑、并且正持有共享的输出缓冲区，这时候换组合只会让
    /// 两次写入互相覆盖。
    @available(iOS 18.0, *)
    private static func isInferenceTimeout(_ error: Error) -> Bool {
        guard let modelError = error as? KaraokeVocalModel.ModelError else { return false }
        if case .inferenceTimedOut = modelError { return true }
        return false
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

    // MARK: - 算子落在哪个设备上

    /// 单独一个入口：查每个算子被安排在哪个设备上。
    ///
    /// 为什么值得单独查：`computeUnits` 只是**倾向**，不是承诺。模型里只要有一个算子
    /// 神经引擎不吃，Core ML 会把那一整段留在 CPU 上，而加载照样成功、形状照样全对 ——
    /// 除了耗时变长，没有任何错误可看。这里的输出就是「到底接没接上」的直接证据。
    ///
    /// `.cpuAndNeuralEngine` 按定义**不包含 GPU**：想用 GPU 必须选 `.all` 或 `.cpuAndGPU`。
    /// 所以「GPU 没接上」在这条配置下是预期行为，不是缺陷 —— 两档都查一遍才能看出差别。
    ///
    /// ⚠️ 这一步**很慢**：`MLComputePlan.load` 不是"读一下描述"，它会为这一档计算单元
    /// 把模型完整加载并编译一次。两档就是两遍。30 MB 的模型在真机上单档也要几十秒，
    /// 所以这里逐档报进度，并且允许取消 —— 否则界面只能干等。
    static func checkComputeUnits(
        progress: @escaping (Double?, String) -> Void = { _, _ in },
        isCancelled: @escaping () -> Bool = { false }
    ) async -> [String] {
        if #available(iOS 18.0, *) {
            return await computeUnitsReport(progress: progress, isCancelled: isCancelled)
        }
        let version = await systemVersion()
        return ["plan: needs iOS 18 (this is \(version))"]
    }

    @available(iOS 18.0, *)
    private static func computeUnitsReport(
        progress: @escaping (Double?, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) async -> [String] {
        var lines: [String] = []
        let installed = KaraokeModelStore.Kind.allCases.filter { KaraokeModelStore.isInstalled($0) }
        guard !installed.isEmpty else {
            return ["plan: nothing installed — download a model first"]
        }

        // `.all` 在前：它是唯一同时含 GPU 与神经引擎的档，也是唯一可能达标的那档。
        let unitList: [MLComputeUnits] = [.all, .cpuAndNeuralEngine]
        let combos = installed.count * unitList.count
        var index = 0

        for kind in installed {
            lines.append("\(kind.rawValue):")
            for units in unitList {
                if isCancelled() {
                    lines.append("  cancelled after \(index) of \(combos) combination(s)")
                    return lines
                }
                let label = title(of: units)
                // 不确定态：单档耗时完全不可预测，画百分比只会骗人。
                progress(nil, "\(kind.rawValue) \(label): compiling (may take a minute)")

                lines.append("  \(label):")
                lines.append(contentsOf: await computePlanLines(
                    kind: kind,
                    units: units,
                    isCancelled: isCancelled
                ))
                index += 1
                progress(
                    Double(index) / Double(combos),
                    "\(kind.rawValue) \(label): done"
                )
            }
        }
        log(lines.joined(separator: " | "))
        return lines
    }

    /// 单档的超时。超过就当这一档不可用，不把整个动作挂死。
    ///
    /// `MLComputePlan.load` 在模型有问题或设备忙时会一直不返回，而它没有取消入口 ——
    /// 只能在外面比谁先到。宁可报"这一档超时"，也不要让用户对着转圈等到杀 App。
    private static let planTimeout: UInt64 = 120 * 1_000_000_000

    @available(iOS 18.0, *)
    private static func computePlanLines(
        kind: KaraokeModelStore.Kind,
        units: MLComputeUnits,
        isCancelled: @escaping () -> Bool
    ) async -> [String] {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        let url = KaraokeModelStore.modelURL(for: kind)

        // 超时 + 取消竞速：`MLComputePlan.load` 没有取消入口，只能比谁先返回。
        // 输的那一路留在后台自己跑完（它不占主线程），结果丢弃。
        let timeout = planTimeout
        let loaded: MLComputePlan? = await withTaskGroup(of: MLComputePlan?.self) { group in
            group.addTask {
                try? await MLComputePlan.load(contentsOf: url, configuration: configuration)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeout)
                return nil
            }
            group.addTask {
                // 用户点了取消：每 250 ms 看一次，最多等到超时。
                let step: UInt64 = 250 * 1_000_000
                var waited: UInt64 = 0
                while waited < timeout {
                    try? await Task.sleep(nanoseconds: step)
                    waited += step
                    if isCancelled() { return nil }
                }
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        guard let plan = loaded else {
            return ["    timed out or cancelled after \(planTimeout / 1_000_000_000) s"]
        }

        guard case let .program(program) = plan.modelStructure else {
            return ["    not an ML Program — no per-operation plan"]
        }
        guard let main = program.functions["main"] else {
            return ["    no main function"]
        }

        var counts: [String: Int] = [:]
        var total = 0
        // 没有 `deviceUsage` 的算子按**算子名**单独统计。
        //
        // 这一档原来只记成 "unknown"，而它占了全模型的一半（2127/4388）——
        // 于是"神经引擎 0 个"这个结论其实是被它淹掉的。这些算子多半是
        // weight / constant 这类**不参与计算**的节点，但只有名字能证实。
        var unplanned: [String: Int] = [:]
        for operation in main.block.operations {
            total += 1
            guard let usage = plan.deviceUsage(for: operation) else {
                unplanned[operation.operatorName, default: 0] += 1
                continue
            }
            counts[deviceName(usage.preferred), default: 0] += 1
        }
        guard total > 0 else {
            return ["    no operations"]
        }
        let parts = counts
            .sorted { $0.value > $1.value }
            .map { "\($0.key) \($0.value)" }
            .joined(separator: ", ")

        var lines = ["    \(total) op(s) — \(parts)"]
        if !unplanned.isEmpty {
            let planned = total - unplanned.values.reduce(0, +)
            let top = unplanned
                .sorted { $0.value > $1.value }
                .prefix(6)
                .map { "\($0.key) \($0.value)" }
                .joined(separator: ", ")
            lines.append("    no device assigned: \(total - planned) of \(total) — \(top)")
        }
        return lines
    }

    @available(iOS 18.0, *)
    private static func deviceName(_ device: MLComputeDevice) -> String {
        switch device {
        case .cpu: return "cpu"
        case .gpu: return "gpu"
        case .neuralEngine: return "neuralEngine"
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
    private static func separateMixFile(
        url: URL,
        model: KaraokeVocalModel,
        progress: @escaping (Double?, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) async throws -> [String] {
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
        // ⚠️ 同上：**故意不释放**。某一次推理超时之后后台仍在读这几个缓冲，
        // 在这里 `deallocate` 就是 use-after-free。

        let totalWindows = (count + fileHop - 1) / fileHop
        let started = CFAbsoluteTimeGetCurrent()
        var processed = 0
        var start = 0
        while start < count {
            if isCancelled() {
                lines.append("file: cancelled after \(processed) window(s)")
                return lines
            }
            let available = min(window, count - start)
            for i in 0..<available {
                windowLeft[i] = mixLeft[start + i]
                windowRight[i] = mixRight[start + i]
            }
            for i in available..<window {
                windowLeft[i] = 0
                windowRight[i] = 0
            }
            let inferenceError = await separateWithTimeout(
                model: model,
                left: windowLeft,
                right: windowRight,
                vocalsLeft: outLeft,
                vocalsRight: outRight
            )
            if let inferenceError = inferenceError {
                lines.append("file: stopped after \(processed) window(s) — \(inferenceError.localizedDescription)")
                return lines
            }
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
            let done = Double(processed) / Double(max(totalWindows, 1))
            progress(
                ProgressSpan.file.start + ProgressSpan.file.length * min(done, 0.95),
                String(format: "file: window %ld/%ld", processed, totalWindows)
            )
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - started

        var vocalsLeft = [Float](repeating: 0, count: count)
        var vocalsRight = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let divisor = accWeight[i] > 1e-6 ? accWeight[i] : 1
            vocalsLeft[i] = accLeft[i] / divisor
            vocalsRight[i] = accRight[i] / divisor
        }

        progress(ProgressSpan.file.start + ProgressSpan.file.length * 0.96, "file: writing vocals.wav")
        try writeStereo(vocalsLeft, vocalsRight, to: vocalsURL)
        var backingLeft = [Float](repeating: 0, count: count)
        var backingRight = [Float](repeating: 0, count: count)
        for i in 0..<count {
            backingLeft[i] = mixLeft[i] - vocalsLeft[i]
            backingRight[i] = mixRight[i] - vocalsRight[i]
        }
        progress(ProgressSpan.file.start + ProgressSpan.file.length * 0.98, "file: writing backing.wav")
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
