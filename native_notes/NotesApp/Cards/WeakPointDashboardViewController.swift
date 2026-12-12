import SwiftUI
import UIKit

/// ノートを全部読む（裏で）。ゴミ箱のノートは入れない。
enum WeakNoteLoader {
    nonisolated static func load(directory: URL) -> [StudyDocument] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = NoteJSON.decoder()
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> StudyDocument? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(StudyDocument.self, from: data)
            }
            .filter { !NoteWeakData.isTrashed($0) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// ノートが今もあって、ゴミ箱に入っていないか（開く直前に、ファイルの印だけを見て確かめる）。
    /// ファイルの名前は DocumentStore と同じ `<id>.json`。
    nonisolated static func isAvailable(noteID: String, directory: URL) -> Bool {
        struct Mark: Decodable {
            var trashed: FlutterJSON?
        }
        let url = directory.appendingPathComponent("\(noteID).json")
        guard let data = try? Data(contentsOf: url),
              let mark = try? JSONDecoder().decode(Mark.self, from: data) else { return false }
        if case .string(let text)? = mark.trashed, NoteJSON.parseDate(text) != nil { return false }
        return true
    }
}

/// 苦手の記録（今のアプリの弱点ダッシュボード）。単語帳のカード・ノートの付箋・AI 問題の苦手を、
/// 教科ごと・単語帳ごと・フォルダごとに数え、苦手の度合いの高い順に並べる。グラフは Swift Charts。
/// 右上から、苦手な付箋をめくる（暗記）・苦手を書き出す（類似問題づくり用）。
@MainActor
final class WeakPointDashboardViewController: UITableViewController {
    private enum Section {
        case summary
        case subjects
        case history
        case items
        case decks
        case groups
    }

    private enum Row {
        case summary
        case subjectChart
        case subject(WeakBucket)
        case historyChart
        case item(WeakItem)
        case moreItems(Int)
        case deck(WeakBucket)
        case group(WeakBucket)
    }

    static let itemLimit = 15

    private let library: CardLibrary
    private let notes: DocumentStore?
    private let progressStore: QuizProgressStore
    /// ノートを開く（ページの id があればそのページへ）。呼ぶ側（ノート一覧）がつなぐ。無ければ付箋は暗記で開く。
    var onOpenNote: ((_ noteID: String, _ pageID: String?) -> Void)?

