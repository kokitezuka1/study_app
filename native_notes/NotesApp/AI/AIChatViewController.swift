import UIKit

// 「ノートへの質問」と「AIで書き換え」の会話（今のアプリの document_chat_screen.dart）。
// メッセージアプリのような吹き出し。上の切り替えで「質問」「編集」。編集の答えには変更案が付き、
// 下見（差分）を見て選んだものだけを入れる。入れた変更は「元に戻す」でまとめて戻せる。

/// 変更案のついた答え（この画面を開いている間だけ持つ）。
@MainActor
final class AIProposalState {
    let proposal: NoteEditProposal
    let context: NoteAIContext
    var selected: Set<Int>
    var applied = false
    var applying = false
    var report = ""
    var noteUndoable = false
    var noteUndone = false

    init(proposal: NoteEditProposal, context: NoteAIContext) {
        self.proposal = proposal
        self.context = context
        selected = Set(proposal.ops.indices)
    }
}

/// 一度だけ続きを再開する（文字の配置を読み終えた時か、待ちすぎた時）。
private final class AIOnceResumer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
    }
}

final class AIChatViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    enum Mode: Int {
        case ask
        case edit
    }

    private enum Row {
        case message(Int)
        case proposal(Int)
        case partial
        case thinking
        case error
    }

    private weak var host: NoteAIHost?
    private let client: AIClient
    private var messages: [AIChatMessage]
    private var proposals: [Int: AIProposalState] = [:]
    private var mode: Mode
    private var sending = false
    private var partial = ""
    private var errorText: String?
    private var rows: [Row] = []
    /// この会話でノートの AI に送ったページの範囲（速さを優先するとき、見ているページのまわりだけ）。
    private var chatPages: Range<Int>?
    /// 答えを待つ間に出す一言（nil ならいつもの「考えています…」）。
    private var waitingText: String?

    /// 「AIで書き換え」で開いたとき、そのページを中心に頼む（nil なら今見ているページ）。
    var focusPageIndex: Int?
    /// 入力欄に最初から入れておく文。
    var initialDraft: String?
    /// 閉じるボタン（シートで出すとき）。横の枠に入れるときは false にして、閉じるは外側で持つ。
    var showsCloseButton = true

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let inputBar = AIChatInputBar()
    private let modeControl = UISegmentedControl(items: ["質問", "編集"])

    init(host: NoteAIHost, client: AIClient = AIClient(), mode: Mode = .ask, draft: String? = nil) {
        self.host = host
        self.client = client
        self.mode = mode
        messages = host.aiDocument.chatHistory
        initialDraft = draft
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "ノートに質問"
        modeControl.selectedSegmentIndex = mode.rawValue
        modeControl.addAction(UIAction { [weak self] _ in self?.modeChanged() }, for: .valueChanged)
        modeControl.accessibilityIdentifier = "ai-chat-mode"
        navigationItem.titleView = modeControl

        let clear = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"),
            primaryAction: UIAction(title: "新しい会話") { [weak self] _ in self?.confirmClear() }
        )
        clear.accessibilityLabel = "新しい会話"
        navigationItem.rightBarButtonItem = clear
        if showsCloseButton {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.contentInset.top = 8
        tableView.register(AIChatBubbleCell.self, forCellReuseIdentifier: AIChatBubbleCell.reuseID)
        tableView.register(AIProposalCell.self, forCellReuseIdentifier: AIProposalCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "status")
        view.addSubview(tableView)

        inputBar.translatesAutoresizingMaskIntoConstraints = false
        inputBar.onSend = { [weak self] in self?.send() }
        view.addSubview(inputBar)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: inputBar.topAnchor),
            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        if let initialDraft { inputBar.text = initialDraft }
        updatePlaceholder()
        reload(scroll: false)
        DispatchQueue.main.async { [weak self] in self?.scrollToBottom(animated: false) }
        prewarmPages()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if initialDraft != nil { inputBar.focus() }
    }

    /// 開いたらすぐ、最初の質問で送りそうなページの絵を裏で用意しておく（質問してから描くと待ちが長くなる）。
    private func prewarmPages() {
        guard let host else { return }
        let document = host.aiDocument
        guard !document.pages.isEmpty else { return }
        let current = min(max(focusPageIndex ?? host.aiCurrentPageIndex, 0), document.pages.count - 1)
        let plan = NoteAIChatService.plan(
            question: "", pageCount: document.pages.count, current: current, existing: chatPages,
            hasHistory: false, speed: AIAnswerPreferences.load().speed
        )
        let pages = Array(document.pages[NoteAIChatService.clamped(plan.pages, count: document.pages.count)])
        let renderer = host.aiImageRenderer
        Task.detached(priority: .utility) {
            _ = renderer.jpegs(for: pages)
        }
    }

    // MARK: 表示

    private func rebuildRows() {
        var result: [Row] = []
        for i in messages.indices {
            result.append(.message(i))
            if proposals[i] != nil { result.append(.proposal(i)) }
        }
        if sending {
            result.append(partial.isEmpty ? .thinking : .partial)
        }
        if errorText != nil { result.append(.error) }
        rows = result
    }

    private func reload(scroll: Bool = true) {
        rebuildRows()
        tableView.reloadData()
        navigationItem.rightBarButtonItem?.isEnabled = !messages.isEmpty && !sending
        inputBar.isSending = sending
        updateEmptyState()
        if scroll { scrollToBottom(animated: true) }
    }

    private func updateEmptyState() {
        guard rows.isEmpty else {
            contentUnavailableConfiguration = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: mode == .edit ? "wand.and.stars" : "text.bubble")
        if mode == .edit {
            config.text = "ノートの編集を頼む"
            config.secondaryText = "ノートの書き換え・ページの追加/削除/並べ替え・カードや問題の追加を頼めます。\n"
                + "例:「このページの要点を下に書き足して」「重要語のカードを10枚作って」\n変更は確認してから入ります。"
        } else {
            config.text = "プリントに質問する"
            config.secondaryText = "このプリントの内容について質問できます。\n答えは根拠にしたページ番号つきで返ってきます。\n"
                + "質問のほか、ノートの編集やカード・問題の追加も頼めます。"
        }
        contentUnavailableConfiguration = config
    }

    private func updatePlaceholder() {
        inputBar.placeholder = mode == .edit ? "ノートへの変更を頼む" : "質問、またはノートの編集を頼む"
    }

    private func scrollToBottom(animated: Bool) {
        let count = tableView.numberOfRows(inSection: 0)
        guard count > 0 else { return }
        tableView.scrollToRow(at: IndexPath(row: count - 1, section: 0), at: .bottom, animated: animated)
    }

    private var isNearBottom: Bool {
        let visibleBottom = tableView.contentOffset.y + tableView.bounds.height - tableView.adjustedContentInset.bottom
        return tableView.contentSize.height - visibleBottom < 80
    }

    private func modeChanged() {
        mode = Mode(rawValue: modeControl.selectedSegmentIndex) ?? .ask
        updatePlaceholder()
        updateEmptyState()
    }

    // MARK: 送る

    private func append(_ message: AIChatMessage) {
        messages.append(message)
        host?.aiSaveChatHistory(messages)
    }

    private func send() {
        let text = inputBar.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending, let host else { return }
        let before = messages
        inputBar.text = ""
        if mode == .edit {
            append(AIChatMessage(role: "user", text: "【編集】\(text)"))
            runEdit(text, before: before, note: nil)
            return
        }
        append(AIChatMessage(role: "user", text: text))
        sending = true
        partial = ""
        errorText = nil

        let document = host.aiDocument
        let current = min(max(focusPageIndex ?? host.aiCurrentPageIndex, 0), max(document.pages.count - 1, 0))
        let plan = NoteAIChatService.plan(
            question: text, pageCount: document.pages.count, current: current, existing: chatPages,
            hasHistory: !before.isEmpty, speed: AIAnswerPreferences.load().speed
        )
        chatPages = plan.pages
        waitingText = plan.fresh ? Self.readingText(plan.pages, count: document.pages.count) : nil
        reload()

        let service = NoteAIChatService(client: client, renderer: host.aiImageRenderer)
        let readingText = waitingText
        let phases = AsyncStream<NoteAIChatPhase>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let phaseConsumer = Task { [weak self] in
            for await phase in phases.stream {
                self?.showPhase(phase, reading: readingText)
            }
        }
        let (stream, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        let consumer = Task { [weak self] in
            for await value in stream {
                self?.showPartial(value)
            }
        }
        Task { [weak self] in
            do {
                let answer = try await service.ask(
                    document: document, history: before, question: text,
                    pages: plan.pages, fresh: plan.fresh,
                    onPhase: { phase in _ = phases.continuation.yield(phase) }
                ) { value in
                    _ = continuation.yield(value)
                }
                phases.continuation.finish()
                continuation.finish()
                await consumer.value
                await phaseConsumer.value
                self?.finishAsk(answer: answer, question: text, before: before)
            } catch {
                phases.continuation.finish()
                continuation.finish()
                await consumer.value
                await phaseConsumer.value
                self?.fail(error)
            }
        }
    }

    /// 「ページ3〜10を読み込んでいます…」（全体なら「ノートを読み込んでいます…」）。
    static func readingText(_ pages: Range<Int>, count: Int) -> String {
        if pages.lowerBound == 0 && pages.upperBound >= min(count, NoteAIChatService.maxImages) {
            return "ノートを読み込んでいます…"
        }
        return "ページ\(pages.lowerBound + 1)〜\(pages.upperBound)を読み込んでいます…"
    }

    /// 待っている間の一言を、段階に合わせて変える（最初の文字が届いたら答えに替わる）。
    private func showPhase(_ phase: NoteAIChatPhase, reading: String?) {
        guard sending, partial.isEmpty else { return }
        let next: String? = phase == .readingPages ? reading : nil
        guard next != waitingText else { return }
        waitingText = next
        if let row = rows.firstIndex(where: { if case .thinking = $0 { true } else { false } }) {
            tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: .none)
        }
    }

    private func showPartial(_ value: String) {
        guard sending, NoteAIChatService.shouldShowPartial(value) else { return }
        let follow = isNearBottom
        let wasEmpty = partial.isEmpty
        partial = value
        if wasEmpty {
            reload(scroll: follow)
            return
        }
        if let row = rows.firstIndex(where: { if case .partial = $0 { true } else { false } }),
           let cell = tableView.cellForRow(at: IndexPath(row: row, section: 0)) as? AIChatBubbleCell {
            UIView.performWithoutAnimation {
                cell.configure(text: value, isUser: false, isStreaming: true)
                tableView.beginUpdates()
                tableView.endUpdates()
            }
        }
        if follow { scrollToBottom(animated: false) }
    }

    private func finishAsk(answer: String?, question: String, before: [AIChatMessage]) {
        if NoteAIChatService.isEditRedirect(answer) {
            // 質問のつもりで頼まれたノートの編集。AIの返事は残さず、編集として続ける。
            mode = .edit
            modeControl.selectedSegmentIndex = Mode.edit.rawValue
            updatePlaceholder()
            partial = ""
            runEdit(question, before: before, note: "ノートの編集として受け付けました")
            return
        }
        sending = false
        partial = ""
        guard let answer, !answer.isEmpty else {
            errorText = "回答を取得できませんでした"
            reload()
            return
        }
        append(AIChatMessage(role: "model", text: answer))
        reload()
    }

    private func fail(_ error: Error) {
        sending = false
        partial = ""
        errorText = "送信に失敗しました: \(error.localizedDescription)"
        reload()
    }

    /// 編集の本体（ユーザーの発言はもう出してある）。note は答えの先頭に添える一言。
    private func runEdit(_ question: String, before: [AIChatMessage], note: String?) {
        guard let host else { return }
        sending = true
        partial = ""
        errorText = nil
        reload()
        let document = host.aiDocument
        let current = min(max(focusPageIndex ?? host.aiCurrentPageIndex, 0), max(document.pages.count - 1, 0))
        let index = host.aiTextIndex
        let editor = NoteAIEditor(client: client)
        Task { [weak self] in
            let layouts = await Self.layouts(document: document, current: current, index: index)
            let context = NoteAIContext.build(document: document, layouts: layouts, current: current)
            do {
                let proposal = try await editor.ask(context: context, history: before, question: question)
                self?.finishEdit(proposal, context: context, note: note)
            } catch {
                self?.fail(error)
            }
        }
    }

    /// 今のページの近くの文字の配置を読んでから、読めた分を返す（待ちすぎたら読めた分だけ）。
    static func layouts(document: StudyDocument, current: Int, index: PageTextIndex?) async -> [String: PageTextLayout] {
        guard let index else { return [:] }
        let near = document.pages.enumerated()
            .filter { abs($0.offset - current) <= NoteAIContext.nearPages }
            .map(\.element)
        if !index.pending(near).isEmpty {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumer = AIOnceResumer(continuation)
                index.index(near, progress: { _, _ in }, completion: { resumer.resume() })
                Task {
                    try? await Task.sleep(for: .seconds(20))
                    resumer.resume()
                }
            }
        }
        return index.cachedLayouts(for: document.pages)
    }

    private func finishEdit(_ proposal: NoteEditProposal, context: NoteAIContext, note: String?) {
        sending = false
        var parts: [String] = []
        if let note { parts.append(note) }
        if !proposal.reply.isEmpty { parts.append(proposal.reply) }
        if !proposal.ops.isEmpty { parts.append("(変更案 \(proposal.ops.count)件)") }
        let summary = parts.joined(separator: "\n")
        append(AIChatMessage(role: "model", text: summary.isEmpty ? "変更はありません" : summary))
        if !proposal.ops.isEmpty {
            proposals[messages.count - 1] = AIProposalState(proposal: proposal, context: context)
        }
        reload()
    }

    // MARK: 変更案

    private func toggle(_ state: AIProposalState, _ index: Int) {
        guard !state.applied else { return }
        if state.selected.contains(index) { state.selected.remove(index) } else { state.selected.insert(index) }
        reloadProposalRows()
    }

    private func reloadProposalRows() {
        let paths = rows.enumerated().compactMap { offset, row -> IndexPath? in
            if case .proposal = row { return IndexPath(row: offset, section: 0) }
            return nil
        }
        tableView.reloadRows(at: paths, with: .none)
    }

    private func preview(_ state: AIProposalState) {
        let preview = AIEditPreviewViewController(state: state) { [weak self] picked in
            self?.apply(state, picked: picked)
        }
        let navigation = UINavigationController(rootViewController: preview)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(navigation, animated: true)
    }

    private func apply(_ state: AIProposalState, picked: Set<Int>) {
        guard let host, !state.applied, !picked.isEmpty else { return }
        state.selected = picked
        let ops = picked.sorted().map { state.proposal.ops[$0] }
        let context = state.context
        let directory = host.aiImageDirectory
        let pageMapURL = host.aiImageRenderer.pageMapURL
        var outcome = NoteEditApplyOutcome()
        let before = host.aiDocument
        host.aiApplyDocumentChange(actionName: NoteAI.editActionName) { document in
            outcome = NoteEditApplier.apply(ops, context: context, to: &document) { template, width, height in
                directory.flatMap { PageTemplateRenderer.write(template, width: width, height: height, into: $0) }
            }
            if !outcome.duplicatedPages.isEmpty {
                PDFPageMapFile.addAliases(outcome.duplicatedPages, at: pageMapURL)
            }
        }
        let after = host.aiDocument
        state.noteUndoable = after.pages != before.pages || after.extra != before.extra
        if let title = outcome.renamedTitle { host.aiRename(to: title) }
        state.applied = true
        var lines = ["\(outcome.count)件を入れました" + (state.noteUndoable ? "（ノートの変更は「元に戻す」でまとめて戻せます）" : "")]
        if !outcome.skipped.isEmpty {
            lines.append("入れられなかった変更: " + outcome.skipped.joined(separator: "、"))
        }
        state.report = lines.joined(separator: "\n")
        reloadProposalRows()
        UIAccessibility.post(notification: .announcement, argument: lines[0])

        guard !outcome.cards.isEmpty || !outcome.problemSets.isEmpty else { return }
        let cards = outcome.cards, problemSets = outcome.problemSets
        state.applying = true
        Task { [weak self] in
            var extra: [String] = []
            if !cards.isEmpty {
                do {
                    let added = try await host.aiAddCards(cards, document: after)
                    extra.append(added > 0 ? "カードを\(added)枚入れました" : "カードはすべて、すでに入っているものでした")
                } catch {
                    extra.append("カードを入れられませんでした: \(error.localizedDescription)")
                }
            }
            if !problemSets.isEmpty {
                do {
                    let added = try await host.aiAddProblems(problemSets, document: after)
                    extra.append("問題を\(added)問入れました")
                } catch {
                    extra.append("問題を入れられませんでした（自宅サーバーにつながっているか確認してください）")
                }
            }
            state.applying = false
            state.report += "\n" + extra.joined(separator: "\n")
            self?.reloadProposalRows()
        }
    }

    private func undo(_ state: AIProposalState) {
        guard let host, state.noteUndoable, !state.noteUndone else { return }
        if host.aiUndoLastEdit(actionName: NoteAI.editActionName) {
            state.noteUndone = true
            reloadProposalRows()
        } else {
            let alert = UIAlertController(
                title: "まとめては戻せません",
                message: "そのあとにノートを編集したので、まとめては戻せません（ノートの「元に戻す」を使ってください）",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    // MARK: 会話を消す・もう一度送る

    private func confirmClear() {
        let alert = UIAlertController(title: "新しい会話を始める", message: "これまでの会話履歴は削除されます。よろしいですか？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "始める", style: .destructive) { [weak self] _ in
            guard let self else { return }
            messages = []
            proposals = [:]
            errorText = nil
            chatPages = nil
            host?.aiSaveChatHistory([])
            reload(scroll: false)
        })
        present(alert, animated: true)
    }

    private func resend(_ text: String) {
        guard !sending else { return }
        var plain = text
        if plain.hasPrefix("【編集】") {
            plain.removeFirst("【編集】".count)
            mode = .edit
            modeControl.selectedSegmentIndex = Mode.edit.rawValue
            updatePlaceholder()
        }
        inputBar.text = plain
        send()
    }

    // MARK: UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.row] {
        case .message(let i):
            let cell = tableView.dequeueReusableCell(withIdentifier: AIChatBubbleCell.reuseID, for: indexPath) as! AIChatBubbleCell
            cell.configure(text: messages[i].text, isUser: messages[i].isUser, isStreaming: false)
            return cell
        case .partial:
            let cell = tableView.dequeueReusableCell(withIdentifier: AIChatBubbleCell.reuseID, for: indexPath) as! AIChatBubbleCell
            cell.configure(text: partial, isUser: false, isStreaming: true)
            return cell
        case .proposal(let i):
            let cell = tableView.dequeueReusableCell(withIdentifier: AIProposalCell.reuseID, for: indexPath) as! AIProposalCell
            if let state = proposals[i] {
                cell.configure(
                    state: state,
                    onToggle: { [weak self] index in self?.toggle(state, index) },
                    onPreview: { [weak self] in self?.preview(state) },
                    onUndo: { [weak self] in self?.undo(state) }
                )
            }
            return cell
        case .thinking:
            let cell = tableView.dequeueReusableCell(withIdentifier: "status", for: indexPath)
            var config = UIListContentConfiguration.cell()
            config.text = mode == .edit ? "変更案を考えています…" : (waitingText ?? "考えています…")
            config.textProperties.color = .secondaryLabel
            config.textProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = config
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            cell.accessoryView = spinner
            cell.backgroundColor = .clear
            return cell
        case .error:
            let cell = tableView.dequeueReusableCell(withIdentifier: "status", for: indexPath)
            var config = UIListContentConfiguration.cell()
            config.text = errorText
            config.image = UIImage(systemName: "exclamationmark.circle")
            config.imageProperties.tintColor = .systemRed
            config.textProperties.color = .systemRed
            config.textProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = config
            cell.accessoryView = nil
            // 家のサーバーにつながらない・合言葉が違うときは、その場から「つなぐ先」を開ける。
            if let errorText, HomeServerProblem.isConnectionMessage(errorText) {
                var button = LiquidGlass.bordered()
                button.title = ConnectionsEntry.buttonTitle
                button.cornerStyle = .capsule
                button.buttonSize = .small
                let open = LiquidGlass.button(configuration: button, primaryAction: UIAction { [weak self] _ in
                    self?.present(ConnectionsEntry.makeSheet(), animated: true)
                })
                open.sizeToFit()
                cell.accessoryView = open
            }
            cell.backgroundColor = .clear
            return cell
        }
    }

    // MARK: 長押しメニュー

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard case .message(let i) = rows[indexPath.row] else { return nil }
        let message = messages[i]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIMenuElement] = [
                UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = message.text
                },
            ]
            if message.isUser {
                actions.append(UIAction(title: "もう一度送る", image: UIImage(systemName: "arrow.clockwise")) { _ in
                    self?.resend(message.text)
                })
            }
            return UIMenu(children: actions)
        }
    }
}

