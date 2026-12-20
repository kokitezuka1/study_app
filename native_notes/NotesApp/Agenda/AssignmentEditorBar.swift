import UIKit

/// 問題のノートを開いているときの、編集画面の上のバーのボタン（今のアプリの編集画面の「提出」「採点待ち」「点数」）。
/// - 未着手・取り組み中: 「提出」。押すと確かめてから、各ページを PNG にして送り、採点待ちにする。
/// - 自分で採点する問題: 「解答を見る」（解答をノートの最後に加えて、そのページへ）。
/// - 採点待ち: 「採点待ち」（提出し直す・最新の状態にする）。
/// - 採点済み: 「点数」（採点の結果・解答を加えて見る・×だった問題を単語帳に入れる）。
/// 問題のノートでなければボタンは出さない。編集画面からは `barItem()` だけを呼ぶ。
@MainActor
final class AssignmentEditorBar: NSObject {
    private weak var editor: NoteEditorViewController?
    private var item: UIBarButtonItem?
    private var observing = false
    private var busy = false

    init(editor: NoteEditorViewController) {
        self.editor = editor
        super.init()
    }

    private var service: AssignmentService? { AppServices.shared?.agenda.assignments }

    /// このノートの問題（無ければ nil）。
    private var assignment: Assignment? {
        guard let editor else { return nil }
        return service?.forNote(editor.document.id)
    }

    /// バーに置くボタン。問題のノートでなければ nil。同じボタンを使い回し、状態が変わったら中身だけ替える。
    func barItem() -> UIBarButtonItem? {
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(self, selector: #selector(dataChanged), name: .agendaDataChanged, object: nil)
        }
        guard let assignment else { return nil }
        let button = item ?? UIBarButtonItem()
        button.accessibilityIdentifier = "assignmentBar"
        item = button
        configure(button, for: assignment)
        return button
    }

    @objc private func dataChanged() {
        guard let item else { return }
        if let assignment {
            item.isHidden = false
            configure(item, for: assignment)
        } else {
            item.isHidden = true
        }
    }

    private func configure(_ button: UIBarButtonItem, for a: Assignment) {
        button.isEnabled = !busy
        button.style = .plain
        button.primaryAction = nil
        button.menu = nil
        if a.selfGrade {
            button.title = "解答を見る"
            button.image = nil
            button.primaryAction = UIAction(title: "解答を見る") { [weak self] _ in self?.showAnswers(selfGrade: true) }
            return
        }
        switch a.status {
        case "submitted":
            button.title = "採点中…"
            button.menu = UIMenu(title: "採点を待っています", children: [
                UIAction(title: "最新の状態にする", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
                    self?.refresh()
                },
                UIAction(title: "提出し直す", image: UIImage(systemName: "paperplane")) { [weak self] _ in
                    self?.confirmSubmit()
                },
            ])
        case "graded":
            if let s = a.score, let t = a.total {
                button.title = "\(s)/\(t)"
            } else {
                button.title = "採点済み"
            }
            var children: [UIMenuElement] = [
                UIAction(title: "採点の結果", image: UIImage(systemName: "checkmark.seal")) { [weak self] _ in
                    self?.showResult()
                },
            ]
            if a.hasAnswers {
                children.append(UIAction(title: "解答をノートの最後に加えて見る", image: UIImage(systemName: "doc.append")) { [weak self] _ in
                    self?.showAnswers(selfGrade: false)
                })
            }
            let wrong = GradingMistakes.wrongItems(of: a).count
            if wrong > 0, AppServices.shared?.cards != nil {
                children.append(UIAction(title: "×だった\(wrong)問を単語帳に入れる", image: UIImage(systemName: "xmark.seal")) { [weak self] _ in
                    self?.importMistakes()
                })
            }
            button.menu = UIMenu(title: a.displayTitle, children: children)
        default:
            button.title = "提出"
            button.style = .done
            button.primaryAction = UIAction(title: "提出") { [weak self] _ in self?.confirmSubmit() }
        }
    }

    // MARK: 提出

