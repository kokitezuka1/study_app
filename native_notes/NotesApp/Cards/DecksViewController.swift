import UIKit
import UniformTypeIdentifiers

/// 単語帳の一覧（設定アプリのような角丸のリスト）。教科ごとにまとめ、今日の復習の数を出す。
/// 右上の読み込みから、学びのたねの decks.js（または家のサーバーの束の JSON）を入れる。
@MainActor
final class DecksViewController: UITableViewController, UIDocumentPickerDelegate {
    private let library: CardLibrary
    private var sections: [(subject: String, decks: [DeckInfo])] = []
    /// 束ごとの、今日の復習の枚数（1日の上限から割り当てたもの）。
    private var todayCounts: [String: Int] = [:]
    /// ノートの保存先（あれば「苦手の記録」にノートの付箋・AI 問題も入る）。ノート一覧がつなぐ。
    var noteStore: DocumentStore?
    /// 苦手の記録からノートを開く（ページの id があればそのページへ）。ノート一覧がつなぐ。
    var onOpenNote: ((_ noteID: String, _ pageID: String?) -> Void)?
    /// 学びのたねと合わせる設定と、書き出しの読み込み。
    private lazy var manabiItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "arrow.triangle.2.circlepath"), menu: nil)
        item.accessibilityIdentifier = "manabiSyncButton"
        item.accessibilityLabel = "学びのたね"
        return item
    }()

    init(library: CardLibrary) {
        self.library = library
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 行をホームの板と同じガラスにする（GlassScreen）。
    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        GlassScreen.styleCell(cell)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // ホームと同じ背景とガラスの行（Theme/LiquidGlass.swift の GlassScreen。12/21「統一感」）。
        GlassScreen.applyBackground(tableView)
        title = "単語帳"
        navigationItem.largeTitleDisplayMode = .always
        let importItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.down"),
            primaryAction: UIAction(title: "単語帳を読み込む") { [weak self] _ in self?.presentImporter() }
        )
        importItem.accessibilityIdentifier = "importDecksButton"
        importItem.accessibilityLabel = "単語帳を読み込む"
        let weakItem = UIBarButtonItem(
            image: UIImage(systemName: "chart.bar.xaxis"),
            primaryAction: UIAction(title: "苦手の記録") { [weak self] _ in self?.openWeakPoints() }
        )
        weakItem.accessibilityIdentifier = "weakPointsButton"
        weakItem.accessibilityLabel = "苦手の記録"
        updateManabiMenu()
        navigationItem.rightBarButtonItems = [importItem, weakItem, manabiItem]
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "deck")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        var bySubject: [String: [DeckInfo]] = [:]
        for deck in library.store.deckList { bySubject[deck.subject, default: []].append(deck) }
        sections = bySubject.keys.sorted { a, b in
            // 教科の無い束は最後。
            if a.isEmpty != b.isEmpty { return !a.isEmpty }
            return a < b
        }.map { ($0, bySubject[$0] ?? []) }
        todayCounts = library.store.todayCounts()
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard sections.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "rectangle.on.rectangle.angled")
        config.text = "単語帳がありません"
        config.secondaryText = "学びのたねの decks.js を読み込むと、同じカードで復習できます。覚え具合はカードごとに共有されます。"
        var button = LiquidGlass.borderedProminent()
        button.title = "読み込む"
        config.button = button
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.presentImporter() }
        contentUnavailableConfiguration = config
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].decks.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let s = sections[section].subject
        return s.isEmpty ? "そのほか" : s
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "deck", for: indexPath)
        let deck = sections[indexPath.section].decks[indexPath.row]
        let stats = library.store.statsOf(deck.id)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = deck.title
        var detail = "\(deck.styleLabel) · \(deck.count)枚"
        let today = todayCounts[deck.id] ?? 0
        if today > 0 { detail += " · 今日の復習 \(today)" }
        if stats.due > today { detail += " · 後の日 \(stats.due - today)" }
        if stats.fresh > 0 { detail += " · 新しい \(stats.fresh)" }
        content.secondaryText = detail
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityIdentifier = "deck-\(deck.id)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let deck = sections[indexPath.section].decks[indexPath.row]
        navigationController?.pushViewController(DeckViewController(library: library, deckID: deck.id), animated: true)
    }

    override func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let deck = sections[indexPath.section].decks[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.confirmDelete(deck)
            done(false)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    private func confirmDelete(_ deck: DeckInfo) {
        let alert = UIAlertController(
            title: "「\(deck.title)」を削除しますか？",
            message: "この iPad の中の単語帳だけを消します。覚え具合は残るので、読み込み直すと続きから使えます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            self?.library.store.removeDeck(deck.id)
            self?.reload()
        })
        present(alert, animated: true)
    }

    // MARK: 苦手の記録

    func openWeakPoints() {
        let dashboard = WeakPointDashboardViewController(library: library, notes: noteStore)
        dashboard.onOpenNote = onOpenNote
        navigationController?.pushViewController(dashboard, animated: true)
    }

    // MARK: 学びのたね

    private func updateManabiMenu() {
        let on = ManabiSyncBridge.isEnabled()
        let toggle = UIAction(title: "学びのたねと合わせる（試し）",
                              subtitle: "ノートで作った束を家のサーバーにも置き、カードごとに合わせます",
                              state: on ? .on : .off) { [weak self] _ in
            ManabiSyncBridge.setEnabled(!on)
            if !on { HomeSyncController.shared?.smallKvChanged() }
            self?.updateManabiMenu()
        }
        let load = UIAction(title: "学びのたねの書き出しを読み込む", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            self?.presentImporter()
        }
        let export = UIAction(title: "学びのたね用に書き出す",
                              subtitle: "暗号化しない1つのファイル（JSON）にして、共有・ファイルに保存します",
                              image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.askManabiExport()
        }
        manabiItem.menu = UIMenu(title: "学びのたね", children: [toggle, load, export])
    }

    // MARK: 学びのたね用の書き出し

    /// どの束を書き出すかを選ぶ（既定はノートで作ったカードだけ）。公開の場所に置かないよう、ここで一言出す。
    private func askManabiExport() {
        let alert = UIAlertController(
            title: "学びのたね用に書き出す",
            message: "本の内容を含むので、公開の場所には置かないでください。",
            preferredStyle: .alert
        )
        let notes = UIAlertAction(title: "ノートで作ったカードだけ", style: .default) { [weak self] _ in
            self?.exportForManabi(.notes)
        }
        alert.addAction(notes)
        alert.addAction(UIAlertAction(title: "すべてのカード", style: .default) { [weak self] _ in
            self?.exportForManabi(.all)
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.preferredAction = notes
        present(alert, animated: true)
    }

    /// ファイルを作って、共有シート（Mac は書き出しの画面）へ渡す。暗号にはしない・どこへも送らない。
    private func exportForManabi(_ scope: ManabiExport.Scope) {
        guard !ManabiExport.deckIDs(in: library.store, scope: scope).isEmpty else {
            showMessage(scope == .notes
                ? "ノートで作ったカードはまだありません。本の束も書き出すときは「すべてのカード」を選んでください。"
                : "書き出せる単語帳がありません。")
            return
        }
        let url: URL
        do {
            url = try ManabiExport.writeFile(from: library.store, scope: scope).url
        } catch {
            showMessage(FileErrorText.message("書き出せませんでした", error))
            return
        }
        #if targetEnvironment(macCatalyst)
        // Mac は「書き出す」画面で保存先を選ぶ（読み込みと取り違えないよう、delegate は付けない）。
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        present(picker, animated: true)
        #else
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.barButtonItem = manabiItem
        present(share, animated: true)
        #endif
    }

    // MARK: 読み込み

    private func presentImporter() {
        var types: [UTType] = [.javaScript, .json, .plainText]
        if let js = UTType(filenameExtension: "js") { types.append(js) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        importFiles(urls)
    }

    func importFiles(_ urls: [URL]) {
        var added = 0
        var skipped = 0
        var encrypted = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                skipped += 1
                continue
            }
            // 暗号化されたものは解かずに飛ばす。
            if ManabiEncryptionCheck.looksEncrypted(data) {
                encrypted += 1
                continue
            }
            guard let text = String(data: data, encoding: .utf8) else {
                skipped += 1
                continue
            }
            let result = DeckFileImport.importText(text, into: library.store)
            added += result.decks
            skipped += result.skipped
            encrypted += result.encrypted
        }
        reload()
        if encrypted > 0 {
            var text = "暗号化されたファイルが\(encrypted)個あったので、読み込みませんでした（暗号は解きません）。"
                + "学びのたねから、暗号化していない形で書き出したファイルを選んでください。"
            if added > 0 { text += "\n\(added)冊は読み込みました。" }
            showMessage(text)
        } else if added == 0 {
            showMessage("読み込める単語帳がありませんでした。学びのたねの decks.js を選んでください。")
        } else if skipped > 0 {
            showMessage("\(added)冊を読み込みました。\(skipped)個は形が違うので読み込めませんでした。")
        }
    }

    private func showMessage(_ text: String) {
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

/// 単語帳のファイルの読み込み（画面から切り離して単体テストする）。
/// ノートアプリの束はカード id ごとに合わせ、本の束は今までどおり置き換える（ManabiImport）。
enum DeckFileImport {
    struct Result: Equatable, Sendable {
        var decks = 0
        var skipped = 0
        /// 暗号化されていて読まなかった数（解かない）。
        var encrypted = 0
    }

    /// decks.js（CARD_DECKS.push）か、束の JSON（1冊 {id, title, cards} か、その配列、
    /// または {decks, progress} のまとめ）を読む。暗号化されたものは読まない。
    @MainActor
    static func importText(_ text: String, into store: CardStore) -> Result {
        let r = ManabiImport.importText(text, into: store)
        return Result(decks: r.decks, skipped: r.skipped, encrypted: r.encrypted)
    }
}
