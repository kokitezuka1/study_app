import UIKit

/// 教科横断の「今日の復習」（今のアプリのホームの「暗記マーカー」と「カード」を1つの画面に）。
/// 本棚のサイドバーの「今日の復習」から開く。ホームの「今日の復習を始める」（TodayReviewStart.swift）からは、
/// 裏で読んでから最初の段を上に重ねて積む（prepareFirstStep）。
/// - 暗記マーカー: 全部のノートの、期限の来た付箋（期限の古い順・30問）。答えは付箋の記録と暗記の記録に書く。
///   最後まで答えると、今日は済み（日付が変わると戻る）。途中で閉じたら、今日のうちは続きから。
/// - 単語帳のカード: 全部の単語帳の今日の復習を、1日の上限まで続けてめくる（右上のボタンで上限と教科ごとの量を変える）。
/// - もっとやる: 上限に入らなかったカードを、30枚ずつ足す。
/// - 教科別: 教科ごとの数。押すと、その教科の分だけを始める。
@MainActor
final class TodayReviewViewController: UITableViewController {
    private enum Row {
        case stickers
        case cards
        case moreCards
        case subject(TodayReview.SubjectCount)
    }

    private let library: CardLibrary?
    private let notes: DocumentStore
    private let progressStore: QuizProgressStore
    private let doneStore: TodayReviewDoneStore

    private var documents: [String: StudyDocument] = [:]
    private var plan = TodayReview.Plan()
    private var noteSubjects: [String: String] = [:]
    private var deckSubjects: [String: String] = [:]
    private var sections: [(title: String, rows: [Row])] = []
    private var loaded = false
    private var loadGeneration = 0
    /// 最後に保存を頼んだノート（DocumentStore は1冊ずつしか待たないので、別のノートの前に送り出す）。
    private var lastSavedNoteID: String?
    /// 次に読み終えた時に1回だけ呼ぶ（prepareFirstStep）。
    private var onNextLoad: (@MainActor () -> Void)?

