import UIKit

/// 歌单页右缘的 A–Z 索引条。
///
/// 为什么按"滚动位置探测"而不是"行表"：这一页的列表是 Spotify 的 `ListUXPlatform`，
/// 它把行拆成 element 视图、外面套几层 cell，我们既拿不到整份行表、也不该去代理它的
/// 数据源（改数据源等于把换页、懒加载、diffable 的账都接过来）。
/// 所以只做一件事：**按字母二分内容偏移** —— 滚到某个位置，读视口顶上那一行是什么字，
/// 再收敛到目标字母的第一行。这一条对"一行一个 cell"和"section 里嵌一段行"都成立。
enum PlaylistAlphaIndex {

    /// 索引条本身（懒建，挂到页面上，换页不动它）。
    private static weak var bar: PlaylistAlphaIndexBar?
    private static weak var currentPage: UIView?
    private static weak var currentScroller: UIScrollView?
    private static let indexWidth: CGFloat = 22

    /// 页面每一拍都会调：列表够长才画，换页时重建。
    static func schedule(for page: UIView) {
        guard UserDefaults.playlistAlphaIndex else {
            hide()
            return
        }
        guard let scroller = longScroller(in: page) else {
            hide()
            return
        }
        currentPage = page
        currentScroller = scroller

        let indexBar = bar ?? PlaylistAlphaIndexBar()
        indexBar.onPick = { letter in jump(to: letter, in: scroller) }
        if indexBar.superview !== page { page.addSubview(indexBar) }
        let size = PlaylistAlphaIndexBar.size
        indexBar.frame = CGRect(
            x: page.bounds.width - size.width - 2,
            y: (page.bounds.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
        indexBar.isHidden = false
        bar = indexBar
    }

    static func hide() {
        bar?.isHidden = true
        currentScroller = nil
    }

    /// 认列表：页面里**最长的那个** UIScrollView（内容高至少是视口的 3 倍）。
    ///
    /// 不按类名认（`UICollectionView` / `UITableView` 两版都可能在），也不认"第一个"——
    /// 页头自己也有滚动视图。
    private static func longScroller(in page: UIView) -> UIScrollView? {
        var best: UIScrollView?
        var bestRatio: CGFloat = 3
        func walk(_ view: UIView, depth: Int) {
            if depth > 12 { return }
            if let scroll = view as? UIScrollView, scroll.bounds.height > 40 {
                let ratio = scroll.contentSize.height / max(scroll.bounds.height, 1)
                if ratio > bestRatio {
                    bestRatio = ratio
                    best = scroll
                }
            }
            for sub in view.subviews { walk(sub, depth: depth + 1) }
        }
        walk(page, depth: 0)
        return best
    }

    // MARK: - 跳转

    /// 跳到该字母的第一行：对内容偏移做二分，比较"视口顶上那一行"的首字母。
    private static func jump(to letter: String, in scroller: UIScrollView) {
        let visible = scroller.bounds.height
        let maximum = max(scroller.contentSize.height + scroller.adjustedContentInset.bottom - visible, 0)
        guard maximum > 0 else { return }

        var low: CGFloat = 0
        var high = maximum
        var answer = maximum
        // 9 次足够覆盖 500 行（每次砍一半）；探到的位置读不到文字就停在上一档，
        // 不再往下细分 —— 读不到时继续二分只会把用户丢到随机位置。
        for _ in 0 ..< 9 {
            let mid = (low + high) / 2
            scroller.setContentOffset(CGPoint(x: scroller.contentOffset.x, y: mid), animated: false)
            scroller.layoutIfNeeded()
            guard let first = topLetter(in: scroller) else { break }
            if first >= letter {
                answer = mid
                high = mid
            } else {
                low = mid
            }
            if high - low <= visible * 0.5 { break }
        }

        scroller.setContentOffset(
            CGPoint(
                x: scroller.contentOffset.x,
                y: min(max(answer - 8, 0), maximum)
            ),
            animated: true
        )
    }

    /// 视口**顶上那一行**的首字母。
    ///
    /// 取文字有两档：先找 UILabel / UIButton 标题（Spotify 的列表多数仍是 UIKit），
    /// 找不到就退到"顶部那一格里最靠上的 accessibilityLabel"（SwiftUI 画的 element 只有
    /// 无障碍标签，文字不在 UILabel 里）。两档都读不到就返回 nil —— 那时跳转停在原处，
    /// 不会把用户丢到别的地方。
    private static func topLetter(in scroller: UIScrollView) -> String? {
        let top = scroller.contentOffset.y + 44
        let bottom = scroller.contentOffset.y + scroller.bounds.height - 60
        var best: (y: CGFloat, text: String)?

        func consider(_ view: UIView, text: String?) {
            guard let text, !text.isEmpty else { return }
            let frame = view.convert(view.bounds, to: scroller)
            guard frame.minY >= top, frame.minY <= bottom, frame.height >= 8 else { return }
            if best == nil || frame.minY < best!.y { best = (frame.minY, text) }
        }

        func walk(_ view: UIView, depth: Int) {
            if depth > 14 || view.isHidden || view.alpha < 0.05 { return }
            if let label = view as? UILabel {
                consider(view, text: label.text)
            } else if let field = view as? UITextField {
                consider(view, text: field.text)
            } else if let button = view as? UIButton {
                consider(view, text: button.titleLabel?.text)
            }
            for sub in view.subviews { walk(sub, depth: depth + 1) }
        }
        walk(scroller, depth: 0)
        if let best { return indexKey(for: best.text) }

        // 第二档：顶部那一格的无障碍标签。
        let band = top ... top + 80
        func walkCells(_ view: UIView, depth: Int) -> String? {
            if depth > 12 || view.isHidden || view.alpha < 0.05 { return nil }
            if view is UICollectionViewCell || view is UITableViewCell {
                let frame = view.convert(view.bounds, to: scroller)
                if frame.minY >= band.lowerBound - 40, frame.minY <= band.upperBound {
                    let label = view.accessibilityLabel ?? ""
                    if !label.isEmpty { return label }
                }
            }
            for sub in view.subviews {
                if let found = walkCells(sub, depth: depth + 1) { return found }
            }
            return nil
        }
        if let label = walkCells(scroller, depth: 0) { return indexKey(for: label) }
        return nil
    }

    /// 首字母 → 索引键：拉丁字母归 A–Z，其余（中日韩等）一律归 `#`。
    static func indexKey(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return nil }
        let upper = String(first).uppercased()
        if upper >= "A", upper <= "Z", upper.unicodeScalars.first.map({ $0.isASCII }) == true {
            return upper
        }
        return "#"
    }
}

/// 索引条本体：竖排 A–Z + `#` 的玻璃胶囊。拖动时高亮当前字母。
///
/// 用 `draw(_:)` 画 27 个字母而不是 27 个 `UILabel`：它会跟着页面每一拍重排，
/// 视图越多越容易在滚动时掉帧。
final class PlaylistAlphaIndexBar: UIView {

