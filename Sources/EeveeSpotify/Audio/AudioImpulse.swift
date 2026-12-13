import Foundation

/// 导入的脉冲响应（`.wav`）与它到渲染线程之间的那几步纯计算。
///
/// 三段，都是同一份数据的处理：
/// · **读** —— 只认 RIFF/WAVE 里的 PCM 与 IEEE float，交错样本解成每声道一条数组；
/// · **配** —— 文件采样率与设备不一致时线性重采样，然后截到固定抽头数。截断是有意的：
///   这一层做的是短冲激（耳机/箱体校正、DDC 文件，几十毫秒内），不做混响尾；尾巴越长，
///   逐样本卷积的代价线性上升，而听感上最先失去的是细节而不是尾音；
/// · **卷** —— `AudioDSPFIR` 是逐样本 FIR 的参考实现，渲染线程上那份是同一套下标写法
///   （指针版，见 `AudioDSP.convolve`）。
///
/// 这个文件不 import UI / 音频框架、也不碰 `AudioDSP`：CI 用 `swiftc` 真编真跑它
/// （`Tests/AudioDSP/main.swift`），而本机没有 Swift 工具链，这里是它唯一被编译的地方。
enum AudioDSPImpulseTaps {
    /// 卷积核上限（样本数）。1024 在 48 kHz 下约 21 ms，够放下 DDC 与箱体校正的冲激。
    /// 再往上，代价是每帧 1024 次乘加 × 2 声道，收益只剩"更长的尾巴"。
    static let maximum = 1024
}

/// 一份解析好的脉冲响应。样本已经按峰值归一化（见 `normalized`）。
struct AudioDSPImpulse {

    let name: String
    /// 文件自己的采样率，不是设备的。
    let sampleRate: Double
    /// 每声道一条；`1` = 单声道（两个声道共用），`2` = 立体声。
    let channels: [[Double]]

    // MARK: - 读

    /// 解析一个 `.wav`。不认识的容器 / 编码 / 声道数一律返回 `nil`，调用方按"导入失败"处理，
    /// 不会留下半份 IR 在链上。
    static func wav(_ data: Data, name: String) -> AudioDSPImpulse? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              fourCC(bytes, at: 0) == "RIFF",
              fourCC(bytes, at: 8) == "WAVE" else { return nil }

        var format: UInt16 = 0
        var channelCount = 0
        var sampleRate = 0.0
        var bitsPerSample = 0
        var payload: ArraySlice<UInt8>?

        var offset = 12
        while offset + 8 <= bytes.count {
            let identifier = fourCC(bytes, at: offset)
            let size = Int(littleEndian32(bytes, at: offset + 4))
            let body = offset + 8
            let available = bytes.count - body
            guard available >= 0 else { break }
            // 声明长度超过剩余字节的文件是截断的：按实际有的读，剩下的当噪声丢掉。
            let end = body + min(size, available)

            if identifier == "fmt ", end - body >= 16 {
                format = littleEndian16(bytes, at: body)
                channelCount = Int(littleEndian16(bytes, at: body + 2))
                sampleRate = Double(littleEndian32(bytes, at: body + 4))
                bitsPerSample = Int(littleEndian16(bytes, at: body + 14))
                // WAVE_FORMAT_EXTENSIBLE：真正的编码在 SubFormat GUID 的头两个字节。
                if format == 0xFFFE, end - body >= 26 {
                    format = littleEndian16(bytes, at: body + 24)
                }
            } else if identifier == "data" {
                payload = bytes[body..<end]
                break
            }

            offset = body + size + (size % 2)
        }

        guard let payload,
              channelCount >= 1, channelCount <= 2,
              sampleRate >= 8000, sampleRate <= 192000,
              bitsPerSample >= 8 else { return nil }

        let isFloat = format == 3
        guard (format == 1 && [8, 16, 24, 32].contains(bitsPerSample))
            || (isFloat && [32, 64].contains(bitsPerSample)) else { return nil }

        let bytesPerSample = bitsPerSample / 8
        let frameBytes = bytesPerSample * channelCount
        guard frameBytes > 0 else { return nil }
        let frames = payload.count / frameBytes
        guard frames > 0 else { return nil }

        var channels = [[Double]](
            repeating: [Double](repeating: 0, count: frames),
            count: channelCount
        )
        let start = payload.startIndex
        for frame in 0..<frames {
            for channel in 0..<channelCount {
                let sampleOffset = start + frame * frameBytes + channel * bytesPerSample
                channels[channel][frame] = decode(
                    bytes,
                    at: sampleOffset,
                    bits: bitsPerSample,
                    isFloat: isFloat
                )
            }
        }

