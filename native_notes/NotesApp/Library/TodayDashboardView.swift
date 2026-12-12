import UIKit

/// 本棚の「今日」の欄（TodayDashboard を描く）。今のアプリのライブラリの上の「今日」の面と同じ並び:
/// 見出し（今日・日付・開く/閉じる）→ 数字の帯（予定・暗記マーカー・カード・問題）→ 次にやる予定の数行 → 目標まで何日。
/// 狭い時は数字の帯を2×2にする。閉じると見出しと1行のまとめだけ。
/// ドットのテーマでは黒いタイルに点の数字、標準ではシステムの面と太い数字。
@MainActor
final class TodayDashboardView: UIView {
    /// 押した所の行き先。
    enum Destination: Equatable {
        case agenda
        case todayReview
        case cards
        case assignments
        case goals
    }

    var onOpen: (@MainActor (Destination) -> Void)?
    /// 予定の項目のチェック（id）。
    var onToggleItem: (@MainActor (String) -> Void)?
    var onToggleCollapsed: (@MainActor () -> Void)?

    private let surface = DotTileView()
    private let content = UIStackView()
    private var dashboard = TodayDashboard()
    private var collapsed = false
    private var compact = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        content.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 0
        surface.addSubview(content)
        let bottom = surface.bottomAnchor.constraint(equalTo: bottomAnchor)
        // 高さはセルの見積もりと食い違うことがあるので、下だけは少し弱くする。
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom,
            content.topAnchor.constraint(equalTo: surface.topAnchor),
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        accessibilityIdentifier = "todayDashboard"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 中身を描き直す。compact は幅の狭い時（数字の帯を2×2にする）。
    func apply(_ dashboard: TodayDashboard, collapsed: Bool, compact: Bool) {
        self.dashboard = dashboard
        self.collapsed = collapsed
        self.compact = compact
        rebuild()
    }

    // MARK: 色

    private var dot: Bool { DotTheme.isOn }
    private var primaryText: UIColor { dot ? DotTheme.text : .label }
    private var secondaryText: UIColor { dot ? DotTheme.textSecondary : .secondaryLabel }
    private var hairline: UIColor { dot ? DotTheme.hairline : .separator }
    private var accent: UIColor { dot ? DotTheme.accent : .tintColor }

    // MARK: 組み立て

