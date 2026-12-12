import UIKit

/// AI が作ったカードを見て、入れるものを選び、ノートの単語帳（「(ノート名)のカード」）に入れる画面。
/// 入れたカードは学びのたね・家のサーバーと同じ形の束になる（AICardDeck）。
@MainActor
final class AICardDraftsViewController: UITableViewController {
    private let drafts: [AICardDraft]
    private var selected: Set<Int>
    private let deckTitle: String
    private let onAdd: ([AICardDraft]) -> AICardsResult?
    private let onUndo: ((AICardsResult) -> Void)?

    /// onAdd は選んだカードを束に入れて結果を返す（入れられなければ nil）。onUndo は取り消し。
    init(drafts: [AICardDraft], deckTitle: String,
         onAdd: @escaping ([AICardDraft]) -> AICardsResult?, onUndo: ((AICardsResult) -> Void)? = nil) {
        self.drafts = drafts
        selected = Set(drafts.indices)
        self.deckTitle = deckTitle
        self.onAdd = onAdd
        self.onUndo = onUndo
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "AIが作ったカード"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "card")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "追加", primaryAction: UIAction { [weak self] _ in self?.add() }
        )
        navigationItem.rightBarButtonItem?.style = .done
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "すべて選択", primaryAction: UIAction { [weak self] _ in self?.toggleAll() }
        )
        updateButtons()
    }

    private func updateButtons() {
        navigationItem.rightBarButtonItem?.isEnabled = !selected.isEmpty
        navigationItem.rightBarButtonItem?.title = selected.isEmpty ? "追加" : "\(selected.count)枚を追加"
        navigationItem.leftBarButtonItem?.title = selected.count == drafts.count ? "選択を解除" : "すべて選択"
    }

    private func toggleAll() {
        selected = selected.count == drafts.count ? [] : Set(drafts.indices)
        tableView.reloadData()
        updateButtons()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { drafts.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "「\(deckTitle)」に入れます。単語帳と学びのたねで同じカードとしてめくれます。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "card", for: indexPath)
        let draft = drafts[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = draft.front
        var back = draft.back
        if draft.kind == "choice", !draft.choices.isEmpty {
            back += "（選択肢: \(draft.choices.joined(separator: " / "))）"
        }
        if !draft.point.isEmpty { back += "\n" + draft.point }
        content.secondaryText = back
        content.secondaryTextProperties.color = .secondaryLabel
        content.textToSecondaryTextVerticalPadding = 4
        content.image = UIImage(systemName: Self.symbol(for: draft.kind))
        content.imageProperties.tintColor = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = selected.contains(indexPath.row) ? .checkmark : .none
        return cell
    }

    static func symbol(for kind: String) -> String {
        switch kind {
        case "word": "character.book.closed"
        case "choice": "list.bullet.circle"
        default: "questionmark.bubble"
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if selected.contains(indexPath.row) { selected.remove(indexPath.row) } else { selected.insert(indexPath.row) }
        tableView.reloadRows(at: [indexPath], with: .none)
        updateButtons()
    }

    private func add() {
        let chosen = drafts.indices.filter { selected.contains($0) }.map { drafts[$0] }
        guard !chosen.isEmpty else { return }
        guard let result = onAdd(chosen) else {
            let alert = UIAlertController(title: "カードを入れられませんでした", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        var message = "\(result.ids.count)枚を「\(result.deckTitle)」に入れました。"
        if result.skipped > 0 { message += "\n同じ表のカードが\(result.skipped)枚あったので入れませんでした。" }
        let alert = UIAlertController(title: "単語帳に追加しました", message: message, preferredStyle: .alert)
        if let onUndo, !result.ids.isEmpty {
            alert.addAction(UIAlertAction(title: "取り消す", style: .destructive) { _ in onUndo(result) })
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.close() })
        alert.preferredAction = alert.actions.last
        present(alert, animated: true)
    }

    private func close() {
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }
}
