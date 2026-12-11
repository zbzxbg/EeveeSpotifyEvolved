import Foundation

/// 封面取色：从封面的像素里挑出「页面底该用的那个颜色」。
///
/// 与「整图求平均」的差别：平均在多色封面上会调出一块谁都不是的灰（红 + 蓝 = 紫灰），主体色
/// 被抹掉。这里先把样本按颜色聚成几个簇，再在 **OKLab** 里按「占比 + 明度偏好 + 色度」给簇打分
/// 挑一个，最后把挑中的颜色搬到目标明度档 —— 全程在 OKLab 里做，色相不会被「压亮度」顺手抹平。
///
/// 为什么不是 HSB：HSB 的明度是「三个分量里最大的那个」，和「白字看不看得清」（相对亮度）
/// 不是一回事；同一句「饱和度 ≤ 0.55、亮度 ≤ 0.07」在不同色相下压出来的观感差很多。
/// OKLab 的 L 是感知明度，色度 a/b 与 L 正交 ⇒「保色相」与「保对比度」可以分开调。
///
/// 纯算法、不碰 UIKit（`CoverPalette+Image.swift` 负责把 `UIImage` 缩成样本），所以能单测。
enum CoverPalette {

    /// 一个 sRGB 颜色（分量 0…1，**sRGB 编码值**，不是线性值）。
    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    /// OKLab 颜色（L 0…1，a/b 约 −0.4…0.4）。
    struct Lab: Equatable {
        var lightness: Double
        var greenRed: Double
        var blueYellow: Double

        var chroma: Double { (greenRed * greenRed + blueYellow * blueYellow).squareRoot() }
    }

    // MARK: - 调参

    /// 直方图格数：每通道 5 bit。
    private static let levels = 32
    /// 两个簇在 OKLab 里的合并半径：比这近的算同一种颜色。
    private static let mergeRadius = 0.10
    /// 挑种子时的「最理想明度」和它的容忍跨度。
    private static let targetLightness = 0.55
    private static let lightnessSpan = 0.6
    /// 色度到这个量就算「有颜色」，再高的部分不再加分（免得只挑霓虹色）。
    private static let chromaReference = 0.12
    /// 定稿：色度先乘这个系数（把被平均掉的颜色还回来一点），再封顶。
    private static let chromaLift = 1.25
    private static let chromaCap = 0.14
    /// 超出 sRGB 时每次降多少色度。
    private static let chromaStep = 0.004

    // MARK: - 取样 → 底色种子

    /// 从一批像素里挑一个「像这一页底色」的颜色；空样本返回 nil。
    static func seed(from samples: [RGB]) -> RGB? {
        guard !samples.isEmpty else { return nil }

        // ① 5-bit 直方图：同格像素累加（存均值，免得把噪点当独立颜色）。
        var buckets: [Int: (count: Double, red: Double, green: Double, blue: Double)] = [:]
        for sample in samples {
            let key = bucketKey(sample)
            var bucket = buckets[key] ?? (count: 0, red: 0, green: 0, blue: 0)
            bucket.count += 1
            bucket.red += sample.red
            bucket.green += sample.green
            bucket.blue += sample.blue
            buckets[key] = bucket
        }

        // ② 按像素数从多到少合并成簇：近色的权重累加，颜色取加权平均。
        var clusters: [(weight: Double, colour: RGB, lab: Lab)] = []
        for bucket in buckets.values.sorted(by: { $0.count > $1.count }) {
            let colour = RGB(
                red: bucket.red / bucket.count,
                green: bucket.green / bucket.count,
                blue: bucket.blue / bucket.count
            )
            let bucketLab = lab(colour)
            if let index = clusters.firstIndex(where: { distance($0.lab, bucketLab) < mergeRadius }) {
                let total = clusters[index].weight + bucket.count
                let previous = clusters[index].colour
                let mixed = RGB(
                    red: (previous.red * clusters[index].weight + colour.red * bucket.count) / total,
                    green: (previous.green * clusters[index].weight + colour.green * bucket.count) / total,
                    blue: (previous.blue * clusters[index].weight + colour.blue * bucket.count) / total
                )
                clusters[index] = (weight: total, colour: mixed, lab: lab(mixed))
            } else {
                clusters.append((weight: bucket.count, colour: colour, lab: bucketLab))
            }
        }

        let totalWeight = clusters.reduce(0.0) { $0 + $1.weight }
        guard totalWeight > 0 else { return nil }

        // ③ 打分：占比是主项，明度离「中段」越远、色度越低，扣得越多。
        var best: RGB?
        var bestScore = -Double.infinity
        for cluster in clusters {
            let lightnessFit = 1 - min(1, abs(cluster.lab.lightness - targetLightness) / lightnessSpan)
            let chromaFit = 0.4 + 0.6 * min(1, cluster.lab.chroma / chromaReference)
            let score = (cluster.weight / totalWeight) * (0.5 + 0.5 * lightnessFit) * chromaFit
            if score > bestScore {
                bestScore = score
                best = cluster.colour
            }
        }
        return best
    }

