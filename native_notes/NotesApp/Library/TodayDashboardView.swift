import UIKit

/// 本棚のホーム（「すべて」のいちばん上）。今のアプリ（Flutter の library_screen.dart）のホームの上の部分と同じ並び
/// （docs/OLD-HOME-LAYOUT.md）:
///
/// 1. 「今日の一言」（今日のブリーフ。無い日は出さない）と、その上に予定への影響の知らせ（閉じる・予定を作り直す）。
/// 2. iPad・Mac: 「今日」の面（見出し「今日・日付 ｜ 予定を開く ›」→ 数字の帯（今日の予定・暗記マーカー・カード・問題）
///    → 次にやる予定の数行）と、目標の面（「目標」と「○○まで 8日」の札）。幅があれば横に並べ、狭ければ縦に積む。
/// 3. iPhone: 「今日のタスク」の面（見出し・進み具合の線・「2/5完了・残り45分」・次にやる予定3行）→「復習」
///    （カード・暗記マーカー・問題）→ 目標の面。
///
/// 並べ方の決まりは HomeLayout（Library/HomeLayout.swift）。ドットのテーマでは黒いタイルに点の数字、標準ではシステムの面と太い数字。
///
/// Swift だけの欄（本人の頼みで足した。docs/OLD-HOME-LAYOUT.md の 6）: いちばん上（知らせの下）に「今からやること」
/// （今すぐやる 1〜3 件。予定の項目は左の丸で済みに、右のボタンで開く・解く・復習）と「最近開いたノート」
/// （横に流れる表紙。押すと前に見ていたページから開き、長押しで本棚と同じメニュー。ロックしたノートは絵を出さない）。
/// その下に今日の一言と「今日」の欄。どの欄も「⋯」で隠せる（HomeTop・HomeSectionPreference）。
/// 時間割に合わせたノート（HomeClassBoost）は、今からやることのいちばん上の1行と、最近開いたノートの先頭（表紙に「授業中」
/// 「次の授業」の札、見出しに「3限 数学Ⅱ の前」）に出す。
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
    /// 予定への影響の知らせの「予定を作り直す」。
    var onRebuildAgenda: (@MainActor () -> Void)?
    /// 予定への影響の知らせの「閉じる」。
    var onDismissChange: (@MainActor () -> Void)?
    /// 「今からやること」の行を押した（行・右のボタン）。
    var onNowItem: (@MainActor (HomeNowItem) -> Void)?
    /// 「最近開いたノート」の1枚を押した（ノートの id）。
    var onOpenRecent: (@MainActor (String) -> Void)?
    /// 「最近開いたノート」の長押しのメニュー（ノートの id と、元にする絵）。
    var recentMenu: (@MainActor (String, UIView) -> UIMenu?)?
    /// 「今日の復習を始める」を押した（今日の復習をすぐ始める。Cards/TodayReviewStart.swift）。
    var onStartReview: (@MainActor () -> Void)?
    /// ノートの表紙の絵を頼む（出来たら2つ目の閉包で返す。覚えていればすぐ）。
    var thumbnailProvider: (@MainActor (String, @escaping @MainActor @Sendable (UIImage) -> Void) -> Void)?

    private let stack = UIStackView()
    private var dashboard = TodayDashboard()
    private var brief = HomeBrief()
    private var layout = HomeLayout.make(windowWidth: 1200, contentWidth: 900)
    private var showsGoal = true
    private var top = HomeTop()

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        addSubview(stack)
        let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        // 高さはセルの見積もりと食い違うことがあるので、下だけは少し弱くする。
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom,
        ])
        accessibilityIdentifier = "todayDashboard"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 中身を描き直す。showsGoal は目標の面を出すか（予定の置き場が無い時は出さない）。
    /// top は上の2つの欄（今からやること・最近開いたノート）と、「今日」の欄を出すか。
    func apply(_ dashboard: TodayDashboard, brief: HomeBrief, layout: HomeLayout, showsGoal: Bool, top: HomeTop = HomeTop()) {
        self.dashboard = dashboard
        self.brief = brief
        self.layout = layout
        self.showsGoal = showsGoal
        self.top = top
        rebuild()
    }

    // MARK: 色

    private var dot: Bool { DotTheme.isOn }
    private var primaryText: UIColor { dot ? DotTheme.text : .label }
    private var secondaryText: UIColor { dot ? DotTheme.textSecondary : .secondaryLabel }
    private var tertiaryText: UIColor { dot ? DotTheme.textSecondary : .tertiaryLabel }
    private var hairline: UIColor { dot ? DotTheme.hairline : .separator }
    private var accent: UIColor { dot ? DotTheme.accent : .tintColor }
    private var pillFill: UIColor { dot ? DotTheme.tileRaised : .tertiarySystemFill }
    private var hasCards: Bool { dashboard.cardsDue != nil }

    // MARK: 組み立て

    private func rebuild() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 予定への影響の知らせは、いちばん上のまま。
        if let reason = brief.changeReason {
            stack.addArrangedSubview(changeBanner(reason))
        }
        // 「今日の復習を始める」の帯は、今のアプリのホームに無いので出さない（本人の希望でホームを今のアプリと同じに）。
        // 今日の復習は ⌘R・「⋯ › 今日の復習」・「今日」の欄の暗記マーカーとカードから始められる。
        // Swift だけの欄: 今からやること → 最近開いたノート（iPhone も同じ順）。
        if let now = top.now {
            addSection("今からやること", content: nowCard(now))
        }
        if !top.recent.isEmpty {
            // 授業に合わせてノートを前に出した時は、見出しに「3限 数学Ⅱ の前」を添える。
            let title = top.classLabel.map { "最近開いたノート ・ \($0)" } ?? "最近開いたノート"
            addSection(title, content: recentRow(top.recent))
        }
        guard top.showsToday else { return }
        if brief.hasBrief {
            stack.addArrangedSubview(briefCard())
        }
        switch layout.arrangement {
        case .phone:
            let tasks = phoneTasksCard()
            stack.addArrangedSubview(tasks)
            let heading = sectionLabel("復習")
            stack.addArrangedSubview(heading)
            // 見出しは上を広く、下を狭く（今のアプリの SectionLabel の余白 14・8）。
            stack.setCustomSpacing(14, after: tasks)
            stack.setCustomSpacing(8, after: heading)
            stack.addArrangedSubview(reviewCard())
            if showsGoal { stack.addArrangedSubview(goalCard()) }
        case .stacked:
            stack.addArrangedSubview(todayPanel())
            if showsGoal { stack.addArrangedSubview(goalCard()) }
        case .sideBySide:
            let panel = todayPanel()
            guard showsGoal else {
                stack.addArrangedSubview(panel)
                return
            }
            let goal = goalCard()
            goal.widthAnchor.constraint(equalToConstant: HomeLayout.goalCardWidth).isActive = true
            // 今のアプリと同じく、2つの面は同じ高さにそろえる。
            let row = UIStackView(arrangedSubviews: [panel, goal])
            row.axis = .horizontal
            row.alignment = .fill
            row.spacing = 12
            stack.addArrangedSubview(row)
        }
    }

    // MARK: 部品

    /// 面（ドットのテーマでは黒いタイル、標準では薄い灰色の角丸）に中身を入れる。
    private func surface(_ content: UIView, insets: NSDirectionalEdgeInsets = .zero) -> DotTileView {
        let tile = DotTileView()
        if dot {
            tile.fillColor = DotTheme.tile
            tile.cornerRadius = DotTheme.tileCornerRadius
            tile.layer.shadowOpacity = 0.55
        } else {
            tile.fillColor = .secondarySystemBackground
            tile.cornerRadius = 16
            // 標準のテーマでは影を付けない（システムの面と同じ）。
            tile.layer.shadowOpacity = 0
        }
        // iPadOS 26 では、ホームの面もバーと同じガラスの面にする。
        tile.usesGlass = LiquidGlass.isAvailable
        content.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: tile.topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -insets.bottom),
            content.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: insets.leading),
            content.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -insets.trailing),
        ])
        return tile
    }

    /// 全体を押せる入れ物（押している間は少し薄くする）。中の部品は押せなくする。
    private func tappable(_ view: UIView, action: @escaping @MainActor () -> Void) -> UIControl {
        let control = UIControl()
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: control.topAnchor),
            view.bottomAnchor.constraint(equalTo: control.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: control.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: control.trailingAnchor),
        ])
        control.addAction(UIAction { _ in action() }, for: .touchUpInside)
        addPressFeedback(to: control)
        // 押せる板も、ペンを近づけるとふわっと浮く。
        LiquidGlass.addHover(to: control)
        control.accessibilityTraits = .button
        return control
    }

    /// 押している間だけ少し薄くする。
    private func addPressFeedback(to control: UIControl) {
        control.addAction(UIAction { [weak control] _ in control?.alpha = 0.7 }, for: .touchDown)
        control.addAction(UIAction { [weak control] _ in control?.alpha = 1 }, for: .touchUpInside)
        control.addAction(UIAction { [weak control] _ in control?.alpha = 1 }, for: .touchUpOutside)
        control.addAction(UIAction { [weak control] _ in control?.alpha = 1 }, for: .touchCancel)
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

    /// 数字に使う等幅の字。
    private func digits(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: style).pointSize, weight: weight)
    }

    /// 小さな札（教科・目標の日）。
    private func pill(_ text: String, symbol: String? = nil) -> UIView {
        var parts: [UIView] = []
        if let symbol {
            let image = UIImageView(image: UIImage(systemName: symbol))
            image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
            image.tintColor = secondaryText
            image.setContentHuggingPriority(.required, for: .horizontal)
            parts.append(image)
        }
        let textLabel = label(text, style: .caption1, weight: .medium, color: primaryText)
        textLabel.lineBreakMode = .byTruncatingTail
        // 札は字の幅だけ（横の説明の字と伸び縮みの強さが同じだと、札の方が横いっぱいに伸びていた）。
        textLabel.setContentHuggingPriority(.required, for: .horizontal)
        parts.append(textLabel)
        let row = UIStackView(arrangedSubviews: parts)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 4
        let box = padded(row, top: 3, bottom: 3, leading: 8, trailing: 8)
        if let glass = LiquidGlass.makeView(cornerRadius: 8) {
            // iPadOS 26: 小さな札もガラスにする。
            glass.translatesAutoresizingMaskIntoConstraints = false
            box.insertSubview(glass, at: 0)
            NSLayoutConstraint.activate([
                glass.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                glass.topAnchor.constraint(equalTo: box.topAnchor),
                glass.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            ])
        } else {
            box.backgroundColor = pillFill
        }
        box.layer.cornerRadius = 8
        box.layer.cornerCurve = .continuous
        box.setContentHuggingPriority(.required, for: .horizontal)
        box.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return box
    }

    /// 「復習」などの見出し。
    private func sectionLabel(_ text: String) -> UIView {
        let title = label(text, style: .footnote, weight: .semibold, color: secondaryText)
        title.accessibilityTraits = .header
        return padded(title, top: 0, bottom: 0, leading: 4, trailing: 4)
    }

    // MARK: 今日の一言・知らせ

    /// 予定への影響の知らせ（オレンジの地に、閉じる・予定を作り直す）。
    private func changeBanner(_ reason: String) -> UIView {
        let orange = UIColor.systemOrange
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.circle.fill"))
        icon.tintColor = orange
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let message = label(HomeText.changeBanner(reason), style: .subheadline, weight: .semibold)
        message.numberOfLines = 0
        let top = UIStackView(arrangedSubviews: [icon, message])
        top.axis = .horizontal
        top.alignment = .firstBaseline
        top.spacing = 8

        var closeConfig = LiquidGlass.plain()
        closeConfig.title = "閉じる"
        closeConfig.baseForegroundColor = accent
        let closeButton = LiquidGlass.button(configuration: LiquidGlass.glassButton(closeConfig, prominent: false), primaryAction: UIAction { [weak self] _ in self?.onDismissChange?() })
        closeButton.accessibilityIdentifier = "briefChangeDismiss"
        var rebuildConfig = LiquidGlass.filled()
        rebuildConfig.title = "予定を作り直す"
        rebuildConfig.cornerStyle = .capsule
        rebuildConfig.baseBackgroundColor = accent
        rebuildConfig.baseForegroundColor = .white
        rebuildConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
        let rebuildButton = LiquidGlass.button(configuration: LiquidGlass.glassButton(rebuildConfig, prominent: true), primaryAction: UIAction { [weak self] _ in self?.onRebuildAgenda?() })
        rebuildButton.accessibilityIdentifier = "briefChangeRebuild"
        let buttons = UIStackView(arrangedSubviews: [UIView(), closeButton, rebuildButton])
        buttons.axis = .horizontal
        buttons.alignment = .center
        buttons.spacing = 4

        let column = UIStackView(arrangedSubviews: [top, buttons])
        column.axis = .vertical
        column.spacing = 6
        let box = padded(column, top: 12, bottom: 8, leading: 14, trailing: 14)
        box.backgroundColor = orange.withAlphaComponent(0.12)
        box.layer.cornerRadius = 14
        box.layer.cornerCurve = .continuous
        box.accessibilityIdentifier = "brief-change-banner"
        return box
    }

    /// 「今日の一言」（見出し・ほめること・気をつけること）。押すと予定を開く。
    private func briefCard() -> UIView {
        let caption = label("今日の一言", style: .footnote, weight: .medium, color: secondaryText)
        var lines: [UIView] = [caption]
        if !brief.headline.isEmpty {
            let headline = label(brief.headline, style: .headline, weight: .bold)
            headline.numberOfLines = 0
            lines.append(headline)
        }
        for text in brief.praise {
            lines.append(briefLine(text, symbol: "checkmark", tint: .systemOrange))
        }
        for text in brief.warnings {
            lines.append(briefLine(text, symbol: "exclamationmark.triangle.fill", tint: .systemRed))
        }
        let column = UIStackView(arrangedSubviews: lines)
        column.axis = .vertical
        column.spacing = 5
        column.setCustomSpacing(4, after: caption)

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
        chevron.tintColor = tertiaryText
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [column, chevron])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 6

        let card = surface(row, insets: NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 10))
        let control = tappable(card) { [weak self] in self?.onOpen?(.agenda) }
        control.isAccessibilityElement = true
        let spoken = ["今日の一言", brief.headline] + brief.praise + brief.warnings
        control.accessibilityLabel = spoken.filter { !$0.isEmpty }.joined(separator: "。")
        control.accessibilityHint = "予定を開きます"
        control.accessibilityIdentifier = "brief-card"
        return control
    }

    private func briefLine(_ text: String, symbol: String, tint: UIColor) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
        icon.tintColor = tint
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let body = label(text, style: .subheadline)
        body.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [icon, body])
        row.axis = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 7
        return row
    }

    // MARK: 今日の面（iPad・Mac）

    private func todayPanel() -> UIView {
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 0
        column.addArrangedSubview(todayHeader())
        column.addArrangedSubview(separator())
        let dense = layout.metricsPerRow != nil
        let metrics = HomeLayout.metrics(hasCards: hasCards).map { metric($0, dense: dense) }
        for (index, row) in layout.rows(of: metrics).enumerated() {
            if index > 0 { column.addArrangedSubview(separator()) }
            column.addArrangedSubview(metricRow(row))
        }
        // 予定がある日だけ、次にやる予定を出す（今のアプリと同じ）。
        let rows = dashboard.agendaTotal > 0 ? Array(dashboard.upcoming.prefix(layout.upcomingLimit)) : []
        for (index, item) in rows.enumerated() {
            column.addArrangedSubview(index == 0 ? separator() : separator(inset: 48))
            column.addArrangedSubview(agendaRow(item, compact: false))
        }
        if let questions = classQuestionsRow() {
            column.addArrangedSubview(separator())
            column.addArrangedSubview(questions)
        }
        return surface(column)
    }

    /// 見出し: 「今日」・日付・（右）予定を開く ›。
    private func todayHeader() -> UIView {
        let title: UIView
        if dot {
            title = DotHeadingView(number: 0, title: "今日")
        } else {
            title = label("今日", style: .headline, weight: .semibold)
        }
        let date = label(dashboard.dateText, style: .footnote, color: secondaryText)
        date.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var open = LiquidGlass.plain()
        open.title = "予定を開く"
        open.image = UIImage(systemName: "chevron.right")
        open.imagePlacement = .trailing
        open.imagePadding = 2
        open.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        open.baseForegroundColor = accent
        open.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        open.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var a = attributes
            a.font = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.semibold)
            return a
        }
        let openButton = LiquidGlass.button(configuration: LiquidGlass.glassButton(open, prominent: false), primaryAction: UIAction { [weak self] _ in self?.onOpen?(.agenda) })
        openButton.accessibilityIdentifier = "todayDashboardOpenAgenda"
        openButton.setContentHuggingPriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [title, date, UIView(), openButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return padded(row, top: 8, bottom: 6, leading: 16, trailing: 8)
    }

    // MARK: 今日のタスク（iPhone）

    private func phoneTasksCard() -> UIView {
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 0

        // 見出しの行を押すと予定を開く。
        let title = label("今日のタスク", style: .headline, weight: .semibold)
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let date = label(dashboard.dateText, style: .footnote, color: secondaryText)
        date.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption1)
        chevron.tintColor = tertiaryText
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        let headerRow = UIStackView(arrangedSubviews: [title, date, UIView(), chevron])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 8
        let header = tappable(padded(headerRow, top: 12, bottom: 10, leading: 16, trailing: 14)) { [weak self] in
            self?.onOpen?(.agenda)
        }
        header.isAccessibilityElement = true
        header.accessibilityLabel = "今日のタスク \(dashboard.dateText)"
        header.accessibilityHint = "予定を開きます"
        header.accessibilityIdentifier = "dash-agenda"
        column.addArrangedSubview(header)

        if dashboard.agendaTotal > 0 {
            column.addArrangedSubview(padded(progressBar(dashboard.agendaFraction), top: 0, bottom: 10))
        }
        let summary = label(HomeText.phoneSummary(dashboard), style: .footnote, weight: .medium, color: secondaryText)
        summary.numberOfLines = 0
        column.addArrangedSubview(padded(summary, top: 0, bottom: 10))
        for item in dashboard.upcoming.prefix(layout.upcomingLimit) {
            column.addArrangedSubview(separator())
            column.addArrangedSubview(agendaRow(item, compact: true))
        }
        if let questions = classQuestionsRow() {
            column.addArrangedSubview(separator())
            column.addArrangedSubview(questions)
        }
        return surface(column)
    }

    /// iPhone の「復習」の面（カード・暗記マーカー・問題を横に並べる）。
    private func reviewCard() -> UIView {
        let metrics = HomeLayout.phoneReviewMetrics(hasCards: hasCards).map { metric($0, dense: true) }
        return surface(metricRow(metrics))
    }

    private func progressBar(_ fraction: Double) -> UIView {
        if dot {
            let bar = DotProgressStripView()
            bar.progress = fraction
            return bar
        }
        let bar = UIProgressView(progressViewStyle: .default)
        bar.progress = Float(fraction)
        bar.isAccessibilityElement = false
        return bar
    }

    // MARK: 数字の帯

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

    /// 数字の帯の1枠（今のアプリの _DashMetric と同じ中身）。
    private func metric(_ kind: HomeLayout.Metric, dense: Bool) -> UIView {
        let d = dashboard
        switch kind {
        case .agenda:
            return metricView(
                title: "今日の予定",
                value: d.agendaTotal == 0 ? "–" : "\(d.agendaDone)",
                unit: d.agendaTotal == 0 ? "" : "/\(d.agendaTotal)",
                detail: d.agendaDetail,
                progress: d.agendaTotal == 0 ? nil : d.agendaFraction,
                highlight: false, dense: dense, identifier: "dash-agenda", destination: .agenda
            )
        case .stickers:
            // 今のアプリと同じく、今日の復習が無い時は押せない。
            return metricView(
                title: "暗記マーカー", value: "\(d.stickersDue)", unit: "問", detail: d.stickerDetail(),
                progress: nil, highlight: d.stickersDue > 0, dense: dense, identifier: "dash-review",
                destination: d.stickersDue > 0 ? .todayReview : nil
            )
        case .cards:
            return metricView(
                title: "カード", value: "\(d.cardsDue ?? 0)", unit: "枚", detail: "今日の復習",
                progress: nil, highlight: false, dense: dense, identifier: "dash-cards", destination: .cards
            )
        case .problems:
            return metricView(
                title: "問題", value: "\(d.assignmentsTodo)", unit: "件",
                detail: d.assignmentsTodo == 0 ? "未提出なし" : "解いて提出",
                progress: nil, highlight: d.assignmentsTodo > 0, dense: dense, identifier: "dash-problems",
                destination: .assignments
            )
        }
    }

    private func metricView(title: String, value: String, unit: String, detail: String, progress: Double?,
                            highlight: Bool, dense: Bool, identifier: String, destination: Destination?) -> UIView {
        let control = UIControl()
        control.accessibilityIdentifier = identifier
        control.isAccessibilityElement = true
        control.accessibilityLabel = "\(title) \(value == "–" ? "なし" : value)\(unit) \(detail)"
        if let destination {
            control.accessibilityTraits = .button
            control.addAction(UIAction { [weak self] _ in self?.onOpen?(destination) }, for: .touchUpInside)
            addPressFeedback(to: control)
        } else {
            control.accessibilityTraits = .staticText
        }

        let caption = label(title, style: .caption1, weight: .medium, color: secondaryText)
        caption.adjustsFontSizeToFitWidth = true
        caption.minimumScaleFactor = 0.8
        let valueView: UIView
        if dot {
            let number = DotMatrixLabel(pitch: dense ? 2.4 : 3, color: highlight ? DotTheme.accent : DotTheme.text)
            number.text = value == "–" ? "-" : value
            number.isAccessibilityElement = false
            valueView = number
        } else {
            let number = UILabel()
            number.text = value
            number.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .monospacedDigitSystemFont(ofSize: dense ? 20 : 24, weight: .semibold))
            number.adjustsFontForContentSizeCategory = true
            number.textColor = highlight ? .tintColor : .label
            valueView = number
        }
        let unitLabel = label(unit, style: .caption1, weight: .medium, color: secondaryText)
        let valueRow = UIStackView(arrangedSubviews: [valueView, unitLabel])
        valueRow.axis = .horizontal
        valueRow.alignment = dot ? .bottom : .lastBaseline
        valueRow.spacing = 2

        let detailLabel = label(detail, style: .caption2, color: tertiaryText)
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
        if let progress { parts.append(progressBar(progress)) }
        parts.append(detailLabel)
        let column = UIStackView(arrangedSubviews: parts)
        column.axis = .vertical
        column.alignment = .fill
        column.spacing = dense ? 4 : 6
        column.isUserInteractionEnabled = false
        column.translatesAutoresizingMaskIntoConstraints = false
        control.addSubview(column)
        let vertical: CGFloat = dense ? 10 : 12
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: control.topAnchor, constant: vertical),
            column.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -vertical),
            column.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: dense ? 12 : 16),
            column.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: dense ? -8 : -14),
        ])
        return control
    }

    // MARK: 次にやる予定

    /// 1行: チェック・時刻（時間帯）・教科（広い時）・内容・分。チェックで済ませ、行を押すと予定を開く。
    private func agendaRow(_ item: TodayDashboard.NextItem, compact: Bool) -> UIView {
        var check = UIButton.Configuration.plain()  // チェックの丸（ボタンではなく印）はガラスにしない
        check.image = UIImage(systemName: "circle")
        check.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
        check.baseForegroundColor = secondaryText
        check.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 6)
        let id = item.id
        let checkButton = LiquidGlass.button(configuration: check, primaryAction: UIAction { [weak self] _ in self?.onToggleItem?(id) })
        checkButton.accessibilityLabel = "「\(item.task)」を済みにする"
        checkButton.accessibilityIdentifier = "dash-item-check-\(item.id)"
        checkButton.setContentHuggingPriority(.required, for: .horizontal)

        let slot = label(item.slot, style: .footnote, color: secondaryText)
        slot.font = digits(.footnote)
        slot.setContentCompressionResistancePriority(.required, for: .horizontal)
        slot.setContentHuggingPriority(.required, for: .horizontal)
        // 時刻の列は幅をそろえる（今のアプリは 46）。
        slot.widthAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true

        var parts: [UIView] = [slot]
        if !compact && !item.subject.isEmpty {
            parts.append(pill(item.subject))
        }
        let task = label(item.task.isEmpty ? "（名前なし）" : item.task, style: .subheadline)
        task.lineBreakMode = .byTruncatingTail
        task.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        task.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parts.append(task)
        if item.minutes > 0 {
            let minutes = label("\(item.minutes)分", style: .footnote, color: secondaryText)
            minutes.font = digits(.footnote)
            minutes.setContentCompressionResistancePriority(.required, for: .horizontal)
            minutes.setContentHuggingPriority(.required, for: .horizontal)
            parts.append(minutes)
        }
        let texts = UIStackView(arrangedSubviews: parts)
        texts.axis = .horizontal
        texts.alignment = .center
        texts.spacing = 10
        let open = tappable(padded(texts, top: 8, bottom: 8, leading: 0, trailing: 16)) { [weak self] in
            self?.onOpen?(.agenda)
        }
        open.isAccessibilityElement = true
        var spoken = [item.slot]
        if !item.subject.isEmpty { spoken.append(item.subject) }
        spoken.append(item.task)
        if item.minutes > 0 { spoken.append("\(item.minutes)分") }
        open.accessibilityLabel = spoken.filter { !$0.isEmpty }.joined(separator: " ")
        open.accessibilityHint = "予定を開きます"

        let row = UIStackView(arrangedSubviews: [checkButton, open])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        return padded(row, top: 0, bottom: 0, leading: 2, trailing: 0)
    }

    /// 授業でわからなかったこと（Swift だけ。今のアプリのホームには無い）。無ければ nil。
    private func classQuestionsRow() -> UIView? {
        guard dashboard.classQuestionsOpen > 0 else { return nil }
        var config = LiquidGlass.plain()
        config.image = UIImage(systemName: "questionmark.bubble")
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        config.title = "わからなかったこと \(dashboard.classQuestionsOpen)件"
        config.baseForegroundColor = secondaryText
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var a = attributes
            a.font = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.medium)
            return a
        }
        let button = LiquidGlass.button(configuration: LiquidGlass.glassButton(config, prominent: false), primaryAction: UIAction { [weak self] _ in self?.onOpen?(.agenda) })
        button.accessibilityIdentifier = "dash-questions"
        button.contentHorizontalAlignment = .leading
        return padded(button, top: 6, bottom: 6, leading: 10, trailing: 16)
    }

    // MARK: 今日の復習を始める

    /// いちばん上の1枠。押せる時: 左に印、「今日の復習」と内訳、右に数と「始める」（枠のどこを押しても始める）。
    /// 無い時: 落ち着いた色で「今日の復習は終わり」と、済んだこと・次の復習の日（押せない）。高さはどちらも同じ2行。
    private func reviewStartCard() -> UIView {
        let d = dashboard
        let active = d.canStartReview
        let icon = UIImageView(image: UIImage(systemName: active ? "play.circle.fill" : "checkmark.circle"))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title2)
        icon.tintColor = active ? accent : secondaryText
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let heading = label(d.reviewStartHeading, style: .headline, weight: .semibold,
                            color: active ? primaryText : secondaryText)
        heading.lineBreakMode = .byTruncatingTail
        let detail = label(d.reviewStartDetail(), style: .caption1, color: secondaryText)
        detail.lineBreakMode = .byTruncatingTail
        let texts = UIStackView(arrangedSubviews: [heading, detail])
        texts.axis = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var parts: [UIView] = [icon, texts]
        if active {
            parts.append(reviewCountView(d.reviewTotal, unit: d.reviewUnit))
            parts.append(reviewStartPill())
        }
        let row = UIStackView(arrangedSubviews: parts)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        let card = surface(row, insets: NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
        guard active else {
            card.isAccessibilityElement = true
            card.accessibilityTraits = .staticText
            card.accessibilityLabel = d.reviewStartSpoken()
            card.accessibilityIdentifier = "home-review-start"
            return card
        }
        let control = tappable(card) { [weak self] in self?.onStartReview?() }
        control.isAccessibilityElement = true
        control.accessibilityLabel = d.reviewStartSpoken()
        control.accessibilityHint = "今日の復習をすぐ始めます"
        control.accessibilityIdentifier = "home-review-start"
        return control
    }

    /// 今日の分の数（ドットなら点の数字、標準なら太い数字）と単位。
    private func reviewCountView(_ n: Int, unit: String) -> UIView {
        let valueView: UIView
        if dot {
            let number = DotMatrixLabel(pitch: 3, color: DotTheme.accent)
            number.text = "\(n)"
            number.isAccessibilityElement = false
            valueView = number
        } else {
            let number = UILabel()
            number.text = "\(n)"
            number.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .monospacedDigitSystemFont(ofSize: 24, weight: .semibold))
            number.adjustsFontForContentSizeCategory = true
            number.textColor = .tintColor
            valueView = number
        }
        let unitLabel = label(unit, style: .caption1, weight: .medium, color: secondaryText)
        let row = UIStackView(arrangedSubviews: [valueView, unitLabel])
        row.axis = .horizontal
        row.alignment = dot ? .bottom : .lastBaseline
        row.spacing = 2
        row.setContentHuggingPriority(.required, for: .horizontal)
        row.setContentCompressionResistancePriority(.required, for: .horizontal)
        return row
    }

    /// 「▶ 始める」の札（見た目だけ。押すのは枠全体）。
    private func reviewStartPill() -> UIView {
        var config = LiquidGlass.filled()
        config.title = "始める"
        config.image = UIImage(systemName: "play.fill")
        config.imagePadding = 4
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        config.cornerStyle = .capsule
        config.baseBackgroundColor = accent
        config.baseForegroundColor = dot ? DotTheme.background : .white
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 14)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var a = attributes
            a.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
            return a
        }
        let button = LiquidGlass.button(configuration: LiquidGlass.glassButton(config, prominent: true))
        button.isUserInteractionEnabled = false
        button.isAccessibilityElement = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    // MARK: 今からやること・最近開いたノート（Swift だけ）

    /// 見出し（「復習」と同じ形）と中身を足す。前の欄との間を少し広く、見出しと中身の間を狭く。
    private func addSection(_ title: String, content: UIView) {
        if let last = stack.arrangedSubviews.last {
            stack.setCustomSpacing(14, after: last)
        }
        let heading = sectionLabel(title)
        stack.addArrangedSubview(heading)
        stack.setCustomSpacing(8, after: heading)
        stack.addArrangedSubview(content)
        stack.setCustomSpacing(16, after: content)
    }

    /// 「今からやること」の面（1〜3行。無ければ「今やることはありません」）。
    private func nowCard(_ items: [HomeNowItem]) -> UIView {
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 0
        if items.isEmpty {
            let icon = UIImageView(image: UIImage(systemName: "checkmark.circle"))
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
            icon.tintColor = secondaryText
            icon.setContentHuggingPriority(.required, for: .horizontal)
            let text = label("今やることはありません", style: .subheadline, color: secondaryText)
            text.numberOfLines = 0
            let row = UIStackView(arrangedSubviews: [icon, text])
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8
            column.addArrangedSubview(padded(row, top: 12, bottom: 12, leading: 16, trailing: 16))
        }
        let compact = layout.arrangement == .phone
        for (index, item) in items.enumerated() {
            if index > 0 { column.addArrangedSubview(separator(inset: 48)) }
            column.addArrangedSubview(nowRow(item, compact: compact))
        }
        let card = surface(column)
        card.accessibilityIdentifier = "home-now"
        return card
    }

    /// 1行: 左に丸（予定の項目）か印、まん中に内容と札・教科・時刻、右にボタン（開く・解く・復習・見直す）。
    /// 行を押しても右のボタンと同じ。
    private func nowRow(_ item: HomeNowItem, compact: Bool) -> UIView {
        let leading: UIView
        if case .agenda(let itemID, _, _, _) = item.kind {
            var check = UIButton.Configuration.plain()  // チェックの丸（ボタンではなく印）はガラスにしない
            check.image = UIImage(systemName: "circle")
            check.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body)
            check.baseForegroundColor = secondaryText
            check.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 6)
            let checkButton = LiquidGlass.button(configuration: check, primaryAction: UIAction { [weak self] _ in self?.onToggleItem?(itemID) })
            checkButton.accessibilityLabel = "「\(item.title)」を済みにする"
            checkButton.accessibilityIdentifier = "home-now-check-\(itemID)"
            checkButton.setContentHuggingPriority(.required, for: .horizontal)
            checkButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            leading = checkButton
        } else {
            let icon = UIImageView(image: UIImage(systemName: item.symbol))
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
            icon.tintColor = item.urgency == .overdue ? .systemRed : secondaryText
            icon.contentMode = .center
            icon.translatesAutoresizingMaskIntoConstraints = false
            // 丸のボタンと同じくらいの幅にして、内容の左をそろえる。
            icon.widthAnchor.constraint(equalToConstant: 38).isActive = true
            icon.setContentHuggingPriority(.required, for: .horizontal)
            leading = icon
        }

        let title = label(item.title.isEmpty ? "（名前なし）" : item.title, style: .subheadline, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.numberOfLines = 1
        var meta: [UIView] = []
        if !item.badge.isEmpty {
            let badge = pill(item.badge)
            if item.urgency == .overdue {
                badge.backgroundColor = UIColor.systemRed.withAlphaComponent(dot ? 0.3 : 0.15)
            } else if item.urgency == .now {
                badge.backgroundColor = accent.withAlphaComponent(dot ? 0.25 : 0.15)
            }
            meta.append(badge)
        }
        // 広い時は教科を札で、iPhone では2行目の字に入れる。
        if !compact && !item.subject.isEmpty {
            meta.append(pill(item.subject))
        }
        var detailParts: [String] = []
        if compact && !item.subject.isEmpty { detailParts.append(item.subject) }
        if !item.detail.isEmpty { detailParts.append(item.detail) }
        let detail = label(detailParts.joined(separator: " ・ "), style: .caption1, color: secondaryText)
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentHuggingPriority(.defaultLow, for: .horizontal)
        meta.append(detail)
        let metaRow = UIStackView(arrangedSubviews: meta)
        metaRow.axis = .horizontal
        metaRow.alignment = .center
        metaRow.spacing = 6
        let texts = UIStackView(arrangedSubviews: [title, metaRow])
        texts.axis = .vertical
        texts.alignment = .fill
        texts.spacing = 4
        let open = tappable(padded(texts, top: 9, bottom: 9, leading: 0, trailing: 8)) { [weak self] in
            self?.onNowItem?(item)
        }
        open.isAccessibilityElement = true
        var spoken: [String] = []
        if !item.badge.isEmpty { spoken.append(item.badge) }
        spoken.append(item.title)
        if !item.subject.isEmpty { spoken.append(item.subject) }
        if !item.detail.isEmpty { spoken.append(item.detail) }
        open.accessibilityLabel = spoken.joined(separator: " ")
        open.accessibilityHint = "\(item.actionTitle)"
        open.setContentHuggingPriority(.defaultLow, for: .horizontal)
        open.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var action = LiquidGlass.filled()
        action.title = item.actionTitle
        action.cornerStyle = .capsule
        action.baseBackgroundColor = accent.withAlphaComponent(dot ? 0.25 : 0.15)
        action.baseForegroundColor = dot ? DotTheme.text : accent
        action.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12)
        action.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var a = attributes
            a.font = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.semibold)
            return a
        }
        let actionButton = LiquidGlass.button(configuration: LiquidGlass.glassButton(action, prominent: true), primaryAction: UIAction { [weak self] _ in self?.onNowItem?(item) })
        actionButton.accessibilityLabel = "\(item.actionTitle)：\(item.title)"
        actionButton.accessibilityIdentifier = "home-now-action"
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [leading, open, actionButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        return padded(row, top: 0, bottom: 0, leading: 2, trailing: 12)
    }

    /// 「最近開いたノート」の横に流れる列。
    private func recentRow(_ notes: [HomeRecentNote]) -> UIView {
        let width = layout.recentCardWidth
        let now = Date()
        var cards: [UIView] = []
        for note in notes {
            let card = HomeRecentNoteCardView(
                note: note, width: width, dot: dot, subtitle: HomeText.recentSubtitle(note, now: now)
            )
            card.onOpen = { [weak self] id in self?.onOpenRecent?(id) }
            card.menuProvider = { [weak self] id, source in self?.recentMenu?(id, source) }
            if !note.isLocked {
                thumbnailProvider?(note.id, { [weak card] image in card?.setThumbnail(image) })
            }
            cards.append(card)
        }
        let row = UIStackView(arrangedSubviews: cards)
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 14
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.alwaysBounceVertical = false
        row.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(row)
        // 紙の影が切れないよう、上下と左右に少し余白を取る。高さは中身に合わせる。
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -4),
            row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -4),
            scroll.frameLayoutGuide.heightAnchor.constraint(equalTo: scroll.contentLayoutGuide.heightAnchor),
        ])
        scroll.accessibilityIdentifier = "home-recent"
        return scroll
    }

    // MARK: 目標

    /// 目標の面: 左に「目標」、右に「○○まで 8日」の札。押すと目標の日の画面。
    private func goalCard() -> UIView {
        let title = label("目標", style: .headline, weight: .semibold)
        title.setContentHuggingPriority(.required, for: .horizontal)
        let pillText = HomeText.goalPill(dashboard.goal)
        let tag = pill(pillText, symbol: "flag")
        if let goal = dashboard.goal, goal.daysLeft <= 7 {
            // 7日を切ったら札を強調の色にする。
            tag.backgroundColor = accent.withAlphaComponent(dot ? 0.25 : 0.15)
        }
        let row = UIStackView(arrangedSubviews: [title, UIView(), tag])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        let card = surface(row, insets: NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        let control = tappable(card) { [weak self] in self?.onOpen?(.goals) }
        control.isAccessibilityElement = true
        control.accessibilityLabel = "目標 \(pillText)"
        control.accessibilityHint = "目標の日を開きます"
        control.accessibilityIdentifier = "dash-goal"
        return control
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
    nonisolated static let elementKind = "todayDashboard"

    let dashboardView = TodayDashboardView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashboardView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dashboardView)
        let bottom = dashboardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        bottom.priority = UILayoutPriority(999)
        // 左右はノートの格子（セクションの余白 14 + セルの余白 10）にそろえる。
        // iPadOS 26 ではサイドバーが一覧の上に浮くので、セーフエリア（サイドバーの右）から測る（左がサイドバーの下に隠れないように）。
        NSLayoutConstraint.activate([
            dashboardView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            dashboardView.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 24),
            dashboardView.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -24),
            bottom,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }
}

