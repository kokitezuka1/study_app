import UIKit

// AI の変更案の下見（入れる前に、何がどう変わるかを見て選ぶ）。
// 角丸のリストで、ページごとにまとめる。書き換えは前後の差分（消える所は赤の取り消し線、増える所は緑）。

final class AIEditPreviewViewController: UITableViewController {
    private struct Section {
        var title: String
        var items: [Int]
    }

    private let state: AIProposalState
    private let onApply: @MainActor (Set<Int>) -> Void
    private var selected: Set<Int>
    private var sections: [Section] = []

    init(state: AIProposalState, onApply: @escaping @MainActor (Set<Int>) -> Void) {
        self.state = state
        self.onApply = onApply
        selected = state.selected
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "変更の下見"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        buildSections()
        updateApplyButton()
    }

    private func buildSections() {
        var byPage: [Int: [Int]] = [:]
        var whole: [Int] = []
        for (index, op) in state.proposal.ops.enumerated() {
            if let page = op.pageNumber(state.context) {
                byPage[page, default: []].append(index)
            } else {
                whole.append(index)
            }
        }
        var result: [Section] = []
        if !state.proposal.reply.isEmpty {
            result.append(Section(title: "AIの説明", items: []))
        }
        for page in byPage.keys.sorted() {
            result.append(Section(title: page == 0 ? "先頭" : "\(page)ページ目", items: byPage[page] ?? []))
        }
        if !whole.isEmpty { result.append(Section(title: "ノート全体", items: whole)) }
        sections = result
    }

    private func updateApplyButton() {
        let item = UIBarButtonItem(
            title: selected.isEmpty ? "適用" : "\(selected.count)件を適用",
            primaryAction: UIAction { [weak self] _ in self?.applyTapped() }
        )
        item.style = .done
        item.isEnabled = !selected.isEmpty && !state.applied
        navigationItem.rightBarButtonItem = item
    }

    private func applyTapped() {
        let picked = selected
        dismiss(animated: true) { [onApply] in onApply(picked) }
    }

    // MARK: UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].items.isEmpty ? 1 : sections[section].items.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections[section].title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == sections.count - 1 ? "入れたい変更にチェックを付けて「適用」。ノートの変更は「元に戻す」1回でまとめて戻せます。" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let section = sections[indexPath.section]
        guard !section.items.isEmpty else {
            var config = UIListContentConfiguration.cell()
            config.attributedText = AIMarkdown.attributed(state.proposal.reply, textStyle: .subheadline, color: .secondaryLabel)
            cell.contentConfiguration = config
            cell.accessoryType = .none
            cell.selectionStyle = .none
            return cell
        }
        let index = section.items[indexPath.row]
        let op = state.proposal.ops[index]
        var config = UIListContentConfiguration.subtitleCell()
        config.text = op.describe(state.context)
        config.textProperties.font = .preferredFont(forTextStyle: .body)
        config.secondaryAttributedText = detail(for: op)
        config.textToSecondaryTextVerticalPadding = 6
        config.image = UIImage(systemName: Self.symbol(for: op.op))
        cell.contentConfiguration = config
        cell.accessoryType = selected.contains(index) ? .checkmark : .none
        cell.selectionStyle = state.applied ? .none : .default
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let section = sections[indexPath.section]
        guard !state.applied, !section.items.isEmpty else { return }
        let index = section.items[indexPath.row]
        if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
        tableView.reloadRows(at: [indexPath], with: .none)
        updateApplyButton()
    }

    /// 変更の中身（前後の差分・書き足す文・カードの一覧など）。
    private func detail(for op: NoteEditOp) -> NSAttributedString? {
        let font = UIFont.preferredFont(forTextStyle: .subheadline)
        let before = op.beforeText(state.context)
        let after = op.afterText
        if op.op == "edit_text" || op.op == "rename_note", let before, let after {
            let diff = AITextDiff.segments(before: before, after: after)
            let out = NSMutableAttributedString()
            out.append(AITextDiff.attributed(diff.before, font: font))
            out.append(NSAttributedString(string: "\n↓\n", attributes: [.font: font, .foregroundColor: UIColor.tertiaryLabel]))
            out.append(AITextDiff.attributed(diff.after, font: font))
            return out
        }
        if op.op == "delete", let before {
            return AITextDiff.attributed([AITextDiff.Segment(text: before, kind: .removed)], font: font)
        }
        if let after, op.op == "add_text" || op.op == "add_page" || op.op == "insert_page" {
            return AITextDiff.attributed([AITextDiff.Segment(text: after, kind: .inserted)], font: font)
        }
        let details = op.details()
        guard !details.isEmpty else { return nil }
        return NSAttributedString(string: details.map { "・\($0)" }.joined(separator: "\n"), attributes: [
            .font: font, .foregroundColor: UIColor.secondaryLabel,
        ])
    }

    static func symbol(for op: String) -> String {
        switch op {
        case "add_text": "text.badge.plus"
        case "edit_text": "pencil.line"
        case "delete": "trash"
        case "marker", "sticker": "highlighter"
        case "outline": "bookmark"
        case "add_page", "insert_page": "doc.badge.plus"
        case "delete_page": "doc.badge.minus"
        case "move_page": "arrow.up.arrow.down"
        case "duplicate_page": "plus.square.on.square"
        case "rename_note": "character.cursor.ibeam"
        case "add_cards": "rectangle.on.rectangle.angled"
        case "add_problems": "checklist"
        default: "sparkles"
        }
    }
}
