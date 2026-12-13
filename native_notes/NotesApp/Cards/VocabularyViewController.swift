import UIKit

/// ノートの単語帳（今のアプリの vocabulary_screen.dart）。単語・読み・意味・例文と、元のプリントのページ。
/// タップで編集、左へスワイプで削除（下の「元に戻す」か ⌘Z で戻せる）、長押しで編集・削除。
/// 右上の＋で手入力で追加、…から単語帳のカードにして、めくって覚えられる。
/// …の「ページで探して追加」で、語句をノートのページの上で探し（ノート内検索と同じ文字の配置）、見つけた場所ごと
/// 単語帳に入れられる。場所のある単語は、長押しから暗記マーカーで隠せる（今のアプリの _locateVocabularyEntry）。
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
    /// あれば「ページで探して追加」「ページで場所を探す」を出す（編集画面の文字の配置）。
    var textIndex: PageTextIndex?
    /// あれば、場所のある単語を暗記マーカーで隠せる（ページの id と、ページの画像座標の枠）。
    var onMarkSticker: ((String, CGRect) -> Void)?
    /// ページの文字を読んでいる回（画面を閉じたら止める）。
    private var indexRun: PageTextIndex.Run?
    private var indexActivity: ActivityItem?
    private var moreItem: UIBarButtonItem?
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
                     textIndex: PageTextIndex? = nil, onMarkSticker: ((String, CGRect) -> Void)? = nil,
                     onChange: @escaping ([NoteVocabularyEntry]) -> Void) -> UIViewController {
        let vc = VocabularyViewController(document: document, currentPageID: currentPageID, onChange: onChange)
        vc.cardLibrary = cardLibrary
        vc.textIndex = textIndex
        vc.onMarkSticker = onMarkSticker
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
        var moreActions: [UIMenuElement] = []
        if textIndex != nil {
            moreActions.append(UIAction(title: "ページで探して追加", image: UIImage(systemName: "text.magnifyingglass")) { [weak self] _ in
                self?.askFindOnPages()
            })
        }
        if cardLibrary != nil {
            moreActions.append(UIAction(title: "カードにしてめくる", image: UIImage(systemName: "rectangle.on.rectangle.angled")) { [weak self] _ in
                self?.studyAsCards()
            })
        }
        if !moreActions.isEmpty {
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: moreActions))
            more.accessibilityLabel = "そのほか"
            right.append(more)
            moreItem = more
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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 閉じたら、ページの文字を読むのをやめる（読み終えたページは覚えたまま）。
        if let run = indexRun {
            indexRun = nil
            textIndex?.cancel(run)
        }
        indexActivity?.finish()
        indexActivity = nil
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
        if let page = pageNumber(e) { lines.append("元のプリント: \(page)ページ目" + (e.sourceRect != nil ? "（場所あり）" : "")) }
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
        let canFind = textIndex != nil
        let canMark = onMarkSticker != nil && e.pageID != nil && e.sourceRect != nil
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var items: [UIMenuElement] = [
                UIAction(title: "編集", image: UIImage(systemName: "pencil")) { _ in self?.edit(e) },
            ]
            if canFind {
                items.append(UIAction(title: "ページで場所を探す", image: UIImage(systemName: "text.magnifyingglass")) { _ in
                    self?.findOnPages(e.word, for: e)
                })
            }
            if canMark {
                items.append(UIAction(title: "暗記マーカーで隠す", image: UIImage(systemName: "highlighter")) { _ in
                    self?.mark(e)
                })
            }
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in self?.remove(e) },
            ]))
            return UIMenu(children: items)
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
        guard var saved = NoteVocabulary.edited(entry, word: word, reading: reading, meaning: meaning,
                                                example: example, pageID: currentPageID) else { return }
        // 場所がまだなら、もう読んであるページの文字から探しておく（読み直しはしない）。
        if saved.sourceRect == nil, let found = locateInCachedPages(saved) {
            saved.pageID = found.pageID
            saved.sourceRect = found.rect
        }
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

    // MARK: ページで探す

    /// 単語のページ（無ければ全部のページ）の、もう読んである文字から語句を探す。
    private func locateInCachedPages(_ entry: NoteVocabularyEntry) -> VocabularyLocator.Hit? {
        guard let index = textIndex else { return nil }
        let pages = entry.pageID.flatMap { id in document.pages.first { $0.id == id } }.map { [$0] } ?? document.pages
        return VocabularyLocator.hits(entry.word, pages: pages, layouts: index.cachedLayouts(for: pages), limit: 1).first
    }

    private func askFindOnPages() {
        let alert = UIAlertController(title: "ページで探して追加", message: "ノートのページの上で語句を探して、見つけた場所ごと単語帳に入れます。",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "語句"
            field.clearButtonMode = .whileEditing
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.returnKeyType = .search
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "探す", style: .default) { [weak self, weak alert] _ in
            let term = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !term.isEmpty else { return }
            self?.findOnPages(term, for: nil)
        })
        present(alert, animated: true)
    }

    /// 語句をすべてのページで探す。まだ文字を読んでいないページは読んでから（画面の上に進み具合を出す）。
    /// entry があれば、その単語の場所を直す。無ければ、見つけた場所で新しく足す。
    private func findOnPages(_ term: String, for entry: NoteVocabularyEntry?) {
        guard let index = textIndex, indexRun == nil else { return }
        let pages = document.pages
        let pending = index.pending(pages)
        guard !pending.isEmpty else {
            showHits(term, for: entry)
            return
        }
        let total = pending.count
        let activity = ActivityCenter.shared.begin("ページの文字を読んでいます 0/\(total)", progress: 0, in: view.window)
        indexActivity = activity
        indexRun = index.index(pages, progress: { [weak activity] done, all in
            activity?.update("ページの文字を読んでいます \(done)/\(all)", progress: Double(done) / Double(max(all, 1)))
        }, completion: { [weak self, weak activity] in
            activity?.finish()
            guard let self, self.indexRun != nil else { return }
            self.indexRun = nil
            self.indexActivity = nil
            self.showHits(term, for: entry)
        })
    }

    private func showHits(_ term: String, for entry: NoteVocabularyEntry?) {
        guard let index = textIndex, view.window != nil else { return }
        let pages = document.pages
        let hits = VocabularyLocator.hits(term, pages: pages, layouts: index.cachedLayouts(for: pages), limit: 12)
        guard !hits.isEmpty else {
            let alert = UIAlertController(title: "見つかりませんでした",
                                          message: "「\(term)」はページの文字の中にありませんでした。写真や手書きは、読み取れていないこともあります。",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        let sheet = UIAlertController(title: "「\(term)」が見つかった所", message: "\(hits.count)か所\(hits.count >= 12 ? "以上" : "")",
                                      preferredStyle: .actionSheet)
        for hit in hits {
            let line = hit.line.replacingOccurrences(of: "\n", with: " ")
            let short = line.count > 28 ? String(line.prefix(28)) + "…" : line
            sheet.addAction(UIAlertAction(title: "\(hit.pageIndex + 1)ページ目: \(short)", style: .default) { [weak self] _ in
                self?.useHit(hit, term: term, for: entry)
            })
        }
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let moreItem {
                popover.sourceItem = moreItem
            } else {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        present(sheet, animated: true)
    }

    /// 見つけた場所を単語に付ける（無ければ足す）。そのあと、暗記マーカーで隠すか・意味を書くかを聞く。
    private func useHit(_ hit: VocabularyLocator.Hit, term: String, for entry: NoteVocabularyEntry?) {
        var saved: NoteVocabularyEntry
        if let entry, let i = entries.firstIndex(where: { $0.id == entry.id }) {
            saved = entries[i]
            saved.pageID = hit.pageID
            saved.sourceRect = hit.rect
            entries[i] = saved
        } else {
            let example = hit.line == term ? "" : hit.line
            guard let made = NoteVocabulary.edited(nil, word: term, reading: "", meaning: "", example: example,
                                                   pageID: hit.pageID) else { return }
            saved = made
            saved.sourceRect = hit.rect
            entries.append(saved)
            // 英単語なら「調べた英単語」にも入れる（家のサーバーが次の日からカードにする。今のアプリの調べる・訳すと同じ）。
            StudyLogStore.shared.recordLookup(term, context: hit.line)
        }
        commit()
        let result = saved
        let done = UIAlertController(title: "「\(result.word)」の場所を覚えました",
                                     message: "\(hit.pageIndex + 1)ページ目", preferredStyle: .alert)
        if onMarkSticker != nil {
            done.addAction(UIAlertAction(title: "暗記マーカーで隠す", style: .default) { [weak self] _ in self?.mark(result) })
        }
        if result.meaning.isEmpty {
            done.addAction(UIAlertAction(title: "意味を書く", style: .default) { [weak self] _ in self?.edit(result) })
        }
        done.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        present(done, animated: true)
    }

    /// 単語の場所に暗記マーカーを置く（編集画面がページに足す。取り消せる）。
    private func mark(_ entry: NoteVocabularyEntry) {
        guard let pageID = entry.pageID, let rect = entry.sourceRect, let onMarkSticker else { return }
        onMarkSticker(pageID, rect)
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
    /// 書きかけのまま下へなぞって閉じようとしたら確かめる（Platform/UnsavedChangesGuard.swift）。
    private lazy var unsavedGuard = UnsavedChangesGuard(owner: self) { [weak self] in
        self?.fields.map { $0.field.text } ?? []
    }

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
        unsavedGuard.attach()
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