/// 「最近開いたノート」の1枚（上に表紙の絵、下に題名と「5分前」など）。
/// 押すと開き（前に見ていたページから。NoteEditorViewController が LastPageMemory で戻す）、長押し・右クリックで本棚と同じメニュー。
/// ロックしたノートは絵を出さず、鍵の印だけにする。
@MainActor
final class HomeRecentNoteCardView: UIView, UIContextMenuInteractionDelegate {
    let noteID: String
    var onOpen: (@MainActor (String) -> Void)?
    var menuProvider: (@MainActor (String, UIView) -> UIMenu?)?

    private let paper = UIView()
    private let thumbnail = UIImageView()

    /// 表紙の縦横比（A4 縦に近い形）。
    static let paperAspect: CGFloat = 1.3

    init(note: HomeRecentNote, width: CGFloat, dot: Bool, subtitle: String) {
        noteID = note.id
        super.init(frame: .zero)
        let primary: UIColor = dot ? DotTheme.text : .label
        let secondary: UIColor = dot ? DotTheme.textSecondary : .secondaryLabel

        paper.translatesAutoresizingMaskIntoConstraints = false
        paper.layer.cornerRadius = 8
        paper.layer.cornerCurve = .continuous
        if dot {
            paper.layer.borderWidth = 1
            paper.layer.borderColor = DotTheme.hairline.cgColor
        } else {
            paper.layer.shadowColor = UIColor.black.cgColor
            paper.layer.shadowOpacity = 0.12
            paper.layer.shadowRadius = 3
            paper.layer.shadowOffset = CGSize(width: 0, height: 1)
            paper.layer.borderWidth = 0.5
            paper.layer.borderColor = UIColor.separator.cgColor
        }
        if note.isLocked {
            paper.backgroundColor = dot ? DotTheme.tileRaised : .tertiarySystemFill
            let lock = UIImageView(image: UIImage(systemName: "lock.fill"))
            lock.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title2)
            lock.tintColor = secondary
            lock.translatesAutoresizingMaskIntoConstraints = false
            paper.addSubview(lock)
            NSLayoutConstraint.activate([
                lock.centerXAnchor.constraint(equalTo: paper.centerXAnchor),
                lock.centerYAnchor.constraint(equalTo: paper.centerYAnchor),
            ])
        } else {
            paper.backgroundColor = .white
            thumbnail.translatesAutoresizingMaskIntoConstraints = false
            thumbnail.contentMode = .scaleAspectFill
            thumbnail.clipsToBounds = true
            thumbnail.layer.cornerRadius = 8
            thumbnail.layer.cornerCurve = .continuous
            thumbnail.isAccessibilityElement = false
            paper.addSubview(thumbnail)
            NSLayoutConstraint.activate([
                thumbnail.topAnchor.constraint(equalTo: paper.topAnchor),
                thumbnail.bottomAnchor.constraint(equalTo: paper.bottomAnchor),
                thumbnail.leadingAnchor.constraint(equalTo: paper.leadingAnchor),
                thumbnail.trailingAnchor.constraint(equalTo: paper.trailingAnchor),
            ])
        }

