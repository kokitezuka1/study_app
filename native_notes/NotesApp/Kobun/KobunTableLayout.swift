import UIKit

/// 表の文字の見た目（画面用と、ノートに貼る画像用で替える）。
struct KobunTableStyle {
    var font: UIFont
    var boldFont: UIFont
    var textColor: UIColor
    var faintColor: UIColor
    var lineColor: UIColor
    var headerFill: UIColor
    var padX: CGFloat = 8
    var padY: CGFloat = 6
    var minColumnWidth: CGFloat = 48

    /// 画面用（ダイナミックタイプ・ダークモードに合わせる）。
    @MainActor
    static func screen(traits: UITraitCollection? = nil) -> KobunTableStyle {
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        let bold = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        return KobunTableStyle(
            font: font,
            boldFont: bold,
            textColor: .label,
            faintColor: .tertiaryLabel,
            lineColor: .separator,
            headerFill: .secondarySystemFill
        )
    }

    /// ノートに貼る画像用（白地。今のアプリの表の画像と同じ色）。
    static var paper: KobunTableStyle { KobunTableStyle(
        font: .systemFont(ofSize: 13),
        boldFont: .systemFont(ofSize: 13, weight: .bold),
        textColor: UIColor(red: 0x1B / 255, green: 0x22 / 255, blue: 0x30 / 255, alpha: 1),
        faintColor: UIColor(red: 0x8A / 255, green: 0x93 / 255, blue: 0xA3 / 255, alpha: 1),
        lineColor: UIColor(red: 0xB9 / 255, green: 0xC3 / 255, blue: 0xD3 / 255, alpha: 1),
        headerFill: UIColor(red: 0xE6 / 255, green: 0xED / 255, blue: 0xF8 / 255, alpha: 1)
    ) }
}

/// 表の並べ方（列の幅・行の高さ）。今のアプリの kobun_table_image.dart と同じ決め方:
/// 文字が1行に入る幅を基本に（全体の45%まで）、全体が横幅にちょうど合うよう伸び縮みさせる。
struct KobunTableLayout {
    var columnWidths: [CGFloat]
    /// 0 番目は見出しの行。
    var rowHeights: [CGFloat]
    /// 0 番目は見出しの行。各行は列の数だけ。
    var cells: [[NSAttributedString]]
    var width: CGFloat
    var height: CGFloat { rowHeights.reduce(0, +) }

    /// 列の数に合う、表の最小の幅（これより狭い画面では横にスクロールさせる）。
    static func minimumWidth(columns: Int, style: KobunTableStyle) -> CGFloat {
        CGFloat(columns) * max(style.minColumnWidth, style.font.pointSize * 4)
    }

    static func make(_ table: KobunTable, width: CGFloat, style: KobunTableStyle) -> KobunTableLayout {
        let cols = max(1, table.header.count)
        let inner = max(1, width)

        func paragraph(_ align: NSTextAlignment) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.alignment = align
            p.lineBreakMode = .byWordWrapping
            p.lineHeightMultiple = 1.1
            return p
        }
        let center = paragraph(.center)
        let left = paragraph(.left)

        var cells: [[NSAttributedString]] = []
        cells.append((0..<cols).map { c in
            NSAttributedString(string: c < table.header.count ? table.header[c] : "", attributes: [
                .font: style.boldFont, .foregroundColor: style.textColor, .paragraphStyle: center,
            ])
        })
        for row in table.rows {
            cells.append((0..<cols).map { c in
                let s = c < row.count ? row[c] : ""
                let isForm = table.isConjugationTable && c >= 2 && c <= 7
                let bold = table.isConjugationTable && c == 0
                return NSAttributedString(string: s, attributes: [
                    .font: bold ? style.boldFont : style.font,
                    .foregroundColor: s == "○" ? style.faintColor : style.textColor,
                    .paragraphStyle: isForm ? center : left,
                ])
            })
        }

