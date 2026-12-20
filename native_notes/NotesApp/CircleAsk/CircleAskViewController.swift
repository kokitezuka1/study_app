import UIKit

// 「囲んで質問」の答えの画面（iPad は囲んだ所を指す吹き出し、iPhone は下からのシート）。
//
// 上に切り抜いた絵と、すぐ押せる質問（わかりやすく説明・解き方・要点・英語↔日本語・確認問題）。
// 自分で書いた質問も送れる。答えは書かれていく途中から見せ、続けて質問すると同じ会話の続きになる。
// 答えは「ノートに貼る」（囲んだ所の横にテキストボックス）・「カードにする」・「コピー」。

@MainActor
final class CircleAskViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    /// 1回の質問と答え。
    private struct Turn {
        /// 吹き出しに出す文字（すぐ押せる質問はその名前）。
        var display: String
        /// AI に送る質問。
        var question: String
        var quick: CircleAskQuick?
        var answer: String?
    }

    private enum Row {
        case user(Int)
        case answer(Int)
        case actions(Int)
        case partial
        case thinking
        case error
        case settings
    }

    /// 閉じた時（吹き出しの外のタップ・閉じるボタン・シートを下げた）。囲みの面を外すのに使う。
    var onFinish: (() -> Void)?

    private weak var host: CircleAskHost?
    private let region: CircleAskRegion
    private let sessionKey: String
    private let makeClient: @Sendable () -> AIClient

    private var material: CircleAskMaterial?
    private var images: [Data] = []
    private var thumbnail: UIImage?
    private var isPreparing = true
    private var preparation: Task<Void, Never>?
    private var askTask: Task<Void, Never>?

    private var turns: [Turn] = []
    private var sending = false
    private var partial = ""
    private var errorText: String?
    private var lastFailed: (question: String, display: String, quick: CircleAskQuick?)?
    private var needsSettings = false
    private var pasted: Set<Int> = []
    private var stuck: Set<Int> = []
    private var carded: Set<Int> = []
    private var copied: Set<Int> = []
    private var finished = false
    private var rows: [Row] = []

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let inputBar = AIChatInputBar()
    private let header = UIView()
    private let thumbnailView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let captionLabel = UILabel()
    private let chipStack = UIStackView()
    private var chipButtons: [UIButton] = []
    private var thumbnailHeight: NSLayoutConstraint!

    /// - Parameter makeClient: 送るたびに作る（設定を変えたら次の質問から効く）。テストでは差し替える。
    init(host: CircleAskHost, region: CircleAskRegion,
         makeClient: @escaping @Sendable () -> AIClient = { AIClient() }) {
        self.host = host
        self.region = region
        self.makeClient = makeClient
        sessionKey = CircleAskPrompt.sessionKey(noteID: host.circleAskNoteID, pageID: region.pageID, rect: region.rect, nonce: UUID().uuidString)
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 420, height: 600)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "囲んで質問"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        // つなぐ先を開くので、どの入口でも同じ記号（設定の「つなぐ先」と同じ）。
        let settings = UIBarButtonItem(
            image: UIImage(systemName: ConnectionsEntry.symbolName),
            primaryAction: UIAction(title: ConnectionsEntry.buttonTitle) { [weak self] _ in self?.openSettings() }
        )
        settings.accessibilityLabel = ConnectionsEntry.buttonTitle
        navigationItem.rightBarButtonItem = settings

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.keyboardDismissMode = .interactive
        tableView.register(AIChatBubbleCell.self, forCellReuseIdentifier: AIChatBubbleCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "plain")
        view.addSubview(tableView)

        inputBar.translatesAutoresizingMaskIntoConstraints = false
        inputBar.placeholder = "この部分について質問"
        inputBar.onSend = { [weak self] in self?.sendTyped() }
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

        configureHeader()
        needsSettings = !AISettingsStore.load().hasAI
        reload(scroll: false)
        prepare()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeHeader()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            finish()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // esc（閉じる）を受けられるように。入力欄を打ち始めると入力欄が受け、esc はここまで届く。
        if !isFirstResponder { becomeFirstResponder() }
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(title: "閉じる", action: #selector(escapePressed), input: UIKeyCommand.inputEscape, modifierFlags: [])
        return [escape]
    }

    @objc private func escapePressed() {
        dismiss(animated: true)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        preparation?.cancel()
        askTask?.cancel()
        onFinish?()
    }

    // MARK: 上（切り抜いた絵・すぐ押せる質問）

    private func configureHeader() {
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.contentMode = .scaleAspectFit
        thumbnailView.backgroundColor = .secondarySystemBackground
        thumbnailView.layer.cornerRadius = 12
        thumbnailView.layer.cornerCurve = .continuous
        thumbnailView.layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        thumbnailView.layer.borderColor = UIColor.separator.cgColor
        thumbnailView.clipsToBounds = true
        thumbnailView.isAccessibilityElement = true
        thumbnailView.accessibilityLabel = "囲んだところ"
        thumbnailView.accessibilityTraits = .image

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        spinner.startAnimating()
        thumbnailView.addSubview(spinner)

        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionLabel.font = .preferredFont(forTextStyle: .footnote)
        captionLabel.adjustsFontForContentSizeCategory = true
        captionLabel.textColor = .secondaryLabel
        captionLabel.numberOfLines = 2
        captionLabel.text = "囲んだところを読み取っています…"

        chipStack.axis = .horizontal
        chipStack.spacing = 8
        chipStack.translatesAutoresizingMaskIntoConstraints = false
        for quick in CircleAskQuick.allCases {
            var config = UIButton.Configuration.gray()
            config.cornerStyle = .capsule
            config.title = quick.title
            config.image = UIImage(systemName: quick.symbol)
            config.imagePadding = 5
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
            config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.askQuick(quick)
            })
            button.accessibilityIdentifier = "circle-ask-\(quick.rawValue)"
            chipButtons.append(button)
            chipStack.addArrangedSubview(button)
        }
        let chipScroll = UIScrollView()
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.showsHorizontalScrollIndicator = false
        chipScroll.alwaysBounceHorizontal = true
        chipScroll.addSubview(chipStack)

        header.addSubview(thumbnailView)
        header.addSubview(captionLabel)
        header.addSubview(chipScroll)

        let aspect = region.rect.height / max(1, region.rect.width)
        thumbnailHeight = thumbnailView.heightAnchor.constraint(equalToConstant: min(150, max(70, 360 * aspect)))
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            thumbnailView.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
            thumbnailHeight,
            spinner.centerXAnchor.constraint(equalTo: thumbnailView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: thumbnailView.centerYAnchor),
            captionLabel.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 6),
            captionLabel.leadingAnchor.constraint(equalTo: header.layoutMarginsGuide.leadingAnchor),
            captionLabel.trailingAnchor.constraint(equalTo: header.layoutMarginsGuide.trailingAnchor),
            chipScroll.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 10),
            chipScroll.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            chipScroll.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            chipScroll.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
            chipScroll.heightAnchor.constraint(equalTo: chipStack.heightAnchor),
            chipStack.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chipStack.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chipStack.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor, constant: 16),
            chipStack.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor, constant: -16),
        ])
        tableView.tableHeaderView = header
    }

    /// 上の部分の高さを中身に合わせる（tableHeaderView は自動では伸びない）。
    private func sizeHeader() {
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let size = header.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        if abs(header.frame.height - size.height) > 0.5 || abs(header.frame.width - width) > 0.5 {
            header.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
            tableView.tableHeaderView = header
        }
    }

    private func updateHeader() {
        spinner.stopAnimating()
        thumbnailView.image = thumbnail
        if thumbnail == nil {
            thumbnailView.image = UIImage(systemName: "photo")
            thumbnailView.tintColor = .tertiaryLabel
            thumbnailView.contentMode = .center
        }
        var caption = "\(material?.context.pageNumber ?? 1)ページ"
        let text = material?.cropText.replacingOccurrences(of: "\n", with: " ") ?? ""
        if !text.isEmpty {
            caption += "・「\(CircleAskPrompt.trimmed(text, limit: 60))」"
        } else if thumbnail == nil {
            caption += "・絵を作れませんでした"
        }
        captionLabel.text = caption
        thumbnailView.accessibilityValue = text.isEmpty ? nil : text
        view.setNeedsLayout()
    }

    // MARK: 用意（絵・文字）

    private func prepare() {
        guard let host else { return }
        let region = self.region
        let context = host.circleAskPageContext(pageID: region.pageID)
        let itemsText = host.circleAskTextInRect(pageID: region.pageID, rect: region.rect)
        preparation = Task { [weak self] in
            guard let host = self?.host else { return }
            let box = await host.circleAskPageImage(pageID: region.pageID, rect: region.rect,
                                                   maxPixel: CircleAskImageProcessing.renderPixels)
            var prepared: CircleAskPreparedImage?
            var ocr = ""
            if let box {
                async let image = CircleAskImageProcessing.prepare(box, region: region)
                async let text = CircleAskTextReader.shared.recognize(box)
                prepared = await image
                ocr = await text
            }
            guard let self, !Task.isCancelled else { return }
            self.material = CircleAskMaterial(
                context: context,
                ocrText: ocr,
                itemsText: itemsText,
                hasImage: prepared != nil,
                fadedOutside: prepared?.fadedOutside ?? false
            )
            self.images = prepared.map { [$0.jpeg] } ?? []
            self.thumbnail = prepared.map { UIImage(cgImage: $0.image) }
            self.isPreparing = false
            self.updateHeader()
        }
    }

    // MARK: 送る

    private func askQuick(_ quick: CircleAskQuick) {
        // 訳す向きは囲みの中の文字で決めるので、読み終えてから質問の文を作る。
        ask(display: quick.title, quick: quick, question: nil)
    }

    private func sendTyped() {
        let text = inputBar.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        inputBar.text = ""
        ask(display: text, quick: nil, question: text)
    }

    /// question が nil なら、quick の質問の文を（読み終えた文字で）作る。
    private func ask(display: String, quick: CircleAskQuick?, question: String?) {
        guard !sending, host != nil else { return }
        let settings = AISettingsStore.load()
        guard settings.hasAI else {
            needsSettings = true
            reload()
            return
        }
        needsSettings = false
        errorText = nil
        lastFailed = nil
        let history = completedHistory()
        let firstTurn = history.isEmpty
        turns.append(Turn(display: display, question: question ?? "", quick: quick, answer: nil))
        let turnIndex = turns.count - 1
        sending = true
        partial = ""
        reload()

        let session = sessionKey
        // 速さを優先するときは軽いモデルで答える（囲んだ所の絵1枚と短い質問なので十分速く正確）。
        let model: AIGenerateRequest.Model? = AIAnswerPreferences.load().speed == .fast ? .haiku : nil
        let client = makeClient()
        let service = CircleAskService(client: client)
        let (stream, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        let consumer = Task { [weak self] in
            for await value in stream {
                self?.showPartial(value)
            }
        }
        askTask = Task { [weak self] in
            await self?.preparation?.value
            guard let self, !Task.isCancelled else {
                continuation.finish()
                return
            }
            let fallback = CircleAskMaterial(context: .empty, ocrText: "", itemsText: "", hasImage: false, fadedOutside: false)
            let material = self.material ?? fallback
            let images = self.images
            let text = question ?? quick?.instruction(cropText: material.cropText) ?? display
            if self.turns.indices.contains(turnIndex) { self.turns[turnIndex].question = text }
            do {
                let answer = try await service.ask(
                    material: material, history: history, question: text, images: images,
                    session: session, firstTurn: firstTurn, model: model
                ) { value in
                    _ = continuation.yield(value)
                }
                continuation.finish()
                await consumer.value
                self.finishAsk(answer: answer, turnIndex: turnIndex)
            } catch {
                continuation.finish()
                await consumer.value
                self.failAsk(error, turnIndex: turnIndex, display: display, quick: quick, question: question)
            }
        }
    }

    /// 答えまで終わった質問の履歴（サーバーに渡す形）。
    private func completedHistory() -> [AIHistoryTurn] {
        var result: [AIHistoryTurn] = []
        for turn in turns {
            guard let answer = turn.answer else { continue }
            result.append(AIHistoryTurn(role: "user", text: turn.question))
            result.append(AIHistoryTurn(role: "model", text: answer))
        }
        return result
    }

    private func showPartial(_ value: String) {
        guard sending else { return }
        let wasEmpty = partial.isEmpty
        partial = value
        if wasEmpty {
            reload()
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
        scrollToBottom(animated: false)
    }

    private func finishAsk(answer: String, turnIndex: Int) {
        sending = false
        partial = ""
        if answer.isEmpty {
            if turns.indices.contains(turnIndex) { turns.remove(at: turnIndex) }
            errorText = "回答を取得できませんでした"
        } else if turns.indices.contains(turnIndex) {
            turns[turnIndex].answer = answer
            inputBar.placeholder = "続けて質問"
            UIAccessibility.post(notification: .announcement, argument: "回答が届きました")
        }
        reload()
    }

    private func failAsk(_ error: Error, turnIndex: Int, display: String, quick: CircleAskQuick?, question: String?) {
        sending = false
        partial = ""
        if turns.indices.contains(turnIndex) { turns.remove(at: turnIndex) }
        if error is CancellationError {
            reload()
            return
        }
        if let aiError = error as? AIError, aiError == .notConfigured {
            needsSettings = true
        } else {
            errorText = error.localizedDescription
            lastFailed = (question: question ?? "", display: display, quick: quick)
        }
        reload()
    }

    private func retry() {
        guard let failed = lastFailed else { return }
        ask(display: failed.display, quick: failed.quick, question: failed.question.isEmpty ? nil : failed.question)
    }

    private func openSettings() {
        present(NoteAI.makeSettings(), animated: true)
    }

    // MARK: 答えの使い道

    private func paste(_ index: Int) {
        guard let host, turns.indices.contains(index), let answer = turns[index].answer else { return }
        let text = CircleAskPrompt.plainText(answer)
        if host.circleAskInsertTextBox(pageID: region.pageID, nextTo: region.rect, text: text) {
            pasted.insert(index)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: "ノートに貼りました")
        } else {
            showAlert(title: "ノートに貼れませんでした", message: "ページが見つかりませんでした。")
        }
        reloadActionRows()
    }

    /// 答えを、しまえる付箋にして囲んだ所の横に置く（見出しは質問。しまった形で置くので、ページは散らからない）。
    private func stick(_ index: Int) {
        guard let host, turns.indices.contains(index), let answer = turns[index].answer, !stuck.contains(index) else { return }
        let text = CircleAskPrompt.plainText(answer)
        let question = turns[index].display.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = question.isEmpty ? "AIの答え" : String(question.prefix(24))
        if host.circleAskInsertFoldingSticky(pageID: region.pageID, nextTo: region.rect, title: title, text: text) {
            stuck.insert(index)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: "付箋にしまいました")
        } else {
            showAlert(title: "付箋にできませんでした", message: "ページが見つかりませんでした。")
        }
        reloadActionRows()
    }

    private func makeCard(_ index: Int) {
        guard turns.indices.contains(index), let answer = turns[index].answer, !carded.contains(index) else { return }
        let turn = turns[index]
        let front = CircleAskPrompt.cardFront(question: turn.question, quick: turn.quick, cropText: material?.cropText ?? "")
        let back = CircleAskPrompt.trimmed(CircleAskPrompt.plainText(answer), limit: 2000)
        let pageID = region.pageID
        Task { [weak self] in
            guard let host = self?.host else { return }
            do {
                try await host.circleAskAddCard(front: front, back: back, pageID: pageID)
                guard let self else { return }
                self.carded.insert(index)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                UIAccessibility.post(notification: .announcement, argument: "カードにしました")
                self.reloadActionRows()
            } catch {
                self?.showAlert(title: "カードにできませんでした", message: error.localizedDescription)
            }
        }
    }

    private func copy(_ index: Int) {
        guard turns.indices.contains(index), let answer = turns[index].answer else { return }
        UIPasteboard.general.string = answer
        copied.insert(index)
        UIAccessibility.post(notification: .announcement, argument: "コピーしました")
        reloadActionRows()
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: 表

    private func rebuildRows() {
        var result: [Row] = []
        if needsSettings { result.append(.settings) }
        let lastAnswered = turns.lastIndex { $0.answer != nil }
        for (i, turn) in turns.enumerated() {
            result.append(.user(i))
            if turn.answer != nil {
                result.append(.answer(i))
                if i == lastAnswered, !sending { result.append(.actions(i)) }
            }
        }
        if sending { result.append(partial.isEmpty ? .thinking : .partial) }
        if errorText != nil { result.append(.error) }
        rows = result
    }

    private func reload(scroll: Bool = true) {
        rebuildRows()
        tableView.reloadData()
        inputBar.isSending = sending
        for button in chipButtons { button.isEnabled = !sending }
        if scroll { scrollToBottom(animated: true) }
    }

    private func reloadActionRows() {
        let paths = rows.indices.compactMap { index -> IndexPath? in
            if case .actions = rows[index] { return IndexPath(row: index, section: 0) }
            return nil
        }
        if !paths.isEmpty { tableView.reloadRows(at: paths, with: .none) }
    }

    private func scrollToBottom(animated: Bool) {
        let count = tableView.numberOfRows(inSection: 0)
        guard count > 0 else { return }
        tableView.scrollToRow(at: IndexPath(row: count - 1, section: 0), at: .bottom, animated: animated)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.row] {
        case .user(let i):
            let cell = tableView.dequeueReusableCell(withIdentifier: AIChatBubbleCell.reuseID, for: indexPath) as! AIChatBubbleCell
            cell.configure(text: turns[i].display, isUser: true, isStreaming: false)
            return cell
        case .answer(let i):
            let cell = tableView.dequeueReusableCell(withIdentifier: AIChatBubbleCell.reuseID, for: indexPath) as! AIChatBubbleCell
            cell.configure(text: turns[i].answer ?? "", isUser: false, isStreaming: false)
            return cell
        case .partial:
            let cell = tableView.dequeueReusableCell(withIdentifier: AIChatBubbleCell.reuseID, for: indexPath) as! AIChatBubbleCell
            cell.configure(text: partial, isUser: false, isStreaming: true)
            return cell
        case .thinking:
            let cell = plainCell(indexPath)
            var config = UIListContentConfiguration.cell()
            config.text = isPreparing ? "囲んだところを読み取っています…" : "考えています…"
            config.textProperties.color = .secondaryLabel
            config.textProperties.font = .preferredFont(forTextStyle: .subheadline)
            config.image = UIImage(systemName: "sparkles")
            config.imageProperties.tintColor = .systemPurple
            cell.contentConfiguration = config
            return cell
        case .error:
            return errorCell(indexPath)
        case .settings:
            return settingsCell(indexPath)
        case .actions(let i):
            return actionsCell(indexPath, index: i)
        }
    }

    private func plainCell(_ indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "plain", for: indexPath)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.contentConfiguration = nil
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        return cell
    }

    private func errorCell(_ indexPath: IndexPath) -> UITableViewCell {
        let cell = plainCell(indexPath)
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .systemRed
        label.text = errorText
        var arranged: [UIView] = [label]
        var buttons: [UIButton] = []
        if lastFailed != nil {
            var config = UIButton.Configuration.tinted()
            config.title = "もう一度"
            config.image = UIImage(systemName: "arrow.clockwise")
            config.imagePadding = 6
            config.cornerStyle = .capsule
            config.buttonSize = .small
            buttons.append(UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.retry() }))
        }
        // 家のサーバーにつながらない・合言葉が違うときは、その場から「つなぐ先」を開ける。
        if let errorText, HomeServerProblem.isConnectionMessage(errorText) {
            var config = UIButton.Configuration.bordered()
            config.title = ConnectionsEntry.buttonTitle
            config.cornerStyle = .capsule
            config.buttonSize = .small
            buttons.append(UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.openSettings() }))
        }
        if !buttons.isEmpty { arranged.append(leadingRow(buttons)) }
        install(arranged, in: cell)
        return cell
    }

    private func settingsCell(_ indexPath: IndexPath) -> UITableViewCell {
        let cell = plainCell(indexPath)
        let box = UIView()
        box.backgroundColor = .secondarySystemBackground
        box.layer.cornerRadius = 14
        box.layer.cornerCurve = .continuous
        var content = UIListContentConfiguration.subtitleCell()
        content.image = UIImage(systemName: "exclamationmark.triangle.fill")
        content.imageProperties.tintColor = .systemOrange
        content.text = ConnectionService.ai.notReadyTitle
        content.secondaryText = ConnectionService.ai.notReadyMessage + "入れると、囲んだところについて質問できます。"
        content.secondaryTextProperties.color = .secondaryLabel
        let contentView = UIListContentView(configuration: content)
        var config = UIButton.Configuration.filled()
        config.title = ConnectionsEntry.buttonTitle
        config.image = UIImage(systemName: "gearshape")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.buttonSize = .small
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.openSettings() })
        let buttonRow = leadingRow([button])
        buttonRow.isLayoutMarginsRelativeArrangement = true
        buttonRow.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
        let stack = UIStackView(arrangedSubviews: [contentView, buttonRow])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
        ])
        install([box], in: cell)
        return cell
    }

    private func actionsCell(_ indexPath: IndexPath, index: Int) -> UITableViewCell {
        let cell = plainCell(indexPath)
        func button(_ title: String, done: String, symbol: String, isDone: Bool, action: @escaping @MainActor () -> Void) -> UIButton {
            var config = UIButton.Configuration.bordered()
            config.title = isDone ? done : title
            config.image = UIImage(systemName: isDone ? "checkmark" : symbol)
            config.imagePadding = 5
            config.cornerStyle = .capsule
            config.buttonSize = .small
            return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        }
        let paste = button("ノートに貼る", done: "貼りました", symbol: "text.badge.plus", isDone: pasted.contains(index)) { [weak self] in
            self?.paste(index)
        }
        let sticky = button("付箋にしまう", done: "しまいました", symbol: "note.text", isDone: stuck.contains(index)) { [weak self] in
            self?.stick(index)
        }
        sticky.isEnabled = !stuck.contains(index)
        let card = button("カードにする", done: "カードにしました", symbol: "rectangle.on.rectangle.angled", isDone: carded.contains(index)) { [weak self] in
            self?.makeCard(index)
        }
        card.isEnabled = !carded.contains(index)
        let copy = button("コピー", done: "コピーしました", symbol: "doc.on.doc", isDone: copied.contains(index)) { [weak self] in
            self?.copy(index)
        }
        // 4つは1列に入りきらないので、貼る2つ ／ ほかの2つ に分ける。
        install([leadingRow([sticky, paste]), leadingRow([card, copy])], in: cell)
        return cell
    }

    /// 横に並べて左に寄せる（入りきらなければ縦に並べ直さず、ボタンの文字が縮む）。
    private func leadingRow(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views + [UIView()])
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .center
        return row
    }

    private func install(_ views: [UIView], in cell: UITableViewCell) {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
        ])
    }

    // 答えの吹き出しの長押し: コピー・ノートに貼る・カードにする。
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard rows.indices.contains(indexPath.row), case .answer(let i) = rows[indexPath.row] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            UIMenu(children: [
                UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc")) { _ in self?.copy(i) },
                UIAction(title: "付箋にしまう", image: UIImage(systemName: "note.text")) { _ in self?.stick(i) },
                UIAction(title: "ノートに貼る", image: UIImage(systemName: "text.badge.plus")) { _ in self?.paste(i) },
                UIAction(title: "カードにする", image: UIImage(systemName: "rectangle.on.rectangle.angled")) { _ in self?.makeCard(i) },
            ])
        }
    }
}
