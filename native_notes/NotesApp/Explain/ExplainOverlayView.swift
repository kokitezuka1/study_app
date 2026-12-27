import CoreText
import UIKit

/// 解説のカーソルと書き込みを、ページの上に重ねて描く面（触れない。ペン・指はそのまま下のページへ行く）。
/// ページの絵（PageCanvasView）の子として置くので、スクロール・拡大に付いて動く。ノートのデータには何も書かない。
@MainActor
final class ExplainOverlayView: UIView {
    /// ページの画像座標の大きさ。
    var imageSize: CGSize = .zero {
        didSet { if imageSize != oldValue { setNeedsLayout() } }
    }

    private var marks: [ExplainMark] = []
    private var cursor: CGPoint?
    private var layers: [Int: MarkLayer] = [:]
    private let marksView = UIView()
    private let cursorView = ExplainCursorView()

    /// 書き込み1つの層と、いま当てている中身（変わった所だけ直す）。
    private struct MarkLayer {
        var layer: CAShapeLayer
        var scale: CGFloat
        var characters: Int
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityIdentifier = "explainOverlay"
        marksView.isUserInteractionEnabled = false
        addSubview(marksView)
        cursorView.isHidden = true
        addSubview(cursorView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private var scale: CGFloat { imageSize.width > 0 ? bounds.width / imageSize.width : 0 }

    func show(marks: [ExplainMark], cursor: CGPoint?) {
        self.marks = marks
        self.cursor = cursor
        render()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        marksView.frame = bounds
        render()
    }

    private func render() {
        let k = scale
        guard k > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let ids = Set(marks.map(\.id))
        for (id, item) in layers where !ids.contains(id) {
            item.layer.removeFromSuperlayer()
            layers[id] = nil
        }
        for mark in marks { update(mark, k) }
        if let cursor {
            cursorView.isHidden = false
            cursorView.place(tip: CGPoint(x: cursor.x * k, y: cursor.y * k))
        } else {
            cursorView.isHidden = true
        }
    }

    private func update(_ mark: ExplainMark, _ k: CGFloat) {
        let fresh = layers[mark.id] == nil
        var item = layers[mark.id] ?? MarkLayer(layer: CAShapeLayer(), scale: 0, characters: -1)
        let layer = item.layer
        let color = InkBridge.uiColor(mark.argb)
        switch mark.shape {
        case .path(let points, let width), .band(let points, let width):
            if item.scale != k {
                let path = CGMutablePath()
                path.addLines(between: points.map { CGPoint(x: $0.x * k, y: $0.y * k) })
                layer.path = path
                layer.fillColor = nil
                layer.lineJoin = .round
                if case .band = mark.shape {
                    layer.lineCap = .butt
                    layer.lineWidth = width * k
                    layer.strokeColor = color.withAlphaComponent(0.32).cgColor
                    layer.compositingFilter = "multiplyBlendMode"
                } else {
                    layer.lineCap = .round
                    layer.lineWidth = max(width * k, 2)
                    layer.strokeColor = color.cgColor
                }
            }
            layer.strokeEnd = mark.progress
        case .text(let text, let rect, let fontSize, let handwritten):
            let count = Int((Double(text.count) * mark.progress).rounded())
            if item.scale != k || item.characters != count {
                let shown = String(text.prefix(count))
                layer.path = Self.textPath(shown, rect: CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k),
                                           fontSize: fontSize * k, handwritten: handwritten)
                layer.fillColor = color.cgColor
                // 下の字と重なっても読めるように、細い白の縁を付ける。
                layer.shadowColor = UIColor.white.cgColor
                layer.shadowOpacity = 1
                layer.shadowRadius = 1.5
                layer.shadowOffset = .zero
                item.characters = count
            }
        }
        // 自分で作った層は、粗い絵（1倍）のままにしない。
        layer.contentsScale = max(traitCollection.displayScale, 2)
        item.scale = k
        layers[mark.id] = item
        if fresh { marksView.layer.addSublayer(layer) }
    }

    /// 手書き風の書体（端末にある順）。
    static func font(size: CGFloat, handwritten: Bool) -> UIFont {
        if handwritten {
            for name in ["Klee-Medium", "KleeOne-Regular", "HiraMaruProN-W4"] {
                if let font = UIFont(name: name, size: size) { return font }
            }
        }
        return .systemFont(ofSize: size, weight: .medium)
    }

    /// 文字の形（枠の左上から、枠の幅で折り返す）。
    static func textPath(_ text: String, rect: CGRect, fontSize: CGFloat, handwritten: Bool) -> CGPath {
        let out = CGMutablePath()
        guard !text.isEmpty, fontSize > 0 else { return out }
        let string = NSAttributedString(string: text, attributes: [.font: font(size: fontSize, handwritten: handwritten)])
        let setter = CTFramesetterCreateWithAttributedString(string)
        // 高さは切れないように余らせる。
        let size = CGSize(width: rect.width, height: max(rect.height, fontSize * 2) * 3)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine] else { return out }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (line, origin) in zip(lines, origins) {
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { continue }
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let value = attributes[kCTFontAttributeName as String] else { continue }
                // CTRun の書体の属性は、いつも CTFont（代わりの書体に替わった字もここで分かる）。
                let font = value as! CTFont
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                for (glyph, position) in zip(glyphs, positions) {
                    guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                    // CoreText は上が正。画面の向きに返す。
                    let x = rect.minX + origin.x + position.x
                    let y = rect.minY + size.height - origin.y - position.y
                    out.addPath(path, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: y))
                }
            }
        }
        return out
    }
}

/// Duet のカーソル（矢印と名札）。先が指す所に来る。
@MainActor
private final class ExplainCursorView: UIView {
    private let arrow = CAShapeLayer()
    private let tag = UILabel()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        let color = InkBridge.uiColor(ExplainColor.purple.argb)
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: 21))
        path.addLine(to: CGPoint(x: 5.5, y: 16))
        path.addLine(to: CGPoint(x: 14.5, y: 15.5))
        path.close()
        arrow.path = path.cgPath
        arrow.fillColor = color.cgColor
        arrow.strokeColor = UIColor.white.cgColor
        arrow.lineWidth = 1.5
        arrow.lineJoin = .round
        arrow.contentsScale = 3
        layer.addSublayer(arrow)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        tag.text = "Duet"
        tag.font = .systemFont(ofSize: 11, weight: .semibold)
        tag.textColor = .white
        tag.textAlignment = .center
        tag.backgroundColor = color
        tag.layer.cornerRadius = 8
        tag.layer.cornerCurve = .continuous
        tag.clipsToBounds = true
        tag.frame = CGRect(x: 12, y: 19, width: 36, height: 16)
        addSubview(tag)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func place(tip: CGPoint) {
        frame.origin = tip
    }
}