        // 1行に入れたときの幅。
        var natural = [CGFloat](repeating: 0, count: cols)
        for c in 0..<cols {
            var w: CGFloat = 0
            for row in cells {
                let size = row[c].boundingRect(
                    with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                w = max(w, ceil(size.width))
            }
            natural[c] = min(w + style.padX * 2, inner * 0.45)
        }
        let sum = max(1, natural.reduce(0, +))
        var widths = natural.map { max(style.minColumnWidth, $0 * inner / sum) }
        let fix = inner / max(1, widths.reduce(0, +))
        widths = widths.map { $0 * fix }

        let heights = cells.map { row in
            var h: CGFloat = 0
            for c in 0..<cols {
                let bounds = row[c].boundingRect(
                    with: CGSize(width: max(1, widths[c] - style.padX * 2), height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                h = max(h, ceil(bounds.height))
            }
            return h + style.padY * 2
        }
        return KobunTableLayout(columnWidths: widths, rowHeights: heights, cells: cells, width: inner)
    }

    /// `origin` を左上にして描く（今の UIGraphics の文脈に）。
    func draw(at origin: CGPoint, style: KobunTableStyle) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let total = CGRect(x: origin.x, y: origin.y, width: width, height: height)
        if let headH = rowHeights.first {
            style.headerFill.setFill()
            context.fill(CGRect(x: origin.x, y: origin.y, width: width, height: headH))
        }
        var y = origin.y
        for (r, row) in cells.enumerated() {
            var x = origin.x
            for (c, text) in row.enumerated() where c < columnWidths.count {
                let rect = CGRect(x: x + style.padX, y: y + style.padY,
                                  width: max(1, columnWidths[c] - style.padX * 2),
                                  height: max(1, rowHeights[r] - style.padY * 2))
                text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                x += columnWidths[c]
            }
            y += rowHeights[r]
        }
        // 罫線。
        context.saveGState()
        style.lineColor.setStroke()
        context.setLineWidth(0.8)
        context.stroke(total)
        var ly = origin.y
        for h in rowHeights.dropLast() {
            ly += h
            context.move(to: CGPoint(x: origin.x, y: ly))
            context.addLine(to: CGPoint(x: origin.x + width, y: ly))
        }
        var lx = origin.x
        for w in columnWidths.dropLast() {
            lx += w
            context.move(to: CGPoint(x: lx, y: origin.y))
            context.addLine(to: CGPoint(x: lx, y: origin.y + height))
        }
        context.strokePath()
        context.restoreGState()
    }
}

/// 項目を、白地の1枚の画像にする（ノートに貼る用。今のアプリの renderKobunEntry と同じ見た目）。
enum KobunTableImage {
    static var accent: UIColor { UIColor(red: 0x2F / 255, green: 0x5F / 255, blue: 0xA8 / 255, alpha: 1) }
    static var titleFill: UIColor { UIColor(red: 0xF3 / 255, green: 0xF6 / 255, blue: 0xFB / 255, alpha: 1) }