    init(library: CardLibrary?, notes: DocumentStore, progressStore: QuizProgressStore = .shared,
         doneStore: TodayReviewDoneStore = TodayReviewDoneStore()) {
        self.library = library
        self.notes = notes
        self.progressStore = progressStore
        self.doneStore = doneStore
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "今日の復習"
        navigationItem.largeTitleDisplayMode = .always
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.accessibilityIdentifier = "todayReview"
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.load() }, for: .valueChanged)
        if let library {
            let amount = UIBarButtonItem(image: UIImage(systemName: "slider.horizontal.3"), primaryAction: UIAction { [weak self] _ in
                self?.navigationController?.pushViewController(ReviewLimitViewController(library: library), animated: true)
            })
            amount.accessibilityLabel = "復習の量"
            amount.accessibilityIdentifier = "reviewLimit"
            navigationItem.rightBarButtonItem = amount
        }
        NotificationCenter.default.addObserver(self, selector: #selector(themeDidChange), name: ThemeService.didChange, object: nil)
        applyThemeBackground()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // めくって戻ったら、数え直す。
        load()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        notes.flush()
    }

    @objc private func themeDidChange() {
        applyThemeBackground()
        tableView.reloadData()
    }

    private func applyThemeBackground() {
        tableView.backgroundColor = DotTheme.isOn ? DotTheme.background : .systemGroupedBackground
    }

    // MARK: 読む

    private func load() {
        loadGeneration += 1
        let generation = loadGeneration
        notes.flushAndWait()
        let directory = notes.directory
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
            self.apply(docs)
        }
    }

    private func apply(_ docs: [StudyDocument]) {
        loaded = true
        refreshControl?.endRefreshing()
        documents = Dictionary(docs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        noteSubjects = Dictionary(docs.map { ($0.id, $0.subject) }, uniquingKeysWith: { a, _ in a })
        let store = library?.store
        deckSubjects = Dictionary((store?.deckList ?? []).map { ($0.id, $0.subject) }, uniquingKeysWith: { a, _ in a })
        plan = TodayReview.plan(documents: docs, store: store)
        var list: [(title: String, rows: [Row])] = []
        var main: [Row] = [.stickers]
        if library != nil { main.append(.cards) }
        if !plan.moreCards.isEmpty { main.append(.moreCards) }
        list.append(("今日の復習", main))
        let subjects = plan.subjects.filter { $0.total > 0 }
        if !subjects.isEmpty { list.append(("教科別", subjects.map { Row.subject($0) })) }
        sections = list
        contentUnavailableConfiguration = nil
        tableView.reloadData()
        let pending = onNextLoad
        onNextLoad = nil
        pending?()
    }

    // MARK: すぐ始める（ホームの「今日の復習を始める」）

    /// 画面を出す前に読み、最初の段（暗記マーカー、今日の分を済ませていればカード）の画面を作って返す。
    /// 今日の分が無ければ nil（この画面だけを出す）。
    func prepareFirstStep(_ completion: @escaping @MainActor (UIViewController?) -> Void) {
        onNextLoad = { [weak self] in
            completion(self?.makeFirstStep())
        }
        load()
    }

    private func makeFirstStep() -> UIViewController? {
        let done = doneStore.isDone() || (AppServices.shared?.agenda.reviewDone.todayReviewDone ?? false)
        let step = TodayReviewStart.firstStep(
            stickers: plan.stickers.count, stickersDone: done, cards: library == nil ? 0 : plan.cards.count
        )
        switch step {
        case .stickers:
            return makeStickers(plan.stickers, progressKey: QuizProgress.keyForToday(Date()), marksDone: true, title: "今日の復習")
        case .cards:
            return makeCards(plan.cards, name: Self.allCardsSessionName)
        case .overview:
            return nil
        }
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let title = sections[section].title
        return DotTheme.isOn ? "\(DotHeading.number(section + 1)) ・\(title)" : title
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return "押すと、その教科の分だけを始めます。" }
        if plan.isEmpty, plan.cardsLater > 0 {
            return "今日の分は終わりです。残りの\(plan.cardsLater)枚は、明日からの分に回ります。"
        }
        if plan.isEmpty {
            if let next = plan.next {
                let day = next.date.formatted(.dateTime.month(.defaultDigits).day())
                return "今日の復習はありません。次は \(day)（\(next.count)問）です。"
            }
            return "今日の復習はありません。ノートの暗記マーカーや単語帳を覚えると、復習の日がここに来ます。"
        }
        var text = "暗記マーカーは全部のノートから、復習の日が古い順に\(TodayReview.stickerLimit)問まで出します。"
        if plan.cardsLater > 0 {
            text += "カードは大事な教科と忘れかけのものから出します。残りの\(plan.cardsLater)枚は、明日からの分に回ります。"
        }
        return text
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let dot = DotTheme.isOn
        var content = UIListContentConfiguration.subtitleCell()
        content.secondaryTextProperties.color = dot ? DotTheme.textSecondary : .secondaryLabel
        if dot { content.textProperties.color = DotTheme.text }
        cell.accessoryType = .none
        cell.accessoryView = nil
        cell.selectionStyle = .default
        switch sections[indexPath.section].rows[indexPath.row] {
        case .stickers:
            let n = plan.stickers.count
            content.text = "暗記マーカー"
            if doneStore.isDone(), n > 0 {
                content.secondaryText = "今日は完了・もう一度めくれます"
            } else {
                content.secondaryText = n == 0 ? "期限の来た付箋はありません" : "全部のノートの付箋"
            }
            content.image = UIImage(systemName: "highlighter")
            content.imageProperties.tintColor = dot ? DotTheme.textSecondary : .systemPink
            cell.accessoryView = Self.countView(n, unit: "問", done: doneStore.isDone())
            cell.selectionStyle = n > 0 ? .default : .none
            cell.accessibilityIdentifier = "todayReviewStickers"
            cell.accessibilityLabel = "暗記マーカー、\(n)問"
        case .cards:
            let n = plan.cards.count
            let decks = Set(plan.cards.map(\.deck)).count
            content.text = "単語帳のカード"
            content.secondaryText = n > 0 ? "\(decks)冊の今日の復習"
                : plan.cardsDone > 0 ? "今日は\(plan.cardsDone)枚の復習をしました" : "今日の復習のカードはありません"
            content.image = UIImage(systemName: "rectangle.on.rectangle.angled")
            content.imageProperties.tintColor = dot ? DotTheme.textSecondary : .systemOrange
            cell.accessoryView = Self.countView(n, unit: "枚", done: false)
            cell.selectionStyle = n > 0 ? .default : .none
            cell.accessibilityIdentifier = "todayReviewCards"
            cell.accessibilityLabel = "単語帳のカード、\(n)枚"
        case .moreCards:
            let n = plan.moreCards.count
            content.text = "もっとやる"
            content.secondaryText = "残りの\(plan.cardsLater)枚から、次の\(n)枚"
            content.image = UIImage(systemName: "plus.rectangle.on.rectangle")
            content.imageProperties.tintColor = dot ? DotTheme.textSecondary : .secondaryLabel
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "todayReviewMore"
        case .subject(let s):
            content.text = s.subject
            var parts: [String] = []
            if s.stickers > 0 { parts.append("付箋 \(s.stickers)") }
            if s.cards > 0 { parts.append("カード \(s.cards)") }
            content.secondaryText = parts.joined(separator: "・")
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityIdentifier = "todayReviewSubject-\(s.subject)"
        }
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.listGroupedCell()
        if dot { background.backgroundColor = DotTheme.tile }
        cell.backgroundConfiguration = background
        return cell
    }

    /// 数（ドットなら点の数字。今日の分が済んでいれば灰色）。
    private static func countView(_ n: Int, unit: String, done: Bool) -> UIView {
        if DotTheme.isOn {
            let dots = DotMatrixLabel(pitch: 2, color: n > 0 && !done ? DotTheme.accent : DotTheme.textSecondary)
            dots.text = "\(n)"
            dots.spokenText = "\(n)\(unit)"
            dots.frame = CGRect(origin: .zero, size: dots.intrinsicContentSize)
            return dots
        }
        let label = UILabel()
        label.text = "\(n)\(unit)"
        label.font = .monospacedDigitSystemFont(ofSize: 17, weight: n > 0 && !done ? .semibold : .regular)
        label.textColor = n > 0 && !done ? .label : .secondaryLabel
        label.sizeToFit()
        return label
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let cell = tableView.cellForRow(at: indexPath)
        switch sections[indexPath.section].rows[indexPath.row] {
        case .stickers:
            startStickers(plan.stickers, progressKey: QuizProgress.keyForToday(Date()), marksDone: true, title: "今日の復習")
        case .cards:
            startCards(plan.cards, name: Self.allCardsSessionName)
        case .moreCards:
            startCards(plan.moreCards, name: "今日の復習（もっとやる）")
        case .subject(let s):
            let picked = TodayReview.filter(plan, subject: s.subject, noteSubjects: noteSubjects, deckSubjects: deckSubjects)
            chooseSubject(s.subject, stickers: picked.stickers, cards: picked.cards, from: cell)
        }
    }

    // MARK: 始める

    private func chooseSubject(_ subject: String, stickers: [StickerQuizTarget], cards: [StudySession.Item],
                               from cell: UITableViewCell?) {
        let runStickers: () -> Void = { [weak self] in
            self?.startStickers(stickers, progressKey: nil, marksDone: false, title: "\(subject)の復習")
        }
        let runCards: () -> Void = { [weak self] in
            self?.startCards(cards, name: "今日の復習（\(subject)）")
        }
        if cards.isEmpty {
            runStickers()
            return
        }
        if stickers.isEmpty {
            runCards()
            return
        }
        let sheet = UIAlertController(title: "\(subject)の今日の復習", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "暗記マーカー（\(stickers.count)問）", style: .default) { _ in runStickers() })
        sheet.addAction(UIAlertAction(title: "単語帳のカード（\(cards.count)枚）", style: .default) { _ in runCards() })
        sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let cell {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            } else {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
        }
        present(sheet, animated: true)
    }

    /// 全部の単語帳の今日の復習の名前（途中で閉じた続きを覚える鍵にもなる）。
    /// 上限を付ける前の続き（何百枚もの並び）を引き継がないよう、前の「すべての単語帳」から名前を変えてある。
    static let allCardsSessionName = "今日の復習（カード）"

    private func startStickers(_ targets: [StickerQuizTarget], progressKey: String?, marksDone: Bool, title: String) {
        guard let quiz = makeStickers(targets, progressKey: progressKey, marksDone: marksDone, title: title) else { return }
        navigationController?.pushViewController(quiz, animated: true)
    }

    private func makeStickers(_ targets: [StickerQuizTarget], progressKey: String?, marksDone: Bool,
                              title: String) -> UIViewController? {
        guard !targets.isEmpty else { return nil }
        let quiz = StickerQuizViewController(
            targets: targets, imageDirectory: notes.images.directory, pdfDirectory: notes.pdfDirectory,
            progressKey: progressKey, progressStore: progressStore
        ) { [weak self] target, grade in
            self?.record(target, grade: grade)
        }
        quiz.title = title
        if marksDone {
            // 最後まで答えた時だけ、今日の分を済みにする（途中で閉じたら、続きからできる）。
            let done = doneStore
            quiz.onFinished = { done.markDone() }
        }
        return quiz
    }

    private func startCards(_ items: [StudySession.Item], name: String) {
        guard let study = makeCards(items, name: name) else { return }
        navigationController?.pushViewController(study, animated: true)
    }

    private func makeCards(_ items: [StudySession.Item], name: String) -> UIViewController? {
        guard let library, !items.isEmpty else { return nil }
        // 今日のうちに途中で閉じていれば、その続きから。日が変われば、その日に選んだ順で始める。
        let now = Date()
        let session = library.store.session(name)
            .flatMap { StudySession.isSameDay($0, as: now) ? StudySession(items: items, resume: $0, now: now) : nil }
            ?? StudySession(items: items)
        return StudyViewController(library: library, title: name, session: session)
    }

    /// 付箋への答えをノートに記録して保存する（苦手の記録の画面と同じ）。
    private func record(_ target: StickerQuizTarget, grade: ReviewGrade) {
        guard var doc = documents[target.noteID] else { return }
        // 読んだ後で消されたノートには書かない（書くと、消したノートがよみがえる）。
        guard notes.exists(id: target.noteID) else {
            documents.removeValue(forKey: target.noteID)
            return
        }
        guard NoteStickerReview.record(&doc, pageID: target.page.id, stickerID: target.sticker.id, grade: grade) != nil else { return }
        documents[target.noteID] = doc
        if let last = lastSavedNoteID, last != doc.id { notes.flush() }
        lastSavedNoteID = doc.id
        notes.scheduleSave(doc)
    }
}
