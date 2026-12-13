import UIKit

/// 次のテストの範囲を決める画面（シートで出す）。名前・日付・番号かページ・範囲（2つ目以降も）。
@MainActor
final class TestRangeViewController: UITableViewController, UITextFieldDelegate {
    private enum Row {
        case name, hasDate, date, by, span, more, delete
    }

    private let info: DeckInfo
    private let current: CardTestRange?
    private let onSave: (CardTestRange?) -> Void

    private let nameField = UITextField()
    private let dateSwitch = UISwitch()
    private let datePicker = UIDatePicker()
    private let bySegment = UISegmentedControl(items: ["番号", "ページ"])
    private let fromField = UITextField()
    private let toField = UITextField()
    private let moreField = UITextField()
    private var errorText: String?
    /// 書きかけのまま下へなぞって閉じようとしたら確かめる（Platform/UnsavedChangesGuard.swift）。
    private lazy var unsavedGuard = UnsavedChangesGuard(owner: self) { [weak self] in
        guard let self else { return [] }
        return [
            self.nameField.text,
            self.dateSwitch.isOn ? CardDates.dateKey(self.datePicker.date) : "",
            String(self.bySegment.selectedSegmentIndex),
            self.fromField.text, self.toField.text, self.moreField.text,
        ]
    }

    init(info: DeckInfo, current: CardTestRange?, onSave: @escaping (CardTestRange?) -> Void) {
        self.info = info
        self.current = current
        self.onSave = onSave
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var sections: [[Row]] {
        var list: [[Row]] = [[.name], dateSwitch.isOn ? [.hasDate, .date] : [.hasDate], [.by, .span, .more]]
        if current != nil { list.append([.delete]) }
        return list
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "次のテストの範囲"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        let save = UIBarButtonItem(systemItem: .save, primaryAction: UIAction { [weak self] _ in self?.save() })
        save.style = .done
        navigationItem.rightBarButtonItem = save
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.keyboardDismissMode = .interactive

        nameField.placeholder = "例 GE小テスト"
        nameField.text = current?.label
        nameField.clearButtonMode = .whileEditing
        nameField.returnKeyType = .done
        nameField.delegate = self

        dateSwitch.isOn = !(current?.date.isEmpty ?? true)
        dateSwitch.addAction(UIAction { [weak self] _ in self?.dateSwitchChanged() }, for: .valueChanged)
        datePicker.datePickerMode = .date
        datePicker.preferredDatePickerStyle = .compact
        let today = Calendar.current.startOfDay(for: Date())
        datePicker.minimumDate = today
        datePicker.maximumDate = Calendar.current.date(byAdding: .day, value: 365, to: today)
        datePicker.date = current.flatMap { Self.date(from: $0.date) }.map { max($0, today) } ?? today

        // 本や番号のある束は番号から（今のアプリと同じ）。
        let byNumber = current.map { $0.by == .no } ?? (info.parts.contains { $0.by == "no" } || info.book)
        bySegment.selectedSegmentIndex = byNumber ? 0 : 1

        for f in [fromField, toField] {
            f.keyboardType = .numberPad
            f.textAlignment = .center
            f.borderStyle = .roundedRect
            f.delegate = self
        }
        fromField.placeholder = "から"
        toField.placeholder = "まで"
        fromField.text = current.map { "\($0.from)" }
        toField.text = current.map { "\($0.to)" }
        fromField.accessibilityIdentifier = "testRangeFrom"
        toField.accessibilityIdentifier = "testRangeTo"

        moreField.placeholder = "ほかの範囲（例 494-509, 520-530）"
        moreField.text = current?.more.map { "\($0.from)-\($0.to)" }.joined(separator: ", ")
        moreField.keyboardType = .numbersAndPunctuation
        moreField.delegate = self
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsavedGuard.attach()
    }

    private static func date(from key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    private func dateSwitchChanged() {
        let path = IndexPath(row: 1, section: 1)
        if dateSwitch.isOn {
            tableView.insertRows(at: [path], with: .fade)
        } else {
            tableView.deleteRows(at: [path], with: .fade)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: "テストの名前（なくてもよい）"
        case 2: "範囲"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 1: "テストの日が過ぎると、この範囲は使わなくなります。"
        case 2: errorText ?? "番号は本の問題番号や見出し語の番号です。同じページの番号のないカードも一緒に出します。"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        var content = cell.defaultContentConfiguration()
        switch sections[indexPath.section][indexPath.row] {
        case .name:
            embed(nameField, in: cell)
            return cell
        case .hasDate:
            content.text = "テストの日を決める"
            cell.accessoryView = dateSwitch
        case .date:
            content.text = "テストの日"
            cell.accessoryView = datePicker
        case .by:
            embed(bySegment, in: cell)
            return cell
        case .span:
            let dash = UILabel()
            dash.text = "〜"
            dash.textColor = .secondaryLabel
            dash.setContentHuggingPriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [fromField, dash, toField])
            row.spacing = 12
            row.alignment = .center
            fromField.widthAnchor.constraint(equalTo: toField.widthAnchor).isActive = true
            embed(row, in: cell)
            return cell
        case .more:
            embed(moreField, in: cell)
            return cell
        case .delete:
            content.text = "範囲を消す"
            content.textProperties.color = .systemRed
            content.textProperties.alignment = .center
            cell.selectionStyle = .default
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if sections[indexPath.section][indexPath.row] == .delete {
            onSave(nil)
            dismiss(animated: true)
        }
    }

    private func embed(_ view: UIView, in cell: UITableViewCell) {
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(view)
        let m = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: m.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: m.trailingAnchor),
            view.topAnchor.constraint(equalTo: m.topAnchor),
            view.bottomAnchor.constraint(equalTo: m.bottomAnchor),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
    }

    // MARK: 保存

    private func save() {
        let a = Int(fromField.text?.trimmingCharacters(in: .whitespaces) ?? "")
        let b = Int(toField.text?.trimmingCharacters(in: .whitespaces) ?? "") ?? a
        guard let a, let b else {
            errorText = "範囲の「から」に数字を入れてください"
            tableView.reloadSections(IndexSet(integer: 2), with: .none)
            fromField.becomeFirstResponder()
            return
        }
        let range = CardTestRange(
            deck: info.id,
            by: bySegment.selectedSegmentIndex == 1 ? .page : .no,
            from: a,
            to: b,
            label: nameField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            date: dateSwitch.isOn ? CardDates.dateKey(datePicker.date) : "",
            more: CardTestRange.parseSpans(moreField.text ?? "")
        )
        onSave(range)
        dismiss(animated: true)
    }
}