    /// `layoutWidth` は点、`scale` 倍の細かさの画像にする。
    static func render(_ entry: KobunEntry, layoutWidth: CGFloat = 760, scale: CGFloat = 2) -> UIImage {
        let style = KobunTableStyle.paper
        let margin: CGFloat = 16
        let inner = layoutWidth - margin * 2

        let titleText = NSAttributedString(string: entry.title, attributes: [
            .font: UIFont.systemFont(ofSize: 22, weight: .bold), .foregroundColor: style.textColor,
        ])
        let tagText = NSAttributedString(string: entry.category, attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: accent,
        ])
        let titleSize = titleText.boundingRect(with: CGSize(width: inner - 120, height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        let tagSize = tagText.size()
        let titleH = ceil(titleSize.height) + 16

        struct Block {
            var caption: NSAttributedString
            var captionHeight: CGFloat
            var layout: KobunTableLayout
        }
        let blocks: [Block] = entry.tables.map { table in
            let cap = NSAttributedString(string: table.caption, attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: accent,
            ])
            return Block(caption: cap, captionHeight: ceil(cap.size().height),
                         layout: KobunTableLayout.make(table, width: inner, style: style))
        }
        let notes: [NSAttributedString] = entry.notes.map {
            NSAttributedString(string: "・\($0)", attributes: [
                .font: UIFont.systemFont(ofSize: 12), .foregroundColor: style.textColor,
            ])
        }
        let noteHeights = notes.map {
            ceil($0.boundingRect(with: CGSize(width: inner - 4, height: .greatestFiniteMagnitude),
                                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        }

        var height = margin + titleH + 12
        for b in blocks { height += b.captionHeight + 4 + b.layout.height + 12 }
        for h in noteHeights { height += h + 4 }
        height += margin - 4

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let size = CGSize(width: layoutWidth, height: ceil(height))
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            var y = margin
            let titleRect = CGRect(x: margin, y: y, width: inner, height: titleH)
            titleFill.setFill()
            UIBezierPath(roundedRect: titleRect, cornerRadius: 6).fill()
            accent.setFill()
            ctx.fill(CGRect(x: margin, y: y, width: 4, height: titleH))
            titleText.draw(with: CGRect(x: margin + 14, y: y + 8, width: inner - 120, height: titleSize.height + 2),
                           options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            tagText.draw(at: CGPoint(x: margin + inner - tagSize.width - 12, y: y + (titleH - tagSize.height) / 2))
            y += titleH + 12

            for b in blocks {
                b.caption.draw(at: CGPoint(x: margin + 2, y: y))
                y += b.captionHeight + 4
                b.layout.draw(at: CGPoint(x: margin, y: y), style: style)
                y += b.layout.height + 12
            }
            for (n, h) in zip(notes, noteHeights) {
                n.draw(with: CGRect(x: margin + 2, y: y, width: inner - 4, height: h + 2),
                       options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                y += h + 4
            }
        }
    }
}

/// 表1つを、画面の文字で描く（画像ではない。ダークモード・文字の大きさに合わせる）。
final class KobunTableView: UIView {
    let table: KobunTable
    private var layout: KobunTableLayout?
    private var style: KobunTableStyle
    private lazy var heightConstraint = heightAnchor.constraint(equalToConstant: 44)

    init(table: KobunTable) {
        self.table = table
        self.style = KobunTableStyle.screen()
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = Self.accessibilityText(table)
        heightConstraint.priority = .required
        heightConstraint.isActive = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (view: KobunTableView, _: UITraitCollection) in
            view.style = KobunTableStyle.screen(traits: view.traitCollection)
            view.layout = nil
            view.setNeedsLayout()
            view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 読み上げ用（見出しと各行を「、」でつなぐ）。
    static func accessibilityText(_ table: KobunTable) -> String {
        var lines = [table.caption]
        for row in table.rows {
            let pairs = zip(table.header, row).compactMap { h, v -> String? in
                v.isEmpty ? nil : "\(h) \(v == "○" ? "なし" : v)"
            }
            lines.append(pairs.joined(separator: "、"))
        }
        return lines.joined(separator: "。")
    }

    var minimumWidth: CGFloat {
        KobunTableLayout.minimumWidth(columns: table.header.count, style: style)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        if layout == nil || abs((layout?.width ?? 0) - bounds.width) > 0.5 {
            layout = KobunTableLayout.make(table, width: bounds.width, style: style)
            let h = ceil(layout?.height ?? 44)
            if abs(heightConstraint.constant - h) > 0.5 {
                heightConstraint.constant = h
            }
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let layout else { return }
        let clip = UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: layout.width, height: layout.height), cornerRadius: 8)
        UIGraphicsGetCurrentContext()?.saveGState()
        clip.addClip()
        layout.draw(at: .zero, style: style)
        UIGraphicsGetCurrentContext()?.restoreGState()
    }
}
