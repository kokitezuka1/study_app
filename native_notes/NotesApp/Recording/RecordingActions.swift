import UIKit

/// 録音の一覧と詳しい画面で共通の操作（名前の変更・削除・書き出し・始める）。
@MainActor
enum RecordingActions {
    /// 名前の変更（空にすると日付の表示に戻る）。
    static func rename(_ recording: NoteRecording, from presenter: UIViewController, store storeOverride: RecordingStore? = nil) {
        let store = storeOverride ?? .shared
        let alert = UIAlertController(title: "名前を変更", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = recording.title
            field.placeholder = NoteRecording.shortDate(recording.startedAt)
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak alert] _ in
            store.rename(id: recording.id, to: alert?.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }

    /// 削除の確認（今のアプリと同じ文）。消したら `deleted` を呼ぶ。
    static func confirmDelete(
        _ recording: NoteRecording,
        from presenter: UIViewController,
        store storeOverride: RecordingStore? = nil,
        deleted: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        let store = storeOverride ?? .shared
        let alert = UIAlertController(title: "録音を削除", message: "この録音を削除しますか？元に戻せません。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel))
        alert.addAction(UIAlertAction(title: "削除", style: .destructive) { _ in
            store.delete(recording)
            deleted()
        })
        presenter.present(alert, animated: true)
    }

    /// 音声ファイルを書き出す（共有シート）。ファイル名はノートの題と日時。
    static func share(
        _ recording: NoteRecording,
        noteTitle: String,
        from presenter: UIViewController,
        sourceItem: UIPopoverPresentationControllerSourceItem?,
        store storeOverride: RecordingStore? = nil
    ) {
        let store = storeOverride ?? .shared
        Task { @MainActor in
            do {
                let source = try await store.ensureLocalFile(recording)
                let url = try exportCopy(of: source, named: RecordingExportName.fileName(for: recording, noteTitle: noteTitle))
                let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                if let popover = sheet.popoverPresentationController {
                    if let sourceItem {
                        popover.sourceItem = sourceItem
                    } else {
                        popover.sourceView = presenter.view
                        popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                    }
                }
                presenter.present(sheet, animated: true)
            } catch {
                showError(error.localizedDescription, from: presenter)
            }
        }
    }

    /// 共有用に、分かりやすい名前で一時フォルダへ写す。
    static func exportCopy(of source: URL, named fileName: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RecordingExport", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(fileName)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    /// 録音を始める。マイクが使えなければ、設定アプリへの案内を出す。
    static func startRecording(docID: String, pageIndex: Int, from presenter: UIViewController) {
        Task { @MainActor in
            do {
                try await NoteRecorder.shared.start(docID: docID, pageIndex: pageIndex)
            } catch NoteRecorder.StartError.permissionDenied {
                let alert = UIAlertController(
                    title: "マイクを使えません",
                    message: "設定アプリで、このアプリのマイクの使用を許可してください。",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
                alert.addAction(UIAlertAction(title: "設定を開く", style: .default) { _ in
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                })
                presenter.present(alert, animated: true)
            } catch {
                showError(error.localizedDescription, from: presenter)
            }
        }
    }

    /// 録音を止めて保存し、短い知らせを出す。
    static func stopRecording(toastIn view: UIView?) {
        guard let saved = NoteRecorder.shared.stop() else { return }
        let auto = RecordingInsights.shared.auto
        let message = "録音を保存しました（\(NoteRecording.format(saved.duration))）" + (auto ? "。文字起こしを始めます" : "")
        if let view { RecordingToast.show(message, in: view) }
    }

    static func showError(_ message: String, from presenter: UIViewController) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter.present(alert, animated: true)
    }
}

/// 画面の下に少しだけ出る知らせ（今のアプリの SnackBar の代わり）。
@MainActor
enum RecordingToast {
    static func show(_ message: String, in view: UIView, duration: TimeInterval = 2.5) {
        let label = PaddedLabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.textAlignment = .center
        label.backgroundColor = .secondarySystemBackground
        label.layer.cornerRadius = 18
        label.layer.cornerCurve = .continuous
        label.layer.masksToBounds = true
        label.alpha = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        label.accessibilityTraits = .staticText
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
        UIAccessibility.post(notification: .announcement, argument: message)
        UIView.animate(withDuration: 0.25) { label.alpha = 1 }
        UIView.animate(withDuration: 0.3, delay: duration, options: []) {
            label.alpha = 0
        } completion: { _ in
            label.removeFromSuperview()
        }
    }

    private final class PaddedLabel: UILabel {
        private let insets = UIEdgeInsets(top: 9, left: 18, bottom: 9, right: 18)

        override func drawText(in rect: CGRect) {
            super.drawText(in: rect.inset(by: insets))
        }

        override var intrinsicContentSize: CGSize {
            let size = super.intrinsicContentSize
            return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
        }
    }
}
