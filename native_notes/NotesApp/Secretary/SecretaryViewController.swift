import UIKit

/// 秘書の画面（今のアプリの SecretaryScreen）。メッセージアプリのような会話と、上に知らせ・カード。
///
/// 上: 状態の知らせ、ログインの承認、秘書からの依頼（確認のカード）、承認待ち、報告、今日の声かけ（画面の4割まで、多ければその中でスクロール）。
/// 下: 「会話」と「秘書がやったこと」の切り替え。会話は下に入力欄（iPad のキーボードは Enter で送る・Shift+Enter で改行）。
/// 開いている間は10秒ごとに秘書の返事を読み直す。データを変えることは、どれも確かめてから行う。
@MainActor
final class SecretaryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextViewDelegate {
    private enum Row {
        case earlier
        case empty
        case day(Date)
        case message(SecretaryMessage, claudeCode: Bool)
        case delivery(SecretaryDelivery)
    }

    private enum DidItem {
        case server(SecretaryUndoItem)
        case local(SecretaryActionRecord)
    }

    private let environment: SecretaryEnvironment
    private var service: SecretaryService { environment.service }

    private let topScroll = UIScrollView()
    private let topStack = UIStackView()
    private var topMax: NSLayoutConstraint!
    private let segment = UISegmentedControl(items: ["会話", "秘書がやったこと"])
    private let table = UITableView(frame: .zero, style: .plain)
    private let didTable = UITableView(frame: .zero, style: .insetGrouped)
    private let inputBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let textView = SecretaryInputTextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system)
    /// 声で入力（端末の中で文字にして、入力欄に入れる。送るのは本人）。
    private let micButton = UIButton(type: .system)
    private let dictation = SecretaryDictation()
    /// 声で入力を始めた時に、入力欄にあった文字（認識した文字はこの後ろに続ける）。
    private var dictationBase = ""
    private var textHeight: NSLayoutConstraint!

    private var days = 1
    private var notesOpen = true
    private var rows: [Row] = []
    private var lastID = ""
    private var stickToBottom = true
    private var didSections: [(title: String, items: [DidItem])] = []
    private var reportView: SecretaryReportView?
    private var shownReport: SecretaryReport?
    private var visible = false

    init(environment: SecretaryEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var deviceName: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    // MARK: 組み立て

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "秘書"
        view.backgroundColor = .systemBackground
        GlassScreen.applyBackground(view)  // ホームと同じ背景（12/21「統一感」）
        navigationItem.largeTitleDisplayMode = .never
        configureNavigationItems()
        buildTop()
        buildTables()
        buildInputBar()
        layout()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(dataChanged), name: SecretaryService.didChange, object: nil)
        center.addObserver(self, selector: #selector(dataChanged), name: SecretaryActionCenter.didChange, object: nil)
        center.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        reloadAll()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        service.startWatching(daysBack: days)
        service.markNotesSeen()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        service.stopWatching()
        dictation.cancel()
        updateMic()
    }

    private func configureNavigationItems() {
        if presentingViewController != nil || navigationController?.presentingViewController != nil {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            Task { await self.service.refresh(daysBack: self.days) }
            if let actions = self.environment.actions { Task { await actions.scanPending() } }
        })
        refresh.accessibilityLabel = "読み直す"
        let menu = UIMenu(children: [
            UIAction(title: "通知を受け取る（ntfy）", image: UIImage(systemName: "bell.badge")) { [weak self] _ in self?.openNtfy() },
            UIAction(title: "つなぐ先（家のサーバー）", image: UIImage(systemName: "server.rack")) { [weak self] _ in self?.openConnections() },
            UIAction(title: "秘書の設定", image: UIImage(systemName: "gearshape")) { [weak self] _ in self?.openSettings() },
        ])
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        more.accessibilityLabel = "メニュー"
        navigationItem.rightBarButtonItems = [more, refresh]
    }

    private func buildTop() {
        topScroll.translatesAutoresizingMaskIntoConstraints = false
        topScroll.alwaysBounceVertical = false
        topScroll.showsVerticalScrollIndicator = true
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topStack.axis = .vertical
        topStack.spacing = 8
        topScroll.addSubview(topStack)
        view.addSubview(topScroll)
        segment.translatesAutoresizingMaskIntoConstraints = false
        segment.selectedSegmentIndex = 0
        segment.addAction(UIAction { [weak self] _ in self?.tabChanged() }, for: .valueChanged)
        view.addSubview(segment)
    }

    private func buildTables() {
        for t in [table, didTable] {
            t.translatesAutoresizingMaskIntoConstraints = false
            t.dataSource = self
            t.delegate = self
            view.addSubview(t)
        }
        table.separatorStyle = .none
        table.allowsSelection = true
        table.keyboardDismissMode = .interactive
        table.register(SecretaryBubbleCell.self, forCellReuseIdentifier: SecretaryBubbleCell.reuseID)
        table.register(SecretaryCaptionCell.self, forCellReuseIdentifier: SecretaryCaptionCell.reuseID)
        table.register(UITableViewCell.self, forCellReuseIdentifier: "earlier")
        // 会話の表だけ黒い四角に見えないよう、ホームと同じ背景を透かす（12/23 シミュレーター確認）。
        table.backgroundColor = .clear
        didTable.backgroundColor = .clear
        didTable.register(UITableViewCell.self, forCellReuseIdentifier: "did")
        didTable.isHidden = true
    }

    private func buildInputBar() {
        inputBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(inputBar)
        let hairline = UIView()
        hairline.translatesAutoresizingMaskIntoConstraints = false
        hairline.backgroundColor = .separator
        inputBar.contentView.addSubview(hairline)

        let field = UIView()
        field.translatesAutoresizingMaskIntoConstraints = false
        field.backgroundColor = .systemBackground
        field.layer.cornerRadius = 18
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor.separator.cgColor
        inputBar.contentView.addSubview(field)

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.delegate = self
        textView.accessibilityLabel = "秘書にメッセージ"
        textView.onSubmit = { [weak self] in self?.send() }
        field.addSubview(textView)

        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.text = "秘書にメッセージ"
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        field.addSubview(placeholder)

        sendButton.translatesAutoresizingMaskIntoConstraints = false
        sendButton.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30)), for: .normal)
        LiquidGlass.adopt(sendButton, prominent: true, image: UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)))
        sendButton.accessibilityLabel = "送信"
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .primaryActionTriggered)
        sendButton.isEnabled = false
        inputBar.contentView.addSubview(sendButton)

        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.addAction(UIAction { [weak self] _ in self?.toggleDictation() }, for: .primaryActionTriggered)
        inputBar.contentView.addSubview(micButton)
        dictation.onText = { [weak self] text in
            guard let self else { return }
            self.textView.text = self.dictationBase + text
            self.textViewDidChange(self.textView)
        }
        dictation.onStop = { [weak self] in self?.updateMic() }
        updateMic()

        textHeight = textView.heightAnchor.constraint(equalToConstant: 36)
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: inputBar.contentView.topAnchor),
            hairline.leadingAnchor.constraint(equalTo: inputBar.contentView.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: inputBar.contentView.trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1 / max(1, view.traitCollection.displayScale)),
            field.topAnchor.constraint(equalTo: inputBar.contentView.topAnchor, constant: 8),
            field.bottomAnchor.constraint(equalTo: inputBar.contentView.bottomAnchor, constant: -8),
            micButton.leadingAnchor.constraint(equalTo: inputBar.contentView.layoutMarginsGuide.leadingAnchor),
            micButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -2),
            micButton.widthAnchor.constraint(equalToConstant: 36),
            micButton.heightAnchor.constraint(equalToConstant: 36),
            field.leadingAnchor.constraint(equalTo: micButton.trailingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),
            sendButton.trailingAnchor.constraint(equalTo: inputBar.contentView.layoutMarginsGuide.trailingAnchor),
            sendButton.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -2),
            sendButton.widthAnchor.constraint(equalToConstant: 36),
            sendButton.heightAnchor.constraint(equalToConstant: 36),
            textView.topAnchor.constraint(equalTo: field.topAnchor),
            textView.bottomAnchor.constraint(equalTo: field.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 6),
            textView.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -6),
            textHeight,
            placeholder.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 11),
            placeholder.centerYAnchor.constraint(equalTo: textView.centerYAnchor),
        ])
    }

    private func layout() {
        let margins = view.layoutMarginsGuide
        topMax = topScroll.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.4)
        let fit = topScroll.heightAnchor.constraint(equalTo: topStack.heightAnchor)
        // 字の縮みにくさ（750）より弱くする。同じ強さだと、上限に当たったとき中身のほうが押しつぶされて字が重なる。
        fit.priority = UILayoutPriority(740)
        NSLayoutConstraint.activate([
            topScroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            topScroll.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            topScroll.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            topMax, fit,
            topStack.topAnchor.constraint(equalTo: topScroll.contentLayoutGuide.topAnchor),
            topStack.bottomAnchor.constraint(equalTo: topScroll.contentLayoutGuide.bottomAnchor),
            topStack.leadingAnchor.constraint(equalTo: topScroll.contentLayoutGuide.leadingAnchor),
            topStack.trailingAnchor.constraint(equalTo: topScroll.contentLayoutGuide.trailingAnchor),
            topStack.widthAnchor.constraint(equalTo: topScroll.frameLayoutGuide.widthAnchor),

            segment.topAnchor.constraint(equalTo: topScroll.bottomAnchor, constant: 6),
            segment.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            segment.trailingAnchor.constraint(equalTo: margins.trailingAnchor),

            table.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: inputBar.topAnchor),

            didTable.topAnchor.constraint(equalTo: segment.bottomAnchor, constant: 4),
            didTable.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            didTable.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            didTable.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    // MARK: 読み直し

    @objc private func dataChanged() {
        reloadAll()
        if visible && !service.unreadNotes.isEmpty { service.markNotesSeen() }
    }

    @objc private func keyboardChanged(_ note: Notification) {
        // キーボードが出ている間は、上の知らせを狭くして会話を残す。
        let showing = note.name == UIResponder.keyboardWillShowNotification
        topMax.isActive = false
        topMax = topScroll.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: showing ? 0.22 : 0.4)
        topMax.isActive = true
        // キーボードと同じ速さで縮める（急に跳ばない）。
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        guard view.window != nil, duration > 0 else { return }
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.view.layoutIfNeeded()
        }
    }

    private func reloadAll() {
        rebuildTop()
        reloadConversation()
        reloadDid()
    }

    private func tabChanged() {
        let did = segment.selectedSegmentIndex == 1
        table.isHidden = did
        inputBar.isHidden = did
        didTable.isHidden = !did
        if did { view.endEditing(true) }
    }

    // MARK: 上の知らせ・カード

    private func rebuildTop() {
        topStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if !environment.isConnected {
            topStack.addArrangedSubview(SecretaryBannerView(
                symbol: "server.rack", text: ConnectionService.secretary.notReadyTitle + "。" + ConnectionService.secretary.notReadyMessage
                    + "（右上のメニューの「つなぐ先（家のサーバー）」から開けます）",
                color: .secondaryLabel))
        }
        if service.stalled {
            let text: String
            if let s = service.status, !s.alive {
                text = "秘書が止まっています"
            } else {
                let mins = Int((service.clock().timeIntervalSince(service.status?.at ?? service.clock())) / 60)
                text = "秘書が止まっています（最後の確認 \(mins)分前）"
            }
            topStack.addArrangedSubview(SecretaryBannerView(symbol: "exclamationmark.triangle.fill", text: text, color: .systemRed))
        }
        if service.lastError != nil {
            topStack.addArrangedSubview(SecretaryBannerView(
                symbol: "wifi.slash", text: Self.offlineBannerText(HomeNetworkMonitor.shared.situation),
                color: .secondaryLabel))
        }
        for login in service.pendingLogins() {
            topStack.addArrangedSubview(SecretaryLoginCardView(approval: login) { [weak self] ok in
                guard let self else { return }
                Task { await self.service.decide(login.id, ok: ok) }
            })
        }
        for card in environment.actions?.pending ?? [] {
            topStack.addArrangedSubview(SecretaryActionCardView(
                card: card,
                onRun: { [weak self] in self?.run(card) },
                onDecline: { [weak self] in self?.decline(card) }
            ))
        }
        // 実行中の命令（PDF の取り込みなど、長い命令の途中の知らせ）。
        for job in environment.actions?.running ?? [] {
            topStack.addArrangedSubview(SecretaryBannerView(
                symbol: "hourglass", text: "「\(job.title)」を実行中: \(job.label)", color: .systemIndigo))
        }
        let approvals = service.pendingApprovals().filter { !$0.isConnectorLogin }
        if !approvals.isEmpty {
            topStack.addArrangedSubview(approvalsRow(count: approvals.count))
        }
        if let report = service.report() {
            if report != shownReport || reportView == nil {
                shownReport = report
                reportView = SecretaryReportView(report: report)
            }
            if let reportView { topStack.addArrangedSubview(reportView) }
        }
        let notes = service.notesToday()
        if !notes.isEmpty {
            var config = LiquidGlass.plain()
            config.title = "今日の声かけ \(notes.count)件"
            config.image = UIImage(systemName: notesOpen ? "chevron.up" : "chevron.down")
            config.imagePlacement = .trailing
            config.imagePadding = 4
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            config.baseForegroundColor = .secondaryLabel
            config.contentInsets = .init(top: 2, leading: 2, bottom: 2, trailing: 2)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var a = incoming
                a.font = UIFont.preferredFont(forTextStyle: .footnote)
                return a
            }
            let header = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.notesOpen.toggle()
                self.rebuildTop()
            })
            header.contentHorizontalAlignment = .leading
            topStack.addArrangedSubview(header)
            if notesOpen {
                for n in notes {
                    var undo: UIView?
                    if n.canUndo {
                        let failed = service.undoItem(n.undoId)?.note ?? ""
                        undo = SecretaryUndoControl.make(state: service.undoState(n.undoId), failedNote: failed, onUndo: { [weak self] in
                            self?.confirmServerUndo(id: n.undoId, title: n.headline)
                        })
                    }
                    topStack.addArrangedSubview(SecretaryNoteView(note: n, undo: undo))
                }
            }
        }
        topScroll.isHidden = topStack.arrangedSubviews.isEmpty
    }

    private func approvalsRow(count: Int) -> UIView {
        var config = LiquidGlass.gray()
        config.title = "承認待ち \(count)件"
        config.image = UIImage(systemName: "checkmark.seal.fill")
        config.imagePadding = 8
        config.baseForegroundColor = .label
        config.cornerStyle = .large
        config.contentInsets = .init(top: 12, leading: 14, bottom: 12, trailing: 14)
        let b = LiquidGlass.button(configuration: config, primaryAction: UIAction { [weak self] _ in self?.openApprovals() })
        b.contentHorizontalAlignment = .leading
        b.tintColor = .systemOrange
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = .tertiaryLabel
        chevron.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.centerYAnchor.constraint(equalTo: b.centerYAnchor),
            chevron.trailingAnchor.constraint(equalTo: b.trailingAnchor, constant: -14),
        ])
        return b
    }

    // MARK: 会話

    private func reloadConversation() {
        let all = service.conversation(daysBack: days)
        var next: [Row] = []
        if days < SecretaryService.maxDays { next.append(.earlier) }
        if all.isEmpty { next.append(.empty) }
        var lastDay: DateComponents?
        let calendar = Calendar.current
        for m in all {
            let day = calendar.dateComponents([.year, .month, .day], from: m.at)
            if day != lastDay {
                lastDay = day
                next.append(.day(m.at))
            }
            next.append(.message(m, claudeCode: service.viaClaudeCode(m, all: all)))
            if m.isUser {
                let d = service.delivery(of: m, all: all)
                if d != .replied { next.append(.delivery(d)) }
            }
        }
        rows = next
        table.reloadData()
        let newLast = all.last?.id ?? ""
        if newLast != lastID {
            let first = lastID.isEmpty
            lastID = newLast
            if stickToBottom || first { scrollToEnd(animated: !first) }
        }
    }

    private func scrollToEnd(animated: Bool) {
        guard !rows.isEmpty else { return }
        table.layoutIfNeeded()
        table.scrollToRow(at: IndexPath(row: rows.count - 1, section: 0), at: .bottom, animated: animated)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === table else { return }
        let bottom = scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        stickToBottom = bottom - scrollView.contentOffset.y < 80
    }

    private func send() {
        let text = textView.text ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // 聞いている途中で送ったら、聞くのをやめる（あとから届いた文字で入力欄が埋まらないように）。
        if dictation.isListening {
            dictation.cancel()
            updateMic()
        }
        textView.text = ""
        textViewDidChange(textView)
        stickToBottom = true
        // 家の AI 中継に直接聞き、書かれていく途中から出す（Secretary/SecretaryQuickChat.swift）。
        SecretaryQuickChat.send(text, service: service, device: deviceName)
    }

    // MARK: 声で入力

    private func toggleDictation() {
        if dictation.isListening {
            dictation.stop()
            updateMic()
            return
        }
        dictationBase = textView.text ?? ""
        Task {
            do {
                try await dictation.start()
            } catch {
                showMessage(title: "声で入力できません", message: error.localizedDescription)
            }
            updateMic()
        }
    }

    private func updateMic() {
        let on = dictation.isListening
        let micImage = UIImage(systemName: on ? "mic.fill" : "mic",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium))
        micButton.setImage(micImage, for: .normal)
        micButton.tintColor = on ? .systemRed : .secondaryLabel
        // ガラスのボタン（iPadOS 26）。絵と色はガラスの設定の方に入れる。
        LiquidGlass.adopt(micButton, image: micImage)
        micButton.configuration?.baseForegroundColor = on ? .systemRed : .secondaryLabel
        micButton.accessibilityLabel = on ? "声の入力を止める" : "声で入力"
        placeholder.text = on ? "聞いています…" : "秘書にメッセージ"
    }

    private func loadEarlier() {
        guard days < SecretaryService.maxDays else { return }
        days += 1
        service.setWatchDays(days)
        reloadConversation()
    }

    func textViewDidChange(_ textView: UITextView) {
        let empty = textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        placeholder.isHidden = !textView.text.isEmpty
        sendButton.isEnabled = !empty
        let width = max(textView.bounds.width, 100)
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let maxHeight = textView.font.map { $0.lineHeight * 5 + 16 } ?? 120
        textHeight.constant = min(max(36, fitting), maxHeight)
        textView.isScrollEnabled = fitting > maxHeight
    }

    // MARK: 表

    func numberOfSections(in tableView: UITableView) -> Int {
        tableView === table ? 1 : didSections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tableView === table ? rows.count : didSections[section].items.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        tableView === table ? nil : didSections[section].title
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if tableView === didTable { return didCell(indexPath) }
        switch rows[indexPath.row] {
        case .earlier:
            let cell = tableView.dequeueReusableCell(withIdentifier: "earlier", for: indexPath)
            var c = UIListContentConfiguration.cell()
            c.text = "前の日を読み込む"
            c.textProperties.color = .tintColor
            c.textProperties.alignment = .center
            c.textProperties.font = .preferredFont(forTextStyle: .footnote)
            cell.contentConfiguration = c
            cell.backgroundColor = .clear
            cell.accessibilityTraits = .button
            return cell
        case .empty:
            let cell = tableView.dequeueReusableCell(withIdentifier: SecretaryCaptionCell.reuseID, for: indexPath) as! SecretaryCaptionCell
            cell.configure("秘書に話しかけてみましょう。\n勉強のこと・予定のこと、なんでも。")
            return cell
        case .day(let date):
            let cell = tableView.dequeueReusableCell(withIdentifier: SecretaryCaptionCell.reuseID, for: indexPath) as! SecretaryCaptionCell
            cell.configure(SecretaryStyle.day(date), color: .tertiaryLabel, bold: true)
            return cell
        case .message(let m, let claudeCode):
            let cell = tableView.dequeueReusableCell(withIdentifier: SecretaryBubbleCell.reuseID, for: indexPath) as! SecretaryBubbleCell
            cell.configure(m, claudeCode: claudeCode)
            return cell
        case .delivery(let d):
            let cell = tableView.dequeueReusableCell(withIdentifier: SecretaryCaptionCell.reuseID, for: indexPath) as! SecretaryCaptionCell
            cell.configure(d.label, color: d == .noReply ? .systemRed : .secondaryLabel, alignment: .right, busy: d == .thinking)
            return cell
        }
    }

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        if tableView === table, case .earlier = rows[indexPath.row] { return true }
        return false
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if tableView === table, case .earlier = rows[indexPath.row] { loadEarlier() }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard tableView === table, case .message(let m, _) = rows[indexPath.row] else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var items: [UIMenuElement] = [
                UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = m.text },
            ]
            if m.isUser {
                items.append(UIAction(title: "もう一度送る", image: UIImage(systemName: "arrow.clockwise")) { _ in
                    guard let self else { return }
                    self.stickToBottom = true
                    let device = self.deviceName
                    SecretaryQuickChat.send(m.text, service: self.service, device: device)
                })
            }
            return UIMenu(children: items)
        }
    }

    // MARK: 秘書がやったこと

    private func reloadDid() {
        var sections: [(title: String, items: [DidItem])] = []
        let local = environment.actions?.history ?? []
        if !local.isEmpty {
            sections.append(("この端末で実行した秘書の依頼", local.map { .local($0) }))
        }
        var lastLabel: String?
        for u in service.undoItems() {
            let label = Self.dayLabel(u)
            if label == lastLabel, !sections.isEmpty {
                sections[sections.count - 1].items.append(.server(u))
            } else {
                sections.append((label, [.server(u)]))
                lastLabel = label
            }
        }
        didSections = sections
        didTable.reloadData()
        if sections.isEmpty {
            var config = UIContentUnavailableConfiguration.empty()
            config.image = UIImage(systemName: "sparkles")
            config.text = "秘書がやったことは、まだありません。"
            didTable.backgroundView = UIContentUnavailableView(configuration: config)
        } else {
            didTable.backgroundView = nil
        }
    }

    private static func dayLabel(_ u: SecretaryUndoItem) -> String {
        let day = u.day.isEmpty ? SecretaryTime.jstDate(u.at) : u.day
        let parts = day.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return day }
        return "\(m)月\(d)日"
    }

    private func didCell(_ indexPath: IndexPath) -> UITableViewCell {
        let cell = didTable.dequeueReusableCell(withIdentifier: "did", for: indexPath)
        var c = UIListContentConfiguration.subtitleCell()
        c.secondaryTextProperties.color = .secondaryLabel
        c.secondaryTextProperties.numberOfLines = 0
        c.imageProperties.tintColor = .tintColor
        cell.selectionStyle = .none
        switch didSections[indexPath.section].items[indexPath.row] {
        case .server(let u):
            c.image = UIImage(systemName: u.symbolName)
            c.text = u.title
            c.secondaryText = [u.how, SecretaryStyle.time(u.at)].filter { !$0.isEmpty }.joined(separator: "・")
            cell.accessoryView = accessory(SecretaryUndoControl.make(state: service.undoState(u.id), failedNote: u.note) { [weak self] in
                self?.confirmServerUndo(id: u.id, title: u.title)
            })
        case .local(let r):
            c.image = UIImage(systemName: r.name == "restore_snapshot" ? "arrow.uturn.backward.circle" : "wand.and.stars")
            c.text = r.title
            c.secondaryText = "\(r.summary)・\(SecretaryStyle.time(r.at))"
            if r.undone {
                cell.accessoryView = accessory(SecretaryUndoControl.make(state: .undone, failedNote: "") {})
            } else if r.inverseToken != nil {
                cell.accessoryView = accessory(SecretaryUndoControl.make(state: .available, failedNote: "") { [weak self] in
                    self?.confirmLocalUndo(r)
                })
            } else {
                cell.accessoryView = nil
            }
        }
        cell.contentConfiguration = c
        return cell
    }

    private func accessory(_ view: UIView?) -> UIView? {
        guard let view else { return nil }
        let size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        view.frame = CGRect(origin: .zero, size: CGSize(width: min(max(size.width, 44), 220), height: max(size.height, 30)))
        view.translatesAutoresizingMaskIntoConstraints = true
        return view
    }

    // MARK: 確かめてから行う

    /// 秘書からの依頼の「実行」。消す・ゴミ箱へ入れる命令は、もう一度たずねる。
    private func run(_ card: SecretaryPendingAction) {
        guard let actions = environment.actions else { return }
        let go = { [weak self] in
            Task {
                let ok = await actions.confirm(card.id)
                if !ok, let summary = actions.knownResult(card.id)?["summary"]?.string, actions.knownResult(card.id)?["state"]?.string == "failed" {
                    self?.showMessage(title: "実行できませんでした", message: summary)
                }
            }
        }
        guard SecretaryActionCardView.isDestructive(card) else {
            go()
            return
        }
        let alert = UIAlertController(title: "「\(card.title)」を実行しますか？", message: card.detail, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "実行", style: .destructive) { _ in go() })
        present(alert, animated: true)
    }

    private func decline(_ card: SecretaryPendingAction) {
        guard let actions = environment.actions else { return }
        Task { await actions.decline(card.id) }
    }

    /// 「秘書がやったこと」を元に戻す（秘書に依頼する）。
    private func confirmServerUndo(id: String, title: String) {
        let alert = UIAlertController(title: "「\(title)」を元に戻しますか？", message: "秘書がやる前の状態に戻します。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "元に戻す", style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task { await self.service.undo(id) }
        })
        present(alert, animated: true)
    }

    /// この端末で実行した依頼を、控えから元に戻す。
    private func confirmLocalUndo(_ record: SecretaryActionRecord) {
        guard let actions = environment.actions else { return }
        let alert = UIAlertController(title: "「\(record.title)」を元に戻しますか？", message: "秘書がやる前の状態に戻します。戻したことも、さらに戻せます。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "元に戻す", style: .destructive) { [weak self] _ in
            Task {
                if await actions.undo(record.id) == nil {
                    self?.showMessage(title: "戻せませんでした", message: actions.undoFailure ?? "控えが見つからないか、読めませんでした。")
                }
            }
        })
        present(alert, animated: true)
    }

    private func showMessage(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: シート

    private func openApprovals() {
        let vc = SecretaryApprovalsViewController(service: service)
        let nav = UINavigationController(rootViewController: vc)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    /// 家のサーバーの設定は「つなぐ先」1か所（秘書だけの値は、つなぐ先 › 秘書 › 個別の設定（詳細））。
    private func openConnections() {
        navigationController?.pushViewController(ConnectionsSettingsViewController(), animated: true)
    }

    /// 秘書の設定（右下の秘書のボタン・秘書だけのサーバー）。
    private func openSettings() {
        let vc = SecretarySettingsViewController(environment: environment)
        navigationController?.pushViewController(vc, animated: true)
    }

    /// 届いていないときのお知らせ（モバイル回線なら、そう言う）。
    nonisolated static func offlineBannerText(_ situation: HomeNetworkSituation) -> String {
        let keep = "送った分は端末にためて、つながったら自動で送ります。"
        if situation.isOffline { return "ネットにつながっていません。" + keep }
        if situation.isCellularWithoutVPN {
            return "モバイル回線なので、家のサーバーに届いていません。" + keep + "家のWi-FiかWireGuard（VPN）につなぐと届きます。"
        }
        return "家のサーバーに届いていません。" + keep + "家のWi-FiかWireGuard（VPN）につながっているか確かめてください。"
    }

    /// 通知を受け取る（ntfy アプリで購読する）。トピック名は画面に出さない。
    private func openNtfy() {
        Task {
            guard let ntfy = await service.loadNtfy() else {
                showMessage(title: "通知を受け取る（ntfy）", message: "秘書の通知の準備がまだです")
                return
            }
            let sheet = UIAlertController(title: "通知を受け取る（ntfy）", message: "iPhone・iPad に ntfy アプリを入れて、購読します", preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(title: "ntfy で購読する", style: .default) { _ in
                guard let url = ntfy.appURL else { return }
                Task { @MainActor in
                    // ntfy アプリが入っていないとき: App Store のページへ。
                    let opened = await UIApplication.shared.open(url, options: [:])
                    if !opened { _ = await UIApplication.shared.open(SecretaryNtfy.appStoreURL, options: [:]) }
                }
            })
            sheet.addAction(UIAlertAction(title: "購読先をコピー", style: .default) { _ in
                UIPasteboard.general.string = ntfy.subscribeURL
            })
            sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
            sheet.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
            present(sheet, animated: true)
        }
    }
}

/// 入力欄。iPad・Mac の物理キーボードは Enter で送り、Shift+Enter で改行（日本語の変換中は送らない）。
final class SecretaryInputTextView: UITextView {
    var onSubmit: (() -> Void)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let key = presses.first?.key,
           key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
           !key.modifierFlags.contains(.shift), markedTextRange == nil {
            onSubmit?()
            return
        }
        super.pressesBegan(presses, with: event)
    }
}
