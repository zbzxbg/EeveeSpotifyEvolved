import UIKit

/// **歌单页那排 setting pill** —— 藏掉它。
///
/// 那排是 Spotify 自己的东西，AM 里没有：
/// ```
/// 歌单页    ┌ + 添加 ┐ ┌ ≡ 编辑 ┐ ┌ ↕ 排序 ┐ ┌ ✎ 姓名和详情 ┐      ← 149
/// ```
///
/// 纪律：
/// · **记原值**（`wasHidden`），关开关 / 换页时 `restore` 原样写回 —— 与 `EntityPageAppearance` 其余十处同一个形状；
/// · 每拍有界，页面上没有这排时**什么都不做**；
/// · ⚠️ 藏的是**视图**，不是列表里的行高 ⇒ 若 Spotify 把这一排算进页头高度，藏完会留一条空档。
///
/// **判据的优先级（9.2.10 真机日志）**：
/// 1. **`PlaylistCuration.*` 的 id** —— 最稳。AddButton / SelectButton 在真机上是
///    `ToolbarChipControl`（78×32，y=507），中间几颗没有可读文字 ⇒ 先把 id 命中的控件都收出来，
///    再收它们各自的"那一排"祖先（宽 ≥ 200、高 ≤ 80 的容器）。**不再按"凑够 5 个文字"或
///    "凑够几颗 pill"提前退出**：那两条一旦先撞上页头工具栏的「排序」或列表里同名标签，
///    就会把整趟扫描提前结束，真正的 pill 反而一颗也到不了（上一版在第二页/滚动后就是
///    这样空扫的）。
/// 2. **文字兜底**（编辑 / 姓名和详情 / 排序 …）—— 只扫**页根**，而且**排除页头的
///    `Components.Header.UI.Toolbar.*`**：那条 382×36 的搜索/排序工具条是 4e4b1ec7 特意恢复的，
///    尺寸和 pill 行一模一样、也有「排序」两个字；不排除就会把它当成 pill 行藏掉。
///    有 id 命中时，文字兜底只收和 id 行同一水平带上的那些，免得误伤列表里的同名控件。
/// 3. `ToolbarChipCollectionView` 类名（9.2.2 的中间几颗没有 id、也没有可读文字）；
///    同一份逻辑保留，仍然排除页头工具栏。
///
/// 「喜欢的歌曲」那排 tags chips **不再动**：旧判据 `Toolbar_Core.ToolbarChip*` 属于搜索 / 资料库的工具条，不是它；后来加的形状兜底（≥4 颗、自己那段文字 ≤6 字的 `UIControl`）在真机上也没命中过。与其继续猜类名，那半边判据已删干净 —— 本文件现在**只管歌单页那排 pill**。
enum EntityPageCurationHide {

    /// 那排 pill 的模块前缀。
    private static let identifierMarkers = [
        "PlaylistCuration",
        "CurationActionsToolbar",
    ]

    /// 文字兜底用的**本地化 key**（不是自然语言文字）。
    ///
    /// 9.2.10 IPA 的 `SPTStrings.bundle/Assets.car` 里（`_i18n.KEYS`）逐字有这些 key；
    /// 74 个 locale 都有对应译文（`_i18n.<locale>`），包括当前中文 / 英文 / 日文之外的全部语言。
    /// 标题运行时从 Spotify 自己的 strings bundle 按当前语言取，所以不要在这里写死
    /// "添加 / add / 追加" 之类的字面 —— 例如 9.2.10 的日文实际是「並べ替え」「名前＆詳細」，
    /// 旧的「並び替え / 名前と詳細」根本对不上。
    private static let textMarkerKeys: [String] = [
        // Add（"添加" / "Add" / "追加"）
        "PlaylistCuration_ECMKit:sPlaylistAddMediaButtonTitle",
        // Edit（"编辑" / "Edit" / "編集"）—— CurateContext 与 PlaylistEditing 两个模块各一份
        "ListUXPlatformConsumers_CurateContextPluginImpl:sPlaylistCurationToolbarEditButtonTitle",
        "PlaylistEditing_EditToolbarPluginImpl:sPlaylistCurationToolbarEditButtonTitle",
        // Name & details（"姓名和详情" / "Name & details" / "名前＆詳細"）
        "ListUXPlatformConsumers_CurateContextPluginImpl:sPlaylistCurationToolbarEditDetailsButtonTitle",
        "PlaylistEditing_NameAndDetailsToolbarPluginImpl:sPlaylistCurationToolbarEditDetailsButtonTitle",
        // Reorder / Sort（都可能是「排序 / 並べ替え」）
        "ListUXPlatformConsumers_CurateContextPluginImpl:sPlaylistCurationToolbarReorderButtonTitle",
        "PlaylistEditing_EditToolbarPluginImpl:sPlaylistCurationToolbarReorderButtonTitle",
        "ListUXPlatformConsumers_CurateContextPluginImpl:sPlaylistCurationToolbarSortButtonTitle",
    ]

