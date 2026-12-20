import UIKit

/// 参考書の画面で共通に使うもの（保存先・ノート・ページの画像・貼る処理）。
@MainActor
final class RefBookContext {
    let store: RefBookStore
    /// 参考書にできるノート（今のノート以外）。
    let documents: [StudyDocument]
    let sources: RefBookPageSources
    let isBusy: (@MainActor @Sendable () -> Bool)?
    /// 選んだページの画像（PNG）と、「古文単語帳 p.12」のような名前。
    let onPaste: @MainActor @Sendable (Data, String) -> Void
    /// 貼ったあとに、貼った本の id と本のページ番号を知らせる（文法の項目に結びつけるため）。
    let onPasted: (@MainActor @Sendable (String, Int) -> Void)?

    init(store: RefBookStore, documents: [StudyDocument], sources: RefBookPageSources,
         isBusy: (@MainActor @Sendable () -> Bool)?, onPaste: @escaping @MainActor @Sendable (Data, String) -> Void,
         onPasted: (@MainActor @Sendable (String, Int) -> Void)? = nil) {
        self.store = store
        self.documents = documents
        self.sources = sources
        self.isBusy = isBusy
        self.onPaste = onPaste
        self.onPasted = onPasted
    }

    func document(of book: RefBook) -> StudyDocument? {
        documents.first { $0.id == book.noteId }
    }

    func spreads(_ doc: StudyDocument) -> [Bool] {
        doc.pages.map { refBookPageIsSpread(width: $0.imageWidth, height: $0.imageHeight) }
    }

    func buildTable(_ book: RefBook) {
        guard let doc = document(of: book) else { return }
        store.buildTable(book, document: doc, pageSource: sources.make(doc.id), isBusy: isBusy)
    }

    /// 本のページの画像（見開きなら左右の片方を切り取ったもの）。裏で読む。
    func image(_ doc: StudyDocument, at loc: RefBookLocation, split: Double, maxPixel: Int = 2400) async -> CGImage? {
        guard loc.pdfPage >= 1 && loc.pdfPage <= doc.pages.count else { return nil }
        let page = doc.pages[loc.pdfPage - 1]
        let source = sources.make(doc.id)
        let box = await Task.detached(priority: .userInitiated) { () -> RefBookImageBox? in
            guard let full = source.image(of: page, maxPixel: maxPixel),
                  let cropped = RefBookImage.cropHalf(full, side: loc.side, split: split) else { return nil }
            return RefBookImageBox(cropped)
        }.value
        return box?.image
    }

    /// 進み具合の一文（無ければ nil）。
    func progressText(_ book: RefBook, short: Bool = false) -> String? {
        guard let p = store.progress[book.id] else { return nil }
        if p.failed { return short ? "つくれませんでした。もう一度お試しください" : "対応表をつくれませんでした。設定から作り直せます" }
        if p.paused { return short ? "低電力モードのため止めています" : "対応表づくりを止めています（低電力モードを切るか、設定から作り直してください）" }
        return "ページ番号を読んで対応表をつくっています… \(p.done)/\(p.total)"
    }
}

/// 参考書のページを、本のページ番号で選んで今のノートに貼る（今のアプリの RefBookSheet）。
final class RefBookPasteViewController: UIViewController, UITextFieldDelegate {
    /// シートで出す入口。参考書がまだ無ければ登録の画面から始まる。`openSettings` で設定の一覧を開いた状態にする。
    /// - Parameters:
    ///   - documents: 参考書にできるノート（取り込んだ PDF のノート。今のノートは除く）。
    ///   - sources: ノートのページの画像の取り出し方（ふつうは `.notes(store)`）。
    ///   - isBusy: ペンで書いている間 true（対応表づくりを待たせる）。
    ///   - initialBookID: 最初に選んでおく本（登録に無ければ、最後に使った本）。
    ///   - initialPage: 最初に入れておく本のページ番号。
    ///   - onPasted: 貼ったあとに、本の id と本のページ番号を知らせる（文法の項目に結びつける）。
    ///   - onPaste: 選んだページの PNG と名前。編集画面の「画像を貼る」につなぐ。
    static func make(
        documents: [StudyDocument],
        sources: RefBookPageSources,
        store: RefBookStore = .shared,
        openSettings: Bool = false,
        isBusy: (@MainActor @Sendable () -> Bool)? = nil,
        initialBookID: String? = nil,
        initialPage: Int? = nil,
        onPasted: (@MainActor @Sendable (String, Int) -> Void)? = nil,
        onPaste: @escaping @MainActor @Sendable (Data, String) -> Void
    ) -> UIViewController {
        let context = RefBookContext(store: store, documents: documents, sources: sources, isBusy: isBusy,
                                     onPaste: onPaste, onPasted: onPasted)
        let nav = UINavigationController()
        let paste = RefBookPasteViewController(context: context, initialBookID: initialBookID, initialPage: initialPage)
        if store.books.isEmpty {
            nav.viewControllers = [RefBookEditViewController(context: context, book: nil, isFirst: true)]
        } else if openSettings {
            nav.viewControllers = [paste, RefBookListViewController(context: context)]
        } else {
            nav.viewControllers = [paste]
        }
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        return nav
    }

