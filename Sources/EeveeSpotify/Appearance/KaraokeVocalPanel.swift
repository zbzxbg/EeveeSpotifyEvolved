import Foundation
import UIKit

/// 长按卡拉OK键展开的面板：一条人声量滑杆 + 一个开关。
///
/// 为什么是面板而不是常驻滑杆：常驻控件要抢听歌页的版面与触摸，而它的锚点在
/// 竖屏与横屏下不是同一个 —— 收藏键在横屏是被按下去的，队列字形在有些设备上
/// 根本不出现，挂上去就是悬空。面板挂在键自己身上，键在哪它就在哪，不依赖
/// 任何别的位置。
///
/// 滑杆直接驱动 `KaraokeEngine.setVocalLevel`：那是我们自己的分离链路（模型在
/// 进程内跑），所以可以连续调。Spotify 自带的掩码那条路只有开/关，不在这条
/// 滑杆上。
///
/// 面板自己管生命周期：点面板外、或再点一次键，都收掉。它不进入听歌页的视图
/// 层级管理（不进 `passThrough` 那套），因为面板是浮层，收掉之后不该留下任何
/// 登记。
///
/// 面板挂在 `host`（调用方给的是窗口）上，「点面板外收掉」的识别器也装在那里 ——
/// 见 `PanelView.installOutsideTap(in:)`。
///
/// ⚠️ 这里**不加** `@available(iOS 18.0, *)`：面板只用 `KaraokeEngine` 的控制接口
/// （开关 / 人声量），那些在低版本上照常存在；真正需要 18 的模型与 worker 已经
/// 在 `KaraokeEngine` 内部按 `#available` 收好，低版本上 `isAvailable` 恒为 false、
/// 面板根本不会被弹出来。
enum KaraokeVocalPanel {

    /// 当前展开的面板。同一时刻只允许一个。
    private static weak var current: UIView?

    /// 在 `host` 里弹出面板，位置贴着 `anchor` 的上方。
    ///
    /// 贴着上方而不是下方：键在收藏键上方，它下面就是收藏键与控件条（进度、传输、
    /// 工具行）—— 面板盖过去会让正在放着的歌点不到暂停。上方是歌词正文，调人声量
    /// 的那几秒挡住它不影响操作。
    static func present(from anchor: UIView, in host: UIView) {
        dismiss()

        let anchorFrame = anchor.convert(anchor.bounds, to: host)
        let width: CGFloat = 232
        let height: CGFloat = 116

        // 右对齐到键的右沿，再夹进安全区 —— 键本身贴近屏幕右沿，直接居中对齐
        // 会让面板越界。
        var x = anchorFrame.maxX - width
        x = max(host.safeAreaInsets.left + 8,
                min(x, host.bounds.width - host.safeAreaInsets.right - width - 8))
        var y = anchorFrame.minY - height - 10
        // 上方放不下时翻到下方。
        if y < host.safeAreaInsets.top + 8 {
            y = anchorFrame.maxY + 10
        }

        let panel = PanelView(frame: CGRect(x: x, y: y, width: width, height: height))
        host.addSubview(panel)
        current = panel
        // 「点面板外收掉」必须在面板已经进到宿主之后才装：`superview` 在 `init` 里
        // 还是 nil，那一步挂上去等于没挂。
        panel.installOutsideTap(in: host)
    }

    static func dismiss() {
        current?.removeFromSuperview()
        current = nil
    }

    static var isPresented: Bool { current != nil }

    // MARK: - 面板

    /// 面板本体。不是 `private`：下面的 `UIGestureRecognizerDelegate` 扩展要引用它。
    final class PanelView: UIView {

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

        private weak var outsideTap: UITapGestureRecognizer?

        /// 挂「点面板外收掉」的识别器。**由 `present` 在入宿主之后调**，不能放在
        /// `init` 里：`init` 跑的时候 `superview` 还是 nil。
        ///
        /// 装在宿主（窗口）上、点一次就随面板一起撤；不常驻，免得页面自己那套
        /// 触摸分工每拍都要多走一遍识别。
        func installOutsideTap(in host: UIView) {
            let tap = UITapGestureRecognizer(target: self, action: #selector(hostTapped))
            tap.delegate = self
            host.addGestureRecognizer(tap)
            outsideTap = tap
        }

        deinit {
            if let outsideTap, let view = outsideTap.view {
                view.removeGestureRecognizer(outsideTap)
            }
        }

        @objc private func hostTapped() {
            // 先把自己那枚识别器摘掉再撤面板：识别器由宿主持有，靠 `deinit` 摘是
            // 看释放时机，这里显式收干净。
            if let outsideTap, let view = outsideTap.view {
                view.removeGestureRecognizer(outsideTap)
            }
            KaraokeVocalPanel.dismiss()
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

extension KaraokeVocalPanel.PanelView: UIGestureRecognizerDelegate {
    /// 面板内部的点击不该被"点外面收掉"吃掉。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let touched = touch.view else { return true }
        return !touched.isDescendant(of: self)
    }
}
