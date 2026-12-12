import UIKit

/// 開いているノートの目次の司令塔（今のアプリの toc_coordinator.dart）。編集画面が1つ持つ。
///
/// - 目次の画面（`TocPanelViewController`）を出し、その頼み（開く・名前の変更・削除・章を分ける・まとめる・作る）を
///   ノートに当てて、編集画面へ渡す（`commit`）。目次の画面での直しは、その画面の「元に戻す」で戻せる。
/// - ページの文字は、ノート内検索と同じ `PageTextIndex`（端末の中の読み取り）から使う。目次を開いた時、
///   まだ読んでいないページを読み、読み終えたら増えたページの分だけ目次に足す。
/// - AI の口（`ask`、渡されなければ `TocAI.defaultAsk()`）があれば章にまとめる。AI の設定が無ければ、規則の見出しだけで作る。
@MainActor
final class TocController: TocPanelDelegate {
    /// AI に頼む口。nil ならアプリの AI の設定（`TocAI.defaultAsk()`）を使い、それも無ければ規則の見出しだけ。
    var ask: TocAsk?

    private let textIndex: PageTextIndex?
    private let document: () -> StudyDocument
    private let commit: (StudyDocument) -> Void
    private let openPage: (Int) -> Void

    private weak var panel: TocPanelViewController?
    private var currentIndex = 0
    private(set) var isBuilding = false
    /// 直近の作成で、AI が使えず規則の目次にした理由（あれば）。
    private(set) var lastError: String?
    private var reading: (done: Int, total: Int)?

    /// - Parameters:
    ///   - textIndex: ページの文字の読み取り（編集画面がノート内検索に使っているもの）。nil なら保存された文字だけ。
    ///   - document: いまのノート（呼ぶたびに最新を返す）。
    ///   - commit: 直したノートを編集画面へ渡す（保存の予定まで編集画面がする）。
    ///   - openPage: そのページへスクロールする。
    init(
        textIndex: PageTextIndex?,
        document: @escaping () -> StudyDocument,
        commit: @escaping (StudyDocument) -> Void,
        openPage: @escaping (Int) -> Void
    ) {
        self.textIndex = textIndex
        self.document = document
        self.commit = commit
        self.openPage = openPage
    }

    // MARK: 出す

    /// 目次を出す。`sourceItem` があれば iPad は吹き出し（狭い画面は下からのシート）、無ければシート。
    func present(from presenter: UIViewController, currentIndex: Int, sourceItem: (any UIPopoverPresentationControllerSourceItem)? = nil) {
        self.currentIndex = currentIndex
        let panel = TocPanelViewController(document: document(), currentIndex: currentIndex)
        panel.delegate = self
        self.panel = panel
        let nav = panel.embeddedInNavigation()
        let sheet: UISheetPresentationController?
        if let sourceItem {
            nav.modalPresentationStyle = .popover
            nav.popoverPresentationController?.sourceItem = sourceItem
            sheet = nav.popoverPresentationController?.adaptiveSheetPresentationController
        } else {
            nav.modalPresentationStyle = .pageSheet
            sheet = nav.sheetPresentationController
        }
        sheet?.detents = [.medium(), .large()]
        sheet?.prefersGrabberVisible = true
        sheet?.prefersScrollingExpandsWhenScrolledToEdge = false
        presenter.present(nav, animated: true)
        updateStatus()
        startCollecting()
    }

    /// 「ページへ移動」（⌥⌘G）を出す。
    func presentGoToPage(from presenter: UIViewController, currentIndex: Int) {
        let count = document().pages.count
        guard count > 0 else { return }
        let alert = GoToPagePrompt.make(pageCount: count, currentIndex: currentIndex) { [weak self] index in
            self?.openPage(index)
        }
        presenter.present(alert, animated: true)
    }

    /// ノートが外で変わった時（ページの追加・削除、元に戻すなど）に呼ぶ。出ている目次を直す。
    func documentDidChange(currentIndex: Int? = nil) {
        if let currentIndex { self.currentIndex = currentIndex }
        refresh()
    }

    // MARK: 文字を集める・作る

    /// まだ読んでいないページの文字を、端末の中で読み始める（読み終えたら、増えたページの分だけ目次に足す）。
    func startCollecting() {
        guard let textIndex else { return }
        let pages = document().pages
        guard !textIndex.pending(pages).isEmpty else { return }
        reading = (0, textIndex.pending(pages).count)
        updateStatus()
        textIndex.index(pages, progress: { [weak self] done, total in
            guard let self else { return }
            reading = (done, total)
            updateStatus()
        }, completion: { [weak self] in
            self?.collectingFinished()
        })
    }

    private func collectingFinished() {
        reading = nil
        let doc = document()
        if doc.tocMeta != nil, TocBuilder.hasNewPages(doc, layouts: layouts(for: doc)) {
            build(regenerate: false)
        }
        updateStatus()
    }

    private func layouts(for doc: StudyDocument) -> [String: PageTextLayout] {
        textIndex?.cachedLayouts(for: doc.pages) ?? [:]
    }

