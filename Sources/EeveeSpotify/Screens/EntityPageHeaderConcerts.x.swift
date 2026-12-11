import UIKit

/// 「巡演」卡片：艺人页页头下面的**第二格**（第一格是「最新发布」）。
///
/// 版位与「最新发布」是**上下两格、各占一行**，不是同一格里抢空间：
/// 两格都以 `arrangedSubview` 插进页面那个 `UIStackView`，高度各自收放（没有数据 = 0 高），
/// stack 会把列表依次推下去。卡片不画在页头里 —— 页头改 frame 不会让列表让位（见
/// `EntityPageHeaderManager.setReleaseCard` 的说明），压住列表前两行的事不能再犯一次。
///
/// 每一格的高度里带一条 `EntityPageHeaderMetrics.cardSpacing` 的**上缝**（卡片贴在缝下面）：
/// 两格都在时两张卡片之间留出这条缝，只有巡演时它也把卡片从播放按钮下面推开。
final class EntityPageHeaderConcertsCard: UIView {

    private static let rowHeight: CGFloat = 34
    private static let rowGap: CGFloat = 2
    private static let verticalPadding: CGFloat = 12
    private static let titleHeight: CGFloat = 18
    private static let titleGap: CGFloat = 6

    /// 卡片总高：标题 + 若干行 + 上下留白（**不含**上面那条缝，那条归 `host`）。
    static func height(rows: Int) -> CGFloat {
        guard rows > 0 else { return 0 }
        let count = CGFloat(min(rows, ArtistConcerts.maxRows))
        return verticalPadding * 2 + titleHeight + titleGap
            + count * rowHeight + (count - 1) * rowGap
    }

    private let titleLabel = UILabel()
    private var rows: [EntityPageHeaderConcertRow] = []

    /// 行被点：带上那一场的购票页。
    var onOpen: ((URL) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.10)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous

        titleLabel.text = "artist_concerts_card_title".localized
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        titleLabel.numberOfLines = 1
        addSubview(titleLabel)

        for _ in 0 ..< ArtistConcerts.maxRows {
            let row = EntityPageHeaderConcertRow()
            row.isHidden = true
            row.onOpen = { [weak self] url in self?.onOpen?(url) }
            addSubview(row)
            rows.append(row)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// 上一份数据的指纹（页头每一拍都会把数据推一次，同一份不重画）。
    private var lastSignature: String?

    func update(_ concerts: [ArtistConcert]) {
        let shown = Array(concerts.prefix(ArtistConcerts.maxRows))
        let signature = shown.map { "\($0.identifier)|\($0.date.timeIntervalSince1970)" }.joined(separator: ",")
        guard signature != lastSignature else { return }
        lastSignature = signature

        for (index, row) in rows.enumerated() {
            guard index < shown.count else {
                row.isHidden = true
                continue
            }
            row.isHidden = false
            row.update(shown[index])
        }
        accessibilityLabel = shown.isEmpty
            ? nil
            : (["artist_concerts_card_title".localized]
                + shown.map { "\(ArtistConcertsSource.cardDateFormat.string(from: $0.date)) \($0.city ?? "") \($0.venue ?? "")" })
                .joined(separator: ", ")
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 14
        var y = Self.verticalPadding
        let width = bounds.width - side * 2
        titleLabel.frame = CGRect(x: side, y: y, width: width, height: Self.titleHeight)
        y += Self.titleHeight + Self.titleGap

        for row in rows where !row.isHidden {
            row.frame = CGRect(x: side, y: y, width: width, height: Self.rowHeight)
            y += Self.rowHeight + Self.rowGap
        }
    }
}

/// 卡片里的一行：日期 + 场地/城市。有购票页才可点（没有就只是文字，不做"看得见、点不动"的控件）。
final class EntityPageHeaderConcertRow: UIControl {

    private let dateLabel = UILabel()
    private let detailLabel = UILabel()
    private var url: URL?
    var onOpen: ((URL) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)

        dateLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        dateLabel.textColor = .label
        dateLabel.numberOfLines = 1
        dateLabel.lineBreakMode = .byTruncatingTail
        addSubview(dateLabel)

        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        addSubview(detailLabel)

        addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ concert: ArtistConcert) {
        var parts: [String] = []
        if let city = concert.city { parts.append(city) }
        if let venue = concert.venue { parts.append(venue) }
        detailLabel.text = parts.isEmpty ? concert.name : parts.joined(separator: " · ")
        dateLabel.text = ArtistConcertsSource.cardDateFormat.string(from: concert.date)
        if concert.cancelled {
            detailLabel.text = (detailLabel.text ?? "") + " · " + "artist_concerts_cancelled".localized
        }

        url = concert.ticketURL
        isEnabled = concert.ticketURL != nil
        accessibilityTraits = url == nil ? .staticText : .button
        accessibilityLabel = [dateLabel.text, detailLabel.text].compactMap { $0 }.joined(separator: ", ")
        setNeedsLayout()
    }