// MARK: - 吹き出し

final class AIChatBubbleCell: UITableViewCell {
    static let reuseID = "ai-bubble"

    private let bubble = UIView()
    private let label = UILabel()
    private var leading: NSLayoutConstraint!
    private var trailing: NSLayoutConstraint!
    private var leadingMin: NSLayoutConstraint!
    private var trailingMin: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.layer.cornerRadius = 18
        bubble.layer.cornerCurve = .continuous
        contentView.addSubview(bubble)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        bubble.addSubview(label)

        leading = bubble.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor)
        trailing = bubble.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor)
        leadingMin = bubble.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.layoutMarginsGuide.leadingAnchor, constant: 48)
        trailingMin = bubble.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor, constant: -48)
        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -3),
            bubble.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, isUser: Bool, isStreaming: Bool) {
        // 自分は右の青、AI は左の灰色（メッセージアプリと同じ並び）。
        NSLayoutConstraint.deactivate([leading, trailing, leadingMin, trailingMin])
        NSLayoutConstraint.activate(isUser ? [trailing, leadingMin] : [leading, trailingMin])
        bubble.backgroundColor = isUser ? .systemBlue : .secondarySystemFill
        let color: UIColor = isUser ? .white : .label
        if isUser {
            label.attributedText = NSAttributedString(string: text, attributes: [
                .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: color,
            ])
        } else {
            label.attributedText = AIMarkdown.attributed(text + (isStreaming ? " ▍" : ""), color: color)
        }
        accessibilityLabel = (isUser ? "自分: " : "AI: ") + text
        isAccessibilityElement = true
    }
}