    private let context: RefBookContext
    private var bookID: String?
    /// 手で半ページずらした場所（その本のページだけ。番号や本を変えたら捨てる）。
    private var shiftedLocation: RefBookLocation?
    private var pasting = false
    private var previewKey: String?
    /// 最初に入れておく本のページ番号（文法の項目で覚えたページ）。
    private let initialPage: Int?

    private let bookButton = LiquidGlass.button(configuration: LiquidGlass.plain())
    private let noticeLabel = UILabel()
    private let pageField = UITextField()
    private let prevButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let mappingLabel = UILabel()
    private let mappingRow = UIStackView()
    private let previewView = UIImageView()
    private let messageLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let fixButton = LiquidGlass.button(configuration: LiquidGlass.plain())
    private let pasteButton = LiquidGlass.button(configuration: LiquidGlass.borderedProminent())

    init(context: RefBookContext, initialBookID: String? = nil, initialPage: Int? = nil) {
        self.context = context
        self.initialPage = initialPage.flatMap { $0 >= 1 ? $0 : nil }
        super.init(nibName: nil, bundle: nil)
        title = "参考書のページを貼る"
        let books = context.store.books
        let last = context.store.lastUsedId
        if let initialBookID, books.contains(where: { $0.id == initialBookID }) {
            bookID = initialBookID
        } else {
            bookID = books.contains(where: { $0.id == last }) ? last : books.first?.id
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let settings = UIBarButtonItem(image: UIImage(systemName: "gearshape"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.navigationController?.pushViewController(RefBookListViewController(context: self.context), animated: true)
        })
        settings.accessibilityLabel = "参考書の設定"
        navigationItem.rightBarButtonItem = settings

        bookButton.showsMenuAsPrimaryAction = true
        bookButton.contentHorizontalAlignment = .leading

        noticeLabel.font = .preferredFont(forTextStyle: .footnote)
        noticeLabel.textColor = .secondaryLabel
        noticeLabel.numberOfLines = 0

        pageField.placeholder = "本のページ番号"
        pageField.keyboardType = .numberPad
        pageField.borderStyle = .roundedRect
        pageField.font = .preferredFont(forTextStyle: .title3)
        pageField.delegate = self
        pageField.clearButtonMode = .whileEditing
        pageField.addAction(UIAction { [weak self] _ in
            self?.shiftedLocation = nil
            self?.refresh()
        }, for: .editingChanged)
        if let initialPage { pageField.text = "\(initialPage)" }
        let unit = UILabel()
        unit.text = "ページ  "
        unit.textColor = .secondaryLabel
        unit.font = .preferredFont(forTextStyle: .body)
        pageField.rightView = unit
        pageField.rightViewMode = .always

        prevButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        LiquidGlass.adopt(prevButton)
        prevButton.accessibilityLabel = "半ページ前にずらす"
        prevButton.addAction(UIAction { [weak self] _ in self?.shift(-1) }, for: .primaryActionTriggered)
        nextButton.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        LiquidGlass.adopt(nextButton)
        nextButton.accessibilityLabel = "半ページ後ろにずらす"
        nextButton.addAction(UIAction { [weak self] _ in self?.shift(1) }, for: .primaryActionTriggered)
        mappingLabel.font = .preferredFont(forTextStyle: .subheadline)
        mappingLabel.textAlignment = .center
        mappingLabel.numberOfLines = 0
        mappingRow.axis = .horizontal
        mappingRow.alignment = .center
        mappingRow.addArrangedSubview(prevButton)
        mappingRow.addArrangedSubview(mappingLabel)
        mappingRow.addArrangedSubview(nextButton)
        prevButton.setContentHuggingPriority(.required, for: .horizontal)
        nextButton.setContentHuggingPriority(.required, for: .horizontal)

        let previewBox = UIView()
        previewBox.backgroundColor = .secondarySystemGroupedBackground
        previewBox.layer.cornerRadius = 12
        previewBox.layer.cornerCurve = .continuous
        previewBox.clipsToBounds = true
        previewView.contentMode = .scaleAspectFit
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.textColor = .secondaryLabel
        messageLabel.font = .preferredFont(forTextStyle: .callout)
        spinner.hidesWhenStopped = true
        for v in [previewView, messageLabel, spinner] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            previewBox.addSubview(v)
        }
        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 8),
            previewView.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -8),
            previewView.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 8),
            previewView.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -8),
            messageLabel.centerYAnchor.constraint(equalTo: previewBox.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 20),
            messageLabel.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -20),
            spinner.centerXAnchor.constraint(equalTo: previewBox.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: previewBox.centerYAnchor),
        ])

        fixButton.configuration?.title = "この本のページの場所を直す"
        fixButton.addAction(UIAction { [weak self] _ in self?.fixLocation() }, for: .primaryActionTriggered)
        pasteButton.configuration?.title = "貼る"
        pasteButton.configuration?.image = UIImage(systemName: "photo.badge.plus")
        pasteButton.configuration?.imagePadding = 6
        pasteButton.addAction(UIAction { [weak self] _ in self?.paste() }, for: .primaryActionTriggered)
        let buttons = UIStackView(arrangedSubviews: [fixButton, UIView(), pasteButton])
        buttons.axis = .horizontal
        buttons.alignment = .center

        let stack = UIStackView(arrangedSubviews: [bookButton, noticeLabel, pageField, mappingRow, previewBox, buttons])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
            pageField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            previewBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
        ])
        // 余った高さは確認の画像に回す。
        for v in [bookButton, noticeLabel, pageField, mappingRow, buttons] as [UIView] {
            v.setContentHuggingPriority(.required, for: .vertical)
            v.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        previewBox.setContentHuggingPriority(.defaultLow - 1, for: .vertical)
        previewBox.setContentCompressionResistancePriority(.defaultLow - 1, for: .vertical)

        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged), name: RefBookStore.didChange, object: context.store)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if context.store.book(id: bookID) == nil { bookID = context.store.books.first?.id }
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if context.store.book(id: bookID) != nil { pageField.becomeFirstResponder() }
    }

    @objc private func storeChanged() {
        refresh()
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        string.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private var number: Int? { Int(pageField.text ?? "") }

    /// 今の本・ページ番号から、場所と問題を決める。
    private func resolve() -> (book: RefBook, doc: StudyDocument?, spreads: [Bool], auto: RefBookLocation?, problem: String?)? {
        guard let book = context.store.book(id: bookID) ?? context.store.books.first else { return nil }
        let doc = context.document(of: book)
        let spreads = doc.map { context.spreads($0) } ?? []
        var auto: RefBookLocation?
        var problem: String?
        if doc == nil {
            problem = "「\(book.name)」のもとのノートが見つかりません。参考書の設定で選び直してください"
        } else if let number, number >= 1 {
            auto = book.locate(number, spreads: spreads)
            if auto == nil {
                if book.isGap(number, spreads: spreads) {
                    problem = "本の\(number)ページは、PDFにありません（抜けているページのようです）"
                } else if !book.hasTable && book.anchors.isEmpty {
                    problem = context.store.progress[book.id] != nil
                        ? "対応表をつくっている途中です。終わるまでお待ちください"
                        : "対応表がまだありません。右上の設定でつくってください"
                } else {
                    problem = "本の\(number)ページは、取り込んだPDFにありません"
                }
            }
        }
        return (book, doc, spreads, auto, problem)
    }

    private func refresh() {
        let books = context.store.books
        guard let r = resolve() else {
            // 参考書が全部消えた。
            navigationController?.setViewControllers([RefBookEditViewController(context: context, book: nil, isFirst: true)], animated: false)
            return
        }
        bookID = r.book.id
        bookButton.configuration?.title = r.book.name
        bookButton.configuration?.image = books.count > 1 ? UIImage(systemName: "chevron.up.chevron.down") : nil
        bookButton.configuration?.imagePlacement = .trailing
        bookButton.configuration?.imagePadding = 4
        bookButton.isUserInteractionEnabled = books.count > 1
        bookButton.menu = UIMenu(options: .singleSelection, children: books.map { b in
            UIAction(title: b.name, state: b.id == r.book.id ? .on : .off) { [weak self] _ in
                self?.bookID = b.id
                self?.shiftedLocation = nil
                self?.refresh()
            }
        })
        let notice = context.progressText(r.book)
        noticeLabel.text = notice
        noticeLabel.isHidden = notice == nil

        let loc = shiftedLocation ?? r.auto
        let changed = shiftedLocation != nil && shiftedLocation != r.auto
        if let doc = r.doc, let loc, let number {
            mappingRow.isHidden = false
            let side = loc.side == 0 ? "" : "の\(RefBookLocation.sideLabel(loc.side))"
            mappingLabel.text = "本の\(number)ページ → PDFの\(loc.pdfPage)ページ目\(side)\(changed ? "（ずらし中）" : "")"
            prevButton.isEnabled = r.book.shifted(loc, by: -1, spreads: r.spreads) != nil
            nextButton.isEnabled = r.book.shifted(loc, by: 1, spreads: r.spreads) != nil
            loadPreview(book: r.book, doc: doc, loc: loc)
        } else {
            mappingRow.isHidden = true
            previewKey = nil
            previewView.image = nil
            spinner.stopAnimating()
            messageLabel.isHidden = false
            messageLabel.text = r.problem ?? "ページ番号を入れると、ここに確認が出ます"
        }
        fixButton.isHidden = !(changed && number != nil)
        pasteButton.isEnabled = r.doc != nil && loc != nil && !pasting
    }

    private func loadPreview(book: RefBook, doc: StudyDocument, loc: RefBookLocation) {
        let key = "\(doc.id)|\(loc.pdfPage)|\(loc.side)|\(book.splitPercent)"
        guard previewKey != key else { return }
        previewKey = key
        previewView.image = nil
        messageLabel.isHidden = true
        spinner.startAnimating()
        Task {
            let image = await context.image(doc, at: loc, split: book.split, maxPixel: 1400)
            guard previewKey == key else { return }
            spinner.stopAnimating()
            if let image {
                previewView.image = UIImage(cgImage: image)
            } else {
                messageLabel.isHidden = false
                messageLabel.text = "このページの画像を読み込めませんでした"
            }
        }
    }

    private func shift(_ delta: Int) {
        guard let r = resolve(), let loc = shiftedLocation ?? r.auto, let next = r.book.shifted(loc, by: delta, spreads: r.spreads) else { return }
        shiftedLocation = next
        refresh()
    }

    private func fixLocation() {
        guard let r = resolve(), let number, let loc = shiftedLocation else { return }
        var book = r.book
        book.entries = book.withManual(number, at: loc)
        context.store.upsert(book)
        shiftedLocation = nil
        refresh()
        let alert = UIAlertController(title: nil, message: "本の\(number)ページの場所を覚えました", preferredStyle: .alert)
        present(alert, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak alert] in
            alert?.dismiss(animated: true)
        }
    }

    private func paste() {
        guard !pasting, let r = resolve(), let doc = r.doc, let loc = shiftedLocation ?? r.auto, let number else { return }
        pasting = true
        refresh()
        let book = r.book
        Task {
            let image = await context.image(doc, at: loc, split: book.split)
            pasting = false
            guard let image, let data = RefBookImage.pngData(image) else {
                refresh()
                let alert = UIAlertController(title: "貼れませんでした", message: "このページの画像を読み込めませんでした", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "閉じる", style: .default))
                present(alert, animated: true)
                return
            }
            context.store.lastUsedId = book.id
            let label = "\(book.name) p.\(number)"
            let pastedBookID = book.id
            dismiss(animated: true) { [context] in
                context.onPaste(data, label)
                context.onPasted?(pastedBookID, number)
            }
        }
    }
}

