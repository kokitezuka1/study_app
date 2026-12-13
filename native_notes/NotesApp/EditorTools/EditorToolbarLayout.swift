import UIKit

// ツールバーのカスタマイズ（今のアプリのツールバーの並べ替え・出し入れ）。
// 真ん中の書く道具の並びを、出すもの・順番・ペンの本数で決める。「＋」はいつも右端に出す。
// 出さないペンは「⋯ › ペン」、出さない道具は「＋」・長押しのメニュー・1文字のショートカットから使える。
// 決めた並びはこの端末に覚える（UserDefaults）。編集画面の applyBarLayout が読む。

/// ツールバーに置ける道具。
enum EditorToolbarItemID: String, CaseIterable, Sendable {
    case pens, eraser, lasso, text, marker, reveal, ruler, image, shape, laser, question, select

    var label: String {
        switch self {
        case .pens: "ペン"
        case .eraser: "消しゴム"
        case .lasso: "投げ縄"
        case .text: "テキスト"
        case .marker: "暗記マーカー"
        case .reveal: "暗記マーカーを見せる・隠す"
        case .ruler: "定規"
        case .image: "画像"
        case .shape: OverlayTool.shape.title
        case .laser: OverlayTool.laser.title
        case .question: OverlayTool.question.title
        case .select: OverlayTool.select.title
        }
    }

    var symbolName: String {
        switch self {
        case .pens: "pencil.tip"
        case .eraser: "eraser"
        case .lasso: "lasso"
        case .text: "textformat"
        case .marker: "rectangle.fill"
        case .reveal: "eye.slash"
        case .ruler: "ruler"
        case .image: "photo"
        case .shape: OverlayTool.shape.symbolName
        case .laser: OverlayTool.laser.symbolName
        case .question: OverlayTool.question.symbolName
        case .select: OverlayTool.select.symbolName
        }
    }

    /// 働き（バーのまとまりを分ける。docs/DESIGN-RULES.md）。
    var role: EditorToolbarRole {
        switch self {
        case .marker, .reveal, .question: .study
        default: .write
        }
    }

    /// 道具の面の道具（ボタンは EditorToolsController が作る）。
    var overlayTool: OverlayTool? {
        switch self {
        case .shape: .shape
        case .laser: .laser
        case .question: .question
        case .select: .select
        default: nil
        }
    }
}

/// 道具の働き。バーでは働きごとに別のまとまり（iPadOS 26 では別のガラス）にする。
enum EditorToolbarRole: Sendable {
    /// 書く道具（ペン・消しゴム・投げ縄・テキスト・定規・画像・図形など）。
    case write
    /// 覚える道具（暗記マーカー・見せる隠す・疑問の印）。
    case study
}

/// ツールバーの並び（出すものだけを前から順に。ペンは本数も）。
struct EditorToolbarLayout: Codable, Equatable, Sendable {
    static let key = "notes.editor.toolbarLayout.v1"
    static let didChange = Notification.Name("EditorToolbarLayout.didChange")
    /// 今までの並び（ペン・消しゴム・投げ縄・テキスト ／ 暗記マーカー・見せる隠す）。
    static let standard = EditorToolbarLayout(items: [.pens, .eraser, .lasso, .text, .marker, .reveal], penCount: nil)

    /// 出す道具（前から順。重なりは除く）。
    var items: [EditorToolbarItemID]
    /// 出すペンの本数（nil ならすべて）。
    var penCount: Int?

    init(items: [EditorToolbarItemID], penCount: Int? = nil) {
        var seen = Set<EditorToolbarItemID>()
        self.items = items.filter { seen.insert($0).inserted }
        self.penCount = penCount.map { max($0, 0) }
    }

    /// 表に出す道具を、同じ働きが続く所ごとにまとめる（並びの順はそのまま）。
    /// 書く ／ 覚える の2つまで。3つ以上に分かれる並び（自分で混ぜて並べた時）は、まとめずに1つのまとまりにする
    /// （まとまりを増やしすぎない。HIG のめやすは3つまでで、右に ＋ のまとまりが付くため）。
    static func groups(of items: [EditorToolbarItemID]) -> [[EditorToolbarItemID]] {
        var runs: [[EditorToolbarItemID]] = []
        for item in items {
            if let last = runs.last?.last, last.role == item.role {
                runs[runs.count - 1].append(item)
            } else {
                runs.append([item])
            }
        }
        return runs.count > 2 ? [items] : runs
    }

    /// 出さない道具（いつもの順）。
    var hiddenItems: [EditorToolbarItemID] {
        EditorToolbarItemID.allCases.filter { !items.contains($0) }
    }

    /// ペンを何本出すか（ペンを出さない並びなら0）。
    func visiblePenCount(total: Int) -> Int {
        guard items.contains(.pens) else { return 0 }
        return min(max(penCount ?? total, 0), max(total, 0))
    }

    /// 出す・出さないを切り替える（出す時は後ろに足す）。
    mutating func toggle(_ item: EditorToolbarItemID) {
        if let index = items.firstIndex(of: item) {
            items.remove(at: index)
        } else {
            items.append(item)
        }
    }

    /// 出す道具の順番を変える（範囲の外は何もしない）。
    mutating func move(from source: Int, to destination: Int) {
        guard items.indices.contains(source), items.indices.contains(destination), source != destination else { return }
        let item = items.remove(at: source)
        items.insert(item, at: destination)
    }

    // MARK: 保存（知らない名前は読み飛ばす。前の版の並びが壊れていても標準に戻すだけ）

