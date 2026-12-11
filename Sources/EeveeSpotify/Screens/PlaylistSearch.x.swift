import UIKit

/// 歌单内搜索：**用 Spotify 自己的过滤**，我们只提供输入。
///
/// 这一页本来就有「在此页面上查找」（`Components.Header.UI.Toolbar.SearchField`），但 AM 页头接管
/// 之后它被藏掉了（见 `EntityPageHeader+Playlist` 里那条 `hidPlaylistFind`）。过滤逻辑（哪一行
/// 留下、分组怎么变、空结果怎么画）全在 Spotify 那边，重写一遍等于把它的列表账接过来。
///
/// 所以：把我们输入框的字写进那个隐藏输入框、再 `sendActions(for: .editingChanged)`，
/// 由它去过滤。取消时清空并再发一次，列表原样回来。
enum PlaylistSearch {

    private static weak var spotifyField: UITextField?
    private static weak var spotifyField: UITextField?
    private static weak var bar: PlaylistSearchBar?
    private static weak var button: UIButton?
    private static weak var currentPage: UIView?

    /// 按钮的 target：`addTarget(` 要一个 Objective-C 对象，`PlaylistSearch` 是 enum，
    /// `@objc` 也标不到静态方法上 —— 所以单独拿一个实例转一次手。
    /// 用 `let` 持有：`UIControl` 对 target 是弱引用。
    private static let buttonTarget = PlaylistSearchButtonTarget()

    static var isEnabled: Bool { UserDefaults.playlistSearch }

    /// 页头那一块找到「查找」控件时调一次（它可能还没建出来，所以每拍都可能重调）。
    static func attach(to fieldView: UIView, page: UIView) {
        guard isEnabled else {
            teardown()
            return
        }
        currentPage = page
        if spotifyField == nil {
            spotifyField = textField(in: fieldView)
        }
        installButtonIfNeeded(on: page)
    }

    static func schedule(for page: UIView) {
        guard isEnabled else {
            teardown()
            return
        }
        currentPage = page
        if let searchBar = bar, searchBar.superview !== page { page.addSubview(searchBar) }
        installButtonIfNeeded(on: page)
        if let control = button, control.superview !== page {
            control.removeFromSuperview()
            page.addSubview(control)
        }
        layout(on: page)
    }

    private static func teardown() {
        bar?.removeFromSuperview()
        bar = nil
        button?.removeFromSuperview()
        button = nil
        spotifyField = nil
    }

    // MARK: - 界面

    private static func installButtonIfNeeded(on page: UIView) {
        guard button == nil else { return }
        let size: CGFloat = 30
        let control = UIButton(type: .system)
        control.frame = CGRect(x: page.bounds.width - size - 14, y: 8, width: size, height: size)
        control.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        control.layer.cornerRadius = size / 2
        control.layer.cornerCurve = .continuous
        control.tintColor = .label
        control.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        control.accessibilityLabel = "playlist_search".localized
        buttonTarget.onTap = { showBar() }
        control.addTarget(buttonTarget, action: #selector(PlaylistSearchButtonTarget.tapped), for: .touchUpInside)
        control.autoresizingMask = [.flexibleLeftMargin]
        control.accessibilityIdentifier = "eevee-playlist-search"
        page.addSubview(control)
        button = control
    }

    private static func showBar() {
        guard let page = currentPage else { return }
        let searchBar = bar ?? PlaylistSearchBar()
        if searchBar.superview !== page { page.addSubview(searchBar) }
        layout(on: page)
        searchBar.isHidden = false
        searchBar.onChange = { text in push(text) }
        searchBar.onCancel = { hideBar() }
        bar = searchBar
        searchBar.focus()
    }

    private static func hideBar() {
        push("")
        bar?.isHidden = true
        bar?.endEditing(true)
    }

    private static func layout(on page: UIView) {
        let top = page.safeAreaInsets.top + 6
        let width = max(page.bounds.width - 28, 10)
        button?.frame = CGRect(
            x: page.bounds.width - 44,
            y: top,
            width: 30,
            height: 30
        )
        bar?.frame = CGRect(x: 14, y: top, width: width, height: 38)
    }

    /// 把文字交给 Spotify 那个隐藏输入框并触发它自己的过滤。
    private static func push(_ text: String) {
        guard let field = spotifyField else { return }
        guard field.text != text else { return }
        field.text = text
        field.sendActions(for: .editingChanged)
    }

    private static func textField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        for sub in view.subviews {
            if let found = textField(in: sub) { return found }
        }
        return nil
    }
}

/// 页面上方那条输入框：玻璃胶囊 + 放大镜 + 取消。
final class PlaylistSearchBar: UIView, UITextFieldDelegate {

    private let field = UITextField()
    var onChange: ((String) -> Void)?
    var onCancel: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.14)
        layer.cornerRadius = 19
        layer.cornerCurve = .continuous

        let glyph = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        glyph.tintColor = .secondaryLabel
        glyph.contentMode = .scaleAspectFit
        glyph.frame = CGRect(x: 12, y: 11, width: 16, height: 16)
        addSubview(glyph)

        field.frame = CGRect(x: 34, y: 0, width: 0, height: 38)
        field.placeholder = "playlist_search_placeholder".localized
        field.font = .systemFont(ofSize: 15)
        field.returnKeyType = .search
        field.clearButtonMode = .whileEditing
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.delegate = self
        field.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
        addSubview(field)

        let cancel = UIButton(type: .system)
        cancel.setTitle("playlist_search_cancel".localized, for: .normal)
        cancel.titleLabel?.font = .systemFont(ofSize: 15)
        cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancel.sizeToFit()
        cancel.frame = CGRect(x: bounds.width - cancel.bounds.width - 12, y: 0, width: cancel.bounds.width, height: 38)
        cancel.autoresizingMask = [.flexibleLeftMargin]
        addSubview(cancel)
        cancelButton = cancel
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private weak var cancelButton: UIButton?

    @objc private func editingChanged() {
        onChange?(field.text ?? "")
    }

    @objc private func cancelTapped() {
        field.text = ""
        onCancel?()
    }

    func focus() {
        field.becomeFirstResponder()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cancelWidth = cancelButton?.bounds.width ?? 0
        field.frame = CGRect(
            x: 34,
            y: 0,
            width: max(bounds.width - 34 - cancelWidth - 24, 10),
            height: bounds.height
        )
    }
}

/// 搜索按钮的转接头（见 `PlaylistSearch.buttonTarget`）。
final class PlaylistSearchButtonTarget: NSObject {

    var onTap: (() -> Void)?

    @objc func tapped() {
        onTap?()
    }
}