/// 参考書の設定（登録した本の一覧）。
final class RefBookListViewController: UITableViewController {
    private let context: RefBookContext

    init(context: RefBookContext) {
        self.context = context
        super.init(style: .insetGrouped)
        title = "参考書の設定"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: RefBookStore.didChange, object: context.store)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    @objc private func reload() {
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? context.store.books.count : 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        if indexPath.section == 0 {
            let b = context.store.books[indexPath.row]
            var config = UIListContentConfiguration.subtitleCell()
            config.image = UIImage(systemName: "book.closed")
            config.text = b.name
            config.secondaryText = context.document(of: b)?.title ?? "ノートが見つかりません"
            config.secondaryTextProperties.color = .secondaryLabel
            cell.contentConfiguration = config
            cell.accessoryType = .disclosureIndicator
        } else {
            var config = UIListContentConfiguration.cell()
            config.image = UIImage(systemName: "plus")
            config.text = "参考書を登録"
            config.textProperties.color = .tintColor
            cell.contentConfiguration = config
            cell.accessoryType = .none
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let book = indexPath.section == 0 ? context.store.books[indexPath.row] : nil
        navigationController?.pushViewController(RefBookEditViewController(context: context, book: book, isFirst: false), animated: true)
    }
}

/// 参考書の登録・編集（ノート・名前・見開きの中央・予備の対応・対応表）。
final class RefBookEditViewController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case note, split, anchors, table, delete
    }

    private let context: RefBookContext
    private var editID: String?
    private let isFirst: Bool
    private var noteID = ""
    private var noteTitle = ""
    private var name = ""
    private var splitPercent: Double = 50
    private var anchors: [RefBookAnchor] = []

    init(context: RefBookContext, book: RefBook?, isFirst: Bool) {
        self.context = context
        self.isFirst = isFirst
        super.init(style: .insetGrouped)
        load(book)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func load(_ book: RefBook?) {
        editID = book?.id
        noteID = book?.noteId ?? ""
        noteTitle = book.flatMap { context.document(of: $0)?.title } ?? ""
        name = book?.name ?? ""
        splitPercent = book?.splitPercent ?? 50
        anchors = book?.anchors ?? []
        title = book == nil ? "参考書を登録" : "参考書を編集"
    }

    private var saved: RefBook? { context.store.book(id: editID) }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.keyboardDismissMode = .onDrag
        if isFirst {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        let save = UIBarButtonItem(title: "保存", primaryAction: UIAction { [weak self] _ in self?.saveAndClose() })
        save.style = .done
        navigationItem.rightBarButtonItem = save
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged), name: RefBookStore.didChange, object: context.store)
    }

    @objc private func storeChanged() {
        // 名前の欄の入力を切らないよう、対応表と削除の節だけ読み直す（行の数が変わってもよい）。
        tableView.reloadSections(IndexSet([Section.table.rawValue, Section.delete.rawValue]), with: .none)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .note: 2
        case .split: 1
        case .anchors: anchors.count + 1
        case .table: saved == nil ? 0 : (context.store.progress[editID ?? ""] == nil ? 3 : 4)
        case .delete: saved == nil ? 0 : 1
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .note: "参考書"
        case .split: "見開きの中央の位置: \(Int(splitPercent.rounded()))%"
        case .anchors: "予備の対応（読み取りがうまくいかない本用）"
        case .table: saved == nil ? nil : "対応表"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .note:
            isFirst ? "アプリに取り込んだ参考書の PDF のノートを選びます。ページ番号を読んで、本のページと PDF のページの対応表を自動でつくります（見開きのスキャンにも対応）。" : nil
        case .split: "見開きのスキャンを、左右に分ける位置です。合わない本だけ動かします。"
        case .anchors: "例: 本の12ページが、PDFの14ページ目の左。そこから半ページずつ数えます。"
        case .table: saved == nil ? nil : "タップで場所を直せます（手で直した行が優先されます）。"
        default: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.accessoryType = .none
        cell.accessoryView = nil
        cell.selectionStyle = .default
        switch Section(rawValue: indexPath.section) {
        case .note:
            if indexPath.row == 0 {
                var config = UIListContentConfiguration.valueCell()
                config.image = UIImage(systemName: "menu.book")
                config.text = "ノート"
                config.secondaryText = noteID.isEmpty ? "選ぶ" : noteTitle
                cell.contentConfiguration = config
                cell.accessoryType = .disclosureIndicator
            } else {
                // 欄を載せる行は使い回さない（ほかの行に欄が残らないように）。
                let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
                cell.selectionStyle = .none
                let field = UITextField()
                field.placeholder = "名前（例: 古文単語帳）"
                field.text = name
                field.clearButtonMode = .whileEditing
                field.font = .preferredFont(forTextStyle: .body)
                field.addAction(UIAction { [weak self, weak field] _ in self?.name = field?.text ?? "" }, for: .editingChanged)
                field.translatesAutoresizingMaskIntoConstraints = false
                cell.contentView.addSubview(field)
                NSLayoutConstraint.activate([
                    field.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                    field.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                    field.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                    field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                    field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                ])
                return cell
            }
        case .split:
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            let slider = UISlider()
            slider.minimumValue = 30
            slider.maximumValue = 70
            slider.value = Float(splitPercent)
            slider.minimumValueImage = UIImage(systemName: "rectangle.lefthalf.inset.filled")
            slider.maximumValueImage = UIImage(systemName: "rectangle.righthalf.inset.filled")
            slider.addAction(UIAction { [weak self, weak slider] _ in
                guard let self, let slider else { return }
                let v = Double(slider.value.rounded())
                guard v != self.splitPercent else { return }
                self.splitPercent = v
                if let header = self.tableView.headerView(forSection: Section.split.rawValue) {
                    var config = UIListContentConfiguration.groupedHeader()
                    config.text = self.tableView(self.tableView, titleForHeaderInSection: Section.split.rawValue)
                    header.contentConfiguration = config
                }
            }, for: .valueChanged)
            slider.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(slider)
            NSLayoutConstraint.activate([
                slider.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                slider.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                slider.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 8),
                slider.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
            ])
            return cell
        case .anchors:
            var config = UIListContentConfiguration.cell()
            if indexPath.row < anchors.count {
                let a = anchors[indexPath.row]
                let side = a.side == 0 ? "" : "・\(RefBookLocation.sideLabel(a.side))"
                config.text = "本の\(a.bookPage)ページ = PDFの\(a.pdfPage)ページ目\(side)"
                cell.accessoryType = .disclosureIndicator
            } else {
                config.image = UIImage(systemName: "plus")
                config.text = "対応を足す"
                config.textProperties.color = .tintColor
            }
            cell.contentConfiguration = config
        case .table:
            let progress = context.store.progress[editID ?? ""]
            let rows = progress == nil ? ["status", "build", "show"] : ["status", "progress", "build", "show"]
            var config = UIListContentConfiguration.cell()
            switch rows[indexPath.row] {
            case "status":
                config = UIListContentConfiguration.valueCell()
                config.text = "対応表"
                config.secondaryText = saved.map { $0.hasTable ? "\($0.entries.count)行" : "まだありません" }
                cell.selectionStyle = .none
            case "progress":
                config.text = saved.flatMap { context.progressText($0, short: true) }
                config.textProperties.color = .secondaryLabel
                cell.selectionStyle = .none
                let spinner = UIActivityIndicatorView(style: .medium)
                if progress?.isRunning == true { spinner.startAnimating() }
                cell.accessoryView = spinner
            case "build":
                config.text = (saved?.hasTable ?? false) ? "対応表を作り直す" : "対応表をつくる"
                let running = progress?.isRunning == true
                config.textProperties.color = running ? .tertiaryLabel : .tintColor
                cell.selectionStyle = running ? .none : .default
            default:
                config.text = "対応表を見る・直す"
                let empty = saved?.entries.isEmpty ?? true
                config.textProperties.color = empty ? .tertiaryLabel : .tintColor
                cell.accessoryType = empty ? .none : .disclosureIndicator
            }
            cell.contentConfiguration = config
        case .delete:
            var config = UIListContentConfiguration.cell()
            config.text = "参考書を削除"
            config.textProperties.color = .systemRed
            config.textProperties.alignment = .center
            cell.contentConfiguration = config
        case nil:
            break
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard Section(rawValue: indexPath.section) == .anchors, indexPath.row < anchors.count else { return nil }
        let delete = UIContextualAction(style: .destructive, title: "消す") { [weak self] _, _, done in
            guard let self else { return done(false) }
            self.anchors.remove(at: indexPath.row)
            self.tableView.deleteRows(at: [indexPath], with: .automatic)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .note where indexPath.row == 0:
            let picker = RefBookNotePickerViewController(documents: context.documents) { [weak self] doc in
                guard let self else { return }
                // 名前が空か、前のノートの名前のままなら、選んだノートの名前にする。
                if self.name.trimmingCharacters(in: .whitespaces).isEmpty || self.name == self.noteTitle {
                    self.name = doc.title
                }
                self.noteID = doc.id
                self.noteTitle = doc.title
                self.tableView.reloadSections(IndexSet([Section.note.rawValue]), with: .none)
            }
            navigationController?.pushViewController(picker, animated: true)
        case .anchors:
            editAnchor(at: indexPath.row < anchors.count ? indexPath.row : nil)
        case .table:
            let progress = context.store.progress[editID ?? ""]
            let rows = progress == nil ? ["status", "build", "show"] : ["status", "progress", "build", "show"]
            switch rows[indexPath.row] {
            case "build":
                guard progress?.isRunning != true, let book = save() else { return }
                context.buildTable(book)
                tableView.reloadSections(IndexSet([Section.table.rawValue]), with: .none)
            case "show":
                guard let book = saved, !book.entries.isEmpty else { return }
                navigationController?.pushViewController(RefBookTableViewController(context: context, bookID: book.id), animated: true)
            default:
                break
            }
        case .delete:
            confirmDelete()
        default:
            break
        }
    }

    private func editAnchor(at index: Int?) {
        let current = index.map { anchors[$0] } ?? RefBookAnchor(1, 1, 0)
        let alert = UIAlertController(title: "予備の対応", message: "本のページと、それが載っている PDF のページ。見開きなら左右も選びます。", preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "本のページ"
            f.keyboardType = .numberPad
            f.text = "\(current.bookPage)"
        }
        alert.addTextField { f in
            f.placeholder = "PDFのページ"
            f.keyboardType = .numberPad
            f.text = "\(current.pdfPage)"
        }
        for side in [0, 1, 2] {
            let title = side == 0 ? "ページ全体" : "見開きの\(RefBookLocation.sideLabel(side))"
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak alert] _ in
                guard let self, let fields = alert?.textFields, fields.count == 2 else { return }
                guard let b = Int(fields[0].text ?? ""), let p = Int(fields[1].text ?? ""), b >= 1, p >= 1 else {
                    self.showError("ページ番号は1以上の数字で入れてください")
                    return
                }
                let anchor = RefBookAnchor(b, p, side)
                if let index { self.anchors[index] = anchor } else { self.anchors.append(anchor) }
                self.tableView.reloadSections(IndexSet([Section.anchors.rawValue]), with: .automatic)
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }

    private func showError(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    /// 編集中の内容を保存する（Dart の _saveEdit と同じ）。ノートが同じなら対応表を残す。
    private func save() -> RefBook? {
        view.endEditing(true)
        guard !noteID.isEmpty else {
            showError("参考書にするノートを選んでください")
            return nil
        }
        let old = saved
        let sameNote = old != nil && old?.noteId == noteID
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let book = RefBook(
            id: editID ?? RefBook.newId(),
            name: trimmed.isEmpty ? noteTitle : trimmed,
            noteId: noteID,
            splitPercent: splitPercent,
            rtl: sameNote ? (old?.rtl ?? false) : false,
            entries: sameNote ? (old?.entries ?? []) : [],
            anchors: anchors
        )
        context.store.upsert(book)
        editID = book.id
        return book
    }

    /// 保存して貼る画面へ。新しい本・ノートを選び直した本は、対応表をつくる。
    private func saveAndClose() {
        let wasNew = saved == nil
        let oldNote = saved?.noteId
        guard let book = save() else { return }
        if wasNew || oldNote != book.noteId { context.buildTable(book) }
        context.store.lastUsedId = book.id
        guard let nav = navigationController else { return }
        if let paste = nav.viewControllers.first(where: { $0 is RefBookPasteViewController }) {
            nav.popToViewController(paste, animated: true)
        } else {
            nav.setViewControllers([RefBookPasteViewController(context: context)], animated: true)
        }
    }

    private func confirmDelete() {
        guard let book = saved else { return }
        let alert = UIAlertController(title: "「\(book.name)」を削除", message: "参考書の登録と対応表を消します。ノートと PDF は消えません。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.context.store.remove(id: book.id)
            guard let nav = self.navigationController else { return }
            if self.context.store.books.isEmpty {
                nav.setViewControllers([RefBookEditViewController(context: self.context, book: nil, isFirst: true)], animated: true)
            } else {
                nav.popViewController(animated: true)
            }
        })
        present(alert, animated: true)
    }
}