// MARK: - 変更案のカード

final class AIProposalCell: UITableViewCell {
    static let reuseID = "ai-proposal"

    private let card = UIView()
    private let stack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1 / UIScreen.main.scale
        card.layer.borderColor = UIColor.separator.cgColor
        contentView.addSubview(card)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 6
        stack.alignment = .fill
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            card.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            card.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor, constant: -48),
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        state: AIProposalState,
        onToggle: @escaping @MainActor (Int) -> Void,
        onPreview: @escaping @MainActor () -> Void,
        onUndo: @escaping @MainActor () -> Void
    ) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let header = UILabel()
        header.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        header.adjustsFontForContentSizeCategory = true
        header.text = state.applied ? "変更案" : "変更案（入れたいものにチェック）"
        stack.addArrangedSubview(header)

        for (index, op) in state.proposal.ops.enumerated() {
            var config = LiquidGlass.plain()
            let on = state.selected.contains(index)
            config.image = UIImage(systemName: on ? "checkmark.circle.fill" : "circle")
            config.imagePadding = 8
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
            config.title = op.describe(state.context)
            let details = op.details()
            if !details.isEmpty {
                config.subtitle = details.prefix(4).map { "・\($0)" }.joined(separator: "\n") + (details.count > 4 ? "\n…ほか\(details.count - 4)件" : "")
            }
            config.titleLineBreakMode = .byWordWrapping
            config.baseForegroundColor = state.applied && !on ? .tertiaryLabel : .label
            let button = LiquidGlass.button(configuration: config, primaryAction: UIAction { _ in onToggle(index) })
            button.contentHorizontalAlignment = .leading
            button.tintColor = .systemBlue
            button.isEnabled = !state.applied
            button.accessibilityTraits.insert(on ? .selected : [])
            stack.addArrangedSubview(button)
        }

        if state.applied {
            let report = UILabel()
            report.numberOfLines = 0
            report.font = .preferredFont(forTextStyle: .footnote)
            report.textColor = .secondaryLabel
            report.text = state.noteUndone ? "適用しました（ノートを戻しました）" : (state.report.isEmpty ? "適用しました" : state.report)
            stack.addArrangedSubview(report)
            if state.noteUndoable && !state.noteUndone {
                var undo = LiquidGlass.tinted()
                undo.title = "元に戻す"
                undo.image = UIImage(systemName: "arrow.uturn.backward")
                undo.imagePadding = 6
                undo.cornerStyle = .capsule
                let button = LiquidGlass.button(configuration: undo, primaryAction: UIAction { _ in onUndo() })
                button.contentHorizontalAlignment = .leading
                stack.addArrangedSubview(wrapLeading(button))
            }
        } else {
            var apply = LiquidGlass.filled()
            let count = state.selected.count
            apply.title = count == state.proposal.ops.count ? "下見して適用" : "\(count)件を下見して適用"
            apply.image = UIImage(systemName: "eye")
            apply.imagePadding = 6
            apply.cornerStyle = .capsule
            let button = LiquidGlass.button(configuration: apply, primaryAction: UIAction { _ in onPreview() })
            button.isEnabled = count > 0
            stack.addArrangedSubview(wrapLeading(button))
        }
    }

    private func wrapLeading(_ view: UIView) -> UIView {
        let row = UIStackView(arrangedSubviews: [view, UIView()])
        row.axis = .horizontal
        return row
    }
}

