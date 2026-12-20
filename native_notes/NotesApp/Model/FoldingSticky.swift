import CoreGraphics
import Foundation

// しまえる付箋: テキストボックスに「見出し（題）」と「しまう・広げる」を足したもの。
// 保存はテキストボックス（TextNote）のまま、余りの項目（extra）に fold（しまっているか）・ft（見出し）を入れる。
// 前のアプリ（Flutter）は知らない項目をそのまま書き戻すので、行き来しても消えない（前のアプリではふつうの箱に見える）。
// 見出しの行をタップすると、しまう ⇄ 広げる。しまうと見出しの1行だけになる。
extension TextNote {
    nonisolated static let foldKey = "fold"
    nonisolated static let foldTitleKey = "ft"
    /// しまえる付箋の色（少し濃い黄色。ふつうの箱の薄い黄色と見分けやすく）。
    nonisolated static let foldingBoxColor = 0xFFFF_E082

    /// しまえる付箋か。
    nonisolated var isFoldable: Bool { extra[Self.foldKey] != nil }

    /// しまっているか。
    nonisolated var isFolded: Bool {
        if case .bool(let value)? = extra[Self.foldKey] { return value }
        return false
    }

    /// 決めてある見出し（AIの答えなら質問）。自分で貼った付箋は空。
    nonisolated var fixedFoldTitle: String? {
        if case .string(let value)? = extra[Self.foldTitleKey], !value.isEmpty { return value }
        return nil
    }

    /// 見出し（決めてある見出し → 本文の1行目の頭 → 「付箋」）。
    nonisolated var foldTitle: String {
        if let fixed = fixedFoldTitle { return fixed }
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.isEmpty ? "付箋" : String(first.prefix(24))
    }

    /// 見出しの行に出す文字（▸ しまっている ／ ▾ 広げている）。
    /// 自分で貼った付箋は、広げている時は本文と同じ1行目を繰り返さず「しまう」と出す。
    nonisolated var foldHeaderText: String {
        if isFolded { return "▸ " + foldTitle }
        return "▾ " + (fixedFoldTitle ?? "しまう")
    }

    /// しまう・広げる（箱の高さも合わせる）。
    nonisolated mutating func setFolded(_ folded: Bool) {
        extra[Self.foldKey] = .bool(folded)
        self = TextNoteDrawing.fitted(self)
    }

    /// 新しいしまえる付箋。rect は画像座標（高さは中身に合わせて直す）。
    nonisolated static func foldingSticky(id: String = NoteID.make(), rect: CGRect, title: String, text: String,
                                          fontSize: Double, folded: Bool, now: Date = Date()) -> TextNote {
        var note = TextNote(id: id, rect: rect, text: text, color: TextNote.defaultColor, fontSize: fontSize)
        note.boxStyle = 1
        note.boxColor = foldingBoxColor
        note.editedAt = Int(now.timeIntervalSince1970 * 1000)
        if !title.isEmpty { note.extra[foldTitleKey] = .string(title) }
        note.extra[foldKey] = .bool(folded)
        return TextNoteDrawing.fitted(note)
    }
}

enum FoldingStickyGeometry {
    /// 見出しの行の高さ（画像座標）。
    nonisolated static func headerHeight(_ note: TextNote) -> Double {
        TextNoteGeometry.singleLineHeight(fontSize: note.fontSize)
    }

    /// 点（画像座標）が、しまえる付箋の見出しの行の上か（回転は見ない。付箋は回さない前提）。
    nonisolated static func headerContains(_ note: TextNote, _ point: CGPoint) -> Bool {
        guard note.isFoldable, note.rect.contains(point) else { return false }
        return Double(point.y - note.rect.minY) <= headerHeight(note)
    }
}
