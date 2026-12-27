import UIKit

/// 束・教科の「出す量」を選ぶメニュー（自動・最優先・優先・ふつう・少なめ・休み）。
@MainActor
enum ReviewPriorityMenu {
    static func make(title: String, chosen: ReviewPriority?, automatic: ReviewPriority,
                     choose: @escaping @MainActor (ReviewPriority?) -> Void) -> UIMenu {
        let auto = UIAction(title: "自動（\(automatic.label)）", state: chosen == nil ? .on : .off) { _ in choose(nil) }
        let fixed = ReviewPriority.allCases.map { p in
            UIAction(title: p.label, state: chosen == p ? .on : .off) { _ in choose(p) }
        }
        return UIMenu(title: title, options: [.displayInline, .singleSelection], children: [auto] + fixed)
    }
}

/// 復習の量: 1日の上限と、教科ごとの出す量。今日の復習の画面の右上から開く。
/// 上限ごとに、かかる分と、たまっている分がなくなるまでの日数を、今のカードで計算して並べる。
@MainActor
final class ReviewLimitViewController: UITableViewController {
    private let library: CardLibrary
    private var limits: [Int] = []
    private var subjects: [(name: String, due: Int)] = []
    private var results: [Int: ReviewForecast.Result] = [:]
    private var calculation: Task<Void, Never>?

    init(library: CardLibrary) {
        self.library = library
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "復習の量"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.accessibilityIdentifier = "reviewLimitTable"
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        calculation?.cancel()
    }

    private func reload() {
        let store = library.store
        let current = ReviewLimitSettings.limit() ?? 0
        limits = ReviewLimitSettings.choices
        if !limits.contains(current) { limits.insert(current, at: 0) }
        var due: [String: Int] = [:]
        for info in store.deckList { due[info.subject, default: 0] += store.statsOf(info.id).due }
        subjects = due.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }.map { ($0.key, $0.value) }
        results = [:]
        tableView.reloadData()

        // 何か月分も進めてみるので、裏で計算する。
        let forecast = store.forecast()
        let limits = limits
        calculation?.cancel()
        calculation = Task { [weak self] in
            for n in limits {
                let result = await Task.detached(priority: .userInitiated) {
                    forecast.run(limit: n > 0 ? n : nil, from: Date())
                }.value
                guard !Task.isCancelled, let self else { return }
                self.results[n] = result
                self.tableView.reloadSections(IndexSet(integer: 0), with: .none)
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? limits.count : subjects.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "1日に出すカード" : "教科ごとの出す量"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            let due = subjects.reduce(0) { $0 + $1.due }
            return "いま期限が来ているカードは\(due)枚です。上限に入らないカードは消えず、後の日に回ります。"
                + "分は見積もりで、日数に新しく覚えるカードは入っていません。予定の「カード」から開く分は、上限と関係なく全部出ます。"
        }
        return "最優先は、期限が来た分を先に全部出します。優先は多めに、間隔も短めに出します。少なめはその逆です。休みは「今日の復習」に出しません。"
            + "束ごとに変えるときは、その束の右上のカレンダーのボタンから選びます。この設定はこの端末だけです。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        cell.accessoryView = nil
        cell.accessoryType = .none
        if indexPath.section == 0 {
            let n = limits[indexPath.row]
            content.text = n == 0 ? "上限なし" : "\(n)枚"
            content.secondaryText = results[n].map(Self.describe) ?? "計算しています…"
            cell.accessoryType = n == (ReviewLimitSettings.limit() ?? 0) ? .checkmark : .none
            cell.selectionStyle = .default
            cell.accessibilityIdentifier = "reviewLimit-\(n)"
        } else {
            let s = subjects[indexPath.row]
            content.text = s.name.isEmpty ? WeakPointReport.noSubject : s.name
            content.secondaryText = "期限が来たカード \(s.due)枚"
            let chosen = ReviewLimitSettings.subjectOverride(s.name)
            let automatic = ReviewPriority.detect(subject: s.name)
            let button = UIButton(type: .system)
            button.setTitle(chosen?.label ?? "自動（\(automatic.label)）", for: .normal)
            button.showsMenuAsPrimaryAction = true
            button.menu = ReviewPriorityMenu.make(title: "出す量", chosen: chosen, automatic: automatic) { [weak self] p in
                ReviewLimitSettings.setSubjectOverride(p, for: s.name)
                self?.reload()
            }
            button.sizeToFit()
            cell.accessoryView = button
            cell.selectionStyle = .none
            cell.accessibilityIdentifier = "reviewPriority-\(s.name)"
        }
        cell.contentConfiguration = content
        return cell
    }

    /// 「1日 約12分・25日で追いつく」。
    static func describe(_ r: ReviewForecast.Result) -> String {
        let time = "1日 約\(r.minutes)分（見積もり）"
        guard let days = r.days else { return "\(time)・半年では追いつきません" }
        return days <= 1 ? "\(time)・今日のうちに全部" : "\(time)・約\(days)日で追いつく"
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0 else { return }
        let n = limits[indexPath.row]
        ReviewLimitSettings.setLimit(n > 0 ? n : nil)
        tableView.reloadSections(IndexSet(integer: 0), with: .none)
    }
}
