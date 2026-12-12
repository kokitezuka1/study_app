import UIKit

/// ノートの録音の一覧と再生（編集画面のツールバーの波形のボタンから、吹き出しで出す）。
/// 下の帯の赤いボタンで録音を始める・止める。行を押すと再生して、その行が広がる。
@MainActor
final class RecordingsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let docID: String
    private let noteTitle: @MainActor () -> String
    private let currentPageIndex: @MainActor () -> Int
    private let openPage: @MainActor (Int) -> Void
    private let addToNote: (@MainActor (String, String) -> Void)?
    private var store: RecordingStore { RecordingStore.shared }

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let panel: RecordingControlPanel
    private let player = RecordingPlayer()
    private var recordings: [NoteRecording] = []
    private var activeID: String?
    private var preparingID: String?

    /// - Parameters:
    ///   - currentPageIndex: 録音を始める時に開いているページ（0始まり）。
    ///   - openPage: 「録音したページを開く」で、そのページへ移る。
    ///   - addToNote: 文字起こし・要約をノートに加える（題, 文章）。無ければその操作を出さない。
    init(
        docID: String,
        noteTitle: @escaping @MainActor () -> String,
        currentPageIndex: @escaping @MainActor () -> Int,
        openPage: @escaping @MainActor (Int) -> Void,
        addToNote: (@MainActor (String, String) -> Void)? = nil
    ) {
        self.docID = docID
        self.noteTitle = noteTitle
        self.currentPageIndex = currentPageIndex
        self.openPage = openPage
        self.addToNote = addToNote
        panel = RecordingControlPanel(docID: docID)
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 400, height: 560)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "録音"
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(RecordingCell.self, forCellReuseIdentifier: RecordingCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.accessibilityIdentifier = "recordingsList"
        view.addSubview(tableView)

        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.onRecord = { [weak self] in self?.startRecording() }
        panel.onStop = { [weak self] in
            guard let self else { return }
            RecordingActions.stopRecording(toastIn: self.view)
        }
        panel.onPauseResume = {
            let recorder = NoteRecorder.shared
            recorder.isPaused ? recorder.resume() : recorder.pause()
        }
        view.addSubview(panel)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: panel.topAnchor),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        player.onChange = { [weak self] in self?.playerChanged() }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(storeChanged), name: RecordingStore.didChange, object: nil)
        center.addObserver(self, selector: #selector(insightsChanged), name: RecordingInsights.didChange, object: nil)
        center.addObserver(self, selector: #selector(recorderChanged), name: NoteRecorder.stateDidChange, object: nil)
        center.addObserver(self, selector: #selector(recorderTicked), name: NoteRecorder.didTick, object: nil)
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 閉じたら再生を止める（詳しい画面を上に出しただけの時は止めない）。
        if presentedViewController == nil {
            player.stop()
            activeID = nil
        }
    }

    // MARK: 読み直す

    private func reload() {
        recordings = store.recordings(docID: docID)
        if let activeID, !recordings.contains(where: { $0.id == activeID }) {
            player.stop()
            self.activeID = nil
        }
        tableView.reloadData()
        updateEmptyState()
    }

    private func updateEmptyState() {
        guard recordings.isEmpty else {
            tableView.backgroundView = nil
            return
        }
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(systemName: "waveform")
        config.text = "録音はありません"
        config.secondaryText = "下の赤いボタンで、授業を録音しながらノートを取れます。"
        tableView.backgroundView = UIContentUnavailableView(configuration: config)
    }

    @objc private func storeChanged() { reload() }

    @objc private func insightsChanged() {
        reconfigureVisibleRows()
    }

    @objc private func recorderChanged() { panel.update() }

    @objc private func recorderTicked() { panel.update() }

    private func reconfigureVisibleRows() {
        let paths = tableView.indexPathsForVisibleRows ?? []
        guard !paths.isEmpty else { return }
        tableView.reconfigureRows(at: paths)
    }

    // MARK: 録音

    private func startRecording() {
        RecordingActions.startRecording(docID: docID, pageIndex: currentPageIndex(), from: self)
    }

    // MARK: 再生

    private func togglePlay(_ recording: NoteRecording) {
        if activeID == recording.id, player.isLoaded {
            player.toggle()
            return
        }
        guard preparingID == nil else { return }
        preparingID = recording.id
        Task { @MainActor in
            defer { self.preparingID = nil }
            do {
                let url = try await store.ensureLocalFile(recording)
                try player.load(url: url)
            } catch {
                RecordingActions.showError(error.localizedDescription, from: self)
                return
            }
            setActive(recording.id)
            player.play()
        }
    }

    private func setActive(_ id: String?) {
        let previous = activeID
        activeID = id
        var paths: [IndexPath] = []
        for target in Set([previous, id].compactMap { $0 }) {
            if let row = recordings.firstIndex(where: { $0.id == target }) {
                paths.append(IndexPath(row: row, section: 0))
            }
        }
        guard !paths.isEmpty else { return }
        tableView.performBatchUpdates {
            tableView.reconfigureRows(at: paths)
        }
    }

    private func playerChanged() {
        guard let activeID, let row = recordings.firstIndex(where: { $0.id == activeID }),
              let cell = tableView.cellForRow(at: IndexPath(row: row, section: 0)) as? RecordingCell else { return }
        cell.updateProgress(isPlaying: player.isPlaying, current: player.currentTime, duration: player.duration)
    }

    // MARK: 操作

    private func openDetail(_ recording: NoteRecording) {
        if player.isPlaying { player.pause() }
        let detail = RecordingDetailViewController(
            recording: recording,
            noteTitle: noteTitle(),
            openPage: { [weak self] page in
                self?.openRecordedPage(page)
            },
            addToNote: addToNote
        )
        let nav = UINavigationController(rootViewController: detail)
        nav.modalPresentationStyle = .formSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func openRecordedPage(_ page: Int) {
        // 吹き出し（iPhone ではシート）を閉じてからページへ移る。
        if presentingViewController != nil || navigationController?.presentingViewController != nil {
            (navigationController ?? self).dismiss(animated: true) {
                self.openPage(page)
            }
        } else {
            openPage(page)
        }
    }

    private func delete(_ recording: NoteRecording) {
        RecordingActions.confirmDelete(recording, from: self) { [weak self] in
            guard let self, self.activeID == recording.id else { return }
            self.player.stop()
            self.activeID = nil
        }
    }

    private func share(_ recording: NoteRecording, sourceItem: UIPopoverPresentationControllerSourceItem?) {
        RecordingActions.share(recording, noteTitle: noteTitle(), from: self, sourceItem: sourceItem)
    }

    // MARK: UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { recordings.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: RecordingCell.reuseID, for: indexPath) as! RecordingCell
        let recording = recordings[indexPath.row]
        let active = recording.id == activeID && player.isLoaded
        cell.configure(
            recording: recording,
            status: RecordingInsights.shared.statusLabel(for: recording),
            isActive: active,
            isPlaying: active && player.isPlaying,
            current: active ? player.currentTime : 0,
            duration: active ? player.duration : recording.duration
        )
        cell.onPlay = { [weak self] in self?.togglePlay(recording) }
        cell.onInfo = { [weak self] in self?.openDetail(recording) }
        cell.onSeek = { [weak self] time in self?.player.seek(to: time) }
        cell.onSkip = { [weak self] delta in self?.player.skip(by: delta) }
        cell.onOpenPage = { [weak self] in self?.openRecordedPage(recording.pageIndex) }
        cell.onShare = { [weak self] view in self?.share(recording, sourceItem: view) }
        cell.onDelete = { [weak self] in self?.delete(recording) }
        return cell
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        recordings.isEmpty ? nil : "録音は、このノートを開いていないときも続きます。行を押すと再生します。"
    }

    // MARK: UITableViewDelegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        togglePlay(recordings[indexPath.row])
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let recording = recordings[indexPath.row]
        let delete = UIContextualAction(style: .destructive, title: "削除") { [weak self] _, _, done in
            self?.delete(recording)
            done(false)
        }
        delete.image = UIImage(systemName: "trash")
        let rename = UIContextualAction(style: .normal, title: "名前を変更") { [weak self] _, _, done in
            if let self { RecordingActions.rename(recording, from: self) }
            done(true)
        }
        rename.image = UIImage(systemName: "pencil")
        let config = UISwipeActionsConfiguration(actions: [delete, rename])
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        let recording = recordings[indexPath.row]
        let playing = recording.id == activeID && player.isPlaying
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let sourceView = tableView.cellForRow(at: indexPath)
            return UIMenu(children: [
                UIAction(title: playing ? "一時停止" : "再生", image: UIImage(systemName: playing ? "pause" : "play")) { [weak self] _ in
                    self?.togglePlay(recording)
                },
                UIAction(title: "要約・文字起こし", image: UIImage(systemName: "text.quote")) { [weak self] _ in
                    self?.openDetail(recording)
                },
                UIAction(title: "録音したページを開く", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    self?.openRecordedPage(recording.pageIndex)
                },
                UIMenu(options: .displayInline, children: [
                    UIAction(title: "名前を変更", image: UIImage(systemName: "pencil")) { [weak self] _ in
                        guard let self else { return }
                        RecordingActions.rename(recording, from: self)
                    },
                    UIAction(title: "書き出す", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                        self?.share(recording, sourceItem: sourceView)
                    },
                ]),
                UIAction(title: "削除", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.delete(recording)
                },
            ])
        }
    }
}
