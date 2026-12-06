import Foundation
import UIKit

/// 长按卡拉OK键展开的面板：一条人声量滑杆 + 一个开关。
///
/// 为什么是面板而不是常驻滑杆：常驻控件要抢听歌页的版面与触摸，而它的锚点在
/// 竖屏与横屏下不是同一个 —— 收藏键在横屏是被按下去的，队列字形在有些设备上
/// 根本不出现，挂上去就是悬空。面板锚在键自己身上，键在哪它就在哪。
///
/// 滑杆直接驱动 `KaraokeEngine.setVocalLevel`：那是我们自己的分离链路（模型在
/// 进程内跑），所以可以连续调。Spotify 自带的掩码那条路只有开/关，不在这条
/// 滑杆上。
///
/// **呈现方式是一层模态浮层**（`.overFullScreen` + 半透明底），不是听歌页里的
/// 子视图。「点面板外收掉」靠的是浮层自己那张全屏底视图，它是窗口最上面的一层，
/// 底视图收到 `.touchUpInside` 就收面板 —— 听歌页的触摸分工（歌词容器的放行区、
/// 页内那几层 relay）碰不到它。挂在页面或窗口上的点击识别器做不到这件事：
/// 那些点击先被上面那一层吃掉。
///
/// ⚠️ 这里**不加** `@available(iOS 18.0, *)`：面板只用 `KaraokeEngine` 的控制接口
/// （开关 / 人声量），那些在低版本上照常存在；真正需要 18 的模型与 worker 已经
/// 在 `KaraokeEngine` 内部按 `#available` 收好，低版本上 `isAvailable` 恒为 false、
/// 面板根本不会被弹出来。
enum KaraokeVocalPanel {

    /// 面板卡片的尺寸。浮层要按它算落点。
    private static let cardSize = CGSize(width: 232, height: 116)

    /// 当前展开的浮层。同一时刻只允许一个。
    private static weak var current: OverlayController?

    /// 在 `host`（键所在的窗口）里弹出面板，位置贴着 `anchor` 的上方。
    ///
    /// 贴着上方而不是下方：键在收藏键上方，它下面就是收藏键与控件条（进度、传输、
    /// 工具行）—— 面板盖过去会让正在放着的歌点不到暂停。上方是歌词正文，调人声量
    /// 的那几秒挡住它不影响操作。
    static func present(from anchor: UIView, in host: UIView) {
        // 上一张还在就**立即**收掉：留着它会让这次 present 撞上一个还没结束的转场。
        if let previous = current {
            current = nil
            previous.dismiss(animated: false)
        }
        let fallback = anchor.window ?? (host as? UIWindow)
        guard let presenter = frontPresenter(fallback: fallback) else { return }
        let overlay = OverlayController(anchor: anchor, cardSize: cardSize)
        overlay.modalPresentationStyle = .overFullScreen
        overlay.modalTransitionStyle = .crossDissolve
        presenter.present(overlay, animated: true)
        current = overlay
    }

    static func dismiss() {
        guard let overlay = current else { return }
        current = nil
        overlay.dismiss(animated: true)
    }

    /// 从窗口根往下取**最上面**那个还没在收起的控制器。
    ///
    /// 不能直接拿 `rootViewController`：听歌页自己可能正被 Spotify 以 modal 形式
    /// 盖着（队列页、分享页），从根上 present 会失败。落点用的是键当前所在的窗口，
    /// 而"谁能 present"用的是前台窗口 —— 两者可以不是同一个窗口。
    private static func frontPresenter(fallback: UIWindow?) -> UIViewController? {
        let window = EntityPageAppearance.frontWindow() ?? fallback
        guard let window, var host = window.rootViewController else { return nil }
        while let presented = host.presentedViewController, !presented.isBeingDismissed {
            host = presented
        }
        return host
    }

    // MARK: - 浮层

    /// 半透明底 + 一张面板卡。底是 `UIControl`，点它就是"点面板外"。
    private final class OverlayController: UIViewController {

        private weak var anchor: UIView?
        private let cardSize: CGSize
        private let dimming = UIControl()
        private let card: PanelView

