import UIKit

/// スタディサプリの受講予定表を、前のアプリと同じ「講座 × 週」の大きなマス目で出す。
/// 左に講座の名前（固定）、右に週の列（横に流れる。開くと今週が真ん中に来る）。
/// 色と数はサーバーがスタサプで確認した状態だけで決まる。マスを長押しすると講ごとに自分で完了にできる
/// （表の色は変わらず、「自分で+1」のように別に出す）。マスを押すと講座のページを開く。
/// 右上のボタンで、1週ずつ並べる表（SapuriViewController）にも切り替えられる。
final class SapuriGridViewController: UIViewController, UIContextMenuInteractionDelegate {
    private enum Phase { case past, current, future }

    private static let labelWidth: CGFloat = 112
    private static let columnWidth: CGFloat = 124
    private static let headerHeight: CGFloat = 52
    private static let rowHeight: CGFloat = 76

    private let hub: AgendaHub
    private let scroll = UIScrollView()
    private let content = UIStackView()
    private let weeksScroll = UIScrollView()
    private var jumped = false
    /// 長押しメニュー用に、マスの view から講座と週を引く。
    private var cellTargets: [ObjectIdentifier: (course: String, week: String)] = [:]

    init(hub: AgendaHub) {
        self.hub = hub
        super.init(nibName: nil, bundle: nil)
        title = "受講予定表"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var service: SapuriService { hub.sapuri }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        GlassScreen.applyBackground(view)  // ホームと同じ背景（12/21「統一感」）
        navigationItem.largeTitleDisplayMode = .never
        let list = UIBarButtonItem(image: UIImage(systemName: "list.bullet"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.navigationController?.pushViewController(SapuriViewController(hub: self.hub), animated: true)
        })
        list.accessibilityLabel = "1週ずつ見る"
        navigationItem.rightBarButtonItem = list

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        content.axis = .vertical
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -40),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        rebuild()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        jumpToCurrentIfNeeded()
    }

    @objc private func dataChanged() { rebuild() }

    // MARK: 組み立て

    private func phase(_ w: SapuriWeek) -> Phase {
        let key = SapuriSchedule.mondayKey(hub.agenda.now())
        if w.start < key { return .past }
        return w.start == key ? .current : .future
    }

    private func rebuild() {
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        cellTargets.removeAll()
        guard let s = service.schedule, !s.courses.isEmpty, !s.weeks.isEmpty else {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "calendar")
            config.text = "受講予定表はまだありません"
            config.secondaryText = "家のサーバーが毎朝6:30と夜22:30に作ります。"
            contentUnavailableConfiguration = config
            return
        }
        contentUnavailableConfiguration = nil
        content.addArrangedSubview(intro(s))
        content.addArrangedSubview(grid(s))
    }

    private func intro(_ s: SapuriSchedule) -> UIView {
        var rows: [UIView] = []
        // 凡例（色だけに頼らず、記号と文字も付ける）。
        var legend: [UIView] = []
        for st in SapuriStatus.allCases {
            let icon = Self.statusIcon(st, color: AgendaStyle.sapuriColor(st), side: 15)
            let text = label(s.legendOf(st), style: .caption1, lines: 1)
            text.setContentHuggingPriority(.required, for: .horizontal)
            let item = UIStackView(arrangedSubviews: [icon, text])
            item.spacing = 4
            item.alignment = .center
            legend.append(item)
        }
        let legendRow = UIStackView(arrangedSubviews: legend)
        legendRow.spacing = 14
        legendRow.alignment = .center
        let legendScroll = UIScrollView()
        legendScroll.showsHorizontalScrollIndicator = false
        legendRow.translatesAutoresizingMaskIntoConstraints = false
        legendScroll.addSubview(legendRow)
        NSLayoutConstraint.activate([
            legendRow.topAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.topAnchor),
            legendRow.bottomAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.bottomAnchor),
            legendRow.leadingAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.leadingAnchor),
            legendRow.trailingAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.trailingAnchor),
            legendScroll.heightAnchor.constraint(equalTo: legendRow.heightAnchor),
        ])
        rows.append(legendScroll)

        var note = "色と数はスタサプで確認できた状態です。マスを長押しして講を押すと、自分で完了にできます（「自分で+1」のように別に出ます）。"
        if !s.updated.isEmpty, let d = AgendaTime.parse(s.updated) {
            let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
            note += " 更新 \(c.month ?? 0)/\(c.day ?? 0) \(c.hour ?? 0):\(String(format: "%02d", c.minute ?? 0))"
        }
        rows.append(label(note, style: .caption2, color: .tertiaryLabel))
        if let i = s.currentWeekIndex(hub.agenda.now()), !s.weeks[i].note.isEmpty {
            rows.append(label(s.weeks[i].note, style: .footnote, color: .secondaryLabel))
        }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 0, trailing: 16)
        return stack
    }

    private func grid(_ s: SapuriSchedule) -> UIView {
        // 左: 講座の名前（固定）。
        let labels = UIStackView()
        labels.axis = .vertical
        let corner = UIView()
        corner.heightAnchor.constraint(equalToConstant: Self.headerHeight).isActive = true
        labels.addArrangedSubview(corner)
        for c in s.courses { labels.addArrangedSubview(courseLabel(c)) }
        labels.widthAnchor.constraint(equalToConstant: Self.labelWidth).isActive = true

        // 右: 週の列（横に流れる）。
        weeksScroll.subviews.forEach { $0.removeFromSuperview() }
        weeksScroll.showsHorizontalScrollIndicator = true
        weeksScroll.alwaysBounceHorizontal = true
        let columns = UIStackView()
        columns.axis = .horizontal
        columns.alignment = .top
        columns.translatesAutoresizingMaskIntoConstraints = false
        for w in s.weeks { columns.addArrangedSubview(weekColumn(s, w)) }
        weeksScroll.addSubview(columns)
        NSLayoutConstraint.activate([
            columns.topAnchor.constraint(equalTo: weeksScroll.contentLayoutGuide.topAnchor),
            columns.bottomAnchor.constraint(equalTo: weeksScroll.contentLayoutGuide.bottomAnchor),
            columns.leadingAnchor.constraint(equalTo: weeksScroll.contentLayoutGuide.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: weeksScroll.contentLayoutGuide.trailingAnchor),
            weeksScroll.heightAnchor.constraint(equalTo: columns.heightAnchor),
        ])

        let row = UIStackView(arrangedSubviews: [labels, weeksScroll])
        row.axis = .horizontal
        row.alignment = .top
        return row
    }

    private func courseLabel(_ c: SapuriCourse) -> UIView {
        let name = label(c.displayLabel, style: .subheadline, weight: .bold, lines: 2)
        var items: [UIView] = [name]
        if c.missing { items.append(label("講座情報なし", style: .caption2, color: .systemOrange)) }
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        let box = UIControl()
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: Self.rowHeight),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        if c.canOpen {
            let key = c.key
            box.addAction(UIAction { [weak self] _ in self?.open(key) }, for: .touchUpInside)
            box.accessibilityTraits = .button
            box.accessibilityHint = "講座のページを開く"
        }
        box.isAccessibilityElement = true
        box.accessibilityLabel = c.displayLabel
        return box
    }

    private func weekColumn(_ s: SapuriSchedule, _ w: SapuriWeek) -> UIView {
        let ph = phase(w)
        let isCurrent = ph == .current
        let column = UIStackView()
        column.axis = .vertical
        column.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
        if isCurrent {
            column.backgroundColor = UIColor.tintColor.withAlphaComponent(0.08)
            column.layer.borderColor = UIColor.tintColor.withAlphaComponent(0.5).cgColor
            column.layer.borderWidth = 1
            column.layer.cornerRadius = 8
        }
        // 見出し: 今週 / 12/14〜 / 週の名前。
        var head: [UIView] = []
        if isCurrent { head.append(label("今週", style: .caption2, weight: .heavy, color: .tintColor)) }
        let md = AgendaTime.monthDay(w.start)
        head.append(label("\(md)〜", style: .subheadline, weight: isCurrent ? .heavy : .semibold, color: isCurrent ? .tintColor : .label))
        if !w.label.isEmpty && w.label != md {
            head.append(label(w.label, style: .caption2, color: .tertiaryLabel, lines: 1))
        }
        let headStack = UIStackView(arrangedSubviews: head)
        headStack.axis = .vertical
        headStack.alignment = .center
        headStack.translatesAutoresizingMaskIntoConstraints = false
        let headBox = UIView()
        headBox.addSubview(headStack)
        NSLayoutConstraint.activate([
            headBox.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            headStack.centerXAnchor.constraint(equalTo: headBox.centerXAnchor),
            headStack.centerYAnchor.constraint(equalTo: headBox.centerYAnchor),
            headStack.widthAnchor.constraint(lessThanOrEqualTo: headBox.widthAnchor, constant: -8),
        ])
        column.addArrangedSubview(headBox)
        for c in s.courses { column.addArrangedSubview(cell(c, w, ph)) }
        return column
    }

    private func cell(_ c: SapuriCourse, _ w: SapuriWeek, _ ph: Phase) -> UIView {
        let outer = UIView()
        outer.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        let data = w.cell(c.key)
        if data.lectures.isEmpty {
            let dash = label("—", style: .body, color: .tertiaryLabel)
            dash.translatesAutoresizingMaskIntoConstraints = false
            outer.addSubview(dash)
            NSLayoutConstraint.activate([
                dash.centerXAnchor.constraint(equalTo: outer.centerXAnchor),
                dash.centerYAnchor.constraint(equalTo: outer.centerYAnchor),
            ])
            return outer
        }
        // スタサプ以外の教材は確かめる手段が無いので、自分で完了にした分をそのまま完了として出す。
        let selfDone = service.selfDone(data, course: c.key)
        let selfOnly = c.selfOnly
        let selfText = !selfOnly && selfDone > 0 ? "・自分で+\(selfDone)" : ""
        let doneCount = selfOnly ? min(max(data.done + selfDone, 0), data.total) : data.done
        let ratio = selfOnly && data.total > 0 ? Double(doneCount) / Double(data.total) : data.ratio
        let overall: SapuriStatus = !selfOnly || data.total == 0
            ? data.overall
            : (doneCount >= data.total ? .done : (doneCount > 0 ? .part : .todo))
        let countText = selfOnly ? overall.short : "\(data.done)/\(data.total)講\(selfText)"
        let color = AgendaStyle.sapuriColor(overall)
        let text = SapuriText.cell(c, data)
        let textLines = selfOnly ? 2 : 1

        let box = UIView()
        box.layer.cornerRadius = 12
        box.layer.cornerCurve = .continuous
        box.translatesAutoresizingMaskIntoConstraints = false
        outer.addSubview(box)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: outer.topAnchor, constant: 4),
            box.bottomAnchor.constraint(equalTo: outer.bottomAnchor, constant: -4),
            box.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: 4),
            box.trailingAnchor.constraint(equalTo: outer.trailingAnchor, constant: -4),
        ])
        var rows: [UIView] = []
        let phaseText: String
        switch ph {
        case .current:
            box.backgroundColor = .tertiarySystemFill
            rows.append(label(text, style: .footnote, weight: .bold, lines: textLines))
            rows.append(ProgressBar(fill: ratio, selfFill: !selfOnly && selfDone > 0 && data.total > 0
                                    ? min(data.ratio + Double(selfDone) / Double(data.total), 1) : 0,
                                    color: AgendaStyle.sapuriColor(.done)))
            rows.append(label(countText, style: .caption2, weight: .semibold, color: .secondaryLabel))
            phaseText = "今週 \(countText)"
        case .past:
            box.backgroundColor = color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.14)
            box.layer.borderColor = color.withAlphaComponent(0.55).cgColor
            box.layer.borderWidth = 1
            rows.append(label(text, style: .footnote, weight: .bold, lines: textLines))
            let icon = Self.statusIcon(overall, color: color, side: 14)
            let status = label(selfOnly ? overall.short : "\(overall.short) \(data.done)/\(data.total)\(selfText)",
                               style: .caption2, weight: .bold, color: color, lines: 1)
            let line = UIStackView(arrangedSubviews: [icon, status])
            line.spacing = 4
            line.alignment = .center
            rows.append(line)
            phaseText = "\(overall.short)\(selfText)"
        case .future:
            box.backgroundColor = UIColor.tertiarySystemFill.withAlphaComponent(0.6)
            rows.append(label(text, style: .footnote, lines: 2))
            phaseText = "予定"
        }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 5
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            stack.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: box.topAnchor, constant: 4),
        ])
        box.isAccessibilityElement = true
        box.accessibilityTraits = .button
        box.accessibilityLabel = "\(c.displayLabel) \(AgendaTime.monthDay(w.start))の週 \(text) \(phaseText)"
        box.accessibilityHint = "長押しで講ごとに自分で完了にできます"
        cellTargets[ObjectIdentifier(box)] = (c.key, w.start)
        let key = c.key
        box.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(cellTapped(_:))))
        box.addInteraction(UIContextMenuInteraction(delegate: self))
        box.accessibilityIdentifier = key
        return outer
    }

    // MARK: 操作

    @objc private func cellTapped(_ g: UITapGestureRecognizer) {
        guard let v = g.view, let target = cellTargets[ObjectIdentifier(v)] else { return }
        open(target.course)
    }

    private func open(_ courseKey: String) {
        // URL はここで開くときだけ使う（ほかに出さない）。
        guard let url = service.courseURL(courseKey) else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            guard !ok, let self else { return }
            let alert = UIAlertController(title: nil, message: "講座のページを開けませんでした", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let v = interaction.view, let target = cellTargets[ObjectIdentifier(v)],
              let s = service.schedule, let course = s.course(target.course),
              let week = s.weeks.first(where: { $0.start == target.week }) else { return nil }
        let data = week.cell(course.key)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var children: [UIMenuElement] = []
            let openAction = UIAction(title: "講座を開く", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                self?.open(course.key)
            }
            if !course.canOpen { openAction.attributes = .disabled }
            children.append(openAction)
            var lectures: [UIMenuElement] = []
            for n in data.lectures {
                let status = data.statusOf(n)
                let title = "\(course.lectureTitle(n)) \(course.lectureDetail(n))".trimmingCharacters(in: .whitespaces)
                if status == .done {
                    // スタサプで完了を確認できた講は、そのまま（取り消せない）。
                    let a = UIAction(title: "完了  \(title)", image: UIImage(systemName: status.symbolName)) { _ in }
                    a.attributes = .disabled
                    lectures.append(a)
                    continue
                }
                let selfReported = self.service.isSelfReported(course.key, n)
                let a = UIAction(title: selfReported ? "完了（自分で）  \(title)" : "\(status.short)  \(title)",
                                 image: UIImage(systemName: selfReported ? "checkmark.circle" : status.symbolName)) { [weak self] _ in
                    self?.service.setSelfReported(course.key, n, !selfReported)
                }
                lectures.append(a)
            }
            if !lectures.isEmpty { children.append(UIMenu(title: "", options: .displayInline, children: lectures)) }
            return UIMenu(title: course.displayLabel, children: children)
        }
    }

    private func jumpToCurrentIfNeeded() {
        guard !jumped, let s = service.schedule, let i = s.currentWeekIndex(hub.agenda.now()),
              weeksScroll.bounds.width > 0, weeksScroll.contentSize.width > 0 else { return }
        jumped = true
        let viewport = weeksScroll.bounds.width
        let maxX = max(weeksScroll.contentSize.width - viewport, 0)
        let target = min(max(CGFloat(i) * Self.columnWidth - (viewport - Self.columnWidth) / 2, 0), maxX)
        weeksScroll.setContentOffset(CGPoint(x: target, y: 0), animated: false)
    }

    // MARK: 部品

    /// 状態の丸。大きさを決めておく（決めないと、横に引き伸ばされて楕円になっていた）。
    private static func statusIcon(_ status: SapuriStatus, color: UIColor, side: CGFloat) -> UIImageView {
        let icon = UIImageView(image: UIImage(systemName: status.symbolName,
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: side - 2)))
        icon.tintColor = color
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: side),
            icon.heightAnchor.constraint(equalToConstant: side),
        ])
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        return icon
    }

    private func label(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight? = nil,
                       color: UIColor = .label, lines: Int = 0) -> UILabel {
        let l = UILabel()
        l.text = text
        if let weight {
            let base = UIFont.preferredFont(forTextStyle: style)
            l.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: base.pointSize, weight: weight))
        } else {
            l.font = .preferredFont(forTextStyle: style)
        }
        l.adjustsFontForContentSizeCategory = true
        l.textColor = color
        l.numberOfLines = lines
        l.lineBreakMode = .byTruncatingTail
        return l
    }
}

/// 今週のマスの進み具合のバー（確認済みの分を濃く、自分で完了にした分をその先に薄く）。
private final class ProgressBar: UIView {
    private let fill: Double
    private let selfFill: Double
    private let color: UIColor
    private let track = UIView()
    private let selfBar = UIView()
    private let bar = UIView()

    init(fill: Double, selfFill: Double, color: UIColor) {
        self.fill = min(max(fill, 0), 1)
        self.selfFill = min(max(selfFill, 0), 1)
        self.color = color
        super.init(frame: .zero)
        layer.cornerRadius = 3
        clipsToBounds = true
        track.backgroundColor = .separator
        selfBar.backgroundColor = color.withAlphaComponent(0.35)
        bar.backgroundColor = color
        [track, selfBar, bar].forEach(addSubview)
        heightAnchor.constraint(equalToConstant: 6).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        selfBar.frame = CGRect(x: 0, y: 0, width: bounds.width * selfFill, height: bounds.height)
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width * fill, height: bounds.height)
    }
}