    private func confirmSubmit() {
        guard let editor, let a = assignment else { return }
        guard service?.canSubmit == true else {
            AssignmentNotes.showError(AgendaServerError.notConnected, on: editor)
            return
        }
        editor.endTextEditing()
        editor.syncAfterUndoOrRedo()
        var count = editor.document.pages.count
        if let service, service.answersAdded(a), let start = service.answersStartPage(a), start > 0, start < count {
            count = start
        }
        let again = a.status == "submitted"
        let alert = UIAlertController(
            title: again ? "提出し直しますか？" : "提出しますか？",
            message: "\(count)ページを画像にして家のサーバーへ送り、採点してもらいます。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "提出", style: .default) { [weak self] _ in self?.submit() })
        editor.present(alert, animated: true)
    }

    private func submit() {
        guard let editor, let a = assignment, let service, !busy else { return }
        busy = true
        dataChanged()
        let document = editor.document
        let store = editor.store
        let progress = AssignmentNotes.showProgress("ページを画像にしています…", on: editor)
        Task { [weak self] in
            do {
                let pages = try await AssignmentNotes.renderForSubmission(document, assignment: a, service: service, store: store)
                try await service.submitPages(a, pages: pages) { done, total in
                    progress.message = "ページを送っています（\(done)/\(total)）…"
                }
                self?.finished(progress) { editor in
                    let alert = UIAlertController(title: "提出しました",
                                                  message: "採点が終わると、ここと「問題」の一覧に点数が出ます。",
                                                  preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    editor.present(alert, animated: true)
                }
            } catch {
                self?.finished(progress) { editor in AssignmentNotes.showError(error, on: editor) }
            }
        }
    }

    /// 長い処理が終わった: 知らせを閉じ、ボタンを戻してから続ける。
    private func finished(_ progress: UIAlertController, then next: @escaping @MainActor (NoteEditorViewController) -> Void) {
        busy = false
        dataChanged()
        AssignmentNotes.finish(progress) { [weak self] in
            guard let editor = self?.editor else { return }
            next(editor)
        }
    }

    private func refresh() {
        guard let service else { return }
        Task { await service.refresh() }
    }

    // MARK: 採点の後

    private func showResult() {
        guard let editor, let a = assignment, let hub = AppServices.shared?.agenda else { return }
        let detail = AssignmentDetailViewController(hub: hub, assignment: a)
        let nav = UINavigationController(rootViewController: detail)
        detail.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        )
        editor.present(nav, animated: true)
    }

    /// 解答をノートの最後に加え（もう加えていればそのまま）、解答の最初のページへ動く。
    private func showAnswers(selfGrade: Bool) {
        guard let editor, let a = assignment, let service, !busy else { return }
        editor.endTextEditing()
        editor.syncAfterUndoOrRedo()
        let store = editor.store
        busy = true
        dataChanged()
        let progress = AssignmentNotes.showProgress("解答を用意しています…", on: editor)
        Task { [weak self] in
            do {
                let start: Int
                if selfGrade {
                    start = try await AssignmentNotes.showAnswersForSelfGrade(a, service: service, store: store)
                } else {
                    start = try await AssignmentNotes.appendAnswers(a, service: service, store: store)
                }
                self?.finished(progress) { editor in
                    // 加えたページは、ファイルが変わった知らせで編集画面が読み直してから並ぶ。
                    DispatchQueue.main.async { editor.scrollToPage(at: start, animated: true) }
                }
            } catch {
                self?.finished(progress) { editor in AssignmentNotes.showError(error, on: editor) }
            }
        }
    }

    private func importMistakes() {
        guard let editor, let a = assignment, let library = AppServices.shared?.cards else { return }
        let result = GradingMistakes.add(a, to: library.store)
        if result.added > 0 { library.saveNow() }
        let message = result.added > 0
            ? "「\(result.deckTitle)」に\(result.added)問入れました。次の日からカードでめくれます。"
            : "この問題の×だった所は、もう「\(result.deckTitle)」に入っています。"
        let alert = UIAlertController(title: result.added > 0 ? "単語帳に入れました" : "もう入っています",
                                      message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        editor.present(alert, animated: true)
    }
}