    private func rebuild() {
        for view in content.arrangedSubviews {
            content.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if dot {
            surface.fillColor = DotTheme.tile
            surface.cornerRadius = DotTheme.tileCornerRadius
            surface.layer.shadowOpacity = 0.55
        } else {
            surface.fillColor = .secondarySystemGroupedBackground
            surface.cornerRadius = 16
            // 標準のテーマでは影を付けない（システムの面と同じ）。
            surface.layer.shadowOpacity = 0
        }

        content.addArrangedSubview(headerRow())
        if collapsed {
            content.addArrangedSubview(padded(summaryLabel(), top: 0, bottom: 12))
            return
        }
        content.addArrangedSubview(separator())
        let metrics = metricControls()
        let perRow = compact ? 2 : metrics.count
        var index = 0
        while index < metrics.count {
            if index > 0 { content.addArrangedSubview(separator()) }
            let slice = Array(metrics[index..<min(index + perRow, metrics.count)])
            content.addArrangedSubview(metricRow(slice))
            index += perRow
        }
        let rows = dashboard.upcoming.prefix(compact ? 2 : TodayDashboard.upcomingLimit)
        for item in rows {
            content.addArrangedSubview(separator(inset: 16))
            content.addArrangedSubview(agendaRow(item))
        }
        let footer = footerRow()
        if let footer {
            content.addArrangedSubview(separator())
            content.addArrangedSubview(footer)
        }
    }

    private func padded(_ view: UIView, top: CGFloat = 10, bottom: CGFloat = 10, leading: CGFloat = 16, trailing: CGFloat = 16) -> UIView {
        let box = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: box.topAnchor, constant: top),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -bottom),
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: leading),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -trailing),
        ])
        return box
    }

    private func separator(inset: CGFloat = 0) -> UIView {
        let box = UIView()
        let line = UIView()
        line.backgroundColor = hairline
        line.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(line)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: box.topAnchor),
            line.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: inset),
            line.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            line.heightAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)),
        ])
        return box
    }

    private func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight = .regular, color: UIColor? = nil) -> UILabel {
        let label = UILabel()
        label.text = text
        let base = UIFont.preferredFont(forTextStyle: style)
        label.font = weight == .regular ? base : base.withWeight(weight)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color ?? primaryText
        return label
    }

    /// 見出し: 「今日」・日付・（右）予定を開く・開く/閉じる。
    private func headerRow() -> UIView {
        let title: UIView
        if dot {
            let heading = DotHeadingView(number: 0, title: "今日")
            title = heading
        } else {
            title = label("今日", style: .headline, weight: .semibold)
        }
        let date = label(dashboard.dateText, style: .footnote, color: secondaryText)
        date.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var open = UIButton.Configuration.plain()
        open.title = "予定を開く"
        open.baseForegroundColor = accent
        open.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        let openFont = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        open.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var a = attributes
            a.font = openFont
            return a
        }
        let openButton = UIButton(configuration: open, primaryAction: UIAction { [weak self] _ in self?.onOpen?(.agenda) })
        openButton.accessibilityIdentifier = "todayDashboardOpenAgenda"
        openButton.isHidden = collapsed

        var chevron = UIButton.Configuration.plain()
        chevron.image = UIImage(systemName: collapsed ? "chevron.down" : "chevron.up")
        chevron.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        chevron.baseForegroundColor = secondaryText
        chevron.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        let toggle = UIButton(configuration: chevron, primaryAction: UIAction { [weak self] _ in self?.onToggleCollapsed?() })
        toggle.accessibilityLabel = collapsed ? "今日の欄を開く" : "今日の欄を閉じる"
        toggle.accessibilityIdentifier = "todayDashboardToggle"

        let row = UIStackView(arrangedSubviews: [title, date, UIView(), openButton, toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return padded(row, top: 8, bottom: 8, leading: 16, trailing: 6)
    }

    /// 閉じている時の1行。
    private func summaryLabel() -> UIView {
        let text = label(dashboard.collapsedSummary, style: .subheadline, color: secondaryText)
        text.numberOfLines = 2
        text.font = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular)
        let button = UIControl()
        text.translatesAutoresizingMaskIntoConstraints = false
        text.isUserInteractionEnabled = false
        button.addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: button.topAnchor),
            text.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: button.trailingAnchor),
        ])
        button.addAction(UIAction { [weak self] _ in self?.onToggleCollapsed?() }, for: .touchUpInside)
        button.isAccessibilityElement = true
        button.accessibilityLabel = dashboard.collapsedSummary
        button.accessibilityHint = "今日の欄を開きます"
        button.accessibilityTraits = .button
        return button
    }

    /// 数字の帯の1つずつ（今のアプリと同じ4つ）。
    private func metricControls() -> [UIView] {
        let d = dashboard
        var list: [UIView] = []
        list.append(metric(
            title: "今日の予定",
            value: d.agendaTotal == 0 ? "–" : "\(d.agendaDone)",
            unit: d.agendaTotal == 0 ? "" : "/\(d.agendaTotal)",
            detail: d.agendaDetail,
            progress: d.agendaTotal == 0 ? nil : d.agendaFraction,
            highlight: false,
            identifier: "dash-agenda",
            destination: .agenda
        ))
        list.append(metric(
            title: "暗記マーカー",
            value: "\(d.stickersDue)",
            unit: "問",
            detail: d.stickerDetail(),
            progress: nil,
            highlight: d.stickersDue > 0,
            identifier: "dash-review",
            destination: .todayReview
        ))
        if let cards = d.cardsDue {
            list.append(metric(
                title: "カード",
                value: "\(cards)",
                unit: "枚",
                detail: "今日の復習",
                progress: nil,
                highlight: false,
                identifier: "dash-cards",
                destination: .cards
            ))
        }
        list.append(metric(
            title: "問題",
            value: "\(d.assignmentsTodo)",
            unit: "件",
            detail: d.assignmentsTodo == 0 ? "未提出なし" : "解いて提出",
            progress: nil,
            highlight: d.assignmentsTodo > 0,
            identifier: "dash-problems",
            destination: .assignments
        ))
        return list
    }

    private func metricRow(_ views: [UIView]) -> UIView {
        var arranged: [UIView] = []
        for (index, view) in views.enumerated() {
            if index > 0 {
                let line = UIView()
                line.backgroundColor = hairline
                line.translatesAutoresizingMaskIntoConstraints = false
                line.widthAnchor.constraint(equalToConstant: 1 / max(traitCollection.displayScale, 1)).isActive = true
                arranged.append(line)
            }
            arranged.append(view)
        }
        let row = UIStackView(arrangedSubviews: arranged)
        row.axis = .horizontal
        row.alignment = .fill
        row.spacing = 0
        // 区切りの線以外を同じ幅にする。
        if let first = views.first {
            for view in views.dropFirst() {
                view.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true
            }
        }
        return row
    }

    private func metric(title: String, value: String, unit: String, detail: String, progress: Double?,
                        highlight: Bool, identifier: String, destination: Destination) -> UIView {
        let control = UIControl()
        control.accessibilityIdentifier = identifier
        control.isAccessibilityElement = true
        control.accessibilityTraits = .button
        control.accessibilityLabel = "\(title) \(value == "–" ? "なし" : value)\(unit) \(detail)"
        control.addAction(UIAction { [weak self] _ in self?.onOpen?(destination) }, for: .touchUpInside)

        let caption = label(title, style: .caption1, weight: .medium, color: secondaryText)
        let valueView: UIView
        if dot {
            let number = DotMatrixLabel(pitch: 3, color: highlight ? DotTheme.accent : DotTheme.text)
            number.text = value == "–" ? "-" : value
            number.isAccessibilityElement = false
            valueView = number
        } else {
            let number = UILabel()
            number.text = value
            number.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .monospacedDigitSystemFont(ofSize: 28, weight: .semibold))
            number.adjustsFontForContentSizeCategory = true
            number.textColor = highlight ? .tintColor : .label
            valueView = number
        }
        let unitLabel = label(unit, style: .footnote, weight: .medium, color: secondaryText)
        let valueRow = UIStackView(arrangedSubviews: [valueView, unitLabel])
        valueRow.axis = .horizontal
        valueRow.alignment = .lastBaseline
        if dot { valueRow.alignment = .bottom }
        valueRow.spacing = 3

        let detailLabel = label(detail, style: .caption1, color: secondaryText)
        detailLabel.numberOfLines = 1
        detailLabel.adjustsFontSizeToFitWidth = true
        detailLabel.minimumScaleFactor = 0.8

        // 数字の行は左に寄せる（縦の並びの fill だと単位が右へ離れる）。
        let valueHolder = UIView()
        valueRow.translatesAutoresizingMaskIntoConstraints = false
        valueHolder.addSubview(valueRow)
        NSLayoutConstraint.activate([
            valueRow.topAnchor.constraint(equalTo: valueHolder.topAnchor),
            valueRow.bottomAnchor.constraint(equalTo: valueHolder.bottomAnchor),
            valueRow.leadingAnchor.constraint(equalTo: valueHolder.leadingAnchor),
            valueRow.trailingAnchor.constraint(lessThanOrEqualTo: valueHolder.trailingAnchor),
        ])

        var parts: [UIView] = [caption, valueHolder]
        if let progress {
            if dot {
                let bar = DotProgressStripView()
                bar.progress = progress
                parts.append(bar)
            } else {
                let bar = UIProgressView(progressViewStyle: .default)
                bar.progress = Float(progress)
                parts.append(bar)
            }
        }
        parts.append(detailLabel)
        let stack = UIStackView(arrangedSubviews: parts)
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 6
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: control.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -12),
        ])
        return control
    }

    /// 次にやる予定の1行（左のチェックで済ませる。行を押すと予定を開く）。
    private func agendaRow(_ item: TodayDashboard.NextItem) -> UIView {
        var check = UIButton.Configuration.plain()
        check.image = UIImage(systemName: "circle")
        check.baseForegroundColor = secondaryText
        check.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        let id = item.id
        let checkButton = UIButton(configuration: check, primaryAction: UIAction { [weak self] _ in self?.onToggleItem?(id) })
        checkButton.accessibilityLabel = "「\(item.task)」を済みにする"
        checkButton.accessibilityIdentifier = "dash-item-check-\(item.id)"
        checkButton.setContentHuggingPriority(.required, for: .horizontal)

        let task = label(item.task.isEmpty ? "（名前なし）" : item.task, style: .subheadline, weight: .medium)
        task.lineBreakMode = .byTruncatingTail
        var details: [String] = []
        if !item.subject.isEmpty { details.append(item.subject) }
        if item.minutes > 0 { details.append("\(item.minutes)分") }
        let sub = label(details.joined(separator: " ・ "), style: .caption1, color: secondaryText)
        sub.isHidden = details.isEmpty
        let texts = UIStackView(arrangedSubviews: [task, sub])
        texts.axis = .vertical
        texts.spacing = 2

        let slot = label(item.slot, style: .caption1, weight: .medium, color: secondaryText)
        slot.font = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium)
        slot.setContentHuggingPriority(.required, for: .horizontal)
        slot.setContentCompressionResistancePriority(.required, for: .horizontal)

        let open = UIControl()
        open.addAction(UIAction { [weak self] _ in self?.onOpen?(.agenda) }, for: .touchUpInside)
        texts.isUserInteractionEnabled = false
        texts.translatesAutoresizingMaskIntoConstraints = false
        open.addSubview(texts)
        NSLayoutConstraint.activate([
            texts.topAnchor.constraint(equalTo: open.topAnchor),
            texts.bottomAnchor.constraint(equalTo: open.bottomAnchor),
            texts.leadingAnchor.constraint(equalTo: open.leadingAnchor),
            texts.trailingAnchor.constraint(equalTo: open.trailingAnchor),
        ])
        open.isAccessibilityElement = true
        open.accessibilityLabel = ([item.task] + details).joined(separator: " ")
        open.accessibilityHint = "予定を開きます"
        open.accessibilityTraits = .button

        let row = UIStackView(arrangedSubviews: [checkButton, open, slot])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return padded(row, top: 6, bottom: 6, leading: 10, trailing: 16)
    }

    /// 目標まで何日・授業でわからなかったこと。どちらも無ければ nil。
    private func footerRow() -> UIView? {
        var items: [UIView] = []
        if let text = dashboard.goalText, let goal = dashboard.goal {
            let near = goal.daysLeft <= 7
            items.append(footerButton(symbol: "flag.fill", text: text, tint: near ? accent : secondaryText,
                                      identifier: "dash-goal") { [weak self] in self?.onOpen?(.goals) })
        }
        if dashboard.classQuestionsOpen > 0 {
            items.append(footerButton(symbol: "questionmark.bubble", text: "わからなかったこと \(dashboard.classQuestionsOpen)件",
                                      tint: secondaryText, identifier: "dash-questions") { [weak self] in self?.onOpen?(.agenda) })
        }
        guard !items.isEmpty else { return nil }
        let row = UIStackView(arrangedSubviews: items + [UIView()])
        row.axis = compact ? .vertical : .horizontal
        row.alignment = compact ? .leading : .center
        row.spacing = compact ? 4 : 18
        return padded(row, top: 8, bottom: 8, leading: 10, trailing: 16)
    }

    private func footerButton(symbol: String, text: String, tint: UIColor, identifier: String,
                              action: @escaping @MainActor () -> Void) -> UIView {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        config.title = text
        config.baseForegroundColor = tint
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        let font = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.medium)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var a = attributes
            a.font = font
            return a
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityIdentifier = identifier
        return button
    }
}

/// ドットのテーマの細い進み具合（点を横に並べ、済んだ分を強調の色で光らせる）。
@MainActor
final class DotProgressStripView: UIView {
    var progress: Double = 0 {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 4) }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let diameter: CGFloat = 3
        let pitch: CGFloat = 5
        let count = max(1, Int((bounds.width + pitch - diameter) / pitch))
        let lit = Int((min(max(progress, 0), 1) * Double(count)).rounded())
        let y = bounds.midY - diameter / 2
        for index in 0..<count {
            let color = index < lit ? DotTheme.accent : DotTheme.dotDim
            context.setFillColor(color.cgColor)
            context.fillEllipse(in: CGRect(x: CGFloat(index) * pitch, y: y, width: diameter, height: diameter))
        }
    }
}

/// 一覧の上に置く入れ物（UICollectionView のいちばん上の見出し）。
@MainActor
final class TodayDashboardHeaderView: UICollectionReusableView {
    static let elementKind = "todayDashboard"

    let dashboardView = TodayDashboardView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashboardView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dashboardView)
        let bottom = dashboardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        // 左右はノートの格子（セクションの余白 14 + セルの余白 10）にそろえる。
        NSLayoutConstraint.activate([
            dashboardView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            dashboardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            dashboardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}
