import UIKit

/// ノートの単語帳（今のアプリの vocabulary_screen.dart）。単語・読み・意味・例文と、元のプリントのページ。
/// タップで編集、左へスワイプで削除（下の「元に戻す」か ⌘Z で戻せる）、長押しで編集・削除。
/// 右上の＋で手入力で追加、…から単語帳のカードにして、めくって覚えられる。
///
/// 変えるたびに onChange で全部の単語を返す。呼ぶ側（編集画面）が
/// `NoteVocabulary.write(entries, into: &document)` してノートを保存する。
@MainActor
final class VocabularyViewController: UITableViewController {
    private var entries: [NoteVocabularyEntry]
    private let document: StudyDocument
    private let currentPageID: String?
    private let onChange: ([NoteVocabularyEntry]) -> Void
    /// あれば「カードにしてめくる」を出す。
    var cardLibrary: CardLibrary?
    private let undo = UndoManager()
    private var undoHideTask: Task<Void, Never>?

    override var undoManager: UndoManager? { undo }
    override var canBecomeFirstResponder: Bool { true }

    /// - Parameters:
    ///   - document: ページの番号を出すためと、カードにするときの名前に使う（単語は document から読む）。
    ///   - currentPageID: 追加した単語に付けるページ（今見ているページ）。
    init(document: StudyDocument, currentPageID: String?, onChange: @escaping ([NoteVocabularyEntry]) -> Void) {
        self.document = document
        self.entries = NoteVocabulary.entries(in: document)
        self.currentPageID = currentPageID
        self.onChange = onChange
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// ナビゲーションに包んだ画面（シートで出す用）。閉じるボタン付き。
    static func make(document: StudyDocument, currentPageID: String?, cardLibrary: CardLibrary? = nil,
                     onChange: @escaping ([NoteVocabularyEntry]) -> Void) -> UIViewController {
        let vc = VocabularyViewController(document: document, currentPageID: currentPageID, onChange: onChange)
        vc.cardLibrary = cardLibrary
        vc.showsCloseButton = true
        let nav = UINavigationController(rootViewController: vc)
        nav.modalPresentationStyle = .formSheet
        return nav
    }

    private var showsCloseButton = false

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "word")
        let add = UIBarButtonItem(systemItem: .add, primaryAction: UIAction { [weak self] _ in self?.edit(nil) })
        add.accessibilityLabel = "手入力で追加"
        var right = [add]
        if cardLibrary != nil {
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [
                UIAction(title: "カードにしてめくる", image: UIImage(systemName: "rectangle.on.rectangle.angled")) { [weak self] _ in
                    self?.studyAsCards()
                },
            ]))
            more.accessibilityLabel = "そのほか"
            right.append(more)
        }
        navigationItem.rightBarButtonItems = right
        if showsCloseButton {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    private func reload() {
        title = "単語帳（\(entries.count)）"
        tableView.reloadData()
        if entries.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "character.book.closed")
            config.text = "単語帳はまだ空です"
            config.secondaryText = "右上の＋から手入力で追加できます。"
            var button = UIButton.Configuration.borderedProminent()
            button.title = "追加"
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.edit(nil) }
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    private func commit() {
        reload()
        onChange(entries)
    }

    // MARK: 表

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "word", for: indexPath)
        let e = entries[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = e.word
        content.textProperties.font = .preferredFont(forTextStyle: .title3)
        var lines: [String] = []
        if !e.reading.isEmpty { lines.append(e.reading) }
        if !e.meaning.isEmpty { lines.append(e.meaning) }
        if !e.example.isEmpty { lines.append(e.example) }
        if let page = pageNumber(e) { lines.append("元のプリント: \(page)ページ目") }
        content.secondaryText = lines.joined(separator: "\n")
        content.secondaryTextProperties.color = .secondaryLabel
        content.textToSecondaryTextVerticalPadding = 4
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "vocab-\(e.id)"
        return cell
    }

    private func pageNumber(_ e: NoteVocabularyEntry) -> Int? {
        guard let id = e.pageID, let i = document.pages.firstIndex(where: { $0.id == id }) else { return nil }
        return i + 1
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        edit(entries[indexPath.row])
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let e = entries[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.remove(e)
            done(true)
        }
        delete.image = UIImage(systemName: "trash")
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let e = entries[indexPath.row]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "編集", image: UIImage(systemName: "pencil")) { _ in self?.edit(e) },
                UIMenu(options: .displayInline, children: [
                    UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.remove(e) },
                ]),
            ])
        })
    }

    // MARK: 変える

    private func edit(_ entry: NoteVocabularyEntry?) {
        let editor = VocabularyEditorViewController(entry: entry) { [weak self] word, reading, meaning, example in
            self?.save(entry, word: word, reading: reading, meaning: meaning, example: example)
        }
        let nav = UINavigationController(rootViewController: editor)
        nav.modalPresentationStyle = .formSheet
        present(nav, animated: true)
    }

    private func save(_ entry: NoteVocabularyEntry?, word: String, reading: String, meaning: String, example: String) {
        guard let saved = NoteVocabulary.edited(entry, word: word, reading: reading, meaning: meaning,
                                                example: example, pageID: currentPageID) else { return }
        if let i = entries.firstIndex(where: { $0.id == saved.id }) {
            entries[i] = saved
        } else {
            entries.append(saved)
        }
        commit()
    }

    private func remove(_ entry: NoteVocabularyEntry) {
        guard let at = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries.remove(at: at)
        commit()
        undo.registerUndo(withTarget: self) { target in
            target.entries.insert(entry, at: min(at, target.entries.count))
            target.commit()
            target.hideUndoBar()
        }
        undo.setActionName("「\(entry.word)」の削除")
        showUndoBar("「\(entry.word)」を削除しました")
    }

    /// 下に「元に戻す」を少しのあいだ出す（今のアプリのスナックバーの代わり）。
    private func showUndoBar(_ text: String) {
        guard let nav = navigationController else { return }
        let label = UIBarButtonItem(title: text, style: .plain, target: nil, action: nil)
        label.isEnabled = false
        let undoItem = UIBarButtonItem(title: "元に戻す", primaryAction: UIAction { [weak self] _ in
            self?.undo.undo()
        })
        toolbarItems = [label, .flexibleSpace(), undoItem]
        nav.setToolbarHidden(false, animated: true)
        undoHideTask?.cancel()
        undoHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.hideUndoBar()
        }
    }

    private func hideUndoBar() {
        undoHideTask?.cancel()
        undoHideTask = nil
        navigationController?.setToolbarHidden(true, animated: true)
    }

    // MARK: カードにする

    /// 単語帳を単語帳（カード）の束にして、まだのものからめくる。覚え具合は束の画面と共有。
    private func studyAsCards() {
        guard let library = cardLibrary else { return }
        let deck = NoteVocabulary.deck(for: document, entries: entries)
        guard !deck.cards.isEmpty else { return }
        library.store.setDeck(deck.info, cards: deck.cards)
        let range = CardRange(deck: deck.info.id, by: .all)
        let items = library.store.select(range).map { StudySession.Item(deck: deck.info.id, card: $0) }
        let study = StudyViewController(library: library, title: deck.info.title, session: StudySession(items: items))
        navigationController?.pushViewController(study, animated: true)
    }
}

