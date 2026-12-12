import Foundation
import UIKit

/// 履歴の入口（編集画面・一覧からつなぐ所）。
@MainActor
enum NoteHistory {
    private static var stores: [String: NoteHistoryStore] = [:]

    /// ノートの保存先ごとに1つの履歴（`<notes>/history`）。同じ保存先なら同じものを返す。
    static func store(for documentStore: DocumentStore) -> NoteHistoryStore {
        let key = documentStore.directory.standardizedFileURL.path
        if let existing = stores[key] { return existing }
        let store = NoteHistoryStore(
            directory: documentStore.directory.appendingPathComponent("history", isDirectory: true),
            notesDirectory: documentStore.directory
        )
        stores[key] = store
        return store
    }

    /// 履歴の画面（シート）。行をタップすると中身を見て、「復元」で戻す。
    /// - currentDocument: 今の編集中のノート（「復元前」・「今の状態を保存」に使う）。
    /// - onRestore: 戻したノート。編集画面で中身を入れ替えて保存を予定する。
    static func makeViewController(
        documentStore: DocumentStore,
        currentDocument: @escaping @MainActor () -> StudyDocument,
        onRestore: @escaping @MainActor (StudyDocument) -> Void
    ) -> UIViewController {
        NoteHistoryViewController.make(documentStore: documentStore, currentDocument: currentDocument, onRestore: onRestore)
    }

    /// 編集画面の「…」メニューに入れる2つ（履歴に保存・履歴から復元）。
    static func menuElements(
        documentStore: DocumentStore,
        presenter: UIViewController,
        currentDocument: @escaping @MainActor () -> StudyDocument,
        onRestore: @escaping @MainActor (StudyDocument) -> Void
    ) -> [UIMenuElement] {
        [
            UIAction(title: "履歴に保存", image: UIImage(systemName: "clock.badge.checkmark")) { [weak presenter] _ in
                guard let presenter else { return }
                saveNow(documentStore: documentStore, document: currentDocument(), presenter: presenter)
            },
            UIAction(title: "履歴から復元…", image: UIImage(systemName: "clock.arrow.circlepath")) { [weak presenter] _ in
                guard let presenter else { return }
                let controller = makeViewController(documentStore: documentStore, currentDocument: currentDocument, onRestore: onRestore)
                presenter.present(controller, animated: true)
            },
        ]
    }

    /// 今の状態を「手動で保存」として残し、短く知らせる。
    static func saveNow(documentStore: DocumentStore, document: StudyDocument, presenter: UIViewController) {
        store(for: documentStore).saveInBackground(document, label: NoteVersionLabel.manual) { [weak presenter] version in
            guard let presenter, presenter.presentedViewController == nil else { return }
            let alert = UIAlertController(
                title: version == nil ? "保存できませんでした" : "履歴に保存しました",
                message: version == nil ? nil : "今のノートを履歴バージョンに保存しました。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            presenter.present(alert, animated: true)
        }
    }

    /// 日付の見せ方（例: 2026/12/12 15:04）。
    static func dateText(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }
}

/// 開いてから少したって、書いていない時に「自動保存」（1日1回）をする。今のアプリと同じ:
/// 開いて20秒後。書いている最中なら10秒ずつ待つ（最大10回）。
@MainActor
final class NoteHistoryAutoSaver {
    static let firstDelay: TimeInterval = 20
    static let retryDelay: TimeInterval = 10
    static let maxRetries = 10

    private let history: NoteHistoryStore
    private let document: @MainActor () -> StudyDocument?
    private let isBusy: @MainActor () -> Bool
    private var task: Task<Void, Never>?

    /// - document: 今のノート（画面が閉じていれば nil）。
    /// - isBusy: 書いている・消している最中か。
    init(history: NoteHistoryStore, document: @escaping @MainActor () -> StudyDocument?, isBusy: @escaping @MainActor () -> Bool = { false }) {
        self.history = history
        self.document = document
        self.isBusy = isBusy
    }

    func start() {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(NoteHistoryAutoSaver.firstDelay * 1_000_000_000))
            var attempt = 0
            while attempt < NoteHistoryAutoSaver.maxRetries {
                guard !Task.isCancelled, let busy = self?.isBusy() else { return }
                if !busy { break }
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(NoteHistoryAutoSaver.retryDelay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, let current = self.document() else { return }
            self.history.autoSaveIfStaleInBackground(current)
        }
    }

    /// 画面を閉じる時に止める。
    func cancel() {
        task?.cancel()
        task = nil
    }
}
