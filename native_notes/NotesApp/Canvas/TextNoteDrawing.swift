import UIKit

/// テキストボックスの描き方（画面・PDF・サムネイルで共通）。
/// 画面で見る形と書き出した形がずれないよう、文字の組み方と余白はここだけで決める（Dart の text_note_style.dart と同じ値）。
enum TextNoteDrawing {
    /// 文字の飾り。`scale` は画像座標1あたりの大きさ（画面なら pt、PDF なら 1）。
    nonisolated static func attributes(for note: TextNote, scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let size = CGFloat(note.fontSize) * scale
        var font: UIFont = note.fontFamily.isEmpty ? .systemFont(ofSize: size) : (UIFont(name: note.fontFamily, size: size) ?? .systemFont(ofSize: size))
        var traits = font.fontDescriptor.symbolicTraits
        if note.bold { traits.insert(.traitBold) }
        if note.italic { traits.insert(.traitItalic) }
        if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        let paragraph = NSMutableParagraphStyle()
        let lineHeight = size * CGFloat(TextNoteGeometry.lineHeightRatio)
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.alignment = switch note.align {
        case 1: .center
        case 2: .right
        default: .left
        }
        paragraph.lineBreakMode = .byWordWrapping
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: InkBridge.uiColor(note.color),
            .paragraphStyle: paragraph,
            // 行の高さを広げた分、文字を行の真ん中に置く。
            .baselineOffset: (lineHeight - font.lineHeight) / 4,
        ]
        if note.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if note.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return attributes
    }

    /// 文字の高さ（画像座標）。幅 `width` の箱に入れたとき。
    nonisolated static func textHeight(_ note: TextNote, width: Double) -> Double {
        let inner = max(1, width - TextNoteGeometry.padding(fontSize: note.fontSize) * 2)
        let text = note.text.isEmpty ? " " : note.text
        let bounds = NSAttributedString(string: text, attributes: attributes(for: note)).boundingRect(
            with: CGSize(width: inner, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(Double(bounds.height))
    }

    /// 文字に合わせて高さを直した箱（幅と左上はそのまま）。
    nonisolated static func fitted(_ note: TextNote) -> TextNote {
        var n = note
        n.rect.size.height = CGFloat(TextNoteGeometry.boxHeight(
            textHeight: textHeight(note, width: Double(note.rect.width)), fontSize: note.fontSize))
        return n
    }

    /// 回転する前の箱を、`rect`（いまの座標）に描く。座標は左上が原点・y が下向き（UIKit と同じ向き）。
    /// `scale` は rect の座標で、画像座標1あたりの大きさ。
    nonisolated static func drawUnrotated(_ note: TextNote, in rect: CGRect, scale: CGFloat, context: CGContext) {
        let pad = CGFloat(TextNoteGeometry.padding(fontSize: note.fontSize)) * scale
        let radius = CGFloat(note.fontSize * 0.2) * scale
        if note.boxStyle == 1 {
            context.setFillColor(InkBridge.uiColor(note.boxColor).cgColor)
            context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath)
            context.fillPath()
        }
        UIGraphicsPushContext(context)
        NSAttributedString(string: note.text, attributes: attributes(for: note, scale: scale)).draw(
            with: rect.insetBy(dx: pad, dy: pad),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        UIGraphicsPopContext()
        if note.boxStyle == 2 {
            let width = CGFloat(note.fontSize * 0.06) * scale
            context.setStrokeColor(InkBridge.uiColor(note.boxColor).cgColor)
            context.setLineWidth(width)
            context.addPath(UIBezierPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), cornerRadius: radius).cgPath)
            context.strokePath()
        }
    }

    /// ページのテキストを全部描く層（PDF の書き出し・サムネイル）。座標はページの画像座標（y が下向き）。
    nonisolated static let layer: NotePageDrawing = { page, context in
        for note in page.textNotes where !note.text.isEmpty {
            context.saveGState()
            context.translateBy(x: note.rect.midX, y: note.rect.midY)
            context.rotate(by: CGFloat(note.rotation) * .pi / 180)
            let local = CGRect(x: -note.rect.width / 2, y: -note.rect.height / 2, width: note.rect.width, height: note.rect.height)
            drawUnrotated(note, in: local, scale: 1, context: context)
            context.restoreGState()
        }
    }
}
