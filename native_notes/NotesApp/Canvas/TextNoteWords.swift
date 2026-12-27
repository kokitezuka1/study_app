import UIKit

/// テキストボックスの中の、字1つずつの場所（ページの画像座標）。描く時（TextNoteDrawing）と同じ組み方で並べて測る。
/// 解説の丸・下線を、箱ではなく言葉に合わせるために使う（ノート内検索の光らせ方は変えない）。
@MainActor
enum TextNoteWords {
    /// 字の枠の上と下（ベースラインから、字の大きさに対する割合）。漢字の上の端と、y・g の下の端が入る高さ。
    nonisolated static let above = 0.86
    nonisolated static let below = 0.18

    /// `words` のある所（箱の順、箱の中では読む順）。
    static func find(_ word: String, in page: StudyPage) -> [ExplainPlace] {
        page.textNotes.flatMap { note -> [ExplainPlace] in
            // 字を並べて測るのは、その言葉のある箱だけ。
            guard contains(word, note) else { return [] }
            let center = CGPoint(x: note.rect.midX, y: note.rect.midY)
            return parts(note).flatMap { ExplainWords.find(word, in: lines($0.note, text: $0.text, in: $0.rect)) }.map { place in
                ExplainPlace(lines: place.lines.map { ExplainWords.rotated($0, by: note.rotation, around: center) })
            }
        }
    }

    private static func contains(_ word: String, _ note: TextNote) -> Bool {
        let target = SearchText.normalize(word)
        guard !target.isEmpty else { return false }
        return parts(note).contains { part in
            SearchText.normalize(part.text).filter { !$0.isNewline }.contains(target)
        }
    }

    /// 箱の中の文字の置き場所（しまえる付箋は、見出しと、広げている時の本文）。TextNoteDrawing と同じ余白。
    private static func parts(_ note: TextNote) -> [(note: TextNote, text: String, rect: CGRect)] {
        let pad = CGFloat(TextNoteGeometry.padding(fontSize: note.fontSize))
        let r = note.rect
        guard note.isFoldable else { return [(note, note.text, r.insetBy(dx: pad, dy: pad))] }
        let header = CGFloat(FoldingStickyGeometry.headerHeight(note))
        var title = note
        title.bold = true
        var out = [(note: title, text: note.foldHeaderText, rect: CGRect(x: r.minX + pad, y: r.minY + pad, width: r.width - pad * 2, height: header - pad))]
        if !note.isFolded, !note.text.isEmpty {
            out.append((note, note.text, CGRect(x: r.minX + pad, y: r.minY + header + pad / 2, width: r.width - pad * 2, height: r.height - header - pad / 2)))
        }
        return out
    }

    /// 文字を `rect` の幅で並べた、行ごとの字の枠。
    static func lines(_ note: TextNote, text: String, in rect: CGRect) -> [TextLine] {
        guard rect.width > 0, !text.isEmpty else { return [] }
        let storage = NSTextStorage(string: text, attributes: TextNoteDrawing.attributes(for: note))
        let layout = NSLayoutManager()
        layout.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: rect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let ns = text as NSString
        let size = CGFloat(note.fontSize)
        var out: [TextLine] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { fragment, _, _, glyphs, _ in
            let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard range.length > 0 else { return }
            let baseline = rect.minY + fragment.minY + layout.location(forGlyphAt: glyphs.location).y
            let top = baseline - size * CGFloat(above), height = size * CGFloat(above + below)
            var line = ""
            var chars: [CGRect] = []
            ns.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { piece, at, _, _ in
                guard let piece else { return }
                let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: at, actualCharacterRange: nil), in: container)
                // Swift の1文字と数が合うように、1つに枠1つずつ（合字の中の字は、同じ枠になってもよい）。
                for character in piece {
                    line.append(character)
                    chars.append(CGRect(x: rect.minX + box.minX, y: top, width: box.width, height: height))
                }
            }
            guard !chars.isEmpty else { return }
            out.append(TextLine(text: line, bounds: chars.reduce(CGRect.null) { $0.union($1) }, chars: chars))
        }
        return out
    }
}