        init(anchor: UIView, cardSize: CGSize) {
            self.anchor = anchor
            self.cardSize = cardSize
            self.card = PanelView(frame: CGRect(origin: .zero, size: cardSize))
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear

            // 底视图铺满，自己吃点击。半透明而不是全黑：听歌页的封面取色还要透出来。
            dimming.backgroundColor = UIColor.black.withAlphaComponent(0.3)
            dimming.frame = view.bounds
            dimming.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            dimming.addTarget(self, action: #selector(backdropTapped), for: .touchUpInside)
            view.addSubview(dimming)

            view.addSubview(card)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            placeCard()
        }

        @objc private func backdropTapped() {
            KaraokeVocalPanel.dismiss()
        }

        /// 贴着锚点上方；锚点不在了（页面已经拆掉）就摆到中间，别把卡留在一个
        /// 已经没人知道的坐标上。
        private func placeCard() {
            guard let anchor, anchor.window != nil else {
                card.frame = CGRect(
                    x: ((view.bounds.width - cardSize.width) / 2).rounded(),
                    y: ((view.bounds.height - cardSize.height) / 2).rounded(),
                    width: cardSize.width,
                    height: cardSize.height
                )
                return
            }
            let frame = anchor.convert(anchor.bounds, to: view)
            let safe = view.safeAreaInsets
            // 右对齐到键的右沿，再夹进安全区 —— 键本身贴近屏幕右沿，直接居中对齐
            // 会让面板越界。
            let x = max(safe.left + 8,
                        min(frame.maxX - cardSize.width,
                            view.bounds.width - safe.right - cardSize.width - 8))
            var y = frame.minY - cardSize.height - 10
            // 上方放不下时翻到下方。
            if y < safe.top + 8 { y = frame.maxY + 10 }
            card.frame = CGRect(x: x.rounded(), y: y.rounded(),
                                width: cardSize.width, height: cardSize.height)
        }
    }

    // MARK: - 面板

    /// 面板本体：标题 + 人声量滑杆 + 开关。
    private final class PanelView: UIView {

        private let title = UILabel()
        private let slider = UISlider()
        private let valueLabel = UILabel()
        private let toggle = UISwitch()

        override init(frame: CGRect) {
            super.init(frame: frame)
            // 面板是浮层，用系统材质：听歌页底色一直在变（封面取色），
            // 写死一个颜色在某些封面上会糊成一片。
            let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterialDark))
            blur.frame = bounds
            blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            blur.layer.cornerRadius = 14
            blur.layer.cornerCurve = .continuous
            blur.clipsToBounds = true
            addSubview(blur)

            title.text = "karaoke_vocal_panel_title".localized
            title.font = .preferredFont(forTextStyle: .caption1)
            title.textColor = UIColor.white.withAlphaComponent(0.7)

            valueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            valueLabel.textColor = .white
            valueLabel.textAlignment = .right

            // 滑杆的语义：0 = 保留原唱，1 = 人声完全去掉。
            // 与 `KaraokeEngine.setVocalLevel` 的参数方向一致，不做反转 ——
            // 反转会让"拖到右边更干净"这个直觉在代码里也要反着想。
            slider.minimumValue = 0
            slider.maximumValue = 1
            slider.value = KaraokeEngine.currentVocalLevel
            slider.minimumTrackTintColor = .white
            slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
            slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)

            toggle.isOn = KaraokeEngine.isEnabled
            toggle.addTarget(self, action: #selector(toggleChanged), for: .valueChanged)
            // 缩放必须放在约束数组**外面**：数组字面量的元素类型是
            // `NSLayoutConstraint`，赋值语句的类型是 `()`，混进去就编不过。
            toggle.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)

            for view in [title, slider, valueLabel, toggle] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }

            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                title.topAnchor.constraint(equalTo: topAnchor, constant: 12),

                toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                toggle.centerYAnchor.constraint(equalTo: title.centerYAnchor),

                slider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                slider.trailingAnchor.constraint(equalTo: valueLabel.leadingAnchor, constant: -10),
                slider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),

                valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                valueLabel.centerYAnchor.constraint(equalTo: slider.centerYAnchor),
                valueLabel.widthAnchor.constraint(equalToConstant: 40),
            ])

            refreshLabels()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        @objc private func sliderChanged() {
            KaraokeEngine.setVocalLevel(slider.value)
            // 拖到 0 以上就意味着"要用这个功能"，顺手把开关打开 ——
            // 否则用户拖了滑杆却什么都没变，只会以为坏了。
            if slider.value > 0.01, !KaraokeEngine.isEnabled {
                KaraokeEngine.setEnabled(true)
                toggle.setOn(true, animated: true)
            }
            refreshLabels()
            NowPlayingKaraokeButton.refresh()
        }

        @objc private func toggleChanged() {
            KaraokeEngine.setEnabled(toggle.isOn)
            refreshLabels()
            NowPlayingKaraokeButton.refresh()
        }

        private func refreshLabels() {
            let percent = Int((KaraokeEngine.currentVocalLevel * 100).rounded())
            valueLabel.text = "\(percent)%"
            let enabled = KaraokeEngine.isEnabled
            slider.isEnabled = enabled
            slider.alpha = enabled ? 1 : 0.4
            valueLabel.alpha = enabled ? 1 : 0.4
        }
    }
}