    /// 文字兜底：那一排 pill 的标题（**整串相等**，见文件头），从 Spotify 的
    /// `SPTStrings.bundle` 按当前语言现取并转小写。
    ///
    /// Bundle 读不到时是**空集**，不会退回到自然语言表 —— 还有 id（主路）和类名两条
    /// 语言无关的判据。只比视图自己的那段文字，不进子树 —— 进子树会把整行/整页的文字带回来。
    private static let textMarkers: Set<String> = {
        var markers = Set<String>()
        var bundle = Bundle(path: Bundle.main.bundlePath + "/SPTStrings.bundle")
        if bundle == nil { bundle = Bundle(identifier: "com.spotify.SPTStrings") }
        if let bundle {
            for key in textMarkerKeys {
                let value = bundle.localizedString(forKey: key, value: "", table: nil)
                if !value.isEmpty, value != key {
                    markers.insert(value.lowercased())
                }
            }
        }
        writeDebugLog(
            "[PageRepaint] curation pill titles — SPTStrings bundle "
                + (bundle == nil ? "MISSING" : "loaded")
                + ", \(markers.count) title(s) from \(textMarkerKeys.count) key(s)"
        )
        return markers
    }()

    /// 页头恢复的搜索 / 排序工具条（`Components.Header.UI.Toolbar.Content` /
    /// `Toolbar.Button` / `Toolbar.SearchField` …）。它和 pill 行同为 382×36，而且
    /// 「排序」也命中文字判据 ⇒ 整支排除，绝不能当 pill 行藏掉。
    private static let headerToolbarPrefix = "Components.Header.UI.Toolbar"

    /// 每一拍的扫描上限。页根下先排着整个列表（可见 cell 各自一棵子树）⇒ 原来的 3000 在长
    /// 歌单上可能还没走到 pill 行；给到 5000，仍是亚毫秒级。**一趟 DFS 同时收三种候选**，
    /// 不再因为页头那一趟先撞上文字而提前退出或重复扫三遍。
    private static let maxNodes = 5000

    /// 单趟最多收几颗候选控件（一排 5~6 颗，留一倍余量）。
    private static let targetLimit = 12

    /// 一个被我们藏掉的视图。
    ///
    /// ⚠️ 用 **class** 而不是 struct：`weak var` 不能写在 struct 里（编译器直接报错），
    /// 而这里必须用弱引用 —— 否则换页之后这些记录会把上一页的整棵子树吊住。
    private final class Hidden {
        weak var view: UIView?
        let wasHidden: Bool

        init(view: UIView) {
            self.view = view
            self.wasHidden = view.isHidden
        }
    }

    private static var hidden: [Hidden] = []
    private static var didReport = false

    /// 空扫诊断：每页只报一次，带上"候选 id / 短文字" —— 下一次日志能直接指认那排 pill 的类名或 id。
    private static weak var emptyPage: UIView?
    private static var emptyPasses = 0
    private static var didReportEmpty = false

