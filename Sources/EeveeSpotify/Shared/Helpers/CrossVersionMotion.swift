import SwiftUI

// iOS 16.1 上没有的两处 SwiftUI 动效参数形式，各给一个同义写法。
//
// 两个都是**纯参数化差异**，不是新能力：
//   · `Animation.spring(duration:bounce:)`（iOS 17）与
//     `Animation.spring(response:dampingFraction:)`（iOS 13）是同一根弹簧，
//     `bounce` 就是 `1 - dampingFraction`；
//   · `ContentTransition.numericText()`（iOS 17）在 16 上只有 `.opacity`，
//     滚动数字退回淡入淡出。

extension Animation {
    /// `spring(duration:bounce:)` 的 16 版写法。
    static func eeveeSpring(
        duration: Double,
        bounce: Double,
        blendDuration: Double = 0
    ) -> Animation {
        .spring(
            response: duration,
            dampingFraction: 1 - bounce,
            blendDuration: blendDuration
        )
    }
}

extension ContentTransition {
    /// `numericText()` 的 16 版写法：有 17 就用滚动数字，否则淡入淡出。
    static var eeveeNumericText: ContentTransition {
        if #available(iOS 17.0, *) {
            return .numericText()
        }
        return .opacity
    }
}
