import UIKit

/// 編集画面のツールバーに置く2つのボタン（今のアプリの ToolbarItem.record と ToolbarItem.recordings）。
///
/// - `recordItem`: マイク。押すと録音を始める。録音中は赤い停止ボタンになり、このノートの録音なら経過時間も出す
///   （別のノートで録音中でも、ここから止められる）。
/// - `recordingsItem`: 波形。録音の一覧（再生・名前の変更・削除・書き出し・要約と文字起こし）を吹き出しで出す。
///
/// 編集画面が持っておく（`let recordingItems = RecordingToolbarItems(...)`）。
@MainActor
final class RecordingToolbarItems: NSObject {
    let recordItem: UIBarButtonItem
    let recordingsItem: UIBarButtonItem

    private let docID: String
    private weak var presenter: UIViewController?
    private let noteTitle: @MainActor () -> String
    private let currentPageIndex: @MainActor () -> Int
    private let openPage: @MainActor (Int) -> Void
    private let addToNote: (@MainActor (String, String) -> Void)?
    private let recordButton: UIButton
    private var lastShownSecond = -1

    /// - Parameters:
    ///   - docID: 開いているノートの id。
    ///   - presenter: 吹き出し・知らせを出す画面（編集画面）。
    ///   - noteTitle: ノートの題（書き出すファイル名に使う）。
    ///   - currentPageIndex: 今見ているページ（0始まり）。録音に「何ページで録音」として残す。
    ///   - openPage: そのページへ移る（「録音したページを開く」）。
    ///   - addToNote: 文字起こし・要約をノートに加える（題, 文章）。まだ無ければ nil でよい。
    init(
        docID: String,
        presenter: UIViewController,
        noteTitle: @escaping @MainActor () -> String,
        currentPageIndex: @escaping @MainActor () -> Int,
        openPage: @escaping @MainActor (Int) -> Void,
        addToNote: (@MainActor (String, String) -> Void)? = nil
    ) {
        self.docID = docID
        self.presenter = presenter
        self.noteTitle = noteTitle
        self.currentPageIndex = currentPageIndex
        self.openPage = openPage
        self.addToNote = addToNote
        let button = UIButton(type: .system)
        recordButton = button
        recordItem = UIBarButtonItem(customView: button)
        recordingsItem = UIBarButtonItem(image: UIImage(systemName: "waveform"), primaryAction: nil, menu: nil)
        super.init()

        var config = UIButton.Configuration.plain()
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var updated = attributes
            updated.font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
            return updated
        }
        recordButton.configuration = config
        recordButton.addAction(UIAction { [weak self] _ in self?.toggleRecording() }, for: .primaryActionTriggered)
        recordItem.accessibilityIdentifier = "record"

        recordingsItem.primaryAction = UIAction(title: "録音の一覧", image: UIImage(systemName: "waveform")) { [weak self] _ in
            self?.showRecordings()
        }
        recordingsItem.accessibilityIdentifier = "recordings"

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(recorderChanged), name: NoteRecorder.stateDidChange, object: nil)
        center.addObserver(self, selector: #selector(recorderTicked), name: NoteRecorder.didTick, object: nil)
        update()
    }

    // MARK: 操作

    /// 録音していなければ始め、録音中なら止めて保存する。
    func toggleRecording() {
        guard let presenter else { return }
        if NoteRecorder.shared.isRecording {
            RecordingActions.stopRecording(toastIn: presenter.view)
        } else {
            RecordingActions.startRecording(docID: docID, pageIndex: currentPageIndex(), from: presenter)
        }
    }

    /// 録音の一覧を出す（iPad は吹き出し、iPhone は下からのシート）。
    /// sourceItem: 吹き出しの出どころ（録音のボタンをバーに出していない時は「⋯」など）。
    func showRecordings(sourceItem: UIBarButtonItem? = nil) {
        guard let presenter else { return }
        let list = RecordingsViewController(
            docID: docID,
            noteTitle: noteTitle,
            currentPageIndex: currentPageIndex,
            openPage: openPage,
            addToNote: addToNote
        )
        let nav = UINavigationController(rootViewController: list)
        nav.modalPresentationStyle = .popover
        if let popover = nav.popoverPresentationController {
            popover.sourceItem = sourceItem ?? recordingsItem
            let sheet = popover.adaptiveSheetPresentationController
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        presenter.present(nav, animated: true)
    }

    // MARK: 見た目

    @objc private func recorderChanged() {
        lastShownSecond = -1
        update()
    }

    @objc private func recorderTicked() {
        // 経過時間は1秒ごとにだけ描き直す。
        let second = Int(NoteRecorder.shared.elapsed)
        guard second != lastShownSecond else { return }
        lastShownSecond = second
        update()
    }

    private func update() {
        let recorder = NoteRecorder.shared
        var config = recordButton.configuration ?? .plain()
        if recorder.isRecording {
            let here = recorder.recordingDocID == docID
            config.image = UIImage(systemName: recorder.isPaused ? "pause.circle.fill" : "stop.circle.fill")
            config.baseForegroundColor = .systemRed
            config.title = here ? NoteRecording.format(recorder.elapsed) : nil
            recordButton.accessibilityLabel = "録音を止める"
            recordButton.accessibilityValue = here
                ? "録音中 \(NoteRecording.format(recorder.elapsed))"
                : "別のノートで録音中"
        } else {
            config.image = UIImage(systemName: "mic")
            config.baseForegroundColor = nil
            config.title = nil
            recordButton.accessibilityLabel = "録音を開始"
            recordButton.accessibilityValue = nil
        }
        recordButton.configuration = config
        recordButton.sizeToFit()
    }
}
