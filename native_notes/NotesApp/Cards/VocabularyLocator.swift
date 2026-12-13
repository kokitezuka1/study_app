import CoreGraphics
import Foundation

// ノートの単語帳の語句を、ページの上で探す（今のアプリの _locateVocabularyEntry と同じ考え方）。
// 今のアプリはページの画像を Vision で読み直していたが、ここではノート内検索と同じ文字の配置
// （PageTextIndex が読んだ PageTextLayout。PDF の文字・写真の文字・手書きの文字）とテキストボックスから探す。
// 見つけた枠は、文字の高さに合わせて少し広げる（今のアプリと同じ余白）。端末の中だけで探し、どこにも送らない。

enum VocabularyLocator {
    /// 見つけた語句の1か所。
    struct Hit: Equatable, Sendable {
        var pageIndex: Int
        var pageID: String
        /// 余白を足した枠（ページの画像座標）。
        var rect: CGRect
        /// その行の文字（一覧で見せる）。
        var line: String
    }

    /// 枠に余白を足してページの中に収める（今のアプリと同じ: 高さ×0.16 を、ページの幅×0.002〜0.012 に収める）。
    static func padded(_ rect: CGRect, pageSize: CGSize) -> CGRect {
        let low = pageSize.width * 0.002
        let high = pageSize.width * 0.012
        let padding = min(max(rect.height * 0.16, low), max(low, high))
        let bounds = CGRect(origin: .zero, size: pageSize)
        let out = rect.insetBy(dx: -padding, dy: -padding).intersection(bounds)
        return out.isNull ? rect : out
    }

    /// ページの中の、語句のすべての場所（読む順。余白つき）。
    static func rects(_ word: String, page: StudyPage, layout: PageTextLayout?) -> [CGRect] {
        let size = CGSize(width: page.imageWidth, height: page.imageHeight)
        return NoteSearch.highlightRects(word, page: page, layout: layout)
            .filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
            .map { padded($0, pageSize: size) }
    }

    /// ページの中の、語句の最初の場所。見つからなければ nil。
    static func locate(_ word: String, page: StudyPage, layout: PageTextLayout?) -> CGRect? {
        rects(word, page: page, layout: layout).first
    }

    /// すべてのページから探す（ページの順、ページの中は読む順）。limit を超えたら打ち切る。
    static func hits(_ term: String, pages: [StudyPage], layouts: [String: PageTextLayout], limit: Int = 30) -> [Hit] {
        var out: [Hit] = []
        for (i, page) in pages.enumerated() {
            let layout = layouts[page.id]
            for rect in rects(term, page: page, layout: layout) {
                out.append(Hit(pageIndex: i, pageID: page.id, rect: rect, line: lineText(at: rect, page: page, layout: layout) ?? term))
                if out.count >= limit { return out }
            }
        }
        return out
    }

    /// 枠に重なる行（無ければ、重なるテキストボックス）の文字。
    static func lineText(at rect: CGRect, page: StudyPage, layout: PageTextLayout?) -> String? {
        if let line = layout?.lines.first(where: { $0.bounds.intersects(rect) }) { return line.text }
        return page.textNotes.first(where: { $0.rect.intersects(rect) })?.text
    }
}