    // MARK: - 入口
    //
    // 每拍调一次。只在专辑 / 歌单页上由 `EntityPageAppearance.tick` 调用。
    static func apply(to page: UIView) {
        guard page.window != nil else { return }

        let targets = curationTargets(in: page)
        guard !targets.isEmpty else {
            noteEmptyPass(on: page)
            return
        }

        for view in targets where !hidden.contains(where: { $0.view === view }) {
            hidden.append(Hidden(view: view))
        }
        for view in targets where !view.isHidden {
            view.isHidden = true
        }

        guard !didReport else { return }
        didReport = true
        let described = targets.map { view -> String in
            let frame = view.convert(view.bounds, to: page)
            let size = "\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
            let identifier = view.accessibilityIdentifier ?? "-"
            return "\(NSStringFromClass(type(of: view)))@\(size) id=\(identifier)"
        }
        // ⚠️ 不要在这条字符串的插值里写引号：`swift_member_check.py` 的去字符串扫描器会提前收尾。
        let joined = described.joined(separator: " | ")
        writeDebugLog(
            "[PageRepaint] hid \(targets.count) chrome row(s) the AM look does not have"
                + " (playlist pills): \(joined)"
        )
    }

    /// 关开关 / 换页 / 离开实体页时原样写回。
    static func restore() {
        for record in hidden {
            record.view?.isHidden = record.wasHidden
        }
        hidden.removeAll()
        emptyPage = nil
        emptyPasses = 0
        didReportEmpty = false
    }

    // MARK: - 目标

    /// 这一拍要藏的那些视图。
    ///
    /// id 命中是主判据；文字与类名是兜底。任何一路找到的目标都要先过 `prune`：
    /// 排除页头工具栏、排除整页/整块容器、被祖先盖住的子孙只留祖先。
    private static func curationTargets(in page: UIView) -> [UIView] {
        var marked: [UIView] = []
        var labelled: [UIView] = []
        var rows: [UIView] = []
        collect(in: page, limit: maxNodes, marked: &marked, labelled: &labelled, rows: &rows)

        // 9.2.10 的中间几颗（编辑 / 姓名和详情 / 排序）没有 id（或者没有可读文字）；文字
        // 兜底把它们所在的行一并收出来。有 id 命中时只收与 id 同一水平带上的标签
        // （±60pt）：页头工具栏那条「排序」不在这个带里，列表里的同名标签也不会被带上。
        let anchors = marked.map { $0.convert($0.bounds, to: page) }
        let filteredLabelled = anchors.isEmpty ? labelled : labelled.filter { view in
            let rect = view.convert(view.bounds, to: page)
            return anchors.contains { abs($0.midY - rect.midY) <= 60 }
        }

        var targets: [UIView] = []
        for view in marked {
            targets.append(rowTarget(for: view, in: page))
        }
        for view in filteredLabelled {
            targets.append(rowTarget(for: view, in: page))
        }

        // 9.2.2 的容器类名兜底。只在前面两路都没找到东西时用，免得误伤别的 chip 行。
        if targets.isEmpty { targets.append(contentsOf: rows) }

        // 最后一道：文字之间凑共同祖先（页头工具栏已排除，不会把 382×36 的工具条当行）。
        if targets.isEmpty, marked.count + filteredLabelled.count >= 2,
           let row = commonAncestor(of: marked + filteredLabelled) {
            targets.append(row)
        }

        return prune(targets, in: page)
    }

    /// 去掉被祖先包住的、页头工具栏里的、以及高得不像"一排"的容器（绝不藏整页 / 整块列表）。
    private static func prune(_ targets: [UIView], in page: UIView) -> [UIView] {
        var result: [UIView] = []
        for view in targets {
            guard view !== page else { continue }
            guard view.bounds.height > 1, view.bounds.height <= 200 else { continue }
            // 页根（或装着页根的容器）绝不碰。
            if page.isDescendant(of: view) { continue }
            if result.contains(where: { view === $0 || view.isDescendant(of: $0) }) { continue }
            result.append(view)
        }
        // 后加入的祖先把先加入的子孙收掉（marked 可能同时含 Row 容器与里面的 chip）。
        return result.filter { view in
            !result.contains(where: { other in other !== view && view.isDescendant(of: other) })
        }
    }