        if !note.classBadge.isEmpty {
            // 授業に合わせて前に出したノートの札（「授業中」「次の授業」）を、表紙の左上に。
            let badgeLabel = UILabel()
            badgeLabel.text = note.classBadge
            badgeLabel.font = UIFont.preferredFont(forTextStyle: .caption2).withWeight(.semibold)
            badgeLabel.textColor = .white
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            let badge = UIView()
            badge.backgroundColor = dot ? DotTheme.accent : UIColor.tintColor
            badge.layer.cornerRadius = 6
            badge.layer.cornerCurve = .continuous
            badge.isUserInteractionEnabled = false
            badge.isAccessibilityElement = false
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(badgeLabel)
            paper.addSubview(badge)
            NSLayoutConstraint.activate([
                badgeLabel.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
                badgeLabel.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2),
                badgeLabel.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 6),
                badgeLabel.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -6),
                badge.topAnchor.constraint(equalTo: paper.topAnchor, constant: 6),
                badge.leadingAnchor.constraint(equalTo: paper.leadingAnchor, constant: 6),
                badge.trailingAnchor.constraint(lessThanOrEqualTo: paper.trailingAnchor, constant: -6),
            ])
        }

        let titleLabel = UILabel()
        titleLabel.text = note.title.isEmpty ? "無題のノート" : note.title
        titleLabel.font = UIFont.preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = primary
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        let subtitleLabel = UILabel()
        subtitleLabel.text = subtitle
        subtitleLabel.font = UIFont.monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .regular)
        subtitleLabel.textColor = secondary
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let column = UIStackView(arrangedSubviews: [paper, titleLabel, subtitleLabel])
        column.axis = .vertical
        column.alignment = .fill
        column.spacing = 3
        column.setCustomSpacing(7, after: paper)
        column.isUserInteractionEnabled = false
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: width),
            paper.heightAnchor.constraint(equalTo: paper.widthAnchor, multiplier: Self.paperAspect),
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
        var spoken = [titleLabel.text ?? ""]
        if !note.classBadge.isEmpty { spoken.append(note.classBadge) }
        if note.isLocked { spoken.append("ロック") }
        if !note.subject.isEmpty { spoken.append(note.subject) }
        spoken.append(subtitle)
        accessibilityLabel = spoken.joined(separator: " ")
        accessibilityHint = "前に見ていたページから開きます"
        accessibilityIdentifier = "home-recent-\(note.id)"

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func setThumbnail(_ image: UIImage) {
        thumbnail.image = image
    }

    @objc private func tapped() {
        onOpen?(noteID)
    }

    // MARK: UIContextMenuInteractionDelegate

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = menuProvider?(noteID, self) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}