    // MARK: - 定稿：把种子搬到目标明度

    /// 把种子色压到 `ceiling` 以下，色度乘 `chromaLift` 后封顶；超出 sRGB 就一步步降色度。
    /// 色相保持不变 —— 这就是「底色有颜色、字还看得清」的来由。
    static func fieldColour(seed: RGB, lightness ceiling: Double) -> RGB? {
        let source = lab(seed)
        let lightness = min(source.lightness, ceiling)
        let hue = atan2(source.blueYellow, source.greenRed)
        var chroma = min(source.chroma * chromaLift, chromaCap)
        while chroma > 0 {
            let candidate = Lab(
                lightness: lightness,
                greenRed: chroma * cos(hue),
                blueYellow: chroma * sin(hue)
            )
            if let mapped = colour(candidate) { return mapped }
            chroma = max(0, chroma - chromaStep)
        }
        // 极暗/极亮的种子在 sRGB 里连中性色都要夹：这一档总会落在边界上。
        return colour(Lab(lightness: lightness, greenRed: 0, blueYellow: 0))
    }

    // MARK: - OKLab 换算

    /// sRGB → OKLab（Björn Ottosson 的公开公式）。
    static func lab(_ colour: RGB) -> Lab {
        let red = linear(colour.red)
        let green = linear(colour.green)
        let blue = linear(colour.blue)
        let long = cubeRoot(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let medium = cubeRoot(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let short = cubeRoot(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        return Lab(
            lightness: 0.2104542553 * long + 0.7936177850 * medium - 0.0040720468 * short,
            greenRed: 1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short,
            blueYellow: 0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short
        )
    }

    /// OKLab → sRGB；超出 sRGB 色域时返回 nil（调用方降色度）。
    static func colour(_ lab: Lab) -> RGB? {
        let long = cube(lab.lightness + 0.3963377774 * lab.greenRed + 0.2158037573 * lab.blueYellow)
        let medium = cube(lab.lightness - 0.1055613458 * lab.greenRed - 0.0638541728 * lab.blueYellow)
        let short = cube(lab.lightness - 0.0894841775 * lab.greenRed - 1.2914855480 * lab.blueYellow)
        let red = 4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short
        let green = -1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short
        let blue = -0.0041960863 * long - 0.7034186147 * medium + 1.7076147010 * short
        guard inGamut(red), inGamut(green), inGamut(blue) else { return nil }
        return RGB(red: encoded(red), green: encoded(green), blue: encoded(blue))
    }

    // MARK: - 小工具

    private static func bucketKey(_ colour: RGB) -> Int {
        let red = Int(min(Double(levels - 1), max(0, colour.red * Double(levels))))
        let green = Int(min(Double(levels - 1), max(0, colour.green * Double(levels))))
        let blue = Int(min(Double(levels - 1), max(0, colour.blue * Double(levels))))
        return (red << 10) | (green << 5) | blue
    }

    private static func distance(_ first: Lab, _ second: Lab) -> Double {
        let dLightness = first.lightness - second.lightness
        let dGreenRed = first.greenRed - second.greenRed
        let dBlueYellow = first.blueYellow - second.blueYellow
        return (dLightness * dLightness + dGreenRed * dGreenRed + dBlueYellow * dBlueYellow)
            .squareRoot()
    }

    private static func inGamut(_ component: Double) -> Bool {
        component >= -1e-6 && component <= 1 + 1e-6
    }

    /// sRGB 编码值 → 线性。
    private static func linear(_ component: Double) -> Double {
        let clamped = min(1, max(0, component))
        return clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
    }

    /// 线性 → sRGB 编码值。
    private static func encoded(_ component: Double) -> Double {
        let clamped = min(1, max(0, component))
        return clamped <= 0.0031308
            ? clamped * 12.92
            : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }

    /// 立方根（`pow` 对负底数会 NaN，这里两个方向都要用）。
    private static func cubeRoot(_ value: Double) -> Double {
        value < 0 ? -pow(-value, 1.0 / 3.0) : pow(value, 1.0 / 3.0)
    }

    private static func cube(_ value: Double) -> Double {
        value * value * value
    }
}
