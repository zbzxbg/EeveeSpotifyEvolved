import Foundation

/// 歌词配色的统一解析器。
///
/// 背景由调用方决定（原始颜色 / 静态色 / 归一化后的封面取色），这里负责把
/// 未唱行与已唱行颜色算到足够可读：自动颜色从背景亮度派生，用户自定义的颜色
/// 若达不到最低对比度则朝黑或白方向校正。
enum LyricsColorResolver {
    struct Palette: Equatable {
        var background: UInt32
        var line: UInt32
        var activeLine: UInt32
    }

    /// WCAG AA 正文对比度阈值。
    static let minimumTextContrast = 4.5

    /// `Color.gray` 经 `uInt32` 转换后的值（不透明）。
    static let fallbackBackground: UInt32 = 0xFF7F_7F7F

    static let white: UInt32 = 0xFFFF_FFFF
    static let black: UInt32 = 0xFF00_0000

    /// 保留原始颜色时直接返回；否则使用静态色（为空则用中性灰）作为背景。
    static func resolve(settings: LyricsColorOptions, original: Palette?) -> Palette {
        if settings.displayOriginalColors, let original {
            return original
        }
        let background = parseHex(settings.staticColor) ?? fallbackBackground
        return resolve(settings: settings, background: background)
    }

    /// 按给定背景解析整套配色。背景的 alpha 统一按不透明处理。
    static func resolve(settings: LyricsColorOptions, background: UInt32) -> Palette {
        let opaqueBackground = background | 0xFF00_0000
        let derived = derivedTextColors(forBackground: opaqueBackground)
        let line = settings.lineColorOverride
            .flatMap(parseHex)
            .map { ensuredContrast($0, against: opaqueBackground, minimum: minimumTextContrast) }
            ?? derived.line
        var activeLine = settings.activeLineColorOverride
            .flatMap(parseHex)
            .map { ensuredContrast($0, against: opaqueBackground, minimum: minimumTextContrast) }
            ?? derived.activeLine
        if activeLine == line {
            activeLine = extreme(forBackground: opaqueBackground)
        }
        return Palette(background: opaqueBackground, line: line, activeLine: activeLine)
    }

    /// 自动行色：未唱行是背景朝可读极端色混合一半，已唱行混合更多，
    /// 两者再各自保证达到最低对比度。
    static func derivedTextColors(forBackground background: UInt32) -> (line: UInt32, activeLine: UInt32) {
        let target = extreme(forBackground: background)
        let line = ensuredContrast(
            blend(background, toward: target, amount: 0.55),
            against: background,
            minimum: minimumTextContrast
        )
        var activeLine = ensuredContrast(
            blend(background, toward: target, amount: 0.85),
            against: background,
            minimum: minimumTextContrast
        )
        if activeLine == line { activeLine = target }
        return (line, activeLine)
    }

    /// 把 `color` 朝黑或白中对比度更高的方向混合，刚好达到 `minimum`。
    /// 已经达标的颜色原样返回。
    static func ensuredContrast(_ color: UInt32, against background: UInt32, minimum: Double) -> UInt32 {
        if contrastRatio(color, background) >= minimum { return color }
        let target = extreme(forBackground: background)
        var low = 0.0
        var high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if contrastRatio(blend(color, toward: target, amount: mid), background) >= minimum {
                high = mid
            } else {
                low = mid
            }
        }
        return blend(color, toward: target, amount: high)
    }

    /// 与背景对比度更高的那个极端色。
    static func extreme(forBackground background: UInt32) -> UInt32 {
        contrastRatio(white, background) >= contrastRatio(black, background) ? white : black
    }

    /// 解析设置里存的十六进制颜色；空串或非法格式返回 nil。
    static func parseHex(_ value: String) -> UInt32? {
        let hex = value.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard [3, 6, 8].contains(hex.count), let int = UInt64(hex, radix: 16) else { return nil }
        let r, g, b: UInt64
        switch hex.count {
        case 3:
            (r, g, b) = ((int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (r, g, b) = (int >> 16, int >> 8 & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        }
        return 0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
    }

    static func contrastRatio(_ first: UInt32, _ second: UInt32) -> Double {
        let a = relativeLuminance(first)
        let b = relativeLuminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func relativeLuminance(_ argb: UInt32) -> Double {
        let (r, g, b) = components(argb)
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static func blend(_ argb: UInt32, toward target: UInt32, amount: Double) -> UInt32 {
        let (r, g, b) = components(argb)
        let (tr, tg, tb) = components(target)
        let amount = min(max(amount, 0), 1)
        return pack(
            r: r + (tr - r) * amount,
            g: g + (tg - g) * amount,
            b: b + (tb - b) * amount
        )
    }

    static func components(_ argb: UInt32) -> (r: Double, g: Double, b: Double) {
        (
            Double((argb >> 16) & 0xFF) / 255,
            Double((argb >> 8) & 0xFF) / 255,
            Double(argb & 0xFF) / 255
        )
    }

    /// 打包为不透明 ARGB，并沿用 `Color.uInt32` 的截断取整。
    static func pack(r: Double, g: Double, b: Double) -> UInt32 {
        0xFF00_0000
            | UInt32(min(max(r, 0), 1) * 255) << 16
            | UInt32(min(max(g, 0), 1) * 255) << 8
            | UInt32(min(max(b, 0), 1) * 255)
    }
}
