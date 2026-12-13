import UIKit

/// 「授業でわからなかったこと」を記録するシート（今のアプリの showClassQuestionSheet）。
/// ノートとページを渡すと、そのページを付けて記録する。記録すると明日の予定で振り返りのタスクになる。
@MainActor
final class ClassQuestionSheetViewController: UITableViewController, UITextViewDelegate {
    private let store: ClassQuestionStore
    private let noteID: String
    private let page: Int?
    private let noteTitle: String
    private let subjectField = UITextField()
    private let textView = UITextView()
    private let placeholder = UILabel()
    var onSaved: ((ClassQuestion) -> Void)?
    /// 書きかけのまま下へなぞって閉じようとしたら確かめる（Platform/UnsavedChangesGuard.swift）。
    private lazy var unsavedGuard = UnsavedChangesGuard(owner: self) { [weak self] in
        guard let self else { return [] }
        return [self.subjectField.text, self.textView.text]
    }

    /// シートとして出す（ナビゲーション付き・半分の高さから）。
    static func make(store: ClassQuestionStore, subject: String = "", noteID: String = "", page: Int? = nil,
                     noteTitle: String = "", onSaved: ((ClassQuestion) -> Void)? = nil) -> UIViewController {
        let sheet = ClassQuestionSheetViewController(store: store, subject: subject, noteID: noteID, page: page, noteTitle: noteTitle)
        sheet.onSaved = onSaved
        let nav = UINavigationController(rootViewController: sheet)
        if let presentation = nav.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        return nav
    }

    init(store: ClassQuestionStore, subject: String, noteID: String, page: Int?, noteTitle: String) {
        self.store = store
        self.noteID = noteID
        self.page = page
        self.noteTitle = noteTitle
        super.init(style: .insetGrouped)
        subjectField.text = subject
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "授業でわからなかったこと"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let save = UIBarButtonItem(title: "記録する", primaryAction: UIAction { [weak self] _ in self?.save() })
        save.style = .done
        navigationItem.rightBarButtonItem = save
        subjectField.placeholder = "例: 数学Ⅱ"
        subjectField.font = .preferredFont(forTextStyle: .body)
        subjectField.clearButtonMode = .whileEditing
        subjectField.accessibilityLabel = "教科"
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.delegate = self
        textView.accessibilityIdentifier = "class-question-text"
        textView.accessibilityLabel = "わからなかったこと"
        placeholder.text = "例: 加法定理で tan の式の作り方がわからなかった"
        placeholder.numberOfLines = 0
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.textColor = .placeholderText
        updateSave()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        unsavedGuard.attach()
        textView.becomeFirstResponder()
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        updateSave()
        tableView.performBatchUpdates(nil)
    }

    private func updateSave() {
        navigationItem.rightBarButtonItem?.isEnabled = !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let text = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let q = store.add(text, subject: subjectField.text ?? "", noteID: noteID, page: page)
        onSaved?(q)
        dismiss(animated: true)
    }

    // MARK: 表

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "教科" : "わからなかったこと"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if noteID.isEmpty { return "記録すると、明日の予定で振り返りのタスクになります。" }
        let pageText = page.map { "\($0 + 1)ページ目" } ?? ""
        return "「\(noteTitle)」の\(pageText)を付けて記録します。明日の予定で振り返りのタスクになります。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        cell.selectionStyle = .none
        let field: UIView = indexPath.section == 0 ? subjectField : textView
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(field)
        let margins = cell.contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: margins.topAnchor),
            field.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
            field.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        ])
        if indexPath.section == 1 {
            textView.textContainerInset = .zero
            textView.textContainer.lineFragmentPadding = 0
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.topAnchor.constraint(equalTo: margins.topAnchor),
                placeholder.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
                placeholder.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            ])
            placeholder.isHidden = !textView.text.isEmpty
        }
        return cell
    }
}
