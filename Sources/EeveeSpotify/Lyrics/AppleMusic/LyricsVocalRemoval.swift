import Combine
import Foundation
import UIKit

/// Spotify 自带的人声消除（Karaoke / VocalRemoval）开关。
///
/// 那条链路的入口只有原生全屏歌词页上的一颗按钮。效果本身加在音频管线上
/// （`Creating karaoke audio sink for track …`），不在 UI 上。
///
/// 我们的 Apple Music 风格歌词壳是**盖在**原生页上面的，原生页仍然挂在窗口里、
/// 那颗按钮也还在 —— 所以这里不需要任何私有方法签名，只按无障碍 id 找到它、
/// 发一个 `touchUpInside`，走的就是 Spotify 自己那条掩码管线。
///
/// ⚠️ 那颗按钮有**两个不同的 id**，分别在两个页面上：
/// · `Components.UI.LyricsControlsView.VocalRemovalButton` —— 全屏歌词页的控件条里，
///   旁边还有 `…VocalRemovalVolumeButton`（音量档）与 `…TranslationsButton`。
///   这是**我们壳盖住的那一页**，要用的就是它。
/// · `lyrics-vocal-removal-button` —— 播放器内嵌歌词页的右上角。那一页不在全屏时，
///   而且它是 `hidden` 的 52×32 `Primary`，点它没有效果。
///
/// 只按后者找会**一个都找不到**（壳在的时候那一页根本没上屏），按钮就永远不出现。
/// 所以两个 id 都试，全屏页那个优先。
///
/// 状态只能从控件本身读。原生那颗是 `Tertiary`（Encore 的按钮，不一定是 `UIButton`），
/// 所以按 `UIButton.isSelected` → KVC `selected` → 无障碍 `.selected` 依次试，
/// 全都读不到就当"关"。
final class LyricsVocalRemovalState: ObservableObject {

    static let shared = LyricsVocalRemovalState()

    /// 原生那颗按钮的 id，**按优先级**排：全屏页在前。
    /// 写成常量而不是散在几处，改一次就够。
    private static let identifiers = [
        "Components.UI.LyricsControlsView.VocalRemovalButton",
        "lyrics-vocal-removal-button"
    ]

    /// 这一版 Spotify 上找不找得到那颗按钮。找不到就不画我们的按钮 ——
    /// 画一颗点了没反应的键比不画更糟。
    @Published private(set) var isAvailable = false
    @Published private(set) var isOn = false

    /// 防止"转发 → 动作 → 又转发"成环。与 `WordByWordPlaybackControl` 同一道闸。
    private var isForwardingTap = false

    private init() {}

    /// 找一次、读一次状态。壳出现时、点完之后各调一次。
    ///
    /// 刻意**不放进每帧的 tick**：找控件要遍历整个窗口的视图树，
    /// 每帧一次在听歌页上是几百个节点，白白烧 CPU。
    func refresh() {
        guard let control = Self.findControl() else {
            if isAvailable { isAvailable = false }
            if isOn { isOn = false }
            return
        }
        let selected = Self.isSelected(control)
        if !isAvailable { isAvailable = true }
        if isOn != selected {
            isOn = selected
            writeDebugLog("[VocalRemoval] native state → \(selected ? "on" : "off")")
        }
    }

    /// 点一下原生按钮，然后把状态读回来。
    ///
    /// 掩码是异步接上的（下载 → 建 sink → 生效），状态位不一定在同一个 runloop
    /// 就翻，所以延一拍再读；读不到就保留旧值，不猜。
    func toggle() {
        guard !isForwardingTap else { return }
        guard let control = Self.findControl() else { return }
        isForwardingTap = true
        control.sendActions(for: .touchUpInside)
        isForwardingTap = false
        writeDebugLog("[VocalRemoval] tapped the native button")
        DispatchQueue.main.async { [weak self] in
            self?.refresh()
        }
    }

    // MARK: - 找控件

    private static func findControl() -> UIControl? {
        guard let window = keyWindow else { return nil }
        for identifier in identifiers {
            var matches: [UIControl] = []
            collect(byIdentifier: identifier, in: window, into: &matches)
            if let control = matches.first { return control }
        }
        return nil
    }

    private static func collect(
        byIdentifier identifier: String,
        in view: UIView,
        into result: inout [UIControl]
    ) {
        if let control = view as? UIControl,
           isOnScreen(control),
           !isOwnControl(control),
           control.accessibilityIdentifier == identifier {
            result.append(control)
        }
        for subview in view.subviews {
            collect(byIdentifier: identifier, in: subview, into: &result)
        }
    }

    /// 同一个 id 在树上出现两次：可见的 44×44 `EncoreButton`，和一条 `hidden` 的
    /// 52×32 `Primary`。只认可见、有尺寸的那一颗。
    private static func isOnScreen(_ view: UIView) -> Bool {
        guard view.window != nil, !view.isHidden, view.alpha > 0.01 else { return false }
        return view.bounds.width > 1 && view.bounds.height > 1
    }

    /// 跳过我们自己的壳，否则会找到自己、点自己。
    ///
    /// 判据与 `WordByWordPlaybackControl.isOwnControl` 一致：祖先里挂着
    /// `eevee` 前缀的无障碍 id（我们的 SwiftUI 宿主视图都打这个前缀）。
    private static func isOwnControl(_ view: UIView) -> Bool {
        var node: UIView? = view
        var depth = 0
        while let current = node, depth < 24 {
            if let identifier = current.accessibilityIdentifier,
               identifier.hasPrefix("eevee") {
                return true
            }
            node = current.superview
            depth += 1
        }
        return false
    }

    /// 读选中状态。`EncoreButton` 不一定继承 `UIButton`，所以三条路依次试。
    ///
    /// KVC 那条必须先 `responds(to:)` 探一下：对不存在的 key 直接 `value(forKey:)`
    /// 会抛 ObjC 异常，那是崩溃，不是 nil。
    private static func isSelected(_ control: UIControl) -> Bool {
        if let button = control as? UIButton {
            return button.isSelected
        }
        let selector = NSSelectorFromString("isSelected")
        if control.responds(to: selector),
           let value = control.value(forKey: "selected") as? Bool {
            return value
        }
        return control.accessibilityTraits.contains(.selected)
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }
}
