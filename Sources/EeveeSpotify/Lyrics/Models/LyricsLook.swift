import Foundation

/// 「逐词歌词样式」的一套数值。命名与取值参考 Taurus 的 LyricsLook：
/// 预设同时调字号、行距、模糊、辉光和波浪，而不是只切换某一套渲染器。
struct LyricsLook: Codable, Equatable, Hashable, Sendable {
    var textScale: Double
    var spacingScale: Double
    /// 非焦点行的模糊倍率；0 = 不模糊。
    var blur: Double
    /// 正在唱的字/词的辉光倍率；0 = 不发光。
    var glow: Double
    /// 正在唱的字/词的上抬倍率；0 = 不上抬。
    var wave: Double

    static let appleMusic = Self(
        textScale: 1,
        spacingScale: 1,
        blur: 1,
        glow: 1,
        wave: 1
    )

    static let large = Self(
        textScale: 1.2,
        spacingScale: 1.15,
        blur: 1,
        glow: 1,
        wave: 1
    )

    static let compact = Self(
        textScale: 0.85,
        spacingScale: 0.7,
        blur: 1,
        glow: 1,
        wave: 1
    )

    static let calm = Self(
        textScale: 1,
        spacingScale: 1,
        blur: 0,
        glow: 0,
        wave: 0
    )

    static let vivid = Self(
        textScale: 1.08,
        spacingScale: 1.08,
        blur: 1.4,
        glow: 1.6,
        wave: 1.8
    )

    /// 数值相等才算同一个预设；滑杆的 step 是 0.05，留一点浮点误差。
    func matches(_ other: LyricsLook) -> Bool {
        abs(textScale - other.textScale) < 0.001
            && abs(spacingScale - other.spacingScale) < 0.001
            && abs(blur - other.blur) < 0.001
            && abs(glow - other.glow) < 0.001
            && abs(wave - other.wave) < 0.001
    }
}

enum LyricsLookPreset: String, CaseIterable {
    case appleMusic
    case large
    case compact
    case calm
    case vivid
    /// 只有用户动了字号 / 行距滑杆、数值不再等于任何预设时才会出现。
    case custom

    /// 预设对应的完整样式；`custom` 没有固定值。
    var look: LyricsLook? {
        switch self {
        case .appleMusic: return .appleMusic
        case .large: return .large
        case .compact: return .compact
        case .calm: return .calm
        case .vivid: return .vivid
        case .custom: return nil
        }
    }

    static func matching(_ look: LyricsLook) -> LyricsLookPreset? {
        for preset in allCases {
            guard let candidate = preset.look else { continue }
            if look.matches(candidate) { return preset }
        }
        return nil
    }
}

/// 持久化整份样式。
///
/// 旧版本把字号 / 行距分别存在两个键里；没有新键时从那两个旧值迁移，
/// 第一次写入后只保留新键。读缓存是为了渲染层：每一行每一帧都会问当前样式。
enum LyricsLookStore {
    static let key = "ngzhwm_lyricsLook"
    static let legacyTextScaleKey = "ngzhwm_lyricsTextScale"
    static let legacySpacingScaleKey = "ngzhwm_lyricsLineSpacingScale"

    static var ownedKeys: [String] {
        [key, legacyTextScaleKey, legacySpacingScaleKey]
    }

    private static let textRange: ClosedRange<Double> = 0.8...1.3
    private static let spacingRange: ClosedRange<Double> = 0.7...1.5
    private static let effectRange: ClosedRange<Double> = 0...2

    private static var cached: LyricsLook?

    static var current: LyricsLook {
        if let cached { return cached }
        let loaded = load()
        cached = loaded
        return loaded
    }

    static func set(_ look: LyricsLook) {
        let clamped = LyricsLook(
            textScale: clamp(look.textScale, to: textRange, fallback: 1),
            spacingScale: clamp(look.spacingScale, to: spacingRange, fallback: 1),
            blur: clamp(look.blur, to: effectRange, fallback: 1),
            glow: clamp(look.glow, to: effectRange, fallback: 1),
            wave: clamp(look.wave, to: effectRange, fallback: 1)
        )
        cached = clamped
        if let data = try? JSONEncoder().encode(clamped) {
            UserDefaults.standard.set(data, forKey: key)
        }
        // 第一次写入新键后，旧的字号 / 行距键不再参与，避免下次读回旧值。
        UserDefaults.standard.removeObject(forKey: legacyTextScaleKey)
        UserDefaults.standard.removeObject(forKey: legacySpacingScaleKey)
    }

    /// 恢复默认样式。只清歌词外观自己的键，不碰其他设置。
    static func reset() {
        cached = LyricsLook.appleMusic
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: legacyTextScaleKey)
        UserDefaults.standard.removeObject(forKey: legacySpacingScaleKey)
    }

    /// 重新从磁盘读；设置备份导入 / 整页重置之后由设置页调用。
    static func reload() {
        cached = nil
    }

    private static func load() -> LyricsLook {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(LyricsLook.self, from: data) {
            return LyricsLook(
                textScale: clamp(saved.textScale, to: textRange, fallback: 1),
                spacingScale: clamp(saved.spacingScale, to: spacingRange, fallback: 1),
                blur: clamp(saved.blur, to: effectRange, fallback: 1),
                glow: clamp(saved.glow, to: effectRange, fallback: 1),
                wave: clamp(saved.wave, to: effectRange, fallback: 1)
            )
        }
        // 没有新键：沿用旧版的两档倍率，新增的三种效果按 Apple Music 原值。
        return LyricsLook(
            textScale: storedDouble(forKey: legacyTextScaleKey, fallback: 1, range: textRange),
            spacingScale: storedDouble(forKey: legacySpacingScaleKey, fallback: 1, range: spacingRange),
            blur: 1,
            glow: 1,
            wave: 1
        )
    }

    private static func storedDouble(
        forKey key: String,
        fallback: Double,
        range: ClosedRange<Double>
    ) -> Double {
        guard let number = UserDefaults.standard.object(forKey: key) as? NSNumber else {
            return fallback
        }
        return clamp(number.doubleValue, to: range, fallback: fallback)
    }

    private static func clamp(
        _ value: Double,
        to range: ClosedRange<Double>,
        fallback: Double
    ) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
