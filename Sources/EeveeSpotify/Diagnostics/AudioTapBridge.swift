import AudioToolbox
import CoreAudio
import Foundation

/// 音频输出域的 hook 接线：把 C 侧（`AudioTapProbeHooks.c`）观察到的音频单元调用分发给
/// 真正要用它的功能层。
///
/// 只做两件事，都不改音频：
/// · `AudioUnitSetProperty` 那一拍把 **StreamFormat** 转出去 —— `AudioFeatures` 要采样率
///   与是否交错（换算时间、取 mono），`AudioDSP` 要源单元格式（它的回调产出最终 PCM）；
/// · `AudioOutputUnitStart` 之后让 `AudioTapService` 给这个 unit 挂一次 render notify。
///
/// fishhook 的安装与 render notify 的分发都在 `AudioTapService` 里（一个进程只能装一次）。
/// 日志 tag 是 `[AudioTap]`。
enum AudioTapBridge {

    static let logTag = "AudioTap"

    // MARK: - hook 回调

    /// `AudioUnitSetProperty`：只转发 StreamFormat，其余 property 一律不看。
    ///
    /// 只认 `element == 0`：同一个 unit 上别的 element 也设格式，拿它去解释 RemoteIO 的
    /// buffer 会把声道数取错。
    static func noteSetProperty(
        unit: AudioUnit,
        id: AudioUnitPropertyID,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        data: UnsafeRawPointer?,
        size: UInt32
    ) {
        guard id == kAudioUnitProperty_StreamFormat,
              let data,
              size >= UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
              element == 0 else { return }

        let format = data.load(as: AudioStreamBasicDescription.self)
        let description = componentDescription(of: unit)
        let output = isOutput(description)
        let remote = isRemoteIO(description)

        // RemoteIO 的硬件格式是通过 input scope（bus 0）设进来的，不能只认 output scope。
        //
        // ⚠️ 两个消费方要的不是同一份格式：`AudioFeatures` 只认 RemoteIO（别的输出单元，
        // 比如录制/通话那条路，也会设 StreamFormat，拿它的交错标志去解释 RemoteIO 的
        // buffer 会把 mono 取错）；`AudioDSP` 要的是**源单元**（非输出单元）的格式，
        // 它的回调产出的才是最终 PCM。
        if output, remote {
            AudioFeatures.noteFormat(format)
        }
        AudioDSP.noteFormat(unit: unit, format: format, isOutputUnit: output)
    }

    /// `AudioOutputUnitStart`：先放行原实现（C 侧已调用），再给这个 unit 挂渲染通知。
    static func noteStarted(unit: AudioUnit, status: OSStatus) {
        guard status == noErr else { return }
        let description = componentDescription(of: unit)
        guard isOutput(description) else { return }
        AudioTapService.installRenderNotify(on: unit)
    }

    // MARK: - unit 识别

    private static func componentDescription(of unit: AudioUnit) -> AudioComponentDescription {
        var description = AudioComponentDescription()
        let component = AudioComponentInstanceGetComponent(unit)
        AudioComponentGetDescription(component, &description)
        return description
    }

    private static func isRemoteIO(_ description: AudioComponentDescription) -> Bool {
        description.componentType == kAudioUnitType_Output
            && description.componentSubType == kAudioUnitSubType_RemoteIO
    }

    private static func isOutput(_ description: AudioComponentDescription) -> Bool {
        description.componentType == kAudioUnitType_Output
    }
}