/// 単語を足す・直す（今のアプリのダイアログと同じ4つの欄）。
@MainActor
final class VocabularyEditorViewController: UITableViewController, UITextFieldDelegate {
    private let entry: NoteVocabularyEntry?
    private let onSave: (String, String, String, String) -> Void
    private let fields: [(label: String, field: UITextField)]

    init(entry: NoteVocabularyEntry?, onSave: @escaping (_ word: String, _ reading: String, _ meaning: String, _ example: String) -> Void) {
        self.entry = entry
        self.onSave = onSave
        let names = ["単語・語句", "読み方", "意味", "例文・メモ"]
        let values = [entry?.word ?? "", entry?.reading ?? "", entry?.meaning ?? "", entry?.example ?? ""]
        fields = zip(names, values).map { name, value in
            let f = UITextField()
            f.placeholder = name
            f.text = value
            f.clearButtonMode = .whileEditing
            f.font = .preferredFont(forTextStyle: .body)
            f.adjustsFontForContentSizeCategory = true
            return (label: name, field: f)
        }
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var saveItem: UIBarButtonItem?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = entry == nil ? "単語帳に追加" : "単語を編集"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let save = UIBarButtonItem(title: "保存", style: .done, target: self, action: #selector(saveTapped))
        navigationItem.rightBarButtonItem = save
        saveItem = save
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "field")
        for (i, item) in fields.enumerated() {
            item.field.delegate = self
            item.field.returnKeyType = i == fields.count - 1 ? .done : .next
            item.field.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .editingChanged)
        }
        updateSave()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        fields.first?.field.becomeFirstResponder()
    }

    private func updateSave() {
        let word = fields.first?.field.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        saveItem?.isEnabled = !word.isEmpty
    }

    @objc private func saveTapped() {
        let v = fields.map { $0.field.text ?? "" }
        guard v.count == 4 else { return }
        onSave(v[0], v[1], v[2], v[3])
        dismiss(animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard let i = fields.firstIndex(where: { $0.field === textField }) else { return true }
        if i + 1 < fields.count {
            fields[i + 1].field.becomeFirstResponder()
        } else if saveItem?.isEnabled == true {
            saveTapped()
        }
        return false
    }

    override func numberOfSections(in tableView: UITableView) -> Int { fields.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        fields[section].label
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: indexPath)
        cell.selectionStyle = .none
        let field = fields[indexPath.section].field
        if field.superview !== cell.contentView {
            field.removeFromSuperview()
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
        }
        return cell
    }
}
