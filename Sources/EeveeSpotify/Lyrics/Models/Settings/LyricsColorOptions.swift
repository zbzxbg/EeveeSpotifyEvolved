import Foundation

struct LyricsColorOptions: Codable, Equatable {
    var displayOriginalColors: Bool
    var useStaticColor: Bool
    var staticColor: String
    var normalizationFactor: CGFloat
    // 可选自定义行色；旧设置与旧备份没有这些字段，缺省视为自动配色。
    var useCustomLineColor: Bool? = nil
    var customLineColor: String? = nil
    var useCustomActiveLineColor: Bool? = nil
    var customActiveLineColor: String? = nil

    /// 未唱行自定义颜色（开着开关且有值时才生效）。
    var lineColorOverride: String? {
        guard useCustomLineColor == true, let customLineColor, !customLineColor.isEmpty else { return nil }
        return customLineColor
    }

    /// 已唱/当前行自定义颜色。
    var activeLineColorOverride: String? {
        guard useCustomActiveLineColor == true, let customActiveLineColor, !customActiveLineColor.isEmpty else { return nil }
        return customActiveLineColor
    }
}