    private static let letters: [String] = (0 ..< 26).map {
        String(UnicodeScalar(UInt8(65 + $0)))
    } + ["#"]
    private static let rowHeight: CGFloat = 13
    private static let width: CGFloat = 22
    private static let verticalPadding: CGFloat = 6

    static var size: CGSize {
        CGSize(width: width, height: CGFloat(letters.count) * rowHeight + verticalPadding * 2)
    }

    /// 选了一个字母。
    var onPick: ((String) -> Void)?

    private var highlighted: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.10)
        layer.cornerRadius = Self.width / 2
        layer.cornerCurve = .continuous
        isOpaque = false
        isUserInteractionEnabled = true
        accessibilityLabel = "playlist_alpha_index".localized
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        addGestureRecognizer(pan)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func handleTap() {
        // 轻点默认跳到 A：这一条上没有"点空白"的概念，点哪都先给一个确定行为。
        pick(index: 0)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: self)
        switch gesture.state {
        case .began, .changed:
            pick(index: index(at: point))
        default:
            highlighted = nil
            setNeedsDisplay()
        }
    }

    private func index(at point: CGPoint) -> Int {
        let relative = point.y - Self.verticalPadding
        let index = Int(floor(relative / Self.rowHeight))
        return min(max(index, 0), Self.letters.count - 1)
    }

    private func pick(index: Int) {
        guard index >= 0, index < Self.letters.count else { return }
        if highlighted != index {
            highlighted = index
            setNeedsDisplay()
        }
        onPick?(Self.letters[index])
    }

    override func draw(_ rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        for (index, letter) in Self.letters.enumerated() {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 9, weight: index == highlighted ? .bold : .semibold),
                .foregroundColor: UIColor.label.withAlphaComponent(index == highlighted ? 1 : 0.55),
                .paragraphStyle: paragraph,
            ]
            let row = CGRect(
                x: 0,
                y: Self.verticalPadding + CGFloat(index) * Self.rowHeight,
                width: bounds.width,
                height: Self.rowHeight
            )
            (letter as NSString).draw(in: row, withAttributes: attributes)
        }
    }
}
