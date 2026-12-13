import UIKit

// 編集画面の、フリーボード（ページの外に広げる・無限フリーボード）とレイヤーの入口。
// - 「ページ」の長押しに「フリーボード」（広げる割合・無限に広げる）と「レイヤー…」を足す（今のアプリの
//   ページ周囲の拡張・ページのレイヤーのシートと同じ設定）。どちらも1ページずつ・元に戻せる。
// - 無限フリーボードのページは、書いたものが端に近づいたら、その向きへ広げる（今のアプリの growBoardFor）。
//   広げるのは元に戻す履歴に入れない（今のアプリと同じ）。描いている・打っている間は待つ。
// 計算は Model/PageBoard.swift・Model/PageLayers.swift、絵への当て方は Canvas/PageCanvasView+Board.swift。

@MainActor
final class PageBoardController {
    private weak var editor: NoteEditorViewController?
    private var growTask: Task<Void, Never>?
    /// 広げるまでに待つ時間（書き終わって少し置いてから）。
    private static let growDelay: UInt64 = 700_000_000

    init(editor: NoteEditorViewController) {
        self.editor = editor
    }

    // MARK: 「ページ」の長押し

    func menuElements() -> [UIMenuElement] {
        guard let editor, let view = editor.mostVisiblePage(),
              let page = editor.document.pages.first(where: { $0.id == view.pageID }) else { return [] }
        let pageID = page.id
        let board = page.freeboard
        let none = UIAction(title: "広げない", state: board.expansion <= 0 ? .on : .off) { [weak self] _ in
            self?.setExpansion(0, pageID: pageID)
        }
        let choices = PageFreeboard.expansionChoices.map { value in
            UIAction(title: "四方へ \(Int((value * 100).rounded()))%",
                     state: abs(board.expansion - value) < 0.005 ? .on : .off) { [weak self] _ in
                self?.setExpansion(value, pageID: pageID)
            }
        }
        let infinite = UIAction(
            title: "無限に広げる", subtitle: "書いたところが端に近づくと、その向きへ広がる",
            image: UIImage(systemName: "infinity"), state: board.infinite ? .on : .off
        ) { [weak self] _ in
            self?.setInfinite(!board.infinite, pageID: pageID)
        }
        let summary: String
        if board.infinite {
            summary = "無限"
        } else if board.expansion > 0 {
            summary = "\(Int((board.expansion * 100).rounded()))% 拡張中"
        } else {
            summary = "オフ"
        }
        let freeboardMenu = UIMenu(
            title: "フリーボード", subtitle: summary, image: UIImage(systemName: "arrow.up.left.and.arrow.down.right"),
            children: [
                UIMenu(title: "ページの外に広げる", options: [.displayInline, .singleSelection], children: [none] + choices),
                UIMenu(options: .displayInline, children: [infinite]),
            ]
        )
        let layers = UIAction(title: "レイヤー…", image: UIImage(systemName: "square.3.layers.3d")) { [weak self] _ in
            self?.presentLayers(pageID: pageID)
        }
        return [UIMenu(options: .displayInline, children: [freeboardMenu, layers])]
    }

    private func setExpansion(_ value: Double, pageID: String) {
        changePage(pageID: pageID, actionName: "フリーボードの設定") { page in
            var board = page.freeboard
            board.expansion = min(max(value, 0), 1)
            page.freeboard = board
        }
    }

    private func setInfinite(_ on: Bool, pageID: String) {
        changePage(pageID: pageID, actionName: "フリーボードの設定") { page in
            var board = page.freeboard
            board.infinite = on
            page.freeboard = board
        }
        if on { scheduleGrow() }
    }

    /// 1ページを変える（元に戻せる）。
    private func changePage(pageID: String, actionName: String, _ change: (inout StudyPage) -> Void) {
        editor?.changePages(actionName: actionName) { document in
            guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
            change(&document.pages[index])
        }
    }

    // MARK: 無限フリーボード

    /// ノートが変わった時（少し待ってから、無限フリーボードのページを広げるか確かめる）。
    func documentDidChange() {
        guard let editor, editor.document.pages.contains(where: { $0.freeboard.infinite }) else { return }
        scheduleGrow()
    }

    private func scheduleGrow() {
        growTask?.cancel()
        growTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.growDelay)
            guard !Task.isCancelled else { return }
            self?.growIfNeeded()
        }
    }

    /// 書いたものが端に近いページを広げる。描いている・打っている間は、もう少し待つ。
    private func growIfNeeded() {
        guard let editor else { return }
        if editor.pageViews.contains(where: { $0.isDrawing || $0.textLayer.isEditing }) {
            scheduleGrow()
            return
        }
        for page in editor.document.pages {
            let board = page.freeboard
            guard board.infinite, let content = PageContentBounds.of(page),
                  let next = board.grown(for: content, imageWidth: page.imageWidth, imageHeight: page.imageHeight) else { continue }
            editor.changePageSettingsWithoutUndo(pageID: page.id) { $0.freeboard = next }
        }
    }

    // MARK: レイヤー

    func presentLayers(pageID: String) {
        guard let editor else { return }
        let source = LayerPanelViewController.Source(
            settings: { [weak editor] in
                editor?.document.pages.first(where: { $0.id == pageID })?.layerSettings
            },
            strokeCount: { [weak editor] layerID in
                guard let page = editor?.document.pages.first(where: { $0.id == pageID }) else { return 0 }
                return page.layerSettings.strokes(page.strokes, inLayer: layerID).count
            },
            apply: { [weak self] actionName, change in
                self?.changePage(pageID: pageID, actionName: actionName, change)
            }
        )
        let panel = LayerPanelViewController(source: source)
        let navigation = UINavigationController(rootViewController: panel)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        editor.present(navigation, animated: true)
    }
}
