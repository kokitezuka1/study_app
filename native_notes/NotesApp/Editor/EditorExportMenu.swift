import UIKit

// 編集画面の「書き出す」（題名のメニュー。Pages・Numbers の「書き出す」と同じ場所）。
// 中身は本棚のノートの長押し「書き出す」と同じ3つ（Library/LibraryActions.swift）。
// 書き出しの設定のシートは、いま見ているページを「このページ」として選べる（Library/NoteExportCoordinator.swift）。
// 区切りは増やさない（題名のメニューの、履歴・ロックと同じまとまりに1つの中のメニューとして置く。docs/DESIGN-RULES.md）。

extension NoteEditorViewController {
    /// 題名のメニューの「書き出す」。
    func exportMenu() -> UIMenu {
        let hasPages = !document.pages.isEmpty
        let pageAttributes: UIMenuElement.Attributes = hasPages ? [] : .disabled
        let children: [UIMenuElement] = [
            UIAction(title: "PDFで書き出す", image: UIImage(systemName: "doc.richtext"), attributes: pageAttributes) { [weak self] _ in
                guard let self else { return }
                self.prepareForExport()
                self.noteExporter.export(ids: [self.document.id], anchor: self.exportAnchor)
            },
            UIAction(title: "書き出しの設定…", subtitle: "ページ範囲・PNG・印刷・背景",
                     image: UIImage(systemName: "slider.horizontal.3"), attributes: pageAttributes) { [weak self] _ in
                guard let self else { return }
                self.prepareForExport()
                self.noteExporter.presentOptions(noteID: self.document.id, currentPage: self.currentPageIndex,
                                                 anchor: self.exportAnchor)
            },
            UIAction(title: "元データ（zip）で書き出す", subtitle: "ほかの端末・前のアプリで読み込める",
                     image: UIImage(systemName: "archivebox")) { [weak self] _ in
                guard let self else { return }
                self.prepareForExport()
                self.noteExporter.exportRaw(ids: [self.document.id], anchor: self.exportAnchor)
            },
        ]
        return UIMenu(title: "書き出す", image: UIImage(systemName: "square.and.arrow.up"), children: children)
    }

    /// 書きかけの文字・元に戻した線を確定して、保存の予定に入れる（書き出しはファイルから読むため）。
    private func prepareForExport() {
        endTextEditing()
        syncAfterUndoOrRedo()
    }

    /// 共有シート・印刷を出す場所（題名のメニューはバーのボタンではないので、上のバーから出す）。
    private var exportAnchor: NoteExportCoordinator.Anchor {
        let bar: UIView? = navigationController?.navigationBar
        return .view(bar ?? view)
    }
}
