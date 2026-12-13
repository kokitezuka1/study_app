import UIKit

/// 共有されたものを取り込む流れをまとめる（今のアプリの IosIntegrationService ＋ 画面側の受け取り）。
///
/// - App Group の受信箱（Share Extension が置いたもの）: 前面に来たとき・`printnote://` で開かれたときに読み直す。
/// - アプリに直接渡されたファイル（`onOpenURL` の file URL）: 写してから取り込む。
/// 同じ項目を2回取り込まないよう、取り込み中の id を覚える。取り込めた項目だけを受信箱から消し、
/// 取り込めなかった項目は残す（次に開いたときにもう一度試す）。
@MainActor
final class SharedImportCoordinator {
    static let shared = SharedImportCoordinator()
    /// 今のアプリと同じ URL の形（printnote://...）。
    static let urlScheme = "printnote"

    private var store: DocumentStore?
    private var onImported: (@MainActor (SharedImportResult) -> Void)?
    /// クイックアクション（ホーム画面・ウィジェット）を受け取る。
    var onQuickAction: (@MainActor (SharedQuickAction) -> Void)?
    private let inbox: SharedInboxStore?
    private var inFlight: Set<String> = []
    private var running = false
    private var requested = false

    init(inbox: SharedInboxStore? = SharedInboxStore()) {
        self.inbox = inbox
    }

    /// 起動時に1回。取り込めたら `onImported`（画面に出すのは `presentResult` を使う）。
    func configure(store: DocumentStore, onImported: @escaping @MainActor (SharedImportResult) -> Void) {
        self.store = store
        self.onImported = onImported
        refreshPending()
    }

    /// `onOpenURL` / `application(_:open:)` に渡された URL。処理したら true。
    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        if url.isFileURL {
            // 元データの zip（今のアプリの書き出し）は、ノートとして取り込む（同じノートの確かめ・終わりの知らせつき）。
            if url.pathExtension.lowercased() == "zip", let split = NotesWindowRouter.shared.activeSplit() {
                NoteArchiveImportFlow.start(urls: [url], library: split.library, presenter: split.currentNavigation,
                                            folder: "") { [weak split] id in
                    split?.openNote(id: id)
                }
                return true
            }
            importFiles([url])
            return true
        }
        if url.scheme?.lowercased() == Self.urlScheme {
            refreshPending()
            return true
        }
        return false
    }

    /// 受信箱とクイックアクションを読み直す（前面に戻ったとき・起動直後）。
    func refreshPending() {
        if let action = inbox?.takePendingQuickAction() { onQuickAction?(action) }
        refreshInbox()
    }

    /// ファイルを取り込む（ファイルアプリから・ドラッグで渡されたものなど）。
    func importFiles(_ urls: [URL], destinationDocumentId: String? = nil) {
        guard let store else { return }
        let items = urls.compactMap { try? SharedIncomingFiles.stage($0, destinationDocumentId: destinationDocumentId) }
        guard !items.isEmpty else { return }
        Task {
            let result = await SharedContentImporter.importBatch(items, into: store)
            SharedIncomingFiles.remove(items)
            onImported?(result)
        }
    }

    private func refreshInbox() {
        guard let inbox, store != nil else { return }
        requested = true
        guard !running else { return }
        running = true
        Task {
            while requested {
                requested = false
                let items = inbox.pendingItems().filter { !inFlight.contains($0.id) }
                guard !items.isEmpty, let store = self.store else { continue }
                items.forEach { inFlight.insert($0.id) }
                // まとまり（batchId）ごとに1冊へ。
                var batches: [[SharedInboxItem]] = []
                for item in items {
                    if let index = batches.firstIndex(where: { $0.first?.batchId == item.batchId }) {
                        batches[index].append(item)
                    } else {
                        batches.append([item])
                    }
                }
                for batch in batches {
                    let result = await SharedContentImporter.importBatch(batch, into: store)
                    inbox.complete(ids: result.completedItemIds)
                    // 取り込めなかったものは、次回の読み直しの対象に戻す。
                    batch.forEach { inFlight.remove($0.id) }
                    onImported?(result)
                }
            }
            running = false
        }
    }

    /// 結果を知らせる。ページを足したノートを開くボタン付き。何も無ければ何もしない。
    static func presentResult(_ result: SharedImportResult, from presenter: UIViewController, open: @escaping @MainActor (StudyDocument) -> Void) {
        var lines: [String] = []
        if let document = result.document {
            lines.append(result.createdNewDocument
                ? "「\(document.title)」を作り、\(result.addedPageCount)ページ取り込みました。"
                : "「\(document.title)」に\(result.addedPageCount)ページ足しました。")
        }
        lines += result.failures.map(\.message)
        guard !lines.isEmpty else { return }
        let alert = UIAlertController(
            title: result.document == nil ? "取り込めませんでした" : "共有から取り込みました",
            message: lines.joined(separator: "\n"),
            preferredStyle: .alert
        )
        if let document = result.document {
            alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
            let openAction = UIAlertAction(title: "開く", style: .default) { _ in open(document) }
            alert.addAction(openAction)
            alert.preferredAction = openAction
        } else {
            alert.addAction(UIAlertAction(title: "OK", style: .default))
        }
        var top = presenter
        while let next = top.presentedViewController { top = next }
        top.present(alert, animated: true)
    }
}
