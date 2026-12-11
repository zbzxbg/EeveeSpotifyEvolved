import UIKit

// `CoverPalette` 的 UIKit 一侧：把一张封面缩成像素样本，以及颜色类型之间的互转。
//
// 算法本身在 `CoverPalette.swift`（纯 Foundation，能单测）；这里只做「拿图」这件事。

/// 最近算过的那张封面。
///
/// **强引用**是必要的：否则 `UIImage` 一旦被释放，`===` 可能把下一张图认成同一张（对象地址复用）。
private enum PaletteCache {
    static var image: UIImage?
    static var seed: CoverPalette.RGB?
}

extension CoverPalette {

    /// 把封面缩到 42×42 再取色。
    ///
    /// 为什么不逐点扫原图：一张封面几百上千万像素，逐个转 OKLab 是一次肉眼可见的卡顿；
    /// 而「这块封面的主色」根本不依赖全分辨率 —— 1764 个样本，簇的形状与全图一致。
    /// 同一张图只算一次：`tick` 每 0.6s 就会要一遍。
    static func seed(of image: UIImage) -> RGB? {
        if PaletteCache.image === image { return PaletteCache.seed }
        let result = computeSeed(of: image)
        PaletteCache.image = image
        PaletteCache.seed = result
        return result
    }

    private static func computeSeed(of image: UIImage) -> RGB? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 42
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var samples: [RGB] = []
        samples.reserveCapacity(side * side)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            // 封面基本是不透明的；带透明的边角（有些歌单封面）不计入，免得把底色拉黑。
            guard pixels[index + 3] > 200 else { continue }
            samples.append(RGB(
                red: Double(pixels[index]) / 255,
                green: Double(pixels[index + 1]) / 255,
                blue: Double(pixels[index + 2]) / 255
            ))
        }
        return seed(from: samples)
    }
}

extension CoverPalette.RGB {

    var uiColor: UIColor {
        UIColor(
            red: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: 1
        )
    }

    /// `nil` = 这个 `UIColor` 读不出分量（图案色 / 色彩空间不兼容）。
    init?(_ colour: UIColor) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        guard colour.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        self.init(red: Double(red), green: Double(green), blue: Double(blue))
    }
}
