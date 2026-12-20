import ImageIO
import PencilKit
import UIKit
import Vision

/// 答えを手で書く枠（PencilKit）。薄い罫線の上に書き、1つ戻す・消すができる。
/// 「Apple Pencil だけで描画」の設定が入っていれば、指では書かない。
@MainActor
final class AnswerPadView: UIView, PKCanvasViewDelegate {
    private let canvas = PKCanvasView()
    private let lines = PadLinesView()
    private let undoButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)
    private let placeholder = UILabel()
    let footerLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        clipsToBounds = true
        accessibilityIdentifier = "answerPad"

        lines.isUserInteractionEnabled = false
        lines.backgroundColor = .clear
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = UIPencilInteraction.prefersPencilOnlyDrawing ? .pencilOnly : .anyInput
        canvas.tool = PKInkingTool(.pen, color: .label, width: 4)
        canvas.delegate = self
        canvas.isScrollEnabled = false
        canvas.accessibilityLabel = "答えを書く枠"

        placeholder.text = "ここに答えを書く"
        placeholder.font = .preferredFont(forTextStyle: .subheadline)
        placeholder.textColor = .tertiaryLabel
        placeholder.isUserInteractionEnabled = false

        undoButton.setImage(UIImage(systemName: "arrow.uturn.backward"), for: .normal)
        LiquidGlass.adopt(undoButton)
        undoButton.accessibilityLabel = "1つ戻す"
        undoButton.addAction(UIAction { [weak self] _ in self?.undoStroke() }, for: .primaryActionTriggered)
        clearButton.setImage(UIImage(systemName: "trash"), for: .normal)
        LiquidGlass.adopt(clearButton)
        clearButton.accessibilityLabel = "消す"
        clearButton.addAction(UIAction { [weak self] _ in self?.clear() }, for: .primaryActionTriggered)

        footerLabel.font = .preferredFont(forTextStyle: .subheadline)
        footerLabel.numberOfLines = 2
        footerLabel.isHidden = true

        let buttons = UIStackView(arrangedSubviews: [undoButton, clearButton])
        buttons.axis = .vertical
        buttons.spacing = 4

        for v in [lines, canvas, placeholder, buttons, footerLabel] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: leadingAnchor),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor),
            lines.topAnchor.constraint(equalTo: topAnchor),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor),
            canvas.topAnchor.constraint(equalTo: topAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            placeholder.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            buttons.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            footerLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            footerLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            footerLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        updateButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var isEmpty: Bool { canvas.drawing.strokes.isEmpty }

    func clear() {
        canvas.drawing = PKDrawing()
        updateButtons()
    }

    private func undoStroke() {
        var d = canvas.drawing
        guard !d.strokes.isEmpty else { return }
        d.strokes.removeLast()
        canvas.drawing = d
        updateButtons()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        updateButtons()
    }

    private func updateButtons() {
        let empty = isEmpty
        undoButton.isEnabled = !empty
        clearButton.isEnabled = !empty
        placeholder.isHidden = !empty
    }

    /// 書いた線を、白地に黒の PNG にする（読み取り用）。何も書いていなければ nil。
    func pngForReading() -> Data? {
        let drawing = canvas.drawing
        guard !drawing.strokes.isEmpty else { return nil }
        let rect = drawing.bounds.insetBy(dx: -24, dy: -24)
        var ink: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = drawing.image(from: rect, scale: 2)
        }
        guard let ink else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = ink.scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: ink.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: ink.size))
            ink.draw(at: .zero)
        }
        return image.pngData()
    }

    /// 読み取りの結果を枠の下に出す（nil で消す）。
    func showFooter(_ text: String?, color: UIColor = .secondaryLabel) {
        footerLabel.text = text
        footerLabel.textColor = color
        footerLabel.isHidden = text == nil
    }
}

/// 書く位置の目安になる薄い罫線。
private final class PadLinesView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PadLinesView, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setStrokeColor(UIColor.separator.withAlphaComponent(0.5).cgColor)
        ctx.setLineWidth(1)
        var y = bounds.height * 0.68
        while y < bounds.height {
            ctx.move(to: CGPoint(x: 16, y: y))
            ctx.addLine(to: CGPoint(x: bounds.width - 16, y: y))
            y += 64
        }
        ctx.strokePath()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }
}

/// 手書きの文字を端末の中で読む（Vision。日本語と英語）。
enum HandwritingReader {
    static func read(png: Data) async -> String? {
        await Task.detached(priority: .userInitiated) { readNow(png: png) }.value
    }

    nonisolated static func readNow(png: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["ja-JP", "en-US"]
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        let text = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