    /// 目次を作る。`regenerate` なら全ページを調べ直す（本人が直した章・消した章の記録は残る）。
    func build(regenerate: Bool) {
        guard !isBuilding else { return }
        let doc = document()
        let layouts = self.layouts(for: doc)
        guard let plan = TocBuilder.plan(for: doc, layouts: layouts, regenerate: regenerate) else {
            if doc.tocMeta == nil {
                var updated = doc
                TocBuilder.buildWithRules(&updated, layouts: layouts, regenerate: false)
                commit(updated)
            }
            if regenerate { startCollecting() }
            refresh()
            return
        }
        // 外から口を渡されていなければ、アプリの AI の設定を使う（設定が無ければ規則の見出しだけ）。
        guard let ask = ask ?? TocAI.defaultAsk() else {
            var updated = doc
            TocBuilder.apply(TocBuilder.generateWithRules(plan), plan: plan, to: &updated)
            lastError = nil
            commit(updated)
            if regenerate { startCollecting() }
            refresh()
            return
        }
        isBuilding = true
        updateStatus()
        Task { @MainActor [weak self] in
            let generated = await TocBuilder.generate(plan, ask: ask)
            guard let self else { return }
            // AI を待つ間に変わった内容（章の名前など）に混ぜる。
            var updated = document()
            TocBuilder.apply(generated, plan: plan, to: &updated)
            lastError = generated.error
            isBuilding = false
            commit(updated)
            if regenerate { startCollecting() }
            refresh()
        }
    }

    private func statusText() -> String? {
        if isBuilding { return "目次を作っています…" }
        if let reading, reading.total > 0 { return "ページの文字を読んでいます \(reading.done) / \(reading.total)" }
        if lastError != nil, !document().toc.isEmpty { return "AIが使えなかったので、見出しだけで作りました" }
        return nil
    }

    private func updateStatus() {
        panel?.setStatus(statusText(), busy: isBuilding || reading != nil)
    }

    private func refresh() {
        guard let panel else { return }
        panel.reload(document(), currentIndex: currentIndex)
        updateStatus()
    }

    // MARK: 直す（元に戻せる）

    /// しおり・目次・目次の記録だけを写したもの（元に戻す・やり直すで入れ替える）。
    private struct TocSnapshot: Equatable, Sendable {
        var outline: FlutterJSON?
        var toc: FlutterJSON?
        var meta: FlutterJSON?

        init(_ doc: StudyDocument) {
            outline = doc.extra["outline"]
            toc = doc.extra["toc"]
            meta = doc.extra["tocMeta"]
        }

        func apply(to doc: inout StudyDocument) {
            doc.extra["outline"] = outline
            doc.extra["toc"] = toc
            doc.extra["tocMeta"] = meta
        }
    }

    private func edit(_ actionName: String, _ change: (inout StudyDocument) -> Void) {
        var doc = document()
        let before = TocSnapshot(doc)
        change(&doc)
        let after = TocSnapshot(doc)
        guard before != after else { return }
        commit(doc)
        registerUndo(actionName, restoring: before, redo: after)
        refresh()
    }

    private func registerUndo(_ actionName: String, restoring snapshot: TocSnapshot, redo: TocSnapshot) {
        guard let undo = panel?.editUndoManager else { return }
        undo.registerUndo(withTarget: self) { target in
            target.restore(actionName, snapshot: snapshot, redo: redo)
        }
        undo.setActionName(actionName)
    }

    private func restore(_ actionName: String, snapshot: TocSnapshot, redo: TocSnapshot) {
        var doc = document()
        snapshot.apply(to: &doc)
        commit(doc)
        registerUndo(actionName, restoring: redo, redo: snapshot)
        refresh()
    }

    // MARK: TocPanelDelegate

    func tocPanel(_ panel: TocPanelViewController, openPageAt index: Int) {
        currentIndex = index
        panel.dismiss(animated: true)
        openPage(index)
    }

    func tocPanel(_ panel: TocPanelViewController, renameBookmark id: String, to title: String) {
        edit("しおりの名前の変更") { $0.renameBookmark(id: id, to: title) }
    }

    func tocPanel(_ panel: TocPanelViewController, deleteBookmark id: String) {
        edit("しおりの削除") { $0.removeBookmark(id: id) }
    }

    func tocPanel(_ panel: TocPanelViewController, addBookmarkForPageAt index: Int, title: String) {
        edit("しおりの登録") { doc in
            guard doc.pages.indices.contains(index) else { return }
            doc.addBookmark(pageID: doc.pages[index].id, title: title)
        }
    }

    func tocPanel(_ panel: TocPanelViewController, renameChapter id: String, to title: String) {
        edit("章の名前の変更") { $0.renameToc(id: id, to: title) }
    }

    func tocPanel(_ panel: TocPanelViewController, deleteChapter id: String) {
        edit("章の削除") { $0.removeToc(id: id) }
    }

    func tocPanel(_ panel: TocPanelViewController, splitChapterAtPage index: Int, title: String) {
        edit("章を分ける") { $0.splitToc(atPage: index, title: title) }
    }

    func tocPanel(_ panel: TocPanelViewController, mergeChapterWithNext id: String) {
        edit("章をまとめる") { $0.mergeTocWithNext(id: id) }
    }

    func tocPanel(_ panel: TocPanelViewController, build regenerate: Bool) {
        if regenerate { lastError = nil }
        build(regenerate: regenerate)
    }
}
