import Accelerate
import Foundation

/// 模型的输入输出规格：44.1 kHz 立体声，2048 点 FFT，hop 441，两秒 = 88200 帧 = 201 帧频谱。
enum KaraokeFormat {
    static let sampleRate = 44100
    static let fftSize = 2048
    static let hop = 441
    static let bins = fftSize / 2 + 1          // 1025，单边谱
    static let windowFrames = 88200            // 2 s，模型一次吃的量
    static let stftFrames = windowFrames / hop + 1   // 201，第一个窗对齐 0、最后一个窗刚好补齐
    static let paddedFrames = windowFrames + fftSize // 反射填充后两端各多 1024

    /// 模型张量 `[1, 2050, 201, 2]` 的浮点个数。轴 1 是「bin 优先、双声道交织」（bin f 的声道 c 落在 2f+c），
    /// 轴 3 是实部在前、虚部在后 —— 这是模型内部 band split 索引决定的布局，不是随便选的顺序。
    static let spectrumFloats = 2 * bins * stftFrames * 2
}

/// 模型外面的那层 STFT。模型只吃频谱、只吐频谱，窗与变换都在这里做。
final class KaraokeSTFT {

    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup
    private let inReal: UnsafeMutablePointer<Float>
    private let inImag: UnsafeMutablePointer<Float>
    private let outReal: UnsafeMutablePointer<Float>
    private let outImag: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let pad: UnsafeMutablePointer<Float>
    private let accL: UnsafeMutablePointer<Float>
    private let accR: UnsafeMutablePointer<Float>
    private let weight: UnsafeMutablePointer<Float>
    private let weightSum: UnsafeMutablePointer<Float>

    /// 失败的唯一原因是要不到 DFT 的 setup（长度不是 2 的幂）。参数写死成 2048，构造不会失败，
    /// 但仍然用可失败初始化：以后换窗长时，失败必须显式可见，不能悄悄算错。
    init?() {
        let n = KaraokeFormat.fftSize
        let padded = KaraokeFormat.paddedFrames
        guard let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD),
              let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE) else {
            return nil
        }
        self.forward = forward
        self.inverse = inverse
        inReal = .allocate(capacity: n)
        inImag = .allocate(capacity: n)
        outReal = .allocate(capacity: n)
        outImag = .allocate(capacity: n)
        window = .allocate(capacity: n)
        pad = .allocate(capacity: padded)
        accL = .allocate(capacity: padded)
        accR = .allocate(capacity: padded)
        weight = .allocate(capacity: padded)
        weightSum = .allocate(capacity: n)
        vDSP_vclr(inReal, 1, vDSP_Length(n))
        vDSP_vclr(inImag, 1, vDSP_Length(n))
        vDSP_vclr(outReal, 1, vDSP_Length(n))
        vDSP_vclr(outImag, 1, vDSP_Length(n))
        vDSP_vclr(pad, 1, vDSP_Length(padded))
        vDSP_vclr(accL, 1, vDSP_Length(padded))
        vDSP_vclr(accR, 1, vDSP_Length(padded))

        // 周期 Hann：0.5 - 0.5 cos(2πn/N)，不做归一化，与模型的训练配置一致。
        for i in 0..<n {
            window[i] = 0.5 - 0.5 * cos(2 * Float.pi * Float(i) / Float(n))
            weightSum[i] = window[i] * window[i]
        }
        // 窗与 hop 都是常量 ⇒ 合成端的分母只需算一次，每帧复用。
        vDSP_vclr(weight, 1, vDSP_Length(padded))
        for f in 0..<KaraokeFormat.stftFrames {
            let start = f * KaraokeFormat.hop
            for i in 0..<n {
                weight[start + i] += weightSum[i]
            }
        }
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
        inReal.deallocate()
        inImag.deallocate()
        outReal.deallocate()
        outImag.deallocate()
        window.deallocate()
        pad.deallocate()
        accL.deallocate()
        accR.deallocate()
        weight.deallocate()
        weightSum.deallocate()
    }

    /// 反射填充（两端各 1024），对应 torch.stft 的 `pad_mode='reflect'`：
    /// 左端是源信号第 1024 到 1 帧的镜像，右端是倒数第二帧往回数的镜像，端点本身不重复。
    private func reflectPad(_ source: UnsafePointer<Float>, count: Int) {
        let half = KaraokeFormat.fftSize / 2
        for i in 0..<count {
            pad[half + i] = source[i]
        }
        for i in 0..<half {
            pad[i] = source[half - i]
            pad[half + count + i] = source[count - 2 - i]
        }
    }

    /// 一个两秒窗的频谱，写进模型要的布局（`KaraokeFormat.spectrumFloats` 个 Float）。
    /// 每个位置都会被写到，所以不需要预先清零。
    func analyze(left: UnsafePointer<Float>, right: UnsafePointer<Float>, into spectrum: UnsafeMutablePointer<Float>) {
        let n = KaraokeFormat.fftSize
        let frames = KaraokeFormat.stftFrames
        let bins = KaraokeFormat.bins

        for channel in 0..<2 {
            reflectPad(channel == 0 ? left : right, count: KaraokeFormat.windowFrames)
            for f in 0..<frames {
                let start = f * KaraokeFormat.hop
                for i in 0..<n {
                    inReal[i] = pad[start + i] * window[i]
                    inImag[i] = 0
                }
                vDSP_DFT_Execute(forward, inReal, inImag, outReal, outImag)
                for k in 0..<bins {
                    let base = ((2 * k + channel) * frames + f) * 2
                    spectrum[base] = outReal[k]
                    spectrum[base + 1] = outImag[k]
                }
            }
        }
    }

    /// 频谱还原成两秒波形：逐帧反变换、加合成窗、重叠相加，再除以窗平方和（torch.istft 的做法）。
    ///
    /// 模型吐回来的只有单边谱，反变换前要按共轭对称补回负频率，否则实部只有真值的一半；
    /// DC 与 Nyquist 的虚部按定义是 0，这里强制抹掉。
    func synthesize(_ spectrum: UnsafePointer<Float>, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        let n = KaraokeFormat.fftSize
        let frames = KaraokeFormat.stftFrames
        let bins = KaraokeFormat.bins
        let padded = KaraokeFormat.paddedFrames
        vDSP_vclr(accL, 1, vDSP_Length(padded))
        vDSP_vclr(accR, 1, vDSP_Length(padded))

        let scale = 1 / Float(n)
        for f in 0..<frames {
            let start = f * KaraokeFormat.hop
            for channel in 0..<2 {
                for i in 0..<n {
                    inReal[i] = 0
                    inImag[i] = 0
                }
                for k in 0..<bins {
                    let base = ((2 * k + channel) * frames + f) * 2
                    inReal[k] = spectrum[base]
                    inImag[k] = spectrum[base + 1]
                }
                for k in 1..<(n / 2) {
                    inReal[n - k] = inReal[k]
                    inImag[n - k] = -inImag[k]
                }
                inImag[0] = 0
                inImag[n / 2] = 0
                vDSP_DFT_Execute(inverse, inReal, inImag, outReal, outImag)

                let acc = channel == 0 ? accL : accR
                for i in 0..<n {
                    acc[start + i] += outReal[i] * scale * window[i]
                }
            }
        }

        let half = n / 2
        for i in 0..<KaraokeFormat.windowFrames {
            let divisor = weight[half + i] > 1e-6 ? weight[half + i] : 1
            left[i] = accL[half + i] / divisor
            right[i] = accR[half + i] / divisor
        }
    }
}