        guard channels.contains(where: { channel in channel.contains { $0 != 0 } }) else { return nil }
        return AudioDSPImpulse(name: name, sampleRate: sampleRate, channels: normalized(channels))
    }

    // MARK: - 配

    /// 按设备采样率重采样、截到 `limit` 个抽头；单声道 IR 返回一条，两条声道的返回两条。
    func taps(sampleRate target: Double, limit: Int = AudioDSPImpulseTaps.maximum) -> [[Double]] {
        guard limit > 0 else { return [] }
        return channels.map { source in
            var output = AudioDSPImpulse.resampled(source, from: sampleRate, to: target)
            if output.count > limit {
                output.removeLast(output.count - limit)
            }
            // 空数组进链上等于"静音"，比不装更难查；用单位冲激退化成直通。
            if output.isEmpty { output = [1] }
            return output
        }
    }

    /// 线性重采样。脉冲响应是短信号、带宽本来有限，线性插值引入的误差在可听范围之外；
    /// 换 sinc 只是把同样长度的核算得更贵。
    static func resampled(_ source: [Double], from: Double, to target: Double) -> [Double] {
        guard !source.isEmpty else { return [] }
        guard from > 0, target > 0, abs(target - from) > 0.5 else { return source }

        let step = from / target
        let count = max(1, Int((Double(source.count) - 1) / step))
        var output = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let position = Double(index) * step
            let lower = Int(position)
            let upper = min(lower + 1, source.count - 1)
            let fraction = position - Double(lower)
            output[index] = source[min(lower, source.count - 1)]
                + (source[upper] - source[min(lower, source.count - 1)]) * fraction
        }
        return output
    }

    /// 峰值归一化到 1。
    ///
    /// DDC 文件里的系数常在 0.02 量级，混响 IR 又可能远大于 1：不归一化的话，"导入后声音
    /// 变小/变响"取决于文件本身，用户没法判断是效果还是故障。归一化之后音量由湿/干比与
    /// 前置增益决定，与文件无关。
    private static func normalized(_ channels: [[Double]]) -> [[Double]] {
        var peak = 0.0
        for channel in channels {
            for value in channel {
                peak = max(peak, abs(value))
            }
        }
        guard peak > 0, peak.isFinite else { return channels }
        return channels.map { channel in channel.map { $0 / peak } }
    }

    // MARK: - 字节

    private static func fourCC(_ bytes: [UInt8], at offset: Int) -> String? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<(offset + 4)], encoding: .utf8)
    }

    private static func littleEndian16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func littleEndian32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(bytes[offset + index]) << (8 * index)
        }
        return value
    }

    private static func decode(_ bytes: [UInt8], at offset: Int, bits: Int, isFloat: Bool) -> Double {
        if isFloat {
            if bits == 32 {
                return Double(Float(bitPattern: littleEndian32(bytes, at: offset)))
            }
            var value: UInt64 = 0
            for index in 0..<8 where offset + index < bytes.count {
                value |= UInt64(bytes[offset + index]) << (8 * index)
            }
            return Double(bitPattern: value)
        }

        switch bits {
        case 8:
            return (Double(bytes[offset]) - 128) / 128
        case 16:
            return Double(Int16(bitPattern: littleEndian16(bytes, at: offset))) / 32768
        case 24:
            var value = 0
            for index in 0..<3 where offset + index < bytes.count {
                value |= Int(bytes[offset + index]) << (8 * index)
            }
            if value & 0x800000 != 0 { value -= 0x1000000 }
            return Double(value) / 8_388_608
        default:
            return Double(Int32(bitPattern: littleEndian32(bytes, at: offset))) / 2_147_483_648
        }
    }
}

// MARK: - 逐样本卷积

/// 单声道逐样本 FIR（参考实现）。
///
/// 历史缓冲是 `2 × limit`，写入时两边各写一份：读第 `i` 个抽头时下标 `limit + cursor - i`
/// 永远落在 `1 … 2 × limit - 1` 之间，省掉每抽头一次取模。渲染线程上的指针版逐字相同。
struct AudioDSPFIR {

    private let taps: [Double]
    private var history: [Double]
    private var cursor = 0

    init(taps: [Double]) {
        self.taps = taps
        history = [Double](repeating: 0, count: max(taps.count, 1) * 2)
    }

    mutating func reset() {
        for index in 0..<history.count {
            history[index] = 0
        }
        cursor = 0
    }

    mutating func process(_ input: Double) -> Double {
        let limit = history.count / 2
        guard !taps.isEmpty, limit > 0 else { return input }

        history[cursor] = input
        history[limit + cursor] = input

        var accumulator = 0.0
        for index in 0..<taps.count {
            accumulator += taps[index] * history[limit + cursor - index]
        }

        cursor += 1
        if cursor >= limit { cursor = 0 }
        return accumulator
    }
}

// MARK: - 盘上的那一份

/// IR 文件存在容器里（`Application Support/EeveeSpotifyDSP/impulse.wav`），键里只放显示名。
///
/// 不放 `UserDefaults`：一份 `.wav` 从几十 KB 到几 MB，塞进 plist 会让每次写设置都拷一遍。
enum AudioDSPImpulseStore {

    private static let directoryName = "EeveeSpotifyDSP"
    private static let fileName = "impulse.wav"

    static var fileURL: URL? {
        let manager = FileManager.default
        guard let base = manager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        let directory = base.appendingPathComponent(directoryName, isDirectory: true)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(fileName)
    }

    static func save(_ data: Data) -> Bool {
        guard let url = fileURL else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func load() -> Data? {
        guard let url = fileURL else { return nil }
        return try? Data(contentsOf: url)
    }

    static func remove() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
