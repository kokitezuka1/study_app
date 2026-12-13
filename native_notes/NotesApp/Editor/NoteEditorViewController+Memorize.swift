import UIKit

// 編集画面の「覚える」まわりの小さな足し（単語帳から暗記マーカーを置く）。
// 本体（NoteEditorViewController.swift）には呼び出しだけを置き、中身はここに分ける。

extension NoteEditorViewController {
    /// 単語帳で見つけた語句の場所に、暗記マーカー（横一本の帯）を置く。元に戻せる（changeStickers と同じ仕組み）。
    /// 色は今のアプリの付箋と同じく、そのページの付箋の数で5色を順に回す。
    func addVocabularyMarker(pageID: String, rect: CGRect) {
        guard let page = document.pages.first(where: { $0.id == pageID }),
              !rect.isNull, rect.width > 0, rect.height > 0 else { return }
        let before = page.stickers
        // 同じ場所にもう帯があれば、重ねない。
        if before.contains(where: { $0.rect.insetBy(dx: -1, dy: -1).contains(rect.insetBy(dx: 1, dy: 1)) }) { return }
        let palette = MarkerPalette.colors
        let color = palette[before.count % palette.count].argb
        let band = MarkerSticker.band(covering: rect, color: color)
        changeStickers(pageID: pageID, from: before, to: before + [band])
    }
}