    private var documents: [String: StudyDocument] = [:]
    private var report = WeakPointReport()
    private var sections: [(kind: Section, title: String?, rows: [Row])] = []
    private var showAllItems = false
    private var loaded = false
    /// 読み直しの番号（古い読み込みの結果で、新しい結果を上書きしないため）。
    private var loadGeneration = 0
    /// ほかの所でノートが変わった時の読み直し（続けて来たら、まとめて1回にする）。
    private var reloadTask: Task<Void, Never>?
    /// 最後に保存を頼んだノート（DocumentStore は1冊ずつしか待たないので、別のノートの前に送り出す）。
    private var lastSavedNoteID: String?
    private lazy var actionsItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: nil)
    /// ドットのテーマの時だけ、表の上に出すタイル。
    private lazy var dotHeader = WeakDotHeaderView(frame: CGRect(x: 0, y: 0, width: 320, height: WeakDotHeaderView.height))

    init(library: CardLibrary, notes: DocumentStore?, progressStore: QuizProgressStore = .shared) {
        self.library = library
        self.notes = notes
        self.progressStore = progressStore
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "苦手の記録"
        navigationItem.largeTitleDisplayMode = .always
        actionsItem.accessibilityLabel = "苦手をめくる・書き出す"
        navigationItem.rightBarButtonItem = actionsItem
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "chart")
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.load() }, for: .valueChanged)
        // 本棚（ゴミ箱に入れる・消す）・同期・秘書でノートが変わったら、出ている間は読み直す。
        for name in [Notification.Name.libraryDidChange, .homeSyncNoteDidChange, .secretaryDidEditNote] {
            NotificationCenter.default.addObserver(self, selector: #selector(notesChangedElsewhere), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange), name: ThemeService.didChange, object: nil)
        applyThemeBackground()
    }

    @objc private func themeDidChange() {
        applyThemeBackground()
        if loaded { rebuild() }
    }

    private func applyThemeBackground() {
        tableView.backgroundColor = DotTheme.isOn ? DotTheme.background : .systemGroupedBackground
    }

    @objc private func notesChangedElsewhere() {
        guard loaded else { return }
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self, self.viewIfLoaded?.window != nil else { return }
            self.load()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        load()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        notes?.flush()
    }

    // MARK: 読む

    private func load() {
        loadGeneration += 1
        let generation = loadGeneration
        let decks = DeckWeakData.all(from: library.store)
        guard let store = notes else {
            apply(documents: [], decks: decks)
            return
        }
        store.flushAndWait()
        let directory = store.directory
        if !loaded {
            var config = UIContentUnavailableConfiguration.loading()
            config.text = "集めています…"
            contentUnavailableConfiguration = config
        }
        Task { [weak self] in
            let docs = await Task.detached(priority: .userInitiated) {
                WeakNoteLoader.load(directory: directory)
            }.value
            guard let self, generation == self.loadGeneration else { return }
            self.apply(documents: docs, decks: decks)
        }
    }

    private func apply(documents docs: [StudyDocument], decks: [DeckWeakData]) {
        loaded = true
        refreshControl?.endRefreshing()
        // ゴミ箱・消したノートと、そのノートの AI のカードの束は入れない（一覧にも数にも）。
        let sources = WeakSourceFilter.sources(documents: docs, decks: decks, knowsNotes: notes != nil)
        documents = Dictionary(sources.documents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        report = WeakPointReport.build(notes: sources.documents.map { NoteWeakData(document: $0) }, decks: sources.decks)
        rebuild()
    }

    private func rebuild() {
        var list: [(kind: Section, title: String?, rows: [Row])] = []
        let dot = DotTheme.isOn
        // ドットの時は、まとめの数は上のタイルに出す（説明の文だけ残す）。
        list.append((.summary, nil, dot ? [] : [.summary]))
        var subjectRows: [Row] = []
        if report.weakTotal > 0 { subjectRows.append(.subjectChart) }
        subjectRows += report.bySubject.filter { $0.total > 0 }.map { Row.subject($0) }
        if !subjectRows.isEmpty { list.append((.subjects, "教科別", subjectRows)) }
        if report.hasHistory { list.append((.history, nil, [.historyChart])) }
        if !report.items.isEmpty {
            let limit = showAllItems ? report.items.count : Self.itemLimit
            var rows = report.items.prefix(limit).map { Row.item($0) }
            if report.items.count > limit { rows.append(.moreItems(report.items.count - limit)) }
            list.append((.items, "苦手の多いもの", rows))
        }
        let decks = report.byDeck.filter { $0.totalCards > 0 }
        if !decks.isEmpty { list.append((.decks, "単語帳別", decks.map { Row.deck($0) })) }
        let groups = report.byGroup.filter { $0.total > 0 }
        if !groups.isEmpty { list.append((.groups, "フォルダ別", groups.map { Row.group($0) })) }
        sections = list
        if dot && !report.isEmpty {
            dotHeader.frame.size = CGSize(width: tableView.bounds.width, height: WeakDotHeaderView.height)
            dotHeader.update(report)
            tableView.tableHeaderView = dotHeader
        } else {
            tableView.tableHeaderView = nil
        }
        tableView.reloadData()
        updateEmptyState()
        updateActions()
    }

    private func updateEmptyState() {
        guard report.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "chart.bar.xaxis")
        config.text = "まだ苦手の記録がありません"
        config.secondaryText = "単語帳で「もう一度」を何度か押したカードや、ノートの暗記でまちがえた付箋が、ここに集まります。"
        contentUnavailableConfiguration = config
    }

    private func updateActions() {
        let weakStickers = weakStickerTargets()
        let hasExport = documents.values.contains { !WeakPage.collect($0).isEmpty } || report.weakCards > 0
        let quiz = UIAction(title: "苦手な付箋をめくる", image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.startStickerQuiz(weakStickers)
        }
        quiz.subtitle = weakStickers.isEmpty ? "まちがえた付箋はありません" : "\(weakStickers.count)枚"
        if weakStickers.isEmpty { quiz.attributes = .disabled }
        let export = UIAction(title: "苦手を書き出す", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.exportWeakPoints()
        }
        export.subtitle = "類似問題を作ってもらう画像とプロンプト"
        if !hasExport { export.attributes = .disabled }
        actionsItem.menu = UIMenu(children: [quiz, export])
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let title = sections[section].title else { return nil }
        guard DotTheme.isOn else { return title }
        // ドット: 「02 ・教科別」（01 は上のタイル）。
        let number = sections.prefix(section).filter { $0.title != nil }.count + 2
        return "\(DotHeading.number(number)) ・\(title)"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section].kind {
        case .summary:
            return "カードは「もう一度」が2回以上でまだ定着していないもの、付箋とAI問題は1回でもまちがえたものを苦手として数えます。"
        case .items:
            return "まちがえた割合と、最後にまちがえたかで並べています。"
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case .summary:
            let cell = tableView.dequeueReusableCell(withIdentifier: "chart", for: indexPath)
            cell.selectionStyle = .none
            cell.contentConfiguration = UIHostingConfiguration { WeakSummaryView(report: report) }.margins(.all, 16)
            cell.accessibilityIdentifier = "weakSummary"
            return cell
        case .subjectChart:
            let cell = tableView.dequeueReusableCell(withIdentifier: "chart", for: indexPath)
            cell.selectionStyle = .none
            cell.contentConfiguration = UIHostingConfiguration { WeakSubjectChart(buckets: report.bySubject) }.margins(.all, 16)
            return cell
        case .historyChart:
            let cell = tableView.dequeueReusableCell(withIdentifier: "chart", for: indexPath)
            cell.selectionStyle = .none
            cell.contentConfiguration = UIHostingConfiguration { WeakHistoryChart(days: report.history) }.margins(.all, 16)
            return cell
        default:
            break
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .default
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = .secondaryLabel
        switch row {
        case .subject(let b), .group(let b):
            content.text = b.name
            content.secondaryText = b.detail
            cell.accessoryView = Self.badge(b.weakTotal)
            cell.selectionStyle = .none
        case .deck(let b):
            content.text = b.name
            content.secondaryText = b.detail
            content.image = UIImage(systemName: WeakItemKind.card.symbol)
            content.imageProperties.tintColor = .systemOrange
            cell.accessoryView = Self.badge(b.weakCards)
            cell.selectionStyle = b.weakCards > 0 ? .default : .none
            cell.accessibilityIdentifier = "weakDeck-\(b.key)"
        case .item(let item):
            content.text = item.title
            content.textProperties.numberOfLines = 2
            content.secondaryText = "\(item.place) · \(item.countLabel)"
            content.image = UIImage(systemName: item.kind.symbol)
            content.imageProperties.tintColor = Self.tint(item.kind)
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "weakItem-\(item.id)"
        case .moreItems(let n):
            var c = UIListContentConfiguration.cell()
            c.text = "ほかの\(n)件も表示"
            c.textProperties.color = .tintColor
            cell.contentConfiguration = c
            return cell
        default:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    private static func tint(_ kind: WeakItemKind) -> UIColor {
        switch kind {
        case .card: .systemOrange
        case .sticker: .systemPink
        case .ai: .systemPurple
        }
    }

    /// 苦手の数（赤い丸の数字）。0 ならチェックの印。
    private static func badge(_ n: Int) -> UIView {
        if n == 0 {
            let image = UIImageView(image: UIImage(systemName: "checkmark.circle"))
            image.tintColor = .tertiaryLabel
            image.accessibilityLabel = "苦手なし"
            return image
        }
        if DotTheme.isOn {
            let dots = DotMatrixLabel(pitch: 2, color: DotTheme.accent)
            dots.text = "\(n)"
            dots.spokenText = "苦手 \(n)"
            dots.frame = CGRect(origin: .zero, size: dots.intrinsicContentSize)
            return dots
        }
        let label = PaddedLabel()
        label.text = "\(n)"
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        label.textColor = .systemRed
        label.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
        label.layer.cornerRadius = 12
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.textAlignment = .center
        label.accessibilityLabel = "苦手 \(n)"
        let size = label.intrinsicContentSize
        label.frame = CGRect(x: 0, y: 0, width: max(size.width, 24), height: 24)
        return label
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .item(let item):
            open(item)
        case .moreItems:
            showAllItems = true
            rebuild()
        case .deck(let b) where b.weakCards > 0:
            studyWeakCards(deckID: b.key, only: nil)
        default:
            break
        }
    }

    // MARK: 開く・めくる

    private func open(_ item: WeakItem) {
        if item.kind != .card, !isNoteStillAvailable(item) {
            // 読んだ後でゴミ箱に入った・消されたノート。開かずに、一覧を読み直す。
            load()
            return
        }
        switch item.kind {
        case .card:
            if let deck = item.deckID { studyWeakCards(deckID: deck, only: item.cardID) }
        case .sticker:
            if let onOpenNote, let note = item.noteID {
                onOpenNote(note, item.pageID)
            } else if let id = item.stickerID {
                startStickerQuiz(weakStickerTargets().filter { $0.sticker.id == id })
            }
        case .ai:
            if let onOpenNote, let note = item.noteID { onOpenNote(note, nil) }
        }
    }

    /// ノートの苦手（付箋・AI 問題）の元のノートが、今もゴミ箱の外にあるか。
    private func isNoteStillAvailable(_ item: WeakItem) -> Bool {
        guard WeakSourceFilter.canOpenNote(of: item, liveNoteIDs: Set(documents.keys)) else { return false }
        guard let store = notes, let noteID = item.noteID else { return true }
        return WeakNoteLoader.isAvailable(noteID: noteID, directory: store.directory)
    }

    /// 単語帳の苦手なカードをめくる（only があればそのカードから）。
    private func studyWeakCards(deckID: String, only cardID: String?) {
        let store = library.store
        var list = store.select(CardRange(deck: deckID, by: .weak))
        if let cardID, let i = list.firstIndex(where: { $0.id == cardID }) {
            list.insert(list.remove(at: i), at: 0)
        }
        guard !list.isEmpty else { return }
        let title = CardRange(deck: deckID, by: .weak).describe(store.decks[deckID])
        let items = list.map { StudySession.Item(deck: deckID, card: $0) }
        let study = StudyViewController(library: library, title: title, session: StudySession(items: items))
        navigationController?.pushViewController(study, animated: true)
    }

    /// まちがえた付箋を、苦手の度合いの高い順に。
    private func weakStickerTargets() -> [StickerQuizTarget] {
        let order = Dictionary(report.items.enumerated().compactMap { i, item in item.stickerID.map { ($0, i) } },
                               uniquingKeysWith: { a, _ in a })
        return documents.values
            .flatMap { StickerQuizTarget.targets(in: $0, weakOnly: true) }
            .sorted { (order[$0.sticker.id] ?? Int.max, $0.id) < (order[$1.sticker.id] ?? Int.max, $1.id) }
    }

    private func startStickerQuiz(_ targets: [StickerQuizTarget]) {
        guard let store = notes, !targets.isEmpty else { return }
        let key = targets.count == 1 ? nil : QuizProgress.keyForNote("all", weak: true)
        let quiz = StickerQuizViewController(
            targets: targets, imageDirectory: store.images.directory, pdfDirectory: store.pdfDirectory,
            progressKey: key, progressStore: progressStore
        ) { [weak self] target, grade in
            self?.record(target, grade: grade)
        }
        navigationController?.pushViewController(quiz, animated: true)
    }

    /// 付箋への答えをノートに記録して保存する。
    private func record(_ target: StickerQuizTarget, grade: ReviewGrade) {
        guard let store = notes, var doc = documents[target.noteID] else { return }
        // 読んだ後で消されたノートには書かない（書くと、消したノートがよみがえる）。
        guard store.exists(id: target.noteID) else {
            documents.removeValue(forKey: target.noteID)
            return
        }
        guard NoteStickerReview.record(&doc, pageID: target.page.id, stickerID: target.sticker.id, grade: grade) != nil else { return }
        documents[target.noteID] = doc
        if let last = lastSavedNoteID, last != doc.id { store.flush() }
        lastSavedNoteID = doc.id
        store.scheduleSave(doc)
    }

    // MARK: 書き出し

    private func exportWeakPoints() {
        let pages = documents.values.sorted { $0.updatedAt > $1.updatedAt }.flatMap { WeakPage.collect($0) }
        let cards = report.items.filter { $0.kind == .card }
        let subjects = Set(pages.compactMap { documents[$0.noteID]?.subject } + cards.map(\.subject)).filter { !$0.isEmpty }
        let subject = subjects.count == 1 ? subjects.first ?? "" : ""
        let imageDirectory = notes?.images.directory ?? FileManager.default.temporaryDirectory
        let pdfDirectory = notes?.pdfDirectory ?? FileManager.default.temporaryDirectory
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("苦手の記録", isDirectory: true)
        var config = UIContentUnavailableConfiguration.loading()
        config.text = "書き出しています…"
        let waiting = UIViewController()
        waiting.contentUnavailableConfiguration = config
        waiting.modalPresentationStyle = .formSheet
        present(waiting, animated: true)
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> WeakPointExport? in
                try? WeakPointExporter.export(title: "苦手の記録", subject: subject, pages: pages, cards: cards,
                                              imageDirectory: imageDirectory, pdfDirectory: pdfDirectory, base: base)
            }.value
            waiting.dismiss(animated: true) {
                guard let self else { return }
                if let result {
                    self.present(WeakPointExportViewController.make(export: result), animated: true)
                } else {
                    let alert = UIAlertController(title: "書き出せる苦手がありません", message: nil, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                }
            }
        }
    }
}

extension QuizProgressStore {
    /// アプリで1つの置き場。
    static let shared = QuizProgressStore()
}

/// 数字の周りに少し余白を取るラベル（数のバッジ用）。
final class PaddedLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 16, height: size.height + 6)
    }
}