/// 対応表の一覧（本のページ → PDF のページ）。タップで場所を直す。
final class RefBookTableViewController: UITableViewController {
    private let context: RefBookContext
    private let bookID: String
    private var rows: [RefBookEntry] = []

    init(context: RefBookContext, bookID: String) {
        self.context = context
        self.bookID = bookID
        super.init(style: .insetGrouped)
        title = "対応表"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        reload()
    }

    private func reload() {
        rows = context.store.book(id: bookID)?.tableRows ?? []
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "タップで場所を直せます（手で直した行が優先されます）。"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let e = rows[indexPath.row]
        var config = UIListContentConfiguration.valueCell()
        config.text = "本 p.\(e.bookPage)"
        let mark = e.manual ? "　手で直した" : (e.estimated ? "　推定" : "")
        config.secondaryText = "PDF \(e.pdfPage)ページ目 \(RefBookLocation.sideLabel(e.side))\(mark)"
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let book = context.store.book(id: bookID) else { return }
        let e = rows[indexPath.row]
        let pageCount = context.document(of: book)?.pages.count
        let alert = UIAlertController(title: "本の\(e.bookPage)ページの場所",
                                      message: "PDFのページ（1〜\(pageCount.map { "\($0)" } ?? "?")）と、見開きのどちら側か。",
                                      preferredStyle: .alert)
        alert.addTextField { f in
            f.keyboardType = .numberPad
            f.text = "\(e.pdfPage)"
        }
        for side in [0, 1, 2] {
            let title = side == 0 ? "ページ全体" : "見開きの\(RefBookLocation.sideLabel(side))"
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak alert] _ in
                guard let self, let n = Int(alert?.textFields?.first?.text ?? ""), n >= 1, n <= (pageCount ?? Int.max) else { return }
                guard var latest = self.context.store.book(id: self.bookID) else { return }
                latest.entries = latest.withManual(e.bookPage, at: RefBookLocation(n, side))
                self.context.store.upsert(latest)
                self.reload()
            })
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        present(alert, animated: true)
    }
}

