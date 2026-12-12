import CoreGraphics
import Foundation

// 移植自 MeloX `MeloX/Core/Lyrics/AppleMusicInterludeMotionProfile.swift`（GPL-3.0）。
//
// 间奏「呼吸点」的几何与时间参数（观察自 Apple Music 26.6 的
// `InstrumentalContentLayer` / `LyricsSpecs`）。
struct AppleMusicInterludeMotionProfile: Hashable, Sendable {
    static let iOS26_6 = AppleMusicInterludeMotionProfile(
        dotCount: 3,
        dotLength: 12,
        dotMargin: 8,
        viewHeight: 40,
        fillLeadInDuration: 1,
        fillAnimationDuration: 0.8,
        fillStagger: 0.06,
        inactiveDotOpacity: 0.1,
        cueOutLeadTime: 1.8,
        cuePeakScale: 1.2,
        cuePeakDuration: 1,
        cueFadeDuration: 0.3,
        cueTerminalScale: 0.2,
        cueTerminalScaleDuration: 0.5,
        breathLowerScale: 0.9,
        breathUpperScale: 1.2,
        breathDelay: 0.2,
        breathAnimationInset: 0.4
    )

    let dotCount: Int
    /// 点径、间距与行高：这三项会按正文字号缩（见 `scaledDots(toFontSize:)`）。
    /// 三者一起缩才保持与标定档相同的比例，只缩点径会让行里空出一大块。
    var dotLength: CGFloat
    var dotMargin: CGFloat
    var viewHeight: CGFloat
    let fillLeadInDuration: TimeInterval
    let fillAnimationDuration: TimeInterval
    let fillStagger: TimeInterval
    let inactiveDotOpacity: Double
    let cueOutLeadTime: TimeInterval
    let cuePeakScale: CGFloat
    let cuePeakDuration: TimeInterval
    let cueFadeDuration: TimeInterval
    let cueTerminalScale: CGFloat
    let cueTerminalScaleDuration: TimeInterval
    let breathLowerScale: CGFloat
    let breathUpperScale: CGFloat
    let breathDelay: TimeInterval
    let breathAnimationInset: TimeInterval

    var contentWidth: CGFloat {
        CGFloat(dotCount) * dotLength
            + CGFloat(max(dotCount - 1, 0)) * dotMargin
    }

    /// 这套点阵是按 30pt 正文标定的（Apple Music 全屏页那一档是 36pt，本项目竖屏正文更小，
    /// 按 36 标定会把点缩得太小）。
    static let referenceFontSize: CGFloat = 30

    /// 按正文字号缩放点阵的**尺寸**（点径 / 间距 / 行高），时间参数不动。
    ///
    /// 点径与行高都是绝对值：同一个 12pt 的点配 36pt 正文只占三分之一，配 22pt 正文
    /// 就要占一半还多 —— 看着比 Apple Music 大一圈，放大到呼吸峰值时更明显。
    /// 所以按 `正文字号 / referenceFontSize` 缩一档，并且**只缩不放**（字号比标定值大时
    /// 仍用原尺寸，免得把点放大到把行撑开）。
    ///
    /// 下限 0.6：再小（字号 18pt 以下）点就只剩 7pt 出头，呼吸/冲峰那一下根本看不出来。
    func scaledDots(toFontSize fontSize: CGFloat) -> AppleMusicInterludeMotionProfile {
        guard fontSize > 0 else { return self }
        let raw = fontSize / Self.referenceFontSize
        let factor = min(max(raw, 0.6), 1)
        guard factor < 1 else { return self }
        var scaled = self
        scaled.dotLength = Self.halfPoint(dotLength * factor)
        scaled.dotMargin = Self.halfPoint(dotMargin * factor)
        scaled.viewHeight = Self.halfPoint(viewHeight * factor)
        return scaled
    }

    /// 取到 0.5pt 的整数倍：2x / 3x 屏上都不落在半像素。
    private static func halfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    /// 整排放大到峰值时，向左右**越出内容框**的最大距离。
    ///
    /// 外侧两点的锚点是越界的（`dotAnchorX` 给 1.8 / −0.8），所以缩放会把它们推到
    /// 内容框之外 —— 竖屏歌词区很宽时看不出来，横屏右栏的宽度是算出来的，越界那一截
    /// 就会压出栏外。绘制时把这段预留出来（见 `AppleMusicInterludeRow`）。
    ///
    /// 峰值取 `cuePeakScale` 与 `breathUpperScale` 的较大者：两者都会把点放大。
    var horizontalBleed: (left: CGFloat, right: CGFloat) {
        let peak = max(cuePeakScale, breathUpperScale)
        let growth = dotLength * max(peak - 1, 0)
        var left: CGFloat = 0
        var right: CGFloat = 0
        for index in 0..<dotCount {
            let anchor = dotAnchorX(at: index)
            left = max(left, growth * anchor)
            right = max(right, growth * (1 - anchor))
        }
        return (max(left, 0), max(right, 0))
    }

    /// 退出动画在下一个歌词时间戳之前就视觉结束（淡出 1.3s、缩放塌缩 1.5s 取较大者）。
    var visualExitDuration: TimeInterval {
        max(
            cuePeakDuration + cueFadeDuration,
            cuePeakDuration + cueTerminalScaleDuration
        )
    }

    /// 外侧两点刻意用越界锚点：展开到 1.2x、收缩到 0.2x。
    func dotAnchorX(at index: Int) -> CGFloat {
        switch index {
        case 0:
            return 1.8
        case dotCount - 1:
            return -0.8
        default:
            return 0.5
        }
    }

    func timing(
        for interlude: LyricInterlude
    ) -> AppleMusicInterludeMotionTiming {
        let startTime = interlude.startTime
        let endTime = max(interlude.countdownEndTime, startTime)
        let cueOutTime = max(startTime, endTime - cueOutLeadTime)
        let visualEndTime = min(
            endTime,
            cueOutTime + visualExitDuration
        )
        let activeDuration = max(cueOutTime - startTime, 0)
        let breathCount = max(floor(activeDuration * 0.25), 1)
        let breathHalfCycleDuration = activeDuration
            / breathCount
            * 0.5
        let fillStartTime = startTime + fillLeadInDuration
        let fillDuration = max(cueOutTime - fillStartTime, 0)
        let fillStageInterval = fillDuration / Double(dotCount)

        return AppleMusicInterludeMotionTiming(
            startTime: startTime,
            endTime: endTime,
            visualEndTime: visualEndTime,
            cueOutTime: cueOutTime,
            fillStartTime: fillStartTime,
            fillStageInterval: fillStageInterval,
            breathHalfCycleDuration: breathHalfCycleDuration
        )
    }
}

struct AppleMusicInterludeMotionTiming: Hashable, Sendable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let visualEndTime: TimeInterval
    let cueOutTime: TimeInterval
    let fillStartTime: TimeInterval
    let fillStageInterval: TimeInterval
    let breathHalfCycleDuration: TimeInterval
}