    @objc private func handleTap() {
        guard let url else { return }
        onOpen?(url)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let dateWidth: CGFloat = 84
        dateLabel.frame = CGRect(x: 0, y: 8, width: dateWidth, height: 18)
        detailLabel.frame = CGRect(
            x: dateWidth + 6,
            y: 8,
            width: max(0, bounds.width - dateWidth - 6),
            height: 18
        )
    }
}

/// 「巡演」那一格的建/拆与取数节拍。
///
/// 与「最新发布」那一格同构：插在 stack 里页头（或「最新发布」那一格）**之后**、
/// 高度约束 0/满之间切换。没有演出时高度收成 0，列表自然回到原位。
enum EntityPageHeaderConcerts {

    private static weak var hostView: UIView?
    private static var heightConstraint: NSLayoutConstraint?
    /// 卡片的上缝（有演出时 = `cardSpacing`，没有时 0）。
    ///
    /// **必须跟着高度一起收**：卡片贴着 `bottom` 排，高度为 0 的那几拍若还留着 10pt 上缝，
    /// 卡片就被要求一个负高度 —— Auto Layout 每一拍都会报约束冲突。
    private static var cardTopConstraint: NSLayoutConstraint?
    private static weak var card: EntityPageHeaderConcertsCard?
    private static weak var owner: EntityPageHeaderView?
    private static weak var currentHeader: EntityPageHeaderView?
    private static var currentName = ""

    /// 进艺人页时调一次：有缓存就当场画，没有就取一次。
    static func schedule(for headerView: EntityPageHeaderView, name: String) {
        currentHeader = headerView
        currentName = name

        guard ArtistConcertsSource.isEnabled else {
            hide(headerView: headerView)
            return
        }
        if let cached = ArtistConcertsSource.cached(for: name) {
            apply(cached, to: headerView)
            return
        }

        // 换页时不能留着上一位艺人的巡演。
        hide(headerView: headerView)

        ArtistConcertsSource.fetch(artist: name) { concerts in
            // 回调前可能已经换了页、换了艺人：只认还是这一页这一位。
            guard currentHeader === headerView, currentName == name else { return }
            apply(concerts, to: headerView)
        }
    }

    /// 设置页把开关关掉时当场收掉（不需要等下一次进页）。
    static func hideCurrent() {
        guard let header = currentHeader else { return }
        hide(headerView: header)
    }

    private static func apply(_ concerts: [ArtistConcert], to headerView: EntityPageHeaderView) {
        guard let hostView = slotView(for: headerView) else { return }
        guard let card else { return }
        if card.superview !== hostView { hostView.addSubview(card) }

        let rows = min(concerts.count, ArtistConcerts.maxRows)
        let shows = !concerts.isEmpty
        card.isHidden = !shows
        card.update(concerts)
        // 高度 = 上方的缝 + 卡片本身。两者一起收放 ⇒ 没有演出时这一格仍是 0 高。
        let spacing: CGFloat = shows ? EntityPageHeaderMetrics.cardSpacing : .zero
        cardTopConstraint?.constant = spacing
        heightConstraint?.constant = shows
            ? spacing + EntityPageHeaderConcertsCard.height(rows: rows)
            : .zero
    }

    private static func hide(headerView: EntityPageHeaderView) {
        owner = headerView
        card?.isHidden = true
        cardTopConstraint?.constant = 0
        heightConstraint?.constant = 0
    }

    /// 那一格（懒建）。返回 nil = 这一页的页头不在 stack 里，画不了（宁可不画，也不压住列表）。
    private static func slotView(for headerView: EntityPageHeaderView) -> UIView? {
        guard let container = headerView.superview else { return nil }
        guard let slot = EntityPageHeaderManager.stackSlot(for: container) else { return nil }

        if let owner, owner !== headerView {
            hostView?.removeFromSuperview()
            hostView = nil
            heightConstraint = nil
            cardTopConstraint = nil
            card?.removeFromSuperview()
            card = nil
        }
        owner = headerView

        if let hostView, hostView.superview === slot.stack { return hostView }

        let view = UIView()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "eevee-entity-header-concerts-host"
        view.translatesAutoresizingMaskIntoConstraints = false
        let height = view.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true

        // 「最新发布」那一格若已经在 stack 里，就排在它后面；否则紧跟页头。
        var index = slot.index + 1
        if let release = EntityPageHeaderManager.releaseCardHost,
           release.superview === slot.stack,
           let releaseIndex = slot.stack.arrangedSubviews.firstIndex(of: release) {
            index = releaseIndex + 1
        }
        index = min(index, slot.stack.arrangedSubviews.count)
        slot.stack.insertArrangedSubview(view, at: index)

        hostView = view
        heightConstraint = height

        let card = EntityPageHeaderConcertsCard()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.accessibilityIdentifier = "eevee-entity-header-concerts"
        card.isHidden = true
        card.onOpen = { url in
            UIApplication.shared.open(url)
        }
        view.addSubview(card)
        let top = card.topAnchor.constraint(equalTo: view.topAnchor)
        cardTopConstraint = top
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: EntityPageHeaderMetrics.side),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -EntityPageHeaderMetrics.side),
            top,
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.card = card
        return view
    }
}