    private enum CodingKeys: String, CodingKey { case items, penCount }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = try c.decodeIfPresent([String].self, forKey: .items) ?? []
        self.init(items: names.compactMap(EditorToolbarItemID.init(rawValue:)),
                  penCount: try c.decodeIfPresent(Int.self, forKey: .penCount))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items.map(\.rawValue), forKey: .items)
        try c.encodeIfPresent(penCount, forKey: .penCount)
    }

    static func load(_ defaults: UserDefaults = .standard) -> EditorToolbarLayout {
        guard let data = defaults.data(forKey: key),
              let layout = try? JSONDecoder().decode(EditorToolbarLayout.self, from: data) else { return .standard }
        return layout
    }

    func save(_ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    static func reset(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

// MARK: - 設定の画面

/// ツールバーのカスタマイズの画面（「⋯ › ツールバーをカスタマイズ」）。
/// 上から、ペンの本数・表に出す道具（つまみで並べ替え）・出さない道具・標準に戻す。
@MainActor
final class EditorToolbarSettingsViewController: UITableViewController {
    private enum Section: Int, CaseIterable { case pens, shown, hidden, reset }

    private var layout = EditorToolbarLayout.load()
    private let totalPens: Int

    init(totalPens: Int) {
        self.totalPens = totalPens
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "ツールバー"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
    }

    private func commit() {
        layout.save()
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .pens: "ペン"
        case .shown: "表に出す（つまみで並べ替え）"
        case .hidden: "出さない"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .pens: "出さないペンは「⋯ › ペン」から選べます。"
        case .shown: "書く道具と、覚える道具（暗記マーカー・見せる隠す・疑問の印）は、それぞれ続けて並べると、バーで別のまとまりになります。"
        case .hidden: "「＋」はいつも右端に出ます。出さない道具も「＋」・長押しのメニュー・1文字のショートカットから使えます。"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .pens: 1
        case .shown: layout.items.count
        case .hidden: layout.hiddenItems.count
        case .reset: 1
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        var content = cell.defaultContentConfiguration()
        switch Section(rawValue: indexPath.section) {
        case .pens:
            let shown = layout.visiblePenCount(total: totalPens)
            content.text = layout.items.contains(.pens) ? "出すペン: \(shown) 本（全 \(totalPens) 本）" : "ペンは出さない"
            content.image = UIImage(systemName: "pencil.tip")
            let stepper = UIStepper()
            stepper.minimumValue = 0
            stepper.maximumValue = Double(max(totalPens, 0))
            stepper.value = Double(shown)
            stepper.isEnabled = layout.items.contains(.pens) && totalPens > 0
            stepper.addTarget(self, action: #selector(penCountChanged(_:)), for: .valueChanged)
            cell.editingAccessoryView = stepper
            cell.selectionStyle = .none
        case .shown:
            let item = layout.items[indexPath.row]
            content.text = item.label
            content.image = UIImage(systemName: item.symbolName)
            cell.editingAccessoryView = toggle(isOn: true, tag: indexPath.row, action: #selector(shownToggleChanged(_:)))
            cell.selectionStyle = .none
        case .hidden:
            let item = layout.hiddenItems[indexPath.row]
            content.text = item.label
            content.image = UIImage(systemName: item.symbolName)
            content.textProperties.color = .secondaryLabel
            cell.editingAccessoryView = toggle(isOn: false, tag: indexPath.row, action: #selector(hiddenToggleChanged(_:)))
            cell.selectionStyle = .none
        case .reset:
            content.text = "標準に戻す"
            content.image = UIImage(systemName: "arrow.counterclockwise")
            content.textProperties.color = .tintColor
        case nil:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    private func toggle(isOn: Bool, tag: Int, action: Selector) -> UISwitch {
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.tag = tag
        toggle.addTarget(self, action: action, for: .valueChanged)
        return toggle
    }

    // 編集の印（消す・足す）は出さない。並べ替えのつまみだけ。
    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .shown
    }

    /// 並べ替えは「表に出す」の中だけ。
    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
                            toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        let shown = Section.shown.rawValue
        if proposedDestinationIndexPath.section < shown { return IndexPath(row: 0, section: shown) }
        if proposedDestinationIndexPath.section > shown { return IndexPath(row: max(layout.items.count - 1, 0), section: shown) }
        return proposedDestinationIndexPath
    }

    override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        layout.move(from: sourceIndexPath.row, to: destinationIndexPath.row)
        commit()
        // スイッチの tag（行の番号）を付け直す。
        Task { @MainActor [weak self] in self?.tableView.reloadData() }
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        Section(rawValue: indexPath.section) == .reset
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard Section(rawValue: indexPath.section) == .reset else { return }
        layout = .standard
        EditorToolbarLayout.reset()
        tableView.reloadData()
    }

    // MARK: 操作

    @objc private func penCountChanged(_ stepper: UIStepper) {
        let count = Int(stepper.value.rounded())
        layout.penCount = count >= totalPens ? nil : count
        commit()
        tableView.reloadSections(IndexSet(integer: Section.pens.rawValue), with: .none)
    }

    @objc private func shownToggleChanged(_ toggle: UISwitch) {
        guard layout.items.indices.contains(toggle.tag) else { return }
        layout.toggle(layout.items[toggle.tag])
        commit()
        tableView.reloadData()
    }

    @objc private func hiddenToggleChanged(_ toggle: UISwitch) {
        let hidden = layout.hiddenItems
        guard hidden.indices.contains(toggle.tag) else { return }
        layout.toggle(hidden[toggle.tag])
        commit()
        tableView.reloadData()
    }
}
