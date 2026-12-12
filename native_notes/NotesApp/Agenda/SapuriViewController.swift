import UIKit

/// スタディサプリの受講予定表。今のアプリの大きなマス目の代わりに、1週ずつ講座と講を並べる（下のバーで週を移る）。
/// 色と記号はサーバーがスタサプで確認した状態だけで決まり、丸を押すと自分で完了にできる（表の色は変わらない）。
final class SapuriViewController: UITableViewController {
    private let hub: AgendaHub
    private var weekIndex: Int?

    init(hub: AgendaHub) {
        self.hub = hub
        super.init(style: .insetGrouped)
        title = "受講予定表"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var service: SapuriService { hub.sapuri }
    private var schedule: SapuriSchedule? { service.schedule }

    private var week: SapuriWeek? {
        guard let s = schedule, let i = weekIndex, s.weeks.indices.contains(i) else { return nil }
        return s.weeks[i]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(AgendaCheckCell.self, forCellReuseIdentifier: AgendaCheckCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.register(UITableViewHeaderFooterView.self, forHeaderFooterViewReuseIdentifier: "header")
        NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        jumpToCurrentWeek()
        rebuild()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(schedule?.weeks.isEmpty ?? true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    @objc private func dataChanged() {
        if weekIndex == nil { jumpToCurrentWeek() }
        rebuild()
    }

    private func jumpToCurrentWeek() {
        guard let s = schedule, !s.weeks.isEmpty else {
            weekIndex = nil
            return
        }
        let now = hub.agenda.now()
        if let i = s.currentWeekIndex(now) {
            weekIndex = i
        } else {
            // 今週が表に無ければ、今より後の最初の週、なければ最後の週。
            let key = SapuriSchedule.mondayKey(now)
            weekIndex = s.weeks.firstIndex { $0.start > key } ?? s.weeks.count - 1
        }
    }

    private func rebuild() {
        let s = schedule
        if s == nil || s?.courses.isEmpty == true || s?.weeks.isEmpty == true {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "calendar")
            config.text = "受講予定表はまだありません"
            config.secondaryText = "家のサーバーが毎朝6:30と夜22:30に作ります。"
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
        updateToolbar()
        tableView.reloadData()
    }

    private func updateToolbar() {
        guard let s = schedule, let i = weekIndex else {
            setToolbarItems(nil, animated: false)
            return
        }
        let prev = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), primaryAction: UIAction { [weak self] _ in
            self?.moveWeek(-1)
        })
        prev.isEnabled = i > 0
        prev.accessibilityLabel = "前の週"
        let next = UIBarButtonItem(image: UIImage(systemName: "chevron.right"), primaryAction: UIAction { [weak self] _ in
            self?.moveWeek(1)
        })
        next.isEnabled = i < s.weeks.count - 1
        next.accessibilityLabel = "次の週"
        let current = s.currentWeekIndex(hub.agenda.now())
        let thisWeek = UIBarButtonItem(title: "今週", primaryAction: UIAction { [weak self] _ in
            self?.jumpToCurrentWeek()
            self?.rebuild()
        })
        thisWeek.isEnabled = current != nil && current != i
        setToolbarItems([prev, .flexibleSpace(), thisWeek, .flexibleSpace(), next], animated: false)
    }

    private func moveWeek(_ delta: Int) {
        guard let s = schedule, let i = weekIndex else { return }
        weekIndex = min(max(i + delta, 0), s.weeks.count - 1)
        rebuild()
    }

    private func weekTitle(_ w: SapuriWeek, current: Bool) -> String {
        let range = "\(AgendaTime.monthDay(w.start))〜\(AgendaTime.monthDay(w.end))"
        let base = w.label.isEmpty ? range : "\(w.label)（\(range)）"
        return current ? "今週 ・ \(base)" : base
    }

    // MARK: 表（0: 週と凡例、1…: 講座）

    override func numberOfSections(in tableView: UITableView) -> Int {
        guard let s = schedule, week != nil else { return 0 }
        return 1 + s.courses.count
    }

    private func rows(for course: SapuriCourse) -> [Int] { week?.cell(course.key).lectures ?? [] }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let s = schedule else { return 0 }
        if section == 0 { return SapuriStatus.allCases.count }
        let course = s.courses[section - 1]
        return max(rows(for: course).count, 1) + (course.canOpen ? 1 : 0)
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let s = schedule, let w = week else { return nil }
        let view = tableView.dequeueReusableHeaderFooterView(withIdentifier: "header")
        var config = UIListContentConfiguration.prominentInsetGroupedHeader()
        if section == 0 {
            config.text = weekTitle(w, current: s.currentWeekIndex(hub.agenda.now()) == weekIndex)
        } else {
            let course = s.courses[section - 1]
            let cell = w.cell(course.key)
            config.text = course.displayLabel
            var detail: [String] = []
            if cell.total > 0 { detail.append("\(cell.done)/\(cell.total)") }
            let selfDone = service.selfDone(cell, course: course.key)
            if selfDone > 0 { detail.append("自分で+\(selfDone)") }
            config.secondaryText = detail.isEmpty ? nil : detail.joined(separator: " ・ ")
            config.prefersSideBySideTextAndSecondaryText = true
            config.image = UIImage(systemName: cell.overall.symbolName)
            config.imageProperties.tintColor = AgendaStyle.sapuriColor(cell.overall)
        }
        view?.contentConfiguration = config
        return view
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard let s = schedule else { return nil }
        if section == 0 {
            var text = "色と数はスタサプで確認できた状態です。丸を押すと自分で完了にできます（「自分で+1」のように別に出ます）。"
            if !s.updated.isEmpty, let d = AgendaTime.parse(s.updated) {
                let c = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
                text += " 更新 \(c.month ?? 0)/\(c.day ?? 0) \(c.hour ?? 0):\(String(format: "%02d", c.minute ?? 0))"
            }
            if let note = week?.note, !note.isEmpty { text = note + "\n" + text }
            return text
        }
        let course = s.courses[section - 1]
        return course.missing ? "講座情報なし" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let s = schedule else { return UITableViewCell() }
        if indexPath.section == 0 {
            let status = SapuriStatus.allCases[indexPath.row]
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            var config = UIListContentConfiguration.cell()
            config.image = UIImage(systemName: status.symbolName)
            config.imageProperties.tintColor = AgendaStyle.sapuriColor(status)
            config.text = s.legendOf(status)
            config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
            cell.contentConfiguration = config
            cell.selectionStyle = .none
            return cell
        }
        let course = s.courses[indexPath.section - 1]
        let lectures = rows(for: course)
        let lectureRows = max(lectures.count, 1)
        if indexPath.row >= lectureRows {
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            var config = UIListContentConfiguration.cell()
            config.text = "講座を開く"
            config.image = UIImage(systemName: "arrow.up.right.square")
            config.textProperties.color = .tintColor
            cell.contentConfiguration = config
            cell.selectionStyle = .default
            return cell
        }
        if lectures.isEmpty {
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            var config = UIListContentConfiguration.cell()
            config.text = "この週の予定はありません"
            config.textProperties.color = .secondaryLabel
            cell.contentConfiguration = config
            cell.selectionStyle = .none
            return cell
        }
        let n = lectures[indexPath.row]
        let status = week?.cell(course.key).statusOf(n) ?? .unknown
        let selfReported = service.isSelfReported(course.key, n)
        let verified = status == .done
        let cell = tableView.dequeueReusableCell(withIdentifier: AgendaCheckCell.reuseID, for: indexPath)
        let detail = [course.lectureDetail(n), verified ? "スタサプで確認済み" : (selfReported ? "自分で完了 ・ スタサプでは\(status.short)" : status.short)]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        (cell as? AgendaCheckCell)?.configure(
            .init(title: course.lectureTitle(n), detail: detail, detailColor: verified ? AgendaStyle.sapuriColor(.done) : .secondaryLabel,
                  checked: verified || selfReported, locked: verified,
                  tint: verified ? AgendaStyle.sapuriColor(.done) : .tintColor),
            onToggle: verified ? nil : { [weak self] in
                self?.service.setSelfReported(course.key, n, !selfReported)
            }
        )
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard indexPath.section > 0, let s = schedule else { return false }
        let course = s.courses[indexPath.section - 1]
        return course.canOpen && indexPath.row >= max(rows(for: course).count, 1)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section > 0, let s = schedule else { return }
        let course = s.courses[indexPath.section - 1]
        // URL はここで開くときだけ使う（ほかに出さない）。
        guard let url = service.courseURL(course.key) else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            guard !ok, let self else { return }
            let alert = UIAlertController(title: nil, message: "講座のページを開けませんでした", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(alert, animated: true)
        }
    }
}
