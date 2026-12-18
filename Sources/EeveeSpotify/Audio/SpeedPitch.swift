import EeveeSpotifyC
import Foundation

/// 变速变调：改的是 Spotify 自己的音频输出（引擎在 `Sources/EeveeSpotifyC/SpeedPitch`，
/// 机制见那边的 README），所以对每一首歌都生效，本地文件也一样。
///
/// 与均衡器的关系：`AudioDSP` 包的是**源单元**的 render callback，这个引擎接管的是
/// **RemoteIO** 的 render callback（由它去拉 mixer）⇒ 引擎拉数据时源单元的回调照常执行，
/// 两套叠在同一条链上，互不替代。
///
/// 速度与音高**都不落盘**：每次启动从 1× / 0 半音开始，`pitchFollowsSpeed` 是唯一存下来的选项。
struct SpeedPitchOptions: Codable, Equatable {
    var pitchFollowsSpeed = true
}

extension UserDefaults {
    @UserDefault(key: "eeveeSpeedPitchOptions", defaultValue: SpeedPitchOptions())
    static var speedPitchOptions
}

enum SpeedPitch {

    /// 滑杆范围与步长。
    static let speedRange: ClosedRange<Double> = 0.5...2
    static let speedStep = 0.05
    static let pitchRange: ClosedRange<Double> = -12...12
    /// 直接输入可以越过滑杆，但不超过引擎自己的钳位（`EeveeSpeedPitchSetSpeed/SetSemitones`）。
    static let typedSpeedRange: ClosedRange<Double> = 0.25...4
    static let typedPitchRange: ClosedRange<Double> = -24...24

    // 「私有存储 + 只读计算属性」而不是 `private(set) static var`：仓库的成员检查脚本
    // 认不出 `private(set)` 这种修饰符写法，会把跨文件引用误报成"没有这个成员"。
    private static var installedFlag = false
    /// 引擎装上了没有（`activate` 之后为真）。
    static var installed: Bool { installedFlag }

    /// 速度要等 Spotify 把 mixer 接上输出之后才可设；音高只要引擎够到了输出就行。
    static var speedAvailable: Bool { installed && EeveeSpeedPitchSpeedAvailable() }
    static var pitchAvailable: Bool { installed && EeveeSpeedPitchPitchAvailable() }

    static var speed: Double {
        get { installed ? rounded(EeveeSpeedPitchSpeed()) : 1 }
        set {
            guard installed else { return }
            EeveeSpeedPitchSetSpeed(rounded(newValue))
        }
    }

    static var semitones: Double {
        get { installed ? rounded(Double(EeveeSpeedPitchSemitones())) : 0 }
        set {
            guard installed else { return }
            EeveeSpeedPitchSetSemitones(Float(rounded(newValue)))
        }
    }

    static var pitchFollowsSpeed: Bool {
        get { UserDefaults.speedPitchOptions.pitchFollowsSpeed }
        set {
            var options = UserDefaults.speedPitchOptions
            guard options.pitchFollowsSpeed != newValue else { return }
            options.pitchFollowsSpeed = newValue
            UserDefaults.speedPitchOptions = options
            // 引擎已经跑起来时立刻交接；没装（或还没够到输出）就等下次 `activate` 读这个选项。
            guard installed, EeveeSpeedPitchPitchFollowsSpeed() != newValue else { return }
            EeveeSpeedPitchSetPitchFollowsSpeed(newValue)
        }
    }

    /// 两位小数：消掉 `0.7000000000000001` 这种尾数，界面上和滑杆值才对得上。
    static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    /// 吸附到滑杆步长。回到 1 时要精确等于 1 —— 引擎靠这个值判断能不能把自己摘出链路。
    /// 音高跟随速度时改为吸附到半音，界面显示的半音换算才和实际音高一致。
    static func snapped(_ value: Double, semitones: Bool = false) -> Double {
        if semitones, value > 0 {
            return pow(2, (12 * log2(value)).rounded() / 12)
        }
        return rounded((value / speedStep).rounded() * speedStep)
    }

    static func reset() {
        guard installed else { return }
        EeveeSpeedPitchSetSpeed(1)
        EeveeSpeedPitchSetSemitones(0)
    }

    /// 启动时装一次（`dispatch_once` 在 C 侧）。**必须早于 Spotify 建好自己的音频图**：
    /// 已经建好的那条连接要等它下一次建连才被接管；1× 时是直通，不装开关也听不出区别。
    static func activate() {
        guard !installedFlag else { return }
        // 引擎的音频图/混音上限/每秒统计是诊断信息，跟着「更详细日志记录」走；关着时它一声不响。
        EeveeSpeedPitchSetVerboseLogging(UserDefaults.detailedLogging)
        let reached = EeveeSpeedPitchInstall(UserDefaults.speedPitchOptions.pitchFollowsSpeed) { message in
            writeDebugLog("[SpeedPitch] \(message)")
        }
        installedFlag = true
        writeDebugLog(
            "[SpeedPitch] installed — output \(reached ? "reached" : "not reached")"
                + ", speed \(speedAvailable ? "ready" : "waits for Spotify's output")"
                + ", pitch \(pitchAvailable ? "ready" : "off")"
        )
    }
}