/// 参考書にするノートを選ぶ（名前・フォルダで絞り込める）。
final class RefBookNotePickerViewController: UITableViewController, UISearchResultsUpdating {
    private let documents: [StudyDocument]
    private let onPick: @MainActor @Sendable (StudyDocument) -> Void
    private let searchController = UISearchController(searchResultsController: nil)
    private var shown: [StudyDocument] = []

    init(documents: [StudyDocument], onPick: @escaping @MainActor @Sendable (StudyDocument) -> Void) {
        self.documents = documents
        self.onPick = onPick
        super.init(style: .insetGrouped)
        title = "参考書にするノート"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "doc")
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "ノートを検索"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        filter()
    }

    func updateSearchResults(for searchController: UISearchController) {
        filter()
    }

    private func filter() {
        let q = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
        shown = documents.filter { d in
            !d.pages.isEmpty && (q.isEmpty || d.title.contains(q) || d.group.contains(q))
        }
        tableView.reloadData()
        if shown.isEmpty {
            var config = q.isEmpty ? UIContentUnavailableConfiguration.empty() : UIContentUnavailableConfiguration.search()
            config.text = q.isEmpty ? "ノートがありません" : "見つかりません"
            if q.isEmpty { config.secondaryText = "先に参考書の PDF をノートとして読み込んでください。" }
            contentUnavailableConfiguration = config
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "doc", for: indexPath)
        let d = shown[indexPath.row]
        var config = UIListContentConfiguration.subtitleCell()
        config.image = UIImage(systemName: "doc.richtext")
        config.text = d.title
        config.secondaryText = d.group.isEmpty ? "\(d.pages.count)ページ" : "\(d.group) · \(d.pages.count)ページ"
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        onPick(shown[indexPath.row])
        navigationController?.popViewController(animated: true)
    }
}
