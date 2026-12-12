import UIKit

// 文章の問題をキーボードで答える画面（今のアプリの typed_answer_screen.dart）。
// 問題（題ごとの番号と問題文）と提出のしかたは呼ぶ側が渡す（家のサーバーの「問題」の段でつなぐ）。
// 書きかけは端末に残し（UserDefaults の typedDraft:<問題の id>、今のアプリと同じ名前）、途中で閉じても続きから書ける。

/// 1題。
struct TypedAnswerItem: Equatable, Sendable {
    var no: String
    var prompt: String
    /// 英語の演習の型（free＝英作文 / ja2en＝和文英訳 / en2ja＝英文和訳）。空なら文章の問題・英文和訳。
    var englishType = ""
    /// 英作文の語数の目安。
    var words: Int?
    var note = ""

    init(no: String, prompt: String, englishType: String = "", words: Int? = nil, note: String = "") {
        self.no = no
        self.prompt = prompt
        self.englishType = englishType
        self.words = words
        self.note = note
    }
}

/// 画面の文言（今のアプリと同じ決まり。単体テストする）。
enum TypedAnswerText {
    /// 英語の演習の型の名前とやり方。
    static func englishKind(_ type: String, words: Int?) -> (name: String, how: String) {
        switch type {
        case "free": ("英作文", words.map { "英語で約\($0)語で書いてください" } ?? "英語で書いてください")
        case "ja2en": ("和文英訳", "英語に訳してください")
        case "en2ja": ("英文和訳", "日本語に訳してください")
        default: ("", "")
        }
    }

    nonisolated(unsafe) private static let wordPattern = try? NSRegularExpression(
        pattern: "[A-Za-z0-9\\u00C0-\\u024F]+(?:['\\u2019\\-][A-Za-z0-9\\u00C0-\\u024F]+)*"
    )

    /// 英単語の数（語数の表示用）。don't・well-known は1語。
    static func wordCount(_ text: String) -> Int {
        guard let wordPattern else { return 0 }
        return wordPattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// 題の見出し（「(1)」「1. 英作文」など）。
    static func label(_ item: TypedAnswerItem, index: Int) -> String {
        let base = item.no.isEmpty ? "(\(index + 1))" : item.no
        let kind = englishKind(item.englishType, words: item.words).name
        if kind.isEmpty || item.no.contains(kind) { return base }
        return "\(base) \(kind)"
    }

    /// 英語を書く題か（語数を出す）。
    static func writesEnglish(_ item: TypedAnswerItem) -> Bool {
        item.englishType == "free" || item.englishType == "ja2en"
    }

    static func placeholder(_ item: TypedAnswerItem, translation: Bool) -> String {
        if !item.englishType.isEmpty { return item.englishType == "en2ja" ? "訳を入力" : "英文を入力" }
        return translation ? "訳を入力" : "答えを入力"
    }

    static func countLabel(_ item: TypedAnswerItem, text: String) -> String {
        let n = wordCount(text)
        if item.englishType == "free", let words = item.words { return "\(n) / \(words)語" }
        return "\(n)語"
    }

    static func guide(english: Bool, translation: Bool) -> String {
        if english { return "上の問題を読んで、下に答えを書いてください。書きかけは自動で残ります。" }
        if translation { return "英文を読んで、日本語に訳してください。書きかけは自動で残ります。" }
        return "答えを入力してください（英作文・空所は英文で）。書きかけは自動で残ります。"
    }
}

/// 書きかけの置き場（今のアプリの typedDraft:<id> と同じ名前）。
@MainActor
struct TypedAnswerDrafts {
    var defaults: UserDefaults = .standard

    func key(_ assignmentID: String) -> String { "typedDraft:\(assignmentID)" }

