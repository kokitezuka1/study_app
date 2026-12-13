import UIKit

/// 録音1件の画面: 再生（スライダー・15秒戻る/進む・速さ）と「要約」「文字起こし」。
/// 文字起こしの行を押すと、その時刻から再生する。再生中の行は色が付き、見えるように流れる。
@MainActor
final class RecordingDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Tab: Int {
        case summary = 0
        case transcript = 1
    }

    private var recording: NoteRecording
    private let noteTitle: String
    private let openPage: (@MainActor (Int) -> Void)?
    private let addToNote: (@MainActor (String, String) -> Void)?
    private var store: RecordingStore { RecordingStore.shared }
    private var insights: RecordingInsights { RecordingInsights.shared }

    private let player = RecordingPlayer()
    private var insight = RecordingInsight()
    private var selectedTab: Tab = .transcript
    private var currentSegment: Int?
    private var isScrubbing = false
    private var preparing = false

    private let dateLabel = UILabel()
    private let slider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private let backButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let rateButton = UIButton(type: .system)
    private let pageButton = UIButton(type: .system)
    private let segmented = UISegmentedControl(items: ["要約", "文字起こし"])
    private let body = UIView()
    private let transcriptTable = UITableView(frame: .zero, style: .plain)
    private let summaryView = UITextView()
    private let emptyView = UIContentUnavailableView(configuration: .empty())
    private var shareItem: UIBarButtonItem!
    private var moreItem: UIBarButtonItem!

    init(
        recording: NoteRecording,
        noteTitle: String,
        openPage: (@MainActor (Int) -> Void)? = nil,
        addToNote: (@MainActor (String, String) -> Void)? = nil
    ) {
        self.recording = recording
        self.noteTitle = noteTitle
        self.openPage = openPage
        self.addToNote = addToNote
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 460, height: 720)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        shareItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), primaryAction: UIAction(title: "書き出す") { [weak self] _ in
            self?.share()
        })
        moreItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), primaryAction: nil, menu: nil)
        moreItem.accessibilityLabel = "その他"
        navigationItem.rightBarButtonItems = [moreItem, shareItem]

        buildHeader()
        buildBody()

        player.onChange = { [weak self] in self?.playerChanged() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(dataChanged), name: RecordingStore.didChange, object: nil)
        center.addObserver(self, selector: #selector(dataChanged), name: RecordingInsights.didChange, object: nil)

        insight = store.insight(id: recording.id)
        // 要約があれば要約、無ければ文字起こしを先に見せる（今のアプリと同じ）。
        selectedTab = insight.hasSummary ? .summary : .transcript
        segmented.selectedSegmentIndex = selectedTab.rawValue
        refresh()
        playerChanged()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentedViewController == nil {
            player.stop()
        }
    }

    // MARK: 組み立て

    private func buildHeader() {
        dateLabel.font = .preferredFont(forTextStyle: .subheadline)
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = .secondaryLabel
        dateLabel.numberOfLines = 0

        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.accessibilityLabel = "再生位置"
        slider.addAction(UIAction { [weak self] _ in self?.isScrubbing = true }, for: .touchDown)
        slider.addAction(UIAction { [weak self] _ in self?.scrubbed(finished: false) }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in self?.scrubbed(finished: true) }, for: [.touchUpInside, .touchUpOutside, .touchCancel])

        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
            label.textColor = .secondaryLabel
        }
        remainingLabel.textAlignment = .right
        let times = UIStackView(arrangedSubviews: [elapsedLabel, UIView(), remainingLabel])
        times.axis = .horizontal

        var playConfig = UIButton.Configuration.plain()
        playConfig.image = UIImage(systemName: "play.fill")
        playConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        playButton.configuration = playConfig
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlay() }, for: .primaryActionTriggered)

        configureIcon(backButton, symbol: "gobackward.15", label: "15秒戻る") { [weak self] in self?.skip(-15) }
        configureIcon(forwardButton, symbol: "goforward.15", label: "15秒進む") { [weak self] in self?.skip(15) }

        var rateConfig = UIButton.Configuration.plain()
        rateConfig.title = PlaybackMath.rateLabel(1)
        rateButton.configuration = rateConfig
        rateButton.accessibilityLabel = "再生の速さ"
        rateButton.showsMenuAsPrimaryAction = true
        rateButton.menu = rateMenu()

        var pageConfig = UIButton.Configuration.plain()
        pageConfig.image = UIImage(systemName: "doc.text")
        pageButton.configuration = pageConfig
        pageButton.accessibilityLabel = "録音したページを開く"
        pageButton.isHidden = openPage == nil
        pageButton.addAction(UIAction { [weak self] _ in self?.openRecordedPage() }, for: .primaryActionTriggered)

        let transport = UIStackView(arrangedSubviews: [rateButton, UIView(), backButton, playButton, forwardButton, UIView(), pageButton])
        transport.axis = .horizontal
        transport.alignment = .center
        transport.spacing = 16
        rateButton.widthAnchor.constraint(equalToConstant: 56).isActive = true
        pageButton.widthAnchor.constraint(equalToConstant: 56).isActive = true

        segmented.addAction(UIAction { [weak self] _ in
            guard let self, let tab = Tab(rawValue: self.segmented.selectedSegmentIndex) else { return }
            self.selectedTab = tab
            self.refresh()
        }, for: .valueChanged)

        let header = UIStackView(arrangedSubviews: [dateLabel, slider, times, transport, segmented])
        header.axis = .vertical
        header.spacing = 6
        header.setCustomSpacing(12, after: transport)
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        body.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(body)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            body.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func buildBody() {
        transcriptTable.dataSource = self
        transcriptTable.delegate = self
        transcriptTable.register(UITableViewCell.self, forCellReuseIdentifier: "segment")
        transcriptTable.rowHeight = UITableView.automaticDimension
        transcriptTable.estimatedRowHeight = 56
        transcriptTable.separatorStyle = .none
        transcriptTable.accessibilityIdentifier = "recordingTranscript"

        summaryView.isEditable = false
        summaryView.isSelectable = true
        summaryView.font = .preferredFont(forTextStyle: .body)
        summaryView.adjustsFontForContentSizeCategory = true
        summaryView.textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
        summaryView.backgroundColor = .clear

        for subview in [transcriptTable, summaryView, emptyView] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(subview)
            NSLayoutConstraint.activate([
                subview.topAnchor.constraint(equalTo: body.topAnchor),
                subview.bottomAnchor.constraint(equalTo: body.bottomAnchor),
                subview.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                subview.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            ])
        }
    }

    private func configureIcon(_ button: UIButton, symbol: String, label: String, action: @escaping @MainActor @Sendable () -> Void) {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        button.configuration = config
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
    }

    private func rateMenu() -> UIMenu {
        UIMenu(title: "再生の速さ", children: PlaybackMath.rates.map { rate in
            UIAction(title: PlaybackMath.rateLabel(rate), state: rate == player.rate ? .on : .off) { [weak self] _ in
                self?.setRate(rate)
            }
        })
    }

    // MARK: 中身を出す

    @objc private func dataChanged() {
        if let latest = store.recording(id: recording.id) {
            recording = latest
        } else {
            // 他の端末などで消された。
            player.stop()
            dismiss(animated: true)
            return
        }
        insight = store.insight(id: recording.id)
        refresh()
    }

    private func refresh() {
        title = recording.detailTitle()
        var info = "\(NoteRecording.shortDate(recording.startedAt))・\(NoteRecording.format(recording.duration))"
        info += "・\(recording.pageIndex + 1)ページで録音"
        if !noteTitle.isEmpty { info = "\(noteTitle)・" + info }
        dateLabel.text = info
        moreItem.menu = moreMenu()

        let busy = insights.stage(of: recording.id) == .transcribing
        let error = insights.error(of: recording.id)
        switch selectedTab {
        case .summary:
            transcriptTable.isHidden = true
            if insights.stage(of: recording.id) == .summarizing {
                summaryView.isHidden = true
                var config = UIContentUnavailableConfiguration.loading()
                config.text = "家のサーバーの Claude が要約しています…"
                config.secondaryText = "長い録音は数分かかります。閉じても続きます。"
                showEmpty(config)
            } else if insight.hasSummary {
                summaryView.text = plainFromMarkdown(insight.summary)
                summaryView.isHidden = false
                emptyView.isHidden = true
            } else {
                summaryView.isHidden = true
                var config = UIContentUnavailableConfiguration.empty()
                config.image = UIImage(systemName: "text.badge.star")
                config.text = "要約はまだありません"
                if !insight.hasTranscript || insight.segments.isEmpty {
                    config.secondaryText = error ?? "先に文字起こしすると、その文字起こしを家のサーバーの Claude が要点・用語・確認問題にまとめます。"
                } else if !AISettingsStore.load().hasAI {
                    config.secondaryText = "要約には、設定で AI（家のサーバー）をつないでください。ほかの端末で作った要約は、同期で届くとここに出ます。"
                } else {
                    config.secondaryText = error ?? "文字起こしを家のサーバーの Claude に送り、要点・くわしいまとめ・大事な用語・確認問題にまとめます。"
                    var button = UIButton.Configuration.filled()
                    button.title = "要約する"
                    button.cornerStyle = .capsule
                    config.button = button
                    config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.startSummary() }
                }
                showEmpty(config)
            }
        case .transcript:
            summaryView.isHidden = true
            if busy {
                transcriptTable.isHidden = true
                var config = UIContentUnavailableConfiguration.loading()
                config.text = "この端末で文字起こししています…"
                config.secondaryText = "音声はどこにも送りません。"
                showEmpty(config)
            } else if !insight.hasTranscript || insight.segments.isEmpty {
                transcriptTable.isHidden = true
                var config = UIContentUnavailableConfiguration.empty()
                config.image = UIImage(systemName: "captions.bubble")
                if insight.hasTranscript {
                    config.text = "話し声を聞き取れませんでした"
                    config.secondaryText = error
                } else {
                    config.text = "まだ文字起こししていません"
                    config.secondaryText = error ?? "録音を、この端末の中で文字にします（音声はどこにも送りません）。"
                }
                var button = UIButton.Configuration.filled()
                button.title = insight.hasTranscript ? "文字起こしし直す" : "文字起こしする"
                button.cornerStyle = .capsule
                config.button = button
                config.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.startTranscription() }
                showEmpty(config)
            } else {
                emptyView.isHidden = true
                transcriptTable.isHidden = false
                currentSegment = player.isLoaded ? TranscriptTiming.currentIndex(in: insight.segments, at: player.currentTime) : nil
                transcriptTable.reloadData()
            }
        }
    }

    private func showEmpty(_ config: UIContentUnavailableConfiguration) {
        emptyView.configuration = config
        emptyView.isHidden = false
    }

    private func moreMenu() -> UIMenu {
        let target = self.recording
        var editing: [UIMenuElement] = [
            UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { [weak self] _ in
                guard let self else { return }
                RecordingActions.rename(target, from: self)
            },
        ]
        if openPage != nil {
            editing.append(UIAction(title: "録音したページを開く", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                self?.openRecordedPage()
            })
        }
        let text = currentText()
        var textActions: [UIMenuElement] = [
            UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc"), attributes: text.isEmpty ? .disabled : []) { [weak self] _ in
                self?.copyText()
            },
        ]
        if addToNote != nil {
            textActions.append(UIAction(title: "ノートに加える", image: UIImage(systemName: "doc.badge.plus"), attributes: text.isEmpty ? .disabled : []) { [weak self] _ in
                self?.addTextToNote()
            })
        }
        let busy = insights.stage(of: target.id) != .idle
        var aiActions: [UIMenuElement] = []
        if insight.hasTranscript, !insight.segments.isEmpty, AISettingsStore.load().hasAI {
            aiActions.append(UIAction(
                title: insight.hasSummary ? "要約し直す" : "要約する",
                image: UIImage(systemName: "text.badge.star"),
                attributes: busy ? .disabled : []
            ) { [weak self] _ in
                self?.startSummary()
            })
        }
        let transcribe = UIAction(
            title: insight.hasTranscript ? "文字起こしし直す" : "文字起こしする",
            image: UIImage(systemName: "captions.bubble"),
            attributes: busy ? .disabled : []
        ) { [weak self] _ in
            self?.startTranscription()
        }
        let delete = UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            guard let self else { return }
            RecordingActions.confirmDelete(target, from: self) { [weak self] in
                self?.player.stop()
                self?.dismiss(animated: true)
            }
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: editing),
            UIMenu(options: .displayInline, children: textActions + [transcribe] + aiActions),
            UIMenu(options: .displayInline, children: [delete]),
        ])
    }

    // MARK: 再生

    private func prepare() async -> Bool {
        if player.isLoaded { return true }
        guard !preparing else { return false }
        preparing = true
        updatePlayButton()
        defer {
            preparing = false
            updatePlayButton()
        }
        do {
            try player.load(url: try await store.ensureLocalFile(recording))
            return true
        } catch {
            RecordingActions.showError(error.localizedDescription, from: self)
            return false
        }
    }

    private func togglePlay() {
        Task { @MainActor in
            guard await prepare() else { return }
            player.toggle()
        }
    }

    private func play(from time: TimeInterval) {
        Task { @MainActor in
            guard await prepare() else { return }
            player.play(from: time)
        }
    }

    private func skip(_ delta: TimeInterval) {
        Task { @MainActor in
            guard await prepare() else { return }
            player.skip(by: delta)
        }
    }

    private func setRate(_ rate: Float) {
        player.rate = rate
        rateButton.configuration?.title = PlaybackMath.rateLabel(rate)
        rateButton.menu = rateMenu()
    }

    private func scrubbed(finished: Bool) {
        let duration = player.isLoaded ? player.duration : recording.duration
        let time = Double(slider.value) * duration
        elapsedLabel.text = NoteRecording.format(time)
        remainingLabel.text = PlaybackMath.remainingLabel(current: time, duration: duration)
        guard finished else {
            if player.isLoaded { player.seek(to: time) }
            return
        }
        isScrubbing = false
        Task { @MainActor in
            guard await prepare() else { return }
            player.seek(to: time)
        }
    }

    private func updatePlayButton() {
        var config = playButton.configuration
        config?.showsActivityIndicator = preparing
        config?.image = preparing ? nil : UIImage(systemName: player.isPlaying ? "pause.fill" : "play.fill")
        playButton.configuration = config
        playButton.accessibilityLabel = player.isPlaying ? "一時停止" : "再生"
    }

    private func playerChanged() {
        updatePlayButton()
        let duration = player.isLoaded ? player.duration : recording.duration
        let current = player.currentTime
        if !isScrubbing {
            slider.value = PlaybackMath.fraction(current: current, duration: duration)
            elapsedLabel.text = NoteRecording.format(current)
            remainingLabel.text = PlaybackMath.remainingLabel(current: current, duration: duration)
        }
        slider.accessibilityValue = "\(NoteRecording.format(current))／\(NoteRecording.format(duration))"
        updateCurrentSegment()
    }

    /// 再生位置の行に色を付け、再生中は見える所まで流す。
    private func updateCurrentSegment() {
        guard selectedTab == .transcript, !transcriptTable.isHidden else { return }
        let index = player.isLoaded ? TranscriptTiming.currentIndex(in: insight.segments, at: player.currentTime) : nil
        guard index != currentSegment else { return }
        let previous = currentSegment
        currentSegment = index
        let count = insight.segments.count
        let paths = Set([previous, index].compactMap { $0 })
            .filter { $0 < count }
            .map { IndexPath(row: $0, section: 0) }
        transcriptTable.reconfigureRows(at: paths)
        if let index, player.isPlaying,
           !transcriptTable.isTracking, !transcriptTable.isDragging, !transcriptTable.isDecelerating {
            let path = IndexPath(row: index, section: 0)
            let visible = transcriptTable.indexPathsForVisibleRows ?? []
            if !visible.dropFirst().dropLast().contains(path) {
                transcriptTable.scrollToRow(at: path, at: .middle, animated: true)
            }
        }
    }

    // MARK: 操作

    private func startTranscription() {
        insights.startTranscription(recording)
    }

    private func startSummary() {
        selectedTab = .summary
        segmented.selectedSegmentIndex = Tab.summary.rawValue
        insights.startSummary(recording)
        refresh()
    }

    private func currentText() -> String {
        selectedTab == .summary ? insight.summary : insight.plainText
    }

    private func copyText() {
        let text = selectedTab == .summary ? plainFromMarkdown(insight.summary) : insight.plainText
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        RecordingToast.show("コピーしました", in: view)
    }

    private func addTextToNote() {
        guard let addToNote else { return }
        let summary = selectedTab == .summary
        let text = summary ? insight.summary : insight.plainText
        guard !text.isEmpty else { return }
        let name = recording.title ?? "録音"
        addToNote(summary ? "\(name)の要約" : "\(name)の文字起こし", text)
        RecordingToast.show(summary ? "要約をノートの最後に加えました" : "文字起こしをノートの最後に加えました", in: view)
    }

    private func share() {
        RecordingActions.share(recording, noteTitle: noteTitle, from: self, sourceItem: shareItem)
    }

    private func openRecordedPage() {
        guard let openPage else { return }
        player.stop()
        let page = recording.pageIndex
        dismiss(animated: true) {
            openPage(page)
        }
    }

    // MARK: UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        insight.segments.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "segment", for: indexPath)
        let segment = insight.segments[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = NoteRecording.format(segment.start)
        content.textProperties.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .medium)
        content.textProperties.color = .tintColor
        content.secondaryText = segment.text
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.color = .label
        content.textToSecondaryTextVerticalPadding = 2
        cell.contentConfiguration = content

        var background = UIBackgroundConfiguration.clear()
        if indexPath.row == currentSegment {
            background.backgroundColor = UIColor.tintColor.withAlphaComponent(0.12)
            background.cornerRadius = 10
            background.backgroundInsets = NSDirectionalEdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8)
        }
        cell.backgroundConfiguration = background
        cell.accessibilityHint = "この時刻から再生します"
        return cell
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        play(from: insight.segments[indexPath.row].start)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let segment = insight.segments[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "ここから再生", image: UIImage(systemName: "play")) { [weak self] _ in
                    self?.play(from: segment.start)
                },
                UIAction(title: "コピー", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = segment.text
                },
            ])
        }
    }
}
