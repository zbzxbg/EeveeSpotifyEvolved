// 听歌页的卡拉OK麦克风：一枚 44×44 的透明命中区，只画麦克风字形（没有圆底），
// 贴在**页内歌词**标题行的右端。
//
// 位置的理由：歌词模式下封面缩成 64pt 缩略图、标题挪到它右边，标题行右侧到屏幕右沿
// 那一整段是空的，而且只在歌词模式出现 —— 正好是用户会想跟唱的时刻。不放在
// 歌词正文右边缘：正文居中，那一列会压住文字，还会抢走"点某一行跳转"的触摸。
//
// 三态：
//   · 关闭        `mic.slash`，55% 不透明度；
//   · 准备中      缓冲还没攒满一个窗（约 2 秒）`mic.fill` + 一圈进度弧；
//   · 开启        `mic.fill`，纯白。
//
// 只在 `KaraokeEngine.isAvailable`（iOS 18+ 且装了模型）时出现。模型没装时画一颗
// 点了没反应的键，比不画更糟。
import Foundation
import UIKit

/// 卡拉OK键的点击目标。`UIControl` 的 target/action 要一个 NSObject，
/// 单独一个单例比让 `NowPlayingIOS27` 自己承担更干净。
final class NowPlayingKaraokeTarget: NSObject {
    static let shared = NowPlayingKaraokeTarget()

    @objc func tapped() {
        // `NowPlayingKaraokeButton.toggle` 是 `@MainActor` 的，UI 控件的 target/action
        // 只在主线程来 —— 用仓库既有的 `onMainThreadSync` 把这件事显式表达出来。
        onMainThreadSync { NowPlayingKaraokeButton.toggle() }
    }
}

enum NowPlayingKaraokeButton {

    static let logTag = "[KaraokeButton]"

    /// 键的边长。
    static let side: CGFloat = 44
    /// 离屏幕右沿的距离。
    private static let trailingInset: CGFloat = 12

    private static weak var view: NowPlayingKaraokeControl?

    // MARK: - 摆位置

    /// 把键摆到 `page` 上（幂等）。不满足条件时收掉。
    ///
    /// - Parameters:
    ///   - page: 听歌页根视图。
    ///   - titleRow: 已挪到缩略图右边的标题行（原生那一坨）。用它量右端。
    @MainActor
    static func place(in page: UIView, titleRow: UIView?) {
        guard KaraokeEngine.isAvailable else {
            remove()
            return
        }
        guard let frame = frame(in: page, titleRow: titleRow) else {
            remove()
            return
        }

        let control: NowPlayingKaraokeControl
        if let existing = view, existing.superview === page {
            control = existing
            if control.frame != frame { control.frame = frame }
        } else {
            view?.removeFromSuperview()
            let fresh = NowPlayingKaraokeControl(frame: frame)
            fresh.accessibilityIdentifier = "eevee-npv-karaoke"
            fresh.addTarget(
                NowPlayingKaraokeTarget.shared,
                action: #selector(NowPlayingKaraokeTarget.tapped),
                for: .touchUpInside
            )
            page.addSubview(fresh)
            view = fresh
            control = fresh
            writeDebugLog("[\(logTag)] mic in place at \(frameText(frame))")
        }
        control.refreshAppearance()
        page.bringSubviewToFront(control)
    }

    /// 把键收掉（退出歌词模式 / 开关关闭 / 页面销毁）。
    @MainActor
    static func remove() {
        view?.removeFromSuperview()
        view = nil
    }

    /// 键的落点：标题行的竖直中线、右沿留 `trailingInset`。
    ///
    /// 两条健全性检查（任一不过就不画）：
    /// · 标题行必须已经挪到缩略图右边（`titleRow` 非 nil 且宽度合理）——
    ///   没进歌词模式时标题行横跨整屏，右端那颗键会压到原生控件；
    /// · 落点必须在页面范围内。
    private static func frame(in page: UIView, titleRow: UIView?) -> CGRect? {
        guard let row = titleRow, row.window != nil, row.isDescendant(of: page) else { return nil }
        let rowFrame = row.convert(row.bounds, to: page)
        // 标题行横跨整屏 ⇒ 还在非歌词布局，这时候不放。
        guard rowFrame.width > 0, rowFrame.width < page.bounds.width * 0.8 else { return nil }

        let x = (page.bounds.maxX - side - trailingInset).rounded()
        let y = (rowFrame.midY - side / 2).rounded()
        let rect = CGRect(x: x, y: y, width: side, height: side)
        guard page.bounds.contains(rect) else { return nil }
        return rect
    }

    private static func frameText(_ frame: CGRect) -> String {
        "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))"
    }

    // MARK: - 开关

    @MainActor
    static func toggle() {
        guard KaraokeEngine.isAvailable else { return }
        let next = !KaraokeEngine.isEnabled
        KaraokeEngine.setEnabled(next)
        view?.refreshAppearance()
        writeDebugLog("[\(logTag)] \(next ? "on" : "off")")
    }
}

/// 键本身。自己画，不用 UIButton 的默认样式 —— 这个页面的其它键都是自绘的圆底。
final class NowPlayingKaraokeControl: UIControl {

    private let glyph = UIImageView()
    private let ring = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 只画字形：不铺圆底，背景完全透明（命中区仍是整个 frame）。
        backgroundColor = .clear
        clipsToBounds = false
        isUserInteractionEnabled = true

        // 「准备中」的进度弧：贴在圆底外面一圈，缓冲满了就撤掉。
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.isHidden = true
        layer.addSublayer(ring)

        glyph.contentMode = .center
        glyph.isUserInteractionEnabled = false
        glyph.tintColor = .white
        glyph.frame = bounds
        glyph.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(glyph)

        refreshAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = -4
        ring.frame = bounds
        ring.path = UIBezierPath(
            ovalIn: bounds.insetBy(dx: inset, dy: inset)
        ).cgPath
    }

    /// 按引擎状态刷新图标与颜色。
    func refreshAppearance() {
        let on = KaraokeEngine.isEnabled
        // 只画字形、不铺圆底。`music.mic` 是 Apple Music 那颗斜放的麦克风；
        // 老系统 / 符号缺失时退回 `mic.fill` / `mic.slash`。
        let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        let preferred = UIImage(systemName: "music.mic", withConfiguration: configuration)
        let fallback = UIImage(
            systemName: on ? "mic.fill" : "mic.slash",
            withConfiguration: configuration
        )
        if let image = preferred ?? fallback {
            glyph.image = image.withRenderingMode(.alwaysTemplate)
        }
        glyph.tintColor = UIColor.white.withAlphaComponent(on ? 1.0 : 0.55)
        accessibilityLabel = on ? "Karaoke on" : "Karaoke off"
        accessibilityTraits = on ? [.button, .selected] : [.button]

        // 开着但还没攒够一个窗：画进度弧。这里不做动画，只在刷新时改一段静态弧，
        // 免得在听歌页上多开一个 CADisplayLink。
        let warmingUp = on && !KaraokeEngine.hasSettledAudio
        ring.isHidden = !warmingUp
        ring.strokeEnd = warmingUp ? 0.35 : 1
    }
}