    func read(_ assignmentID: String) -> [String: String]? {
        guard let data = defaults.data(forKey: key(assignmentID)) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    func write(_ assignmentID: String, _ answers: [String: String]) {
        if let data = try? JSONEncoder().encode(answers) { defaults.set(data, forKey: key(assignmentID)) }
    }

    func clear(_ assignmentID: String) {
        defaults.removeObject(forKey: key(assignmentID))
    }
}

/// 文章の問題をキーボードで答える。題ごとに入力欄を出し、提出は submit に渡す。
@MainActor
final class TypedAnswerViewController: UITableViewController, UITextViewDelegate {
    private let assignmentID: String
    private let intro: String
    private let items: [TypedAnswerItem]
    private let translation: Bool
    private let onHandwrite: (() -> Void)?
    private let submit: @MainActor ([String: String]) async throws -> Void
    private let drafts: TypedAnswerDrafts
    private var fields: [String: UITextView] = [:]
    private var countLabels: [String: UILabel] = [:]
    private var sending = false
    private let countItem = UIBarButtonItem(title: "", style: .plain, target: nil, action: nil)

    /// - Parameters:
    ///   - assignmentID: 書きかけを残すキー。
    ///   - initialAnswers: 書きかけが無いときに入れておく答え（前に提出した答えなど）。
    ///   - translation: 英文和訳の問題か（入力欄の案内が変わる）。
    ///   - onHandwrite: 手書きのノートで解く（nil なら出さない）。
    ///   - submit: 提出（{題の番号: 答え}）。失敗したら投げる。
    init(title: String, assignmentID: String, intro: String = "", items: [TypedAnswerItem], translation: Bool = false,
         initialAnswers: [String: String] = [:], drafts: TypedAnswerDrafts = TypedAnswerDrafts(),
         onHandwrite: (() -> Void)? = nil, submit: @escaping @MainActor ([String: String]) async throws -> Void) {
        self.assignmentID = assignmentID
        self.intro = intro
        self.items = items
        self.translation = translation
        self.onHandwrite = onHandwrite
        self.submit = submit
        self.drafts = drafts
        super.init(style: .insetGrouped)
        self.title = title
        let draft = drafts.read(assignmentID)
        for item in items {
            let view = UITextView()
            view.font = .preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.isScrollEnabled = false
            view.backgroundColor = .clear
            view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
            view.textContainer.lineFragmentPadding = 0
            // 試験の練習なので、つづりの指摘・自動修正は出さない。
            view.autocorrectionType = .no
            view.spellCheckingType = .no
            view.smartDashesType = .no
            view.smartQuotesType = .no
            view.inlinePredictionType = .no
            view.text = draft?[item.no] ?? initialAnswers[item.no] ?? ""
            view.accessibilityLabel = TypedAnswerText.placeholder(item, translation: translation)
            view.accessibilityIdentifier = "typed-\(item.no)"
            fields[item.no] = view
            if TypedAnswerText.writesEnglish(item) {
                let label = UILabel()
                label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
                label.textColor = .secondaryLabel
                label.textAlignment = .right
                label.accessibilityIdentifier = "typed-count-\(item.no)"
                countLabels[item.no] = label
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var english: Bool { items.contains { !$0.englishType.isEmpty } }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        tableView.keyboardDismissMode = .interactive
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "prompt")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "field")
        var right = [UIBarButtonItem(title: "提出", style: .done, target: self, action: #selector(submitTapped))]
        if onHandwrite != nil {
            let hand = UIBarButtonItem(image: UIImage(systemName: "pencil.and.scribble"),
                                       primaryAction: UIAction(title: "手書きのノートで解く") { [weak self] _ in
                                           self?.handwrite()
                                       })
            hand.accessibilityLabel = "手書きのノートで解く"
            right.append(hand)
        }
        navigationItem.rightBarButtonItems = right
        for field in fields.values { field.delegate = self }
        toolbarItems = [.flexibleSpace(), countItem, .flexibleSpace()]
        countItem.isEnabled = false
        updateCounts()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(false, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setToolbarHidden(true, animated: animated)
    }

    private var filled: Int {
        items.filter { !(fields[$0.no]?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
    }

    private func answers() -> [String: String] {
        var out: [String: String] = [:]
        for item in items { out[item.no] = fields[item.no]?.text ?? "" }
        return out
    }

    private func updateCounts() {
        countItem.title = "\(filled) / \(items.count)題 書きました"
        for item in items {
            countLabels[item.no]?.text = TypedAnswerText.countLabel(item, text: fields[item.no]?.text ?? "")
        }
    }

    // MARK: 表（1つめは説明、あとは題ごとに問題文と入力欄）

    override func numberOfSections(in tableView: UITableView) -> Int { items.count + 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? (intro.isEmpty ? 0 : 1) : (items[section - 1].prompt.isEmpty ? 1 : 2)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? nil : TypedAnswerText.label(items[section - 1], index: section - 1)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 { return TypedAnswerText.guide(english: english, translation: translation) }
        let item = items[section - 1]
        let how = TypedAnswerText.englishKind(item.englishType, words: item.words).how
        let parts = [how, item.note].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 || (indexPath.row == 0 && !items[indexPath.section - 1].prompt.isEmpty) {
            let cell = tableView.dequeueReusableCell(withIdentifier: "prompt", for: indexPath)
            cell.selectionStyle = .none
            var content = UIListContentConfiguration.cell()
            if indexPath.section == 0 {
                content.text = intro
                content.textProperties.font = .preferredFont(forTextStyle: .body)
            } else {
                let item = items[indexPath.section - 1]
                content.text = item.prompt
                let large = translation || item.englishType == "en2ja"
                content.textProperties.font = .preferredFont(forTextStyle: large ? .title3 : .body)
            }
            content.textProperties.numberOfLines = 0
            cell.contentConfiguration = content
            return cell
        }
        let item = items[indexPath.section - 1]
        let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: indexPath)
        cell.selectionStyle = .none
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        guard let field = fields[item.no] else { return cell }
        let stack = UIStackView(arrangedSubviews: [field])
        if let count = countLabels[item.no] { stack.addArrangedSubview(count) }
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        let minHeight = field.heightAnchor.constraint(greaterThanOrEqualToConstant: 88)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.bottomAnchor),
            minHeight,
        ])
        return cell
    }

    func textViewDidChange(_ textView: UITextView) {
        drafts.write(assignmentID, answers())
        updateCounts()
        // 入力欄の高さを中身に合わせる。
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates(nil)
        }
    }