// MARK: - 入力欄

final class AIChatInputBar: UIView, UITextViewDelegate {
    var onSend: (@MainActor () -> Void)?

    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private let sendButton = UIButton(type: .system)
    private var heightConstraint: NSLayoutConstraint!
    private static let maxHeight: CGFloat = 120

    var text: String {
        get { textView.text }
        set {
            textView.text = newValue
            textChanged()
        }
    }

    var placeholder: String {
        get { placeholderLabel.text ?? "" }
        set { placeholderLabel.text = newValue }
    }

    var isSending = false {
        didSet { textChanged() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        let hairline = UIView()
        hairline.translatesAutoresizingMaskIntoConstraints = false
        hairline.backgroundColor = .separator
        addSubview(hairline)

        let field = UIView()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.layer.cornerRadius = 18
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.separator.cgColor
        addSubview(field)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.delegate = self
        textView.accessibilityIdentifier = "ai-chat-input"
        field.addSubview(textView)

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = .preferredFont(forTextStyle: .body)
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.isUserInteractionEnabled = false
        field.addSubview(placeholderLabel)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28)), for: .normal)
        LiquidGlass.adopt(sendButton, prominent: true, image: UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)))
        sendButton.accessibilityLabel = "送信"
        sendButton.accessibilityIdentifier = "ai-chat-send"
        sendButton.addAction(UIAction { [weak self] _ in self?.onSend?() }, for: .touchUpInside)
        field.addSubview(sendButton)

        heightConstraint = textView.heightAnchor.constraint(equalToConstant: 36)
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            field.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            field.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            field.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            textView.topAnchor.constraint(equalTo: field.topAnchor),
            textView.bottomAnchor.constraint(equalTo: field.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 4),
            textView.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor),
            heightConstraint,
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 11),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor),
            placeholderLabel.centerYAnchor.constraint(equalTo: textView.topAnchor, constant: 18),
            sendButton.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -3),
            sendButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -3),
            sendButton.widthAnchor.constraint(equalToConstant: 32),
            sendButton.heightAnchor.constraint(equalToConstant: 32),
        ])
        textChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focus() {
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: (textView.text as NSString).length, length: 0)
    }

    func textViewDidChange(_ textView: UITextView) {
        textChanged()
    }

    /// ハードウェアキーボードの ⌘return で送る（return は改行・変換の確定のまま）。
    override var keyCommands: [UIKeyCommand]? {
        let command = UIKeyCommand(title: "送信", action: #selector(sendFromKeyboard), input: "\r", modifierFlags: .command)
        command.wantsPriorityOverSystemBehavior = true
        return [command]
    }

    @objc private func sendFromKeyboard() {
        onSend?()
    }

    private func textChanged() {
        let empty = textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        placeholderLabel.isHidden = !textView.text.isEmpty
        sendButton.isEnabled = !empty && !isSending
        let width = max(textView.bounds.width, 100)
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        heightConstraint.constant = min(max(36, fitting), Self.maxHeight)
        textView.isScrollEnabled = fitting > Self.maxHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = textView.bounds.width
        guard width > 0 else { return }
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(36, fitting), Self.maxHeight)
        if abs(heightConstraint.constant - height) > 0.5 {
            heightConstraint.constant = height
            textView.isScrollEnabled = fitting > Self.maxHeight
        }
    }
}
