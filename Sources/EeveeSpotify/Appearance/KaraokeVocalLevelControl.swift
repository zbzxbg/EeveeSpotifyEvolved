// 人声剥离程度的竖直胶囊滑杆。
//
// 语义（与 `KaraokeEngine` 的混音式一致）：**底部 = 原样，顶部 = 人声完全去掉**。
// 引擎那一侧的音量是 1 − fraction（0 = 只剩伴奏，1 = 人声原样），所以拖动时换算一次即可。
//
// 尺寸一律由调用方给的锚点推（竖屏的收藏键 / 横屏的队列字形），不写死页面坐标：
// 宽度 = 锚点宽度夹在上下限内，高度 = 宽度 × 长宽比、再用安全区内的可用高度收窄。
import Foundation
import UIKit

/// 滑杆本体：一个连续曲率的胶囊，填充从底部往上长，拖动直接改引擎的人声音量。
final class KaraokeVocalLevelControl: UIControl {

    /// 轨道（胶囊底）与填充（当前程度）。
    private let track = UIView()
    private let fill = UIView()

    /// 0 = 底部（原样），1 = 顶部（人声全去）。
    private(set) var fraction: CGFloat = 0
    private var dragging = false

    /// 视觉胶囊之外再放宽一点的命中区：胶囊很窄，边缘不好按。
    private static let hitInset: CGFloat = 6

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = [.adjustable]
        accessibilityLabel = "Karaoke vocal removal"

        track.isUserInteractionEnabled = false
        track.layer.cornerCurve = .continuous
        track.clipsToBounds = true
        addSubview(track)

        fill.isUserInteractionEnabled = false
        track.addSubview(fill)

        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        // 胶囊：圆角取短边的一半，连续曲率由 `cornerCurve` 给。
        track.layer.cornerRadius = min(bounds.width, bounds.height) / 2
        layoutFill()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -Self.hitInset, dy: -Self.hitInset).contains(point)
    }

    /// 从引擎当前值刷新外观；拖动中不覆盖用户的手。
    func refresh() {
        if !dragging {
            fraction = 1 - CGFloat(KaraokeEngine.currentVocalLevel)
        }
        let on = KaraokeEngine.isEnabled
        track.backgroundColor = UIColor.white.withAlphaComponent(on ? 0.16 : 0.08)
        fill.backgroundColor = UIColor.white.withAlphaComponent(on ? 1 : 0.35)
        accessibilityValue = "\(Int((fraction * 100).rounded()))%"
        layoutFill()
    }

    // MARK: - 拖动

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        dragging = true
        apply(touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        apply(touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        dragging = false
        sendActions(for: .valueChanged)
        refresh()
    }

    override func cancelTracking(with event: UIEvent?) {
        dragging = false
        refresh()
    }

    // MARK: - 无障碍

    override func accessibilityIncrement() {
        setFraction(fraction + 0.1)
    }

    override func accessibilityDecrement() {
        setFraction(fraction - 0.1)
    }

    // MARK: - 数值

    private func apply(_ touch: UITouch) {
        let height = track.bounds.height
        guard height > 1 else { return }
        let y = touch.location(in: track).y
        setFraction(1 - y / height)
    }

    private func setFraction(_ value: CGFloat) {
        fraction = min(max(value, 0), 1)
        accessibilityValue = "\(Int((fraction * 100).rounded()))%"
        layoutFill()
        // 顶部 = 人声全去 ⇒ 引擎那一侧是 0。
        KaraokeEngine.setVocalLevel(Float(1 - fraction))
    }

    private func layoutFill() {
        let height = (track.bounds.height * fraction).rounded()
        fill.frame = CGRect(
            x: 0,
            y: track.bounds.height - height,
            width: track.bounds.width,
            height: height
        )
    }
}

/// 滑杆的落点：竖屏挂在收藏键上方，横屏挂在队列字形下方。
///
/// 尺寸与间隙都从锚点的框推（见 `place`），所以换机型 / 转屏 / 换页面都不需要改这里。
enum KaraokeVocalLevelSlider {

    static let logTag = "[KaraokeLevel]"

    /// 宽度夹在下限与上限之间：太窄拖不动，太宽会压到旁边。
    private static let minimumWidth: CGFloat = 24
    private static let maximumWidth: CGFloat = 64
    /// 胶囊的高宽比；实际高度再用安全区内的可用空间收窄。
    private static let heightRatio: CGFloat = 3
    /// 太矮就没有线性拖动范围了，宁可这一帧不显示。
    private static let minimumHeight: CGFloat = 88
    /// 与锚点之间的间隙 = 宽度的这个比例。
    private static let gapRatio: CGFloat = 0.25
    /// 离页面安全区边缘的呼吸距离。
    private static let edgeInset: CGFloat = 8

    private static weak var view: KaraokeVocalLevelControl?

    /// 已经摆在 `page` 上的那一颗（给歌词容器的放行区用）。
    @MainActor
    static func existing(in page: UIView) -> UIView? {
        guard let control = view, control.superview === page else { return nil }
        return control
    }

    @MainActor
    static func place(in page: UIView, above anchor: UIView) {
        place(in: page, anchor: anchor, below: false)
    }

    @MainActor
    static func place(in page: UIView, below anchor: UIView) {
        place(in: page, anchor: anchor, below: true)
    }

    @MainActor
    static func remove() {
        view?.removeFromSuperview()
        view = nil
    }

    @MainActor
    private static func place(in page: UIView, anchor: UIView, below: Bool) {
        guard KaraokeEngine.isAvailable, KaraokeEngine.isEnabled else {
            remove()
            return
        }
        guard anchor.window != nil, anchor.isDescendant(of: page) else {
            remove()
            return
        }
        let anchorFrame = anchor.convert(anchor.bounds, to: page)
        guard anchorFrame.width > 1, anchorFrame.height > 1 else {
            remove()
            return
        }

        let side = min(max(anchorFrame.width, minimumWidth), maximumWidth)
        let gap = (side * gapRatio).rounded()
        let safe = page.safeAreaInsets
        let limitTop = safe.top + edgeInset
        let limitBottom = page.bounds.height - safe.bottom - edgeInset
        let wanted = (side * heightRatio).rounded()

        let height: CGFloat
        let y: CGFloat
        if below {
            height = min(wanted, limitBottom - (anchorFrame.maxY + gap))
            y = anchorFrame.maxY + gap
        } else {
            height = min(wanted, (anchorFrame.minY - gap) - limitTop)
            y = anchorFrame.minY - gap - height
        }
        guard height >= minimumHeight else {
            remove()
            return
        }

        let x = min(
            max(anchorFrame.midX - side / 2, safe.left + edgeInset),
            page.bounds.width - safe.right - edgeInset - side
        )
        let frame = CGRect(
            x: x.rounded(),
            y: y.rounded(),
            width: side,
            height: height.rounded()
        )

        let control: KaraokeVocalLevelControl
        if let existing = view, existing.superview === page {
            control = existing
            if control.frame != frame { control.frame = frame }
        } else {
            view?.removeFromSuperview()
            let fresh = KaraokeVocalLevelControl(frame: frame)
            fresh.accessibilityIdentifier = "eevee-npv-karaoke-level"
            page.addSubview(fresh)
            view = fresh
            control = fresh
            writeDebugLog(
                "[\(logTag)] slider in place at \(Int(frame.minX)),\(Int(frame.minY))"
                    + " \(Int(frame.width))×\(Int(frame.height))"
            )
        }
        control.refresh()
        page.bringSubviewToFront(control)
    }
}