    /// 一颗 pill 控件 → 它所在的那一整排。控件自己就是整排容器（宽 ≥ 200）时用它自己；
    /// 否则往上找第一个"宽 ≥ 200、高 ≤ 80"的祖先（真机 382×36 的容器）。找不到就退回控件本身。
    private static func rowTarget(for view: UIView, in page: UIView) -> UIView {
        if view.bounds.width >= 200, view.bounds.height > 1, view.bounds.height <= 80 {
            return view
        }
        var node: UIView? = view.superview
        var fallback: UIView?
        var depth = 0
        while let current = node, current !== page, depth < 8 {
            let height = current.bounds.height
            let width = current.bounds.width
            if height > 1, height <= 80, width >= 200 {
                return current
            }
            if fallback == nil, height > 1, height <= 200, width >= 200 {
                fallback = current
            }
            node = current.superview
            depth += 1
        }
        return fallback ?? view
    }

    // MARK: - 扫描

    /// 单趟深度优先，同时收三种候选，**不按数量提前退出**：
    /// · `marked` —— `PlaylistCuration*` / `CurationActionsToolbar*` 的 id（主判据）；
    /// · `labelled` —— 文字整串命中的 pill（页头工具栏里的不算）；
    /// · `rows` —— `ToolbarChipCollectionView` 容器（9.2.2 的兜底，页头工具栏里的不算）。
    ///
    /// 上一版在 `labelled.count >= 6` 或 `marked.count >= 4` 时就 return：长歌单 + 恢复后的
    /// 页头工具条会让它在真正到达 pill 之前用完名额 ⇒ 空扫；把文字和 id 分到两趟又会
    /// 让前一趟的文字占满后一趟的名额。现在一趟收齐，名额分别记，谁先到都不影响别的。
    private static func collect(
        in root: UIView,
        limit: Int,
        marked: inout [UIView],
        labelled: inout [UIView],
        rows: inout [UIView]
    ) {
        var stack: [UIView] = [root]
        var visited = 0
        while let view = stack.popLast(), visited < limit {
            visited += 1
            if isMarked(view) {
                if marked.count < targetLimit { marked.append(view) }
            } else if isRowChrome(view), !isInsideHeaderToolbar(view) {
                if rows.count < targetLimit { rows.append(view) }
                continue
            } else if view.bounds.height > 1, view.bounds.height <= 80,
                      let text = ownText(of: view), textMarkers.contains(text),
                      !isInsideHeaderToolbar(view) {
                if labelled.count < targetLimit { labelled.append(view) }
                continue
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
    }

    // MARK: - 判据

    /// 那排 pill 的容器类名。
    ///
    /// 9.2.2 上中间三颗既没有 id、文字也读不到，只有这一条能整排收掉 ——
    /// 而且它和 `Toolbar_Core` 那批搜索 / 资料库的 chip 不是同一个类。
    private static let rowClassNameMarker = "ToolbarChipCollectionView"

    /// 类名命中那排 pill 的容器。只认高度像"一排"的：同名的外层容器也可能出现。
    private static func isRowChrome(_ view: UIView) -> Bool {
        let className = NSStringFromClass(type(of: view))
        guard className.contains(rowClassNameMarker) else { return false }
        return view.bounds.height > 1 && view.bounds.height <= 200
    }

    private static func isMarked(_ view: UIView) -> Bool {
        let identifier = view.accessibilityIdentifier ?? ""
        guard identifierMarkers.contains(where: { identifier.contains($0) }) else { return false }
        // 只收"一排"那么高的东西：真机里那排是 44~64pt；id 若落在页头容器上就别动。
        return view.bounds.height > 1 && view.bounds.height <= 200
    }

    /// 这个视图（或它的祖先）是不是页头那条恢复出来的搜索 / 排序工具条。
    private static func isInsideHeaderToolbar(_ view: UIView) -> Bool {
        var node: UIView? = view
        while let current = node {
            if let identifier = current.accessibilityIdentifier,
               identifier.contains(headerToolbarPrefix) {
                return true
            }
            node = current.superview
        }
        return false
    }

    /// 只取**控件自己**那一段文字（不进子树）—— 进子树会把整行/整页的文字都带回来。
    ///
    /// 不限定 `UIControl`：Encore 的 pill 有的只是带 `accessibilityLabel` 的普通视图 /
    /// `UILabel`，按 `UIControl` 收会一颗都命不中（那排 pill 露着的一条来路）。
    private static func ownText(of view: UIView) -> String? {
        var raw = view.accessibilityLabel ?? ""
        if raw.isEmpty, let button = view as? UIButton {
            raw = button.title(for: .normal) ?? button.title(for: .selected) ?? ""
        }
        if raw.isEmpty, let label = view as? UILabel {
            raw = label.text ?? ""
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.isEmpty ? nil : text
    }

    /// 几颗控件**共同**的那一层（往上找，要求它装得下全部、而且自己也不高）。
    private static func commonAncestor(of views: [UIView]) -> UIView? {
        guard let first = views.first else { return nil }
        var node: UIView? = first
        var depth = 0
        while let current = node, depth < 8 {
            let holdsAll = views.allSatisfy { $0 === current || $0.isDescendant(of: current) }
            if holdsAll, current.bounds.height > 1, current.bounds.height <= 200 {
                return current
            }
            node = current.superview
            depth += 1
        }
        return nil
    }

    // MARK: - 空扫诊断

    /// 连续 5 拍（≈3s）都没找到 —— 报一次候选，下一次日志能直接指认。
    ///
    /// 只在**真的空扫**时多走两趟有界 DFS，正常页面（找到就 return）一个字节都不多花。
    private static func noteEmptyPass(on page: UIView) {
        if emptyPage !== page {
            emptyPage = page
            emptyPasses = 0
            didReportEmpty = false
        }
        guard !didReportEmpty else { return }
        emptyPasses += 1
        guard emptyPasses >= 5 else { return }
        didReportEmpty = true

        let ids = sampleIdentifiers(in: page, fragments: ["Curation", "Toolbar"], limit: 6)
        let texts = sampleShortTexts(in: page, limit: 8)
        // 专辑页**本来就没有**这排 pill：两样候选都空就什么都不报，别把日志刷成噪音。
        let hasMarker = !ids.isEmpty || texts.contains(where: { textMarkers.contains($0) })
        guard hasMarker else { return }
        writeDebugLog(
            "[PageRepaint] no curation row after \(emptyPasses) pass(es) —"
                + " ids=[\(ids.joined(separator: ", "))]"
                + " short texts=[\(texts.joined(separator: ", "))]"
        )
    }

    private static func sampleIdentifiers(in root: UIView, fragments: [String], limit: Int) -> [String] {
        var stack: [UIView] = [root]
        var visited = 0
        var found: [String] = []
        while let view = stack.popLast(), visited < maxNodes, found.count < limit {
            visited += 1
            let identifier = view.accessibilityIdentifier ?? ""
            if !identifier.isEmpty, fragments.contains(where: { identifier.contains($0) }) {
                found.append(identifier)
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }

    private static func sampleShortTexts(in root: UIView, limit: Int) -> [String] {
        var stack: [UIView] = [root]
        var visited = 0
        var found: [String] = []
        while let view = stack.popLast(), visited < maxNodes, found.count < limit {
            visited += 1
            if let text = ownText(of: view), text.count <= 12, !found.contains(text) {
                found.append(text)
            }
            stack.append(contentsOf: view.subviews.reversed())
        }
        return found
    }
}