    // MARK: 提出

    @objc private func submitTapped() {
        guard !sending else { return }
        view.endEditing(true)
        let empty = items.count - filled
        guard empty > 0 else {
            send()
            return
        }
        let alert = UIAlertController(title: "まだ書いていない題があります",
                                      message: "\(empty)題が空欄です。空欄は不正解になります。提出しますか？",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "書き続ける", style: .cancel))
        alert.addAction(UIAlertAction(title: "提出する", style: .default) { [weak self] _ in self?.send() })
        present(alert, animated: true)
    }

    private func send() {
        sending = true
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let saved = navigationItem.rightBarButtonItems
        navigationItem.rightBarButtonItems = [UIBarButtonItem(customView: spinner)]
        let payload = answers()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.submit(payload)
                self.drafts.clear(self.assignmentID)
                let alert = UIAlertController(title: "提出しました", message: "採点が終わると「問題」に点数が出ます。",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.close() })
                self.present(alert, animated: true)
            } catch {
                self.sending = false
                self.navigationItem.rightBarButtonItems = saved
                let alert = UIAlertController(title: "提出できませんでした", message: error.localizedDescription,
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    private func handwrite() {
        let open = onHandwrite
        close()
        open?()
    }

    private func close() {
        if let nav = navigationController, nav.viewControllers.first !== self {
            nav.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }
}
